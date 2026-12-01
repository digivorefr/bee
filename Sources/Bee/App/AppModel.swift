import AppKit
import BeeCore
import LocalAuthentication
import Observation
import SwiftUI

/// The application's state: the workspace, its settings and history, the open requests, the lock and the notices.
/// Every change goes through `mutate(_:)`, which saves it. What it does is told by concern in its extensions:
/// navigation, requests, forks, collections, environments, secrets, collection files and notices.
@Observable
final class AppModel {
    private(set) var workspace = Workspace()
    var settings = AppSettings() {
        didSet {
            guard isLoaded, settings != oldValue else { return }
            // Turning the reveal gate off is itself gated: put it back, ask, then apply.
            if oldValue.requireAuthenticationToReveal, !settings.requireAuthenticationToReveal,
               !isRevealGateChangeAuthorized, !storage.isEphemeral {
                settings.requireAuthenticationToReveal = true
                Task { await disableRevealGate() }
                return
            }
            persistSettings()
            agents.settingsChanged()
        }
    }
    private(set) var history: [HistoryEntry] = []
    private(set) var vaultState: VaultState = .unlocked
    private(set) var isLoaded = false
    /// True while the Keychain is asked for the key again.
    private(set) var isUnlocking = false
    var selection: SidebarSelection?
    /// Notices waiting to be read, oldest first: the window shows the first, so none hides another.
    private(set) var notices: [Notice] = []
    var notice: Notice? { notices.first }

    /// Whether a newer version exists, and its installation.
    let updates: UpdateModel
    /// What AI agents may reach through the MCP relay, and the questions they raise.
    let agents = AgentModel()

    @ObservationIgnored let storage: DataLocation
    @ObservationIgnored private let store: WorkspaceStore
    @ObservationIgnored private let transport = URLSessionTransport()
    @ObservationIgnored let runner: RequestRunner
    /// The open requests. Changed here only: `session(for:)`, `refresh(_:)` and `closeSession(_:)`.
    @ObservationIgnored private(set) var sessions: [UUID: RequestSession] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The folder where each collection has its file, once the settings said where it is.
    @ObservationIgnored private(set) var collectionFiles: CollectionFolder?
    /// Collections whose own file could not be opened: their file in the collections folder is left alone.
    @ObservationIgnored private(set) var withheldCollections: Set<UUID> = []
    @ObservationIgnored private var lastRevealAuthorization: Date?
    @ObservationIgnored private var isRevealGateChangeAuthorized = false
    @ObservationIgnored let clipboard = SecretClipboard()

    private static let saveDelay: Duration = .milliseconds(600)
    /// Shorter than a day, so someone who opens Bee every morning is asked every morning.
    private static let updateCheckInterval: TimeInterval = 20 * 60 * 60
    private static let revealGracePeriod: TimeInterval = 30

    /// Read by AgentModel until it reads `storage`.
    @available(*, deprecated, renamed: "storage")
    var environment: DataLocation { storage }

    init(storage: DataLocation = .resolve()) {
        self.storage = storage
        updates = UpdateModel(restartsAfterInstall: !storage.isEphemeral)
        store = WorkspaceStore(directory: storage.dataDirectory, vault: storage.vault)
        runner = RequestRunner(transport: transport, scripts: JSScriptEngine(transport: transport))
        updates.beforeReplacing = { [weak self] in await self?.saveNow() }
        agents.model = self
    }

    // MARK: Loading and saving

    func load() async {
        guard !isLoaded else { return }
        await adopt(store.load())
    }

    /// Puts in place what the store read: at launch, and again once the data is unlocked. Locked, nothing
    /// was opened: the window says so, and nothing can change until the key is there.
    private func adopt(_ loaded: LoadedWorkspace) async {
        // Changes are refused meanwhile, and the settings are put back as saved, not changed by the person.
        isLoaded = false
        vaultState = loaded.vaultState
        workspace = loaded.isFirstLaunch ? SampleData.workspace() : loaded.workspace
        settings = loaded.settings
        withheldCollections = loaded.withheldCollections
        history = await store.loadHistory()
        var reading: CollectionFolder.Reading?
        if !isVaultLocked {
            // The collection files: what changed in them since the last time comes in, and a file Bee
            // does not know yet is a new collection.
            let files = CollectionFolder(
                folder: collectionsFolderURL, stateFile: storage.dataDirectory.appendingPathComponent("collection-files.json"),
                usesTrash: !storage.isEphemeral
            )
            collectionFiles = files
            reading = await files.read(
                into: workspace.collections, reserved: identifiersOutsideCollections, withheld: withheldCollections
            )
            if let reading { workspace.collections = reading.applied(to: workspace.collections) }
            // Forks catch up with what their originals became.
            workspace.forksFollowOriginals()
        }
        isLoaded = true
        agents.settingsChanged()
        guard !isVaultLocked else { return }
        // Every collection gets its file, and what the folder brought in is kept here.
        if loaded.isFirstLaunch || reading?.changed == true { scheduleSave() } else { await writeCollectionFiles() }
        for warning in reading?.warnings ?? [] { fail(warning) }
        // After an update, one line says so and where the changes are listed.
        if let version = WhatsNew.installedVersion, settings.lastRunVersion != version {
            if settings.lastRunVersion != nil {
                inform("Bee was updated to \(version). Help › \(WhatsNew.windowTitle) lists what changed.")
            }
            settings.lastRunVersion = version
        }
        // After the line that says Bee was updated, which it replaces: which variables became secret matters more.
        secureCredentialVariables()
        for warning in loaded.warnings { fail(warning) }
        repairSelection()
        if selection == nil, let first = workspace.collections.first?.allRequests.first {
            selection = .request(first.id)
        }
    }

