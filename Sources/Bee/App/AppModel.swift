import AppKit
import BeeCore
import LocalAuthentication
import Observation
import SwiftUI

// MARK: - Navigation

/// What the sidebar selects and the detail area shows.
enum SidebarSelection: Hashable, Sendable {
    case request(UUID)
    case folder(UUID)
    case collection(UUID)
    case environment(UUID)
    case globals
    case history
}

/// The parts of a request, in wire order. A part is on the page only when the request has it
/// or the person just added it.
enum RequestSection: String, CaseIterable, Hashable, Sendable, Identifiable {
    case pathVariables, parameters, authorization, headers, body, preRequestScript, postResponseScript, settings

    var id: String { rawValue }

    /// True for a part that follows the address: it can be neither added nor removed.
    var followsAddress: Bool { self == .pathVariables }

    var title: String {
        switch self {
        case .pathVariables: "Path variables"
        case .parameters: "Parameters"
        case .authorization: "Authorization"
        case .headers: "Headers"
        case .body: "Body"
        case .preRequestScript: "Pre-request script"
        case .postResponseScript: "Post-response script"
        case .settings: "Settings"
        }
    }

    /// The title as it reads inside a sentence: "Changes path variables".
    var phrase: String { title.prefix(1).lowercased() + title.dropFirst() }
}

enum ResponseSection: String, CaseIterable, Hashable, Sendable, Identifiable {
    case headers, body, tests, variablesSet, console, requestSent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .headers: "Headers"
        case .body: "Body"
        case .tests: "Tests"
        case .variablesSet: "Variables set"
        case .console: "Console"
        case .requestSent: "Request sent"
        }
    }
}

/// A short message shown at the bottom of the window. Information passes after a few seconds; an error, or a
/// notice that offers something to do, stays until it is dismissed.
struct Notice: Identifiable, Equatable {
    enum Kind { case info, error }

    enum Action { case showUpdate }

    let id = UUID()
    var kind: Kind
    var message: String
    var action: Action?

    /// Information that goes away by itself.
    var isPassing: Bool { kind == .info && action == nil }
}

// MARK: - Request session

/// The live state of one open request: its editable content, its last exchange and its page layout.
/// Views bind to `item`; every change is committed to the workspace and saved by the model.
@Observable
final class RequestSession: Identifiable {
    let id: UUID
    var item: RequestItem {
        didSet { if item != oldValue { onChange?(self) } }
    }
    /// `nil` for a draft (a request not kept in a collection).
    var collectionID: UUID?

    var isSending = false
    var sendStartedAt: Date?
    var outcome: RunOutcome?
    /// The response as it may be drawn, copied or saved: secrets the server echoed back are masked.
    var shownResponse: HTTPResponse?
    /// True when `shownResponse` differs from what was received.
    var hidesEchoedSecrets = false
    var receivedAt: Date?
    /// Name of the environment the last exchange used.
    var sentEnvironmentName: String?

    var expandedRequestSections: Set<RequestSection>
    /// Parts the person added that are still empty.
    var addedRequestSections: Set<RequestSection> = []
    var expandedResponseSections: Set<ResponseSection> = [.body, .tests, .variablesSet]

    /// Path variable rows whose name left the address while this request was open. They come back
    /// with their value if the name does (an undo, a cut then paste); they are never saved.
    @ObservationIgnored private var retiredPathVariables: [KeyValue] = []

    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var onChange: ((RequestSession) -> Void)?

    init(item: RequestItem, collectionID: UUID?) {
        id = item.id
        self.item = item
        self.collectionID = collectionID
        expandedRequestSections = Set(RequestSection.allCases.filter { $0 != .settings })
    }

    /// The path variable rows to keep once the address becomes `address`. A row follows its variable
    /// through a rename typed one character at a time; a row whose name is gone is set aside.
    func pathVariables(for address: String) -> [KeyValue] {
        let result = PathVariables.reconcile(
            stored: item.pathVariables, aside: retiredPathVariables, address: address, previous: item.url
        )
        retiredPathVariables = result.aside
        return result.stored
    }

    /// True when the request has content for the part.
    func has(_ section: RequestSection) -> Bool {
        switch section {
        case .pathVariables: !PathVariables.names(in: item.url).isEmpty
        case .parameters: !item.queryParams.isEmpty
        case .authorization: item.auth.kind != .inherit
        case .headers: !item.headers.isEmpty
        case .body: item.body.mode != .none
        case .preRequestScript: !item.preRequestScript.isEmpty
        case .postResponseScript: !item.postResponseScript.isEmpty
        case .settings: item.settings != RequestSettings()
        }
    }

    func isVisible(_ section: RequestSection) -> Bool {
        has(section) || addedRequestSections.contains(section)
    }

    var visibleSections: [RequestSection] { RequestSection.allCases.filter(isVisible) }
    var absentSections: [RequestSection] {
        RequestSection.allCases.filter { !$0.followsAddress && !isVisible($0) }
    }

    /// Puts an absent part on the page, open.
    func add(_ section: RequestSection) {
        addedRequestSections.insert(section)
        expandedRequestSections.insert(section)
        if section == .authorization, item.auth.kind == .inherit { item.auth.kind = .bearer }
        if section == .body, item.body.mode == .none { item.body.mode = .raw }
    }