    /// Asks about updates now if it is due, then again every hour: a copy left open for weeks is told too.
    func keepCheckingForUpdates() async {
        while !Task.isCancelled {
            await checkForUpdatesIfDue()
            try? await Task.sleep(for: .seconds(60 * 60))
        }
    }

    /// Asks whether a newer version is published, at most once a day, and says so when there is one.
    func checkForUpdatesIfDue() async {
        guard isLoaded, settings.checksForUpdates, updates.checksAutomatically(isEphemeral: storage.isEphemeral) else { return }
        if let last = settings.lastUpdateCheck, Date().timeIntervalSince(last) < Self.updateCheckInterval { return }
        let asked = Date()
        await updates.check(quietly: true)
        guard updates.lastAnswer.map({ $0 >= asked }) == true else {
            // Offline or refused: nothing is said, and the question is asked again within the hour.
            return
        }
        settings.lastUpdateCheck = asked
        if case .available(let release) = updates.phase {
            post(Notice(kind: .info, message: "Bee \(release.version) is available.", action: .showUpdate))
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            await self?.saveNow()
        }
    }

    /// Writes the workspace to disk immediately. Called before quitting.
    func saveNow() async {
        saveTask?.cancel()
        guard isLoaded else { return }
        do {
            // The lock state is captured with the snapshot: blanks loaded while locked must never
            // reach the vault, even if it is unlocked before this save runs.
            try await store.save(workspace, secretsHydrated: !isVaultLocked)
        } catch {
            fail("Bee could not save your changes: \(error.localizedDescription) Make room on the disk or check the data folder’s permissions, then make any change to try again.")
        }
        await writeCollectionFiles()
    }

    private func persistSettings() {
        let snapshot = settings
        Task { [store] in try? await store.saveSettings(snapshot) }
    }

    /// Every change to the workspace goes through here so it is saved.
    /// Refused while the data is locked or still being read: the workspace held then is about to be replaced,
    /// and a change made to it would be lost without a word.
    func mutate(_ body: (inout Workspace) -> Void) {
        guard isLoaded, !isVaultLocked else {
            fail(isVaultLocked ? "Your data is locked: unlock it first." : "Bee is still opening your data: try again in a moment.")
            return
        }
        body(&workspace)
        scheduleSave()
    }

    // MARK: Vault

    var isVaultLocked: Bool {
        if case .locked = vaultState { return true }
        return false
    }

    /// The sentence that says why the data is locked, `nil` when it is not.
    var vaultLockReason: String? {
        if case .locked(let reason) = vaultState { return reason }
        return nil
    }

    /// Asks the Keychain for the key again (the person may have denied the first prompt); once it is there,
    /// everything is read again. One try at a time: a second one would put in place what it read, perhaps
    /// before the key came, over what the first one read.
    func retryVaultUnlock() async {
        guard isVaultLocked, !isUnlocking else { return }
        isUnlocking = true
        defer { isUnlocking = false }
        let loaded = await store.unlockVault()
        guard loaded.vaultState == .unlocked else {
            vaultState = loaded.vaultState
            return
        }
        await adopt(loaded)
        for session in sessions.values { refresh(session) }
    }

    /// True when one request only has this identifier in all of Bee: no other collection, fork or one-off
    /// request answers to it.
    func holdsOnce(_ requestID: UUID) -> Bool {
        let inCollections = workspace.collections.reduce(0) { $0 + $1.allRequests.count { $0.id == requestID } }
        let elsewhere = workspace.forks.count { $0.id == requestID } + workspace.scratchRequests.count { $0.id == requestID }
        return inCollections + elsewhere == 1
    }

    // MARK: Sessions

    /// The live session of a request, created on first use. `nil` when the request no longer exists.
    func session(for requestID: UUID) -> RequestSession? {
        if let session = sessions[requestID] { return session }
        guard let located = locate(requestID) else { return nil }
        let session = RequestSession(item: located.item, collectionID: located.collectionID)
        session.onChange = { [weak self] session in self?.commit(session) }
        sessions[requestID] = session
        return session
    }