    /// Takes a part off the page and clears its content.
    func remove(_ section: RequestSection) {
        addedRequestSections.remove(section)
        switch section {
        case .pathVariables: break
        case .parameters: item.queryParams = []
        case .authorization: item.auth.kind = .inherit
        case .headers: item.headers = []
        case .body: item.body.mode = .none
        case .preRequestScript: item.preRequestScript = ""
        case .postResponseScript: item.postResponseScript = ""
        case .settings: item.settings = RequestSettings()
        }
    }
}

// MARK: - Application model

#if DEBUG
/// The key of a throwaway data folder (debug harness), in a file of that folder: never the Keychain.
private struct ThrowawayKeyProvider: VaultKeyProvider {
    let file: URL

    func loadKey() throws -> Data? {
        FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    }

    func storeKey(_ key: Data) throws {
        // Never over a key already there: data sealed with it would no longer open.
        try key.write(to: file, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: file.path)
    }

    func deleteKey() throws {
        try? FileManager.default.removeItem(at: file)
    }
}
#endif

/// Where the application keeps its data and how it protects secrets.
struct AppEnvironment {
    var dataDirectory: URL
    var vault: any SecretVault
    /// True when the data is throwaway (debug harness): no Keychain, no authentication prompts.
    var isEphemeral: Bool

    static func resolve() -> AppEnvironment {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["BEE_DATA_DIR"], !path.isEmpty {
            // Sealed for real, with a key kept in that folder instead of the Keychain: the data stays
            // readable from one run to the next, and no prompt comes up.
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            let vault = EncryptedFileVault(
                fileURL: directory.appendingPathComponent("secrets.vault"),
                keyProvider: ThrowawayKeyProvider(file: directory.appendingPathComponent("throwaway.key"))
            )
            return AppEnvironment(dataDirectory: directory, vault: vault, isEphemeral: true)
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let directory = support.appendingPathComponent("Bee", isDirectory: true)
        let vault = EncryptedFileVault(
            fileURL: directory.appendingPathComponent("secrets.vault"), keyProvider: KeychainKeyProvider()
        )
        return AppEnvironment(dataDirectory: directory, vault: vault, isEphemeral: false)
    }
}

@Observable
final class AppModel {
    private(set) var workspace = Workspace()
    var settings = AppSettings() {
        didSet {
            guard isLoaded, settings != oldValue else { return }
            // Turning the reveal gate off is itself gated: put it back, ask, then apply.
            if oldValue.requireAuthenticationToReveal, !settings.requireAuthenticationToReveal,
               !isRevealGateChangeAuthorized, !environment.isEphemeral {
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

    @ObservationIgnored let environment: AppEnvironment
    @ObservationIgnored private let store: WorkspaceStore
    @ObservationIgnored private let transport = URLSessionTransport()
    @ObservationIgnored private let runner: RequestRunner
    @ObservationIgnored private var sessions: [UUID: RequestSession] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The folder where each collection has its file, once the settings said where it is.
    @ObservationIgnored private var collectionFiles: CollectionFolder?
    /// Collections whose own file could not be opened: their file in the collections folder is left alone.
    @ObservationIgnored private var withheldCollections: Set<UUID> = []
    @ObservationIgnored private var lastRevealAuthorization: Date?
    @ObservationIgnored private var isRevealGateChangeAuthorized = false
    @ObservationIgnored private var clipboardClearTask: Task<Void, Never>?
    /// Change count of the pasteboard right after a secret was copied; `nil` when none is there.
    @ObservationIgnored private var copiedSecretChangeCount: Int?

    private static let saveDelay: Duration = .milliseconds(600)
    /// Shorter than a day, so someone who opens Bee every morning is asked every morning.
    private static let updateCheckInterval: TimeInterval = 20 * 60 * 60
    private static let revealGracePeriod: TimeInterval = 30
    private static let clipboardLifetime: Duration = .seconds(60)

    init(environment: AppEnvironment = .resolve()) {
        self.environment = environment
        updates = UpdateModel(restartsAfterInstall: !environment.isEphemeral)
        store = WorkspaceStore(directory: environment.dataDirectory, vault: environment.vault)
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
                folder: collectionsFolderURL, stateFile: environment.dataDirectory.appendingPathComponent("collection-files.json"),
                usesTrash: !environment.isEphemeral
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
        guard isLoaded, settings.checksForUpdates, updates.checksAutomatically(isEphemeral: environment.isEphemeral) else { return }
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

    // MARK: Collection files

    /// Where each collection has its file: the folder chosen in the settings, `~/Documents/Bee` otherwise.
    var collectionsFolderURL: URL {
        if environment.isEphemeral { return environment.dataDirectory.appendingPathComponent("Shared", isDirectory: true) }
        if let path = settings.collectionsFolder, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return documents.appendingPathComponent("Bee", isDirectory: true)
    }

    /// The identifiers a collection file cannot give to a request of its own: forks and one-off requests.
    private var identifiersOutsideCollections: Set<UUID> {
        Set(workspace.forks.map(\.id)).union(workspace.scratchRequests.map(\.id))
    }

    private func writeCollectionFiles() async {
        // Locked, the secrets held here are blank: a file would lose the variables its secret rows refer to.
        guard let collectionFiles, !isVaultLocked else { return }
        do {
            try await collectionFiles.write(workspace.collections)
        } catch {
            fail(
                "Bee could not write the collection files in \(collectionFiles.folder.path): \(error.localizedDescription) "
                    + "Check that the folder exists and can be written to, or choose another one in Settings › Collections."
            )
        }
    }

    /// Looks at the collections folder now and every two seconds: a file someone changed comes in.
    func keepReadingCollectionFiles() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            await readCollectionFiles()
        }
    }

    func readCollectionFiles() async {
        guard isLoaded, let collectionFiles, !isVaultLocked else { return }
        let reading = await collectionFiles.read(
            into: workspace.collections, reserved: identifiersOutsideCollections, withheld: withheldCollections
        )
        for warning in reading.warnings { fail(warning) }
        // The folder was read while the person may have gone on working: what it brought is merged into
        // the collections as they are now, and what was changed here meanwhile stays.
        let before = workspace.collections
        let merged = reading.applied(to: before)
        guard merged != before else {
            if reading.needsWriting { await writeCollectionFiles() }
            return
        }
        mutate { workspace in
            workspace.collections = merged
        }
        if !isVaultLocked {
            mutate { $0.forksFollowOriginals() }
        }
        for session in sessions.values { refresh(session) }
        repairSelection()
        // Said each time: a file is also how a request could be pointed somewhere else without a word.
        let names = merged.filter { collection in before.first { $0.id == collection.id } != collection }.map(\.name)
        if !names.isEmpty {
            inform("\(names.map { "“\($0)”" }.joined(separator: ", ")) changed in the collections folder. Bee took the changes in.")
        }
    }

    private func persistSettings() {
        let snapshot = settings
        Task { [store] in try? await store.saveSettings(snapshot) }
    }

    /// Every change to the workspace goes through here so it is saved.
    /// Refused while the data is locked or still being read: the workspace held then is about to be replaced,
    /// and a change made to it would be lost without a word.
    private func mutate(_ body: (inout Workspace) -> Void) {
        guard isLoaded, !isVaultLocked else {
            fail(isVaultLocked ? "Your data is locked: unlock it first." : "Bee is still opening your data: try again in a moment.")
            return
        }
        body(&workspace)
        scheduleSave()
    }

    // MARK: Vault

    /// Once: every plain variable named like a credential that holds a value of its own becomes a secret,
    /// and the person is told which. Earlier versions left a variable plain unless it was marked by hand.
    private func secureCredentialVariables() {
        guard !settings.securedCredentialVariables, !isVaultLocked else { return }
        settings.securedCredentialVariables = true
        var secured: [String] = []
        mutate { secured = $0.secureCredentialVariables() }
        guard !secured.isEmpty else { return }
        let names = secured.joined(separator: ", ")
        inform(secured.count == 1
            ? "A variable named like a credential is a secret now, its value in the vault: \(names)."
            : "\(secured.count) variables named like credentials are secrets now, their values in the vault: \(names).")
    }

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

    private func locate(_ requestID: UUID) -> (item: RequestItem, collectionID: UUID?)? {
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
            if guarded != session.item {
                let handler = session.onChange
                session.onChange = nil
                session.item = guarded
                session.onChange = handler
            }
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
    private func refresh(_ session: RequestSession) {
        guard let located = locate(session.id) else {
            sessions[session.id] = nil
            return
        }
        session.collectionID = located.collectionID
        if session.item != located.item {
            let handler = session.onChange
            session.onChange = nil
            session.item = located.item
            session.onChange = handler
        }
    }

    private func dropSessions(in node: CollectionNode) {
        switch node {
        case .request(let request):
            sessions[request.id]?.task?.cancel()
            sessions[request.id] = nil
        case .folder(let folder):
            folder.items.forEach(dropSessions)
        }
    }

    // MARK: Secret downgrades

    /// True when a secret may be shown right now without asking again.
    private var isRevealAuthorized: Bool {
        if environment.isEphemeral || !settings.requireAuthenticationToReveal { return true }
        guard let last = lastRevealAuthorization else { return false }
        return Date().timeIntervalSince(last) < Self.revealGracePeriod
    }

    /// Turning a secret back into a plain value would draw it. Unless the person just authenticated,
    /// the value is cleared instead, so unticking "secret" can never be a way to read one. A value that is
    /// only `{{placeholders}}` draws nothing: it stays, as the lock lets it go without asking.
    private func guardingSecrets(in item: RequestItem, previous: RequestItem) -> RequestItem {
        guard !isRevealAuthorized else { return item }
        let wasSecret = previous.secretSlots()
        let downgraded = Set(wasSecret.keys).subtracting(item.secretSlots().keys).filter { id in
            Self.drawsASecret(wasSecret[id] ?? "")
        }
        guard !downgraded.isEmpty else { return item }
        var item = item
        func clear(_ rows: inout [KeyValue]) {
            for index in rows.indices where downgraded.contains(rows[index].id) { rows[index].value = "" }
        }
        clear(&item.pathVariables)
        clear(&item.queryParams)
        clear(&item.headers)
        clear(&item.body.urlEncoded)
        for index in item.body.formData.indices where downgraded.contains(item.body.formData[index].id) {
            item.body.formData[index].value = ""
        }
        return item
    }

    private func guardingSecrets(in variables: [Variable], previous: [Variable]) -> [Variable] {
        guard !isRevealAuthorized else { return variables }
        let wasSecret = Set(previous.filter { $0.isSecret && Self.drawsASecret($0.value) }.map(\.id))
        return variables.map { variable in
            guard wasSecret.contains(variable.id), !variable.isSecret else { return variable }
            var variable = variable
            variable.value = ""
            return variable
        }
    }

    /// True when showing the value would show a secret: it is not empty, and not only `{{placeholders}}`.
    private static func drawsASecret(_ value: String) -> Bool {
        !value.isEmpty && !TemplateEngine.isPlaceholderOnly(value)
    }

    // MARK: Variables

    /// The variables visible to a request of the given collection, for placeholders in editors.
    func variableContext(collectionID: UUID?) -> VariableContext {
        variableContext(collectionID: collectionID, environmentID: workspace.activeEnvironmentID)
    }

    /// The variables a request reads when it is sent with the given environment, active or not.
    func variableContext(collectionID: UUID?, environmentID: UUID?) -> VariableContext {
        VariableContext(
            environment: workspace.environments.first { $0.id == environmentID }?.variables ?? [],
            collection: workspace.collections.first { $0.id == collectionID }?.variables ?? [],
            globals: workspace.globals
        )
    }

    // MARK: Requests

    /// Creates a request in the selected collection or folder, or as a draft, and selects it.
    @discardableResult
    func newRequest() -> UUID {
        let item = RequestItem()
        switch selection {
        case .collection(let id):
            addRequest(item, toCollection: id, folder: nil)
        case .folder(let id):
            if let collection = workspace.collection(containing: id) {
                addRequest(item, toCollection: collection.id, folder: id)
            } else {
                addDraft(item)
            }
        case .request(let id):
            let place = workspace.placeID(of: id)
            if let collection = workspace.collection(containing: place) {
                addRequest(item, toCollection: collection.id, folder: collection.ancestry(of: place)?.last?.id)
            } else {
                addDraft(item)
            }
        default:
            addDraft(item)
        }
        return item.id
    }

    func addDraft(_ item: RequestItem) {
        mutate { $0.scratchRequests.append(item) }
        selection = .request(item.id)
    }

    func addRequest(_ item: RequestItem, toCollection collectionID: UUID, folder folderID: UUID?) {
        mutate { workspace in
            guard let index = workspace.collections.firstIndex(where: { $0.id == collectionID }) else { return }
            workspace.collections[index].insert(.request(item), inFolder: folderID)
        }
        selection = .request(item.id)
    }

    func duplicateRequest(_ requestID: UUID) {
        guard let located = locate(requestID) else { return }
        let copy = located.item.duplicated(name: located.item.name + " copy")
        if let collectionID = located.collectionID,
           let collection = workspace.collections.first(where: { $0.id == collectionID }) {
            let place = workspace.placeID(of: requestID)
            addRequest(copy, toCollection: collectionID, folder: collection.ancestry(of: place)?.last?.id)
        } else {
            addDraft(copy)
        }
    }

    func renameRequest(_ requestID: UUID, to name: String) {
        // A fork has a name of its own; its request keeps the name of the original.
        if workspace.fork(id: requestID) != nil {
            renameFork(requestID, to: name)
            return
        }
        guard let session = session(for: requestID) else { return }
        session.item.name = name
    }

    // MARK: Forks

    func fork(id: UUID) -> RequestFork? { workspace.fork(id: id) }

    func forks(of requestID: UUID) -> [RequestFork] { workspace.forks(of: requestID) }

    func original(of fork: RequestFork) -> RequestItem? { workspace.collectionRequest(id: fork.originID) }

    /// Forks a request of a collection and selects the fork.
    @discardableResult
    func forkRequest(_ requestID: UUID) -> UUID? {
        // A fork copies the secrets of its original: with the data locked it would copy blanks, and a
        // merge would later put those blanks in the original.
        guard !isVaultLocked else {
            fail("Your data is locked, and a fork copies the secrets of its original. Unlock it, then fork.")
            return nil
        }
        var created: RequestFork?
        mutate { created = $0.addFork(of: requestID) }
        guard let created else {
            inform("Only a request kept in a collection can be forked.")
            return nil
        }
        selection = .request(created.id)
        return created.id
    }

    func renameFork(_ forkID: UUID, to name: String) {
        mutate { $0.renameFork(forkID, to: name) }
    }

    /// A fork holding a change an agent suggests. It is not selected: the person goes to it when they
    /// want to.
    func proposeFork(of requestID: UUID, named name: String, changed: RequestItem, by agent: String) -> UUID? {
        guard !isVaultLocked else { return nil }
        var created: UUID?
        mutate { workspace in
            guard let fork = workspace.addFork(of: requestID, name: name) else { return }
            workspace.suggest(changed, inFork: fork.id, by: agent)
            created = fork.id
        }
        return created
    }

    /// What an agent changes in a fork an agent suggested. False when it is no longer one to revise: the
    /// person edited it, it is being sent, or it is gone.
    func reviseFork(_ forkID: UUID, named name: String, changed: RequestItem, by agent: String) -> Bool {
        // Not while the person reviews its merge: what they merge is what they read.
        guard !isVaultLocked, workspace.fork(id: forkID)?.proposedBy != nil, sessions[forkID]?.isSending != true,
              ShellState.shared.mergingFork != forkID else { return false }
        mutate { workspace in
            workspace.suggest(changed, inFork: forkID, by: agent)
            workspace.renameFork(forkID, to: name)
        }
        if let session = sessions[forkID] { refresh(session) }
        return true
    }

    /// Removes a fork; its original is not touched.
    func discardFork(_ forkID: UUID) {
        guard let fork = workspace.fork(id: forkID) else { return }
        sessions[forkID]?.task?.cancel()
        sessions[forkID] = nil
        mutate { $0.removeFork(forkID) }
        if selection == .request(forkID) { selection = .request(fork.originID) }
    }

    /// Merges a fork into its original, removes it and shows the original.
    /// Returns whether the fork was merged.
    @discardableResult
    func mergeFork(_ forkID: UUID, keepingOriginal: Set<RequestPart> = []) -> Bool {
        guard let fork = workspace.fork(id: forkID) else { return false }
        guard !isVaultLocked else {
            fail("Your data is locked, so Bee cannot tell what this fork changed. Unlock it, then merge.")
            return false
        }
        var originalID: UUID?
        mutate { originalID = $0.mergeFork(forkID, keepingOriginal: keepingOriginal) }
        guard let originalID else {
            fail("The original of “\(fork.name)” is no longer in a collection, so there is nothing to merge into.")
            return false
        }
        sessions[forkID]?.task?.cancel()
        sessions[forkID] = nil
        for session in sessions.values { refresh(session) }
        selection = .request(originalID)
        inform("Merged “\(fork.name)” into “\(fork.item.name)”.")
        return true
    }

    /// Turns a fork into a request of the collection, beside its original.
    func keepForkAsRequest(_ forkID: UUID) {
        guard let fork = workspace.fork(id: forkID),
              let collection = workspace.collection(containing: fork.originID) else { return }
        var item = fork.item
        item.name = "\(fork.item.name) (\(fork.name))"
        let folderID = collection.ancestry(of: fork.originID)?.last?.id
        sessions[forkID]?.task?.cancel()
        sessions[forkID] = nil
        mutate { workspace in
            workspace.removeFork(forkID)
            guard let index = workspace.collections.firstIndex(where: { $0.id == collection.id }) else { return }
            workspace.collections[index].insert(.request(item), inFolder: folderID)
        }
        selection = .request(item.id)
    }

    /// After requests were deleted: their forks go with them.
    private func removeForks(ofRequestsIn nodes: [CollectionNode]) {
        var originals: Set<UUID> = []
        func collect(_ nodes: [CollectionNode]) {
            for node in nodes {
                switch node {
                case .request(let request): originals.insert(request.id)
                case .folder(let folder): collect(folder.items)
                }
            }
        }
        collect(nodes)
        guard workspace.forks.contains(where: { originals.contains($0.originID) }) else { return }
        var removed: [RequestFork] = []
        mutate { removed = $0.removeForks(ofOriginals: originals) }
        for fork in removed {
            sessions[fork.id]?.task?.cancel()
            sessions[fork.id] = nil
        }
    }

    /// How many forks the requests under a node have, for a deletion that asks first.
    func forkCount(in nodes: [CollectionNode]) -> Int {
        nodes.reduce(0) { total, node in
            switch node {
            case .request(let request): total + workspace.forks(of: request.id).count
            case .folder(let folder): total + forkCount(in: folder.items)
            }
        }
    }

    // MARK: Collections and folders

    // MARK: Order of the sidebar

    /// The collections in the order the sidebar shows them.
    var shownCollections: [Collection] { settings.collectionOrder.arranged(workspace.collections, name: \.name) }

    /// The environments in the order the sidebar shows them.
    var shownEnvironments: [BeeCore.Environment] { settings.environmentOrder.arranged(workspace.environments, name: \.name) }

    /// Puts a collection where the person dropped it: in the place of `target`, as the list is shown.
    /// From then on the collections keep the order the person gives them.
    func moveCollection(_ id: UUID, toPlaceOf target: UUID) {
        arrange(\.collections, by: \.collectionOrder, called: "Collections") { $0.moving(id, toPlaceOf: target, in: $1, name: \.name) }
    }

    /// Moves a collection one place up (`-1`) or down (`1`) the list as shown.
    func moveCollection(_ id: UUID, by step: Int) {
        arrange(\.collections, by: \.collectionOrder, called: "Collections") { $0.moving(id, by: step, in: $1, name: \.name) }
    }

    func moveEnvironment(_ id: UUID, toPlaceOf target: UUID) {
        arrange(\.environments, by: \.environmentOrder, called: "Environments") { $0.moving(id, toPlaceOf: target, in: $1, name: \.name) }
    }

    func moveEnvironment(_ id: UUID, by step: Int) {
        arrange(\.environments, by: \.environmentOrder, called: "Environments") { $0.moving(id, by: step, in: $1, name: \.name) }
    }

    /// Gives a list of the sidebar the order `move` makes of it, from the order it is shown in. A list
    /// sorted by name keeps the order the person gives it from then on.
    private func arrange<Item>(
        _ list: WritableKeyPath<Workspace, [Item]>, by order: WritableKeyPath<AppSettings, ListOrder>, called name: String,
        _ move: (ListOrder, [Item]) -> [Item]?
    ) {
        guard let arranged = move(settings[keyPath: order], workspace[keyPath: list]) else { return }
        mutate { $0[keyPath: list] = arranged }
        guard settings[keyPath: order] != .manual else { return }
        settings[keyPath: order] = .manual
        inform("\(name) now keep the order you give them. The menu of their heading sorts them by name again.")
    }

    @discardableResult
    func newCollection() -> UUID {
        let collection = Collection()
        mutate { $0.collections.append(collection) }
        selection = .collection(collection.id)
        return collection.id
    }

    @discardableResult
    func newFolder(inCollection collectionID: UUID, parent folderID: UUID?) -> UUID {
        let folder = Folder()
        mutate { workspace in
            guard let index = workspace.collections.firstIndex(where: { $0.id == collectionID }) else { return }
            workspace.collections[index].insert(.folder(folder), inFolder: folderID)
        }
        selection = .folder(folder.id)
        return folder.id
    }

    func collection(id: UUID) -> Collection? {
        workspace.collections.first { $0.id == id }
    }

    /// Replaces a collection's own fields (name, notes, variables, authorization, scripts).
    /// The tree of items is kept from the workspace so a stale copy can never drop requests.
    func updateCollection(_ collection: Collection) {
        mutate { workspace in
            guard let index = workspace.collections.firstIndex(where: { $0.id == collection.id }) else { return }
            var updated = collection
            updated.items = workspace.collections[index].items
            updated.variables = guardingSecrets(
                in: collection.variables, previous: workspace.collections[index].variables
            )
            workspace.collections[index] = updated
        }
    }

    func renameCollection(_ collectionID: UUID, to name: String) {
        guard var collection = collection(id: collectionID) else { return }
        collection.name = name
        updateCollection(collection)
    }

    func folder(id: UUID) -> Folder? {
        workspace.collection(containing: id)?.folder(id: id)
    }

    func renameFolder(_ folderID: UUID, to name: String) {
        guard var folder = folder(id: folderID) else { return }
        folder.name = name
        updateFolder(folder)
    }

    /// Replaces a folder's own fields; its items are kept from the workspace.
    func updateFolder(_ folder: Folder) {
        mutate { workspace in
            guard let index = workspace.collections.firstIndex(where: { $0.node(id: folder.id) != nil }),
                  let current = workspace.collections[index].folder(id: folder.id) else { return }
            var updated = folder
            updated.items = current.items
            workspace.collections[index].update(updated)
        }
    }

    func deleteCollection(_ collectionID: UUID) {
        guard let collection = collection(id: collectionID) else { return }
        collection.items.forEach(dropSessions)
        mutate { $0.collections.removeAll { $0.id == collectionID } }
        setRequestOrder(.manual, of: collectionID)
        removeForks(ofRequestsIn: collection.items)
        repairSelection()
    }

    /// Deletes a request, a folder or a draft.
    func deleteNode(_ nodeID: UUID) {
        if workspace.fork(id: nodeID) != nil {
            discardFork(nodeID)
            return
        }
        if workspace.scratchRequests.contains(where: { $0.id == nodeID }) {
            sessions[nodeID]?.task?.cancel()
            sessions[nodeID] = nil
            mutate { $0.scratchRequests.removeAll { $0.id == nodeID } }
        } else if let index = workspace.collections.firstIndex(where: { $0.node(id: nodeID) != nil }) {
            var removedNode: CollectionNode?
            mutate { workspace in
                removedNode = workspace.collections[index].remove(id: nodeID)
                if let removedNode { dropSessions(in: removedNode) }
            }
            if let removedNode { removeForks(ofRequestsIn: [removedNode]) }
        }
        repairSelection()
    }

    /// Moves a request, a folder or a draft into a collection (root when `folderID` is nil).
    func moveNode(_ nodeID: UUID, toCollection collectionID: UUID, folder folderID: UUID?, at position: Int? = nil) {
        guard let targetIndex = workspace.collections.firstIndex(where: { $0.id == collectionID }) else { return }
        // A fork stays with its original.
        guard workspace.fork(id: nodeID) == nil else { return }
        // A folder cannot move into itself or one of its descendants.
        if let folderID, workspace.collection(containing: nodeID)?.isFolder(folderID, within: nodeID) == true { return }
        mutate { workspace in
            var node: CollectionNode?
            if let draftIndex = workspace.scratchRequests.firstIndex(where: { $0.id == nodeID }) {
                node = .request(workspace.scratchRequests.remove(at: draftIndex))
            } else if let sourceIndex = workspace.collections.firstIndex(where: { $0.node(id: nodeID) != nil }) {
                node = workspace.collections[sourceIndex].remove(id: nodeID)
            }
            guard let node else { return }
            if !workspace.collections[targetIndex].insert(node, inFolder: folderID, at: position) {
                workspace.collections[targetIndex].insert(node, inFolder: nil)
            }
        }
        for session in sessions.values { refresh(session) }
    }

    /// Puts a request or a folder right before or right after another node of a collection as it is shown,
    /// as a person drops it there. A request from the drafts or from another collection moves there too.
    func moveNode(_ nodeID: UUID, beside target: UUID, after: Bool) {
        guard let landing = landing(of: nodeID, beside: target, after: after) else { return }
        // The rows are where they are shown: a collection sorted by name takes that order first.
        arrangeAsShown(landing.collectionID)
        moveNode(nodeID, toCollection: landing.collectionID, folder: landing.folderID, at: landing.index)
    }

    /// True when a request or a folder put right before or right after `target` would move.
    func canMoveNode(_ nodeID: UUID, beside target: UUID, after: Bool) -> Bool {
        landing(of: nodeID, beside: target, after: after) != nil
    }

    /// Where a request or a folder put beside `target` goes, said of its collection as shown: the order the
    /// collection takes as its own before it moves. A node of another collection, or a draft, has no place
    /// there yet: only the target's place counts.
    private func landing(of nodeID: UUID, beside target: UUID, after: Bool) -> (collectionID: UUID, folderID: UUID?, index: Int)? {
        guard let collection = workspace.collection(containing: target),
              let destination = shown(collection).destination(of: nodeID, beside: target, after: after) else { return nil }
        return (collection.id, destination.folderID, destination.index)
    }

    /// A collection as the sidebar shows what it holds.
    private func shown(_ collection: Collection) -> Collection {
        collection.arranged(requestOrder(of: collection.id))
    }

    /// What holds a request or a folder, itself included, as the sidebar shows it.
    private func shownSiblings(of nodeID: UUID) -> [CollectionNode]? {
        workspace.collection(containing: nodeID).flatMap { shown($0).siblings(of: nodeID) }
    }

    /// How the sidebar orders what a collection holds.
    func requestOrder(of collectionID: UUID) -> ListOrder {
        settings.requestOrders[collectionID.uuidString] ?? .manual
    }

    func setRequestOrder(_ order: ListOrder, of collectionID: UUID) {
        settings.requestOrders[collectionID.uuidString] = order == .manual ? nil : order
    }

    /// A collection sorted by name takes the order it is shown in as its own, as a person starts moving
    /// its requests by hand: from then on it keeps the order they give it.
    private func arrangeAsShown(_ collectionID: UUID) {
        let order = requestOrder(of: collectionID)
        guard order != .manual, let index = workspace.collections.firstIndex(where: { $0.id == collectionID }) else { return }
        let name = workspace.collections[index].name
        mutate { $0.collections[index].items = order.arrangedDeeply($0.collections[index].items) }
        setRequestOrder(.manual, of: collectionID)
        inform("“\(name)” now keeps the order you give its requests. Its menu sorts them by name again.")
    }

    /// Where a request or a folder stands among what holds it, as shown, and how many that holds.
    func position(of nodeID: UUID) -> (index: Int, count: Int)? {
        guard let siblings = shownSiblings(of: nodeID), let index = siblings.firstIndex(where: { $0.id == nodeID }) else { return nil }
        return (index, siblings.count)
    }

    /// Moves a request or a folder one place up (`-1`) or down (`1`) among what holds it, as shown.
    func moveNode(_ nodeID: UUID, by step: Int) {
        guard let siblings = shownSiblings(of: nodeID), let index = siblings.firstIndex(where: { $0.id == nodeID }),
              siblings.indices.contains(index + step) else { return }
        moveNode(nodeID, beside: siblings[index + step].id, after: step > 0)
    }

    private func repairSelection() {
        switch selection {
        case .request(let id) where locate(id) == nil,
             .folder(let id) where folder(id: id) == nil,
             .collection(let id) where collection(id: id) == nil,
             .environment(let id) where !workspace.environments.contains(where: { $0.id == id }):
            selection = nil
        default:
            break
        }
    }

    // MARK: Environments

    @discardableResult
    func newEnvironment() -> UUID {
        let environment = BeeCore.Environment()
        mutate { workspace in
            workspace.environments.append(environment)
            if workspace.activeEnvironmentID == nil { workspace.activeEnvironmentID = environment.id }
        }
        selection = .environment(environment.id)
        return environment.id
    }

    func updateEnvironment(_ environment: BeeCore.Environment) {
        mutate { workspace in
            guard let index = workspace.environments.firstIndex(where: { $0.id == environment.id }) else { return }
            var updated = environment
            updated.variables = guardingSecrets(
                in: environment.variables, previous: workspace.environments[index].variables
            )
            workspace.environments[index] = updated
        }
    }

    func renameEnvironment(_ environmentID: UUID, to name: String) {
        guard var environment = workspace.environments.first(where: { $0.id == environmentID }) else { return }
        environment.name = name
        updateEnvironment(environment)
    }

    func duplicateEnvironment(_ environmentID: UUID) {
        guard let source = workspace.environments.first(where: { $0.id == environmentID }) else { return }
        var copy = source
        copy.id = UUID()
        copy.name = source.name + " copy"
        copy.variables = source.variables.map { var variable = $0; variable.id = UUID(); return variable }
        mutate { $0.environments.append(copy) }
        selection = .environment(copy.id)
    }

    func deleteEnvironment(_ environmentID: UUID) {
        mutate { workspace in
            workspace.environments.removeAll { $0.id == environmentID }
            if workspace.activeEnvironmentID == environmentID {
                workspace.activeEnvironmentID = workspace.environments.first?.id
            }
        }
        repairSelection()
    }

    func setActiveEnvironment(_ environmentID: UUID?) {
        mutate { $0.activeEnvironmentID = environmentID }
    }

    func updateGlobals(_ variables: [Variable]) {
        mutate { $0.globals = guardingSecrets(in: variables, previous: $0.globals) }
    }

    // MARK: Sending

    func send(_ session: RequestSession) {
        send(session, with: workspace.activeEnvironmentID)
    }

    /// What one send brought back, as it was when it ended: another send of the same request, or the
    /// person revealing what the response hides, does not change it.
    nonisolated struct Sent: Sendable {
        var outcome: RunOutcome
        /// The response with every secret known to the run masked.
        var masked: HTTPResponse?
        var receivedAt: Date
        var environmentName: String?
    }

    /// Sends with the given environment, which need not be the active one (an agent names the one it
    /// sends with): the one the person works with stays as it is. `done` is told what this send brought
    /// back, and nothing when the request was already being sent.
    /// `staysOnOrigin`: a redirect to another origin is not followed (an agent's send goes where the person agreed).
    func send(_ session: RequestSession, with environmentID: UUID?, staysOnOrigin: Bool = false, done: ((Sent) -> Void)? = nil) {
        guard !session.isSending else { return }
        var sent = workspace
        sent.activeEnvironmentID = environmentID
        // A fork is sent from the place of its original: same folders, authorization and scripts.
        let input = RunInput(
            item: session.item, collectionID: session.collectionID, workspace: sent, settings: settings,
            placeID: workspace.fork(id: session.id)?.originID, staysOnOrigin: staysOnOrigin
        )
        let environmentName = sent.activeEnvironment?.name
        session.isSending = true
        session.sendStartedAt = Date()
        session.task = Task { [weak self, runner] in
            let outcome = await runner.run(input)
            let shown = await Task.detached { AppModel.masking(outcome.response, with: outcome.redactor) }.value
            guard let self else { return }
            session.isSending = false
            session.sendStartedAt = nil
            session.task = nil
            session.shownResponse = shown
            session.hidesEchoedSecrets = shown?.headers != outcome.response?.headers
                || shown?.body != outcome.response?.body
            // The address a response came from can carry a secret (a path variable, a parameter):
            // it is then never used to name a saved file.
            if let sent = outcome.sentRequest?.url, sent.contains(Redactor.mask) { session.shownResponse?.finalURL = nil }
            session.outcome = outcome
            let receivedAt = Date()
            session.receivedAt = receivedAt
            session.sentEnvironmentName = environmentName
            done?(Sent(outcome: outcome, masked: shown, receivedAt: receivedAt, environmentName: environmentName))
            if !outcome.variableChanges.isEmpty {
                // To the environment the scripts ran with, whichever is active by now.
                mutate { $0.apply(outcome.variableChanges, collectionID: session.collectionID, environmentID: environmentID) }
            }
            record(outcome.historyEntry)
        }
    }

    func cancel(_ session: RequestSession) {
        session.task?.cancel()
    }

    /// A copy of the response where every secret known to the run is masked in headers and in a
    /// textual body, whatever its charset. Binary bodies are left as received.
    nonisolated static func masking(_ response: HTTPResponse?, with redactor: Redactor) -> HTTPResponse? {
        guard var response, !redactor.isEmpty else { return response }
        if let address = response.finalURL?.absoluteString, redactor.redact(address) != address {
            response.finalURL = nil
        }
        response.headers = response.headers.map { HeaderEntry(name: $0.name, value: redactor.redact($0.value)) }
        response.body = redactor.redact(body: response.body)
        return response
    }

    // MARK: History

    private func record(_ entry: HistoryEntry) {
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

    // MARK: Import and export

    /// Imports a Postman or Bee file. Returns a sentence describing what was added.
    @discardableResult
    func importData(_ data: Data) throws -> String {
        switch Importer.detect(data) {
        case .postmanCollection, .beeCollection:
            let collection = try Importer.collection(from: data)
            mutate { $0.collections.append(collection) }
            selection = .collection(collection.id)
            return "Imported collection “\(collection.name)” (\(Wording.counted(collection.allRequests.count, "request", "requests")))."
        case .postmanEnvironment, .beeEnvironment:
            let environment = try Importer.environment(from: data)
            mutate { $0.environments.append(environment) }
            selection = .environment(environment.id)
            return "Imported environment “\(environment.name)” (\(Wording.counted(environment.variables.count, "variable", "variables")))."
        case nil:
            throw ImportError.unrecognizedFormat
        }
    }

    /// Creates a draft from a cURL command.
    func importCurl(_ command: String) throws {
        addDraft(try CurlCodec.parse(command))
    }

    func exportData(forCollection collectionID: UUID) throws -> Data? {
        guard let collection = collection(id: collectionID) else { return nil }
        return try BeeArchive.data(for: collection)
    }

    func exportData(forEnvironment environmentID: UUID) throws -> Data? {
        guard let environment = workspace.environments.first(where: { $0.id == environmentID }) else { return nil }
        return try BeeArchive.data(for: environment)
    }

    /// The request as a cURL command in template form; secret values are never included.
    func curlCommand(for session: RequestSession) -> String {
        let collection = session.collectionID.flatMap { collection(id: $0) }
        let folders = collection?.ancestry(of: workspace.placeID(of: session.id)) ?? []
        let auth = RequestBuilder.effectiveAuth(for: session.item, folders: folders, collection: collection)
        return CurlCodec.command(for: session.item, auth: auth)
    }

    // MARK: Secrets

    /// Asks for Touch ID or the account password before a secret is shown or copied.
    func authorizeReveal() async -> Bool {
        if environment.isEphemeral || !settings.requireAuthenticationToReveal { return true }
        if let last = lastRevealAuthorization, Date().timeIntervalSince(last) < Self.revealGracePeriod {
            return true
        }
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

    /// Copies text to the clipboard and says so with `notice`, which never holds a secret. A secret stays on
    /// this Mac (no Universal Clipboard), is marked concealed in the same write (clipboard managers skip it),
    /// and is removed after a minute or when Bee quits, if it is still there.
    func copy(_ text: String, isSecret: Bool = false, saying notice: String) {
        inform(notice)
        let pasteboard = NSPasteboard.general
        clipboardClearTask?.cancel()
        copiedSecretChangeCount = nil
        guard isSecret else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return
        }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setString(text, forType: .string)
        pasteboard.writeObjects([item])
        copiedSecretChangeCount = pasteboard.changeCount
        clipboardClearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.clipboardLifetime)
            guard !Task.isCancelled else { return }
            self?.clearCopiedSecret()
        }
    }

    /// Removes a copied secret from the clipboard if nothing replaced it since.
    func clearCopiedSecret() {
        guard let changeCount = copiedSecretChangeCount else { return }
        copiedSecretChangeCount = nil
        if NSPasteboard.general.changeCount == changeCount { NSPasteboard.general.clearContents() }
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

    func report(_ error: any Error) {
        fail(error.localizedDescription)
    }

    /// An error in Bee's own words: what happened, and what to do.
    func fail(_ message: String) {
        post(Notice(kind: .error, message: message))
    }

    func inform(_ message: String) {
        post(Notice(kind: .info, message: message))
    }
}