    func locate(_ requestID: UUID) -> (item: RequestItem, collectionID: UUID?)? {
        if let draft = workspace.scratchRequests.first(where: { $0.id == requestID }) {
            return (draft, nil)
        }
        // A fork lives where its original does.
        if let fork = workspace.fork(id: requestID) {
            return (fork.item, workspace.collection(containing: fork.originID)?.id)
        }
        for collection in workspace.collections {
            if let item = collection.request(id: requestID) { return (item, collection.id) }
        }
        return nil
    }

    private func commit(_ session: RequestSession) {
        if let previous = locate(session.id)?.item {
            let guarded = guardingSecrets(in: session.item, previous: previous)
            if guarded != session.item { session.replaceItem(guarded) }
        }
        var followers: [UUID] = []
        let isLocked = isVaultLocked
        // A file the person names here is one they chose: only those are sent.
        let named = session.item.filePaths.subtracting(locate(session.id)?.item.filePaths ?? [])
        mutate { workspace in
            workspace.chosenFiles.formUnion(named)
            if workspace.updateFork(session.item) { return }
            if let collectionID = session.collectionID,
               let index = workspace.collections.firstIndex(where: { $0.id == collectionID }) {
                workspace.collections[index].update(session.item)
                // The forks of this request follow it for the parts they have not changed. With the data
                // locked, what a fork changed cannot be told: nothing follows until it is unlocked.
                if !isLocked { followers = workspace.forksFollow(session.item) }
            } else if let index = workspace.scratchRequests.firstIndex(where: { $0.id == session.id }) {
                workspace.scratchRequests[index] = session.item
            }
        }
        for id in followers {
            if let follower = sessions[id] { refresh(follower) }
        }
    }

    /// Re-reads a session's request from the workspace after a change made elsewhere.
    func refresh(_ session: RequestSession) {
        guard let located = locate(session.id) else {
            sessions[session.id] = nil
            return
        }
        session.collectionID = located.collectionID
        if session.item != located.item { session.replaceItem(located.item) }
    }

    /// Stops what an open request is doing and forgets it: the request is gone, or no longer what it was.
    func closeSession(_ requestID: UUID) {
        sessions[requestID]?.task?.cancel()
        sessions[requestID] = nil
    }

    func dropSessions(in node: CollectionNode) {
        switch node {
        case .request(let request):
            closeSession(request.id)
        case .folder(let folder):
            folder.items.forEach(dropSessions)
        }
    }

    // MARK: Reveal gate

    /// True when a secret may be shown right now without asking again.
    var isRevealAuthorized: Bool {
        if storage.isEphemeral || !settings.requireAuthenticationToReveal { return true }
        guard let last = lastRevealAuthorization else { return false }
        return Date().timeIntervalSince(last) < Self.revealGracePeriod
    }

    /// Asks for Touch ID or the account password before a secret is shown or copied.
    func authorizeReveal() async -> Bool {
        if isRevealAuthorized { return true }
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            // Only a Mac with no password at all has nothing to ask; any other failure denies.
            return policyError?.code == LAError.passcodeNotSet.rawValue
        }
        do {
            let granted = try await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "reveal a secret"
            )
            if granted { lastRevealAuthorization = Date() }
            return granted
        } catch {
            return false
        }
    }

    /// Turns the reveal gate off after the person authenticated.
    private func disableRevealGate() async {
        lastRevealAuthorization = nil
        guard await authorizeReveal() else { return }
        isRevealGateChangeAuthorized = true
        settings.requireAuthenticationToReveal = false
        isRevealGateChangeAuthorized = false
    }

    // MARK: History

    func record(_ entry: HistoryEntry) {
        history.insert(entry, at: 0)
        let limit = max(settings.historyLimit, 1)
        if history.count > limit { history.removeLast(history.count - limit) }
        Task { [store] in try? await store.appendHistory(entry, limit: limit) }
    }

    /// Opens what was sent as a new draft, ready to send again.
    func reopen(_ entry: HistoryEntry) {
        if let sourceID = entry.sourceRequestID, locate(sourceID) != nil {
            selection = .request(sourceID)
        } else {
            addDraft(entry.request.duplicated())
        }
    }

    func removeHistory(_ entryID: UUID) {
        history.removeAll { $0.id == entryID }
        Task { [store] in try? await store.removeHistory(id: entryID) }
    }

    func clearHistory() {
        history = []
        Task { [store] in try? await store.clearHistory() }
    }

    // MARK: Notices

    /// Queues a notice. The same message is not queued twice, and a line of information that has not been
    /// read yet gives way to the next one: what stays is what matters to read.
    func post(_ notice: Notice) {
        guard !notices.contains(where: { $0.kind == notice.kind && $0.message == notice.message }) else { return }
        if notice.isPassing, let last = notices.indices.last, notices[last].isPassing {
            notices[last] = notice
        } else {
            notices.append(notice)
        }
    }

    func dismissNotice(_ id: Notice.ID) {
        notices.removeAll { $0.id == id }
    }
}
