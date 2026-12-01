import AppKit
import BeeCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Metrics

/// Sizes the shell needs that `Theme` does not name yet, built on its values.
enum ShellMetrics {
    static let sidebarMinWidth: CGFloat = 240
    static let sidebarIdealWidth: CGFloat = 280
    static let sidebarMaxWidth: CGFloat = 360
    /// One step of the collections tree.
    static let indent: CGFloat = Theme.Space.l
    static let chevronColumn: CGFloat = Theme.Space.l
    static let glyphColumn: CGFloat = Theme.Space.xl
    /// Holds the longest method (`OPTIONS`) at caption size.
    static let methodColumn: CGFloat = Theme.Space.xxl + Theme.Space.xl
    /// From the text of a sidebar row to halfway to the next one: where the line of a drop is drawn.
    static let rowGap: CGFloat = Theme.Space.nudge
    /// The line of honey where a drop would land, and the ring round a row it would go into.
    static let dropLine: CGFloat = 2
    /// The cell resting on that line.
    static let dropCell: CGFloat = Theme.Size.caption - 4
    static let variableNameColumn: CGFloat = 220
    static let settingsWidth: CGFloat = 460
    /// The measure of the text that says the data is locked.
    static let lockedTextWidth: CGFloat = 420
    static let pageMaxWidth: CGFloat = 860
    /// Stacked under the request, the response leaves the request this share of the height below the
    /// request line (counted as this allowance), and never less than the minimum.
    static let requestLineAllowance: CGFloat = 96
    static let stackedRequestShare: CGFloat = 0.45
    static let stackedRequestMinHeight: CGFloat = 160

    // MARK: Windows and sheets

    static let windowMinSize = CGSize(width: 760, height: 480)
    static let windowDefaultSize = CGSize(width: 1280, height: 800)
    /// The What's New and the update windows.
    static let dialogWindowMinWidth: CGFloat = 440
    static let whatsNewWindowMinHeight: CGFloat = 320
    static let whatsNewWindowDefaultSize = CGSize(width: 560, height: 640)
    static let updateWindowMinHeight: CGFloat = 200
    static let updateWindowDefaultSize = CGSize(width: 520, height: 420)
    /// A sheet: the merge review, an agent's question.
    static let sheetWidth: CGFloat = 540
    /// The parts a merge review lists, before they scroll.
    static let mergePartsMaxHeight: CGFloat = 360
    /// What an agent asks to send, before it scrolls.
    static let agentContentMaxHeight: CGFloat = 220
    static let noticeLifetime: Duration = .seconds(5)
    /// How long opening the data may take before the window says it is opening.
    static let openingDelay: Duration = .milliseconds(400)
}

// MARK: - Shell state

/// What the window remembers while the application runs: which tree rows are open, the row being
/// renamed, and the deletion waiting for confirmation.
@Observable
final class ShellState {
    static let shared = ShellState()

    /// The event monitor that turns a double-click on a sidebar row into a rename, and a click
    /// outside the name being edited into the end of that rename.
    @ObservationIgnored var clickMonitor: Any?
    /// Keeps the name being edited; set by the row while its field is open.
    @ObservationIgnored var commitRename: (() -> Void)?

    enum PendingDelete: Identifiable, Equatable {
        case collection(id: UUID, name: String, requestCount: Int, forkCount: Int)
        case folder(id: UUID, name: String, requestCount: Int, forkCount: Int)
        case request(id: UUID, name: String, forkCount: Int)
        case environment(id: UUID, name: String)
        case fork(id: UUID, name: String)

        var id: UUID {
            switch self {
            case .collection(let id, _, _, _), .folder(let id, _, _, _), .request(let id, _, _),
                 .environment(let id, _), .fork(let id, _): id
            }
        }

        var title: String {
            switch self {
            case .collection(_, let name, let count, _):
                "Delete the collection “\(name)” and its \(Self.requests(count))?"
            case .folder(_, let name, let count, _):
                "Delete the folder “\(name)” and its \(Self.requests(count))?"
            case .request(_, let name, let forks):
                "Delete the request “\(name)” and its \(forks == 1 ? "fork" : "\(forks) forks")?"
            case .environment(_, let name):
                "Delete the environment “\(name)”?"
            case .fork(_, let name):
                "Discard the fork “\(name)”?"
            }
        }

        var message: String {
            switch self {
            case .collection(_, _, _, let forks), .folder(_, _, _, let forks):
                forks == 0 ? "This cannot be undone."
                    : "The \(forks == 1 ? "fork" : "\(forks) forks") of its requests \(forks == 1 ? "is" : "are") deleted too. This cannot be undone."
            case .request: "What the forks changed is lost. This cannot be undone."
            case .environment: "Its variables and secrets are removed from this Mac. This cannot be undone."
            case .fork: "What it changed is lost. The original is not touched."
            }
        }

        var confirmLabel: String {
            switch self {
            case .collection: "Delete collection"
            case .folder: "Delete folder"
            case .request: "Delete request"
            case .environment: "Delete environment"
            case .fork: "Discard fork"
            }
        }

        private static func requests(_ count: Int) -> String {
            Wording.counted(count, "request", "requests")
        }
    }

    /// Collections are open unless listed here; folders are closed unless listed here.
    private var toggled: Set<UUID> = []
    var renaming: SidebarSelection?
    var renameText = ""
    var pendingDelete: PendingDelete?
    /// The fork whose merge is being reviewed.
    var mergingFork: UUID?
    /// The collection, environment, request or folder being dragged, and where it would land.
    var picked: Picked?
    private(set) var landing: Landing?

    /// A row taken by the pointer: a collection, an environment, or a request or folder (a node).
    struct Picked: Equatable {
        enum List { case collections, environments, nodes }

        let token = UUID()
        let list: List
        let id: UUID
    }

    /// Where the picked one would land: a line drawn above or below a row, or a row drawn round when it
    /// would go into it. Nothing in the list moves while the drag goes on (the list follows the pointer by
    /// its rows, which must stay where they are); the rows move once it is dropped.
    struct Landing: Equatable {
        enum Mark: Equatable { case above, below, into }
        /// Where a request or a folder goes: beside a node, or into a folder (or a collection, with none).
        enum Place: Equatable {
            case beside(UUID, after: Bool)
            case into(collection: UUID, folder: UUID?)
        }

        /// The row under the pointer: leaving it takes the mark away.
        let target: UUID
        /// The row the mark is drawn on, and how.
        let row: UUID
        let mark: Mark
        /// For a request or a folder, where it goes.
        var place: Place?
    }

    /// What a row under the pointer is, for a request or a folder dragged over it.
    enum NodeTarget {
        case request
        case folder(collection: UUID)
        /// A fork: what is dropped on it goes after its original, under which it stands.
        case fork(original: UUID)
        case collection
    }

    /// Changes the mark only when it changes: a pointer moving over a row says so many times a second.
    private func mark(_ new: Landing?) {
        if landing != new { landing = new }
    }

    /// The mark of a row, if the drag in flight draws one on it.
    func mark(of row: UUID) -> Landing.Mark? {
        landing?.row == row ? landing?.mark : nil
    }

    /// What a row hands to a drag as it begins: its payload, the row noted as picked up on the way.
    func picking(_ list: Picked.List, _ id: UUID, as payload: String) -> String {
        pickUp(list, id)
        return payload
    }

    /// A row is picked up. Unless told otherwise (a harness), the drag is watched: once the button is up
    /// and no drop came, the line goes.
    func pickUp(_ list: Picked.List, _ id: UUID, watchingMouse: Bool = true) {
        let started = Picked(list: list, id: id)
        picked = started
        mark(nil)
        guard watchingMouse else { return }
        Task { @MainActor in
            while picked?.token == started.token, NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(60))
            }
            // A drop on the list arrives as the button comes up, once what was dragged is read.
            try? await Task.sleep(for: .milliseconds(800))
            if picked?.token == started.token { putDown() }
        }
    }

    /// The pointer over `target` (`isOver`) or leaving it. `order` is the list as shown; `lastRow` the
    /// last row a target fills on screen (a collection and what it holds). The picked one takes the place
    /// of the target: below it coming from above, above it coming from below.
    func hover(_ list: Picked.List, over target: UUID, isOver: Bool, order: [UUID], lastRow: (UUID) -> UUID = { $0 }) {
        guard isOver else {
            if landing?.target == target { mark(nil) }
            return
        }
        guard let picked, picked.list == list, picked.id != target,
              let from = order.firstIndex(of: picked.id), let to = order.firstIndex(of: target) else {
            mark(nil)
            return
        }
        mark(from < to ? Landing(target: target, row: lastRow(target), mark: .below) : Landing(target: target, row: target, mark: .above))
    }

    /// A request or a folder over `row`, the pointer at `fraction` of its height from the top (`nil` when
    /// it leaves). Over a request: before it in its upper half, after it in its lower half. Over a folder:
    /// before it at its top, into it below. Over a collection: into it, at the end.
    func hoverNode(over row: UUID, at fraction: CGFloat?, as kind: NodeTarget, in model: AppModel) {
        guard let fraction else {
            if landing?.target == row { mark(nil) }
            return
        }
        guard let picked, picked.list == .nodes, picked.id != row else {
            mark(nil)
            return
        }
        func beside(_ target: UUID, after: Bool) -> Landing? {
            guard model.canMoveNode(picked.id, beside: target, after: after) else { return nil }
            // After a request, past the forks that stand under it.
            let below = model.workspace.forks(of: target).last?.id ?? target
            return Landing(target: row, row: after ? below : target, mark: after ? .below : .above, place: .beside(target, after: after))
        }
        func into(_ collection: UUID, folder: UUID?) -> Landing? {
            if let folder, model.workspace.collection(containing: folder)?.isFolder(folder, within: picked.id) == true { return nil }
            return Landing(target: row, row: folder ?? collection, mark: .into, place: .into(collection: collection, folder: folder))
        }
        switch kind {
        case .request: mark(beside(row, after: fraction >= 0.5))
        case .folder(let collection): mark(fraction < 0.3 ? beside(row, after: false) : into(collection, folder: row))
        case .fork(let original): mark(beside(original, after: true))
        case .collection: mark(into(row, folder: nil))
        }
    }

    /// A request or a folder dropped: it goes where the mark said. False when none was picked up.
    func dropNode(in model: AppModel) -> Bool {
        let place = landing?.place
        return drop(.nodes) { id in
            switch place {
            case .beside(let target, let after): model.moveNode(id, beside: target, after: after)
            case .into(let collection, let folder): model.moveNode(id, toCollection: collection, folder: folder)
            case nil: break
            }
        }
    }

    /// Dropped: `move` puts the picked one where it goes, the others moving aside. False when nothing of
    /// this list was picked up.
    func drop(_ list: Picked.List, move: @escaping (UUID) -> Void) -> Bool {
        guard let done = picked, done.list == list else { return false }
        putDown()
        // Once the drag is over, not while the list still ends it: its rows then move with an animation.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.snappy(duration: 0.25)) { move(done.id) }
        }
        return true
    }

    /// Dropped `dragged`, of `list`: it moves once the drag is over, or at once when no pick-up was seen to start.
    func drop(_ list: Picked.List, dragged: UUID, move: @escaping (UUID) -> Void) {
        if !drop(list, move: move) { move(dragged) }
    }

    func putDown() {
        picked = nil
        mark(nil)
    }

    func isCollectionExpanded(_ id: UUID) -> Bool { !toggled.contains(id) }
    func isFolderExpanded(_ id: UUID) -> Bool { toggled.contains(id) }

    func toggle(_ id: UUID) {
        if toggled.contains(id) { toggled.remove(id) } else { toggled.insert(id) }
    }

    /// Opens a collection, and one of its folders, so that what goes there is on screen.
    func expand(collection: UUID, folder: UUID?) {
        toggled.remove(collection)
        if let folder { toggled.insert(folder) }
    }

    /// Opens every row above the selected one so it is on screen.
    func reveal(_ selection: SidebarSelection?, in workspace: Workspace) {
        let nodeID: UUID
        switch selection {
        // A fork is shown under its original.
        case .request(let id): nodeID = workspace.placeID(of: id)
        case .folder(let id): nodeID = id
        default: return
        }
        guard let collection = workspace.collection(containing: nodeID) else { return }
        expand(collection: collection.id, folder: nil)
        for folder in collection.ancestry(of: nodeID) ?? [] { expand(collection: collection.id, folder: folder.id) }
    }

    func beginRename(_ selection: SidebarSelection, name: String) {
        renameText = name
        renaming = selection
    }

    func cancelRename() {
        renaming = nil
        commitRename = nil
    }
}

// MARK: - Model conveniences

extension AppModel {
    /// The name of what is selected, for the window title.
    var selectionTitle: String {
        switch selection {
        case .request(let id): session(for: id)?.item.name ?? "Bee"
        case .folder(let id): folder(id: id)?.name ?? "Bee"
        case .collection(let id): collection(id: id)?.name ?? "Bee"
        case .environment(let id): environment(id: id)?.name ?? "Bee"
        case .globals: "Globals"
        case .history: "History"
        case nil: "Bee"
        }
    }

    /// Where the selected thing lives, or what it is.
    var selectionBreadcrumb: String {
        switch selection {
        case .request(let id):
            let place = workspace.placeID(of: id)
            guard let collection = workspace.collection(containing: place) else { return "Draft" }
            let path = path(in: collection, to: place)
            return fork(id: id).map { "Fork “\($0.name)” · \(path)" } ?? path
        case .folder(let id):
            guard let collection = workspace.collection(containing: id) else { return "Folder" }
            return path(in: collection, to: id)
        case .collection: return "Collection"
        case .environment: return "Environment"
        case .globals: return "Variables for every environment"
        case .history, nil: return ""
        }
    }

    private func path(in collection: Collection, to nodeID: UUID) -> String {
        ([collection.name] + (collection.ancestry(of: nodeID) ?? []).map(\.name)).joined(separator: " › ")
    }

    func environment(id: UUID) -> BeeCore.Environment? {
        workspace.environments.first { $0.id == id }
    }

    /// Where a new folder goes for the current selection: the selected collection or folder, or
    /// the folder that holds the selected request.
    var newFolderTarget: (collectionID: UUID, folderID: UUID?)? {
        switch selection {
        case .collection(let id):
            return collection(id: id).map { ($0.id, nil) }
        case .folder(let id):
            return workspace.collection(containing: id).map { ($0.id, id) }
        case .request(let id):
            let place = workspace.placeID(of: id)
            guard let collection = workspace.collection(containing: place) else { return nil }
            return (collection.id, collection.ancestry(of: place)?.last?.id)
        default:
            return nil
        }
    }

    /// The collection the selection belongs to.
    var selectedCollectionID: UUID? {
        switch selection {
        case .collection(let id): collection(id: id)?.id
        case .folder(let id): workspace.collection(containing: id)?.id
        case .request(let id): workspace.collection(containing: workspace.placeID(of: id))?.id
        default: nil
        }
    }

    /// The selected request when it can be forked: one kept in a collection, not itself a fork.
    var forkableRequestID: UUID? {
        guard case .request(let id) = selection, workspace.collectionRequest(id: id) != nil else { return nil }
        return id
    }

    var selectedFork: RequestFork? {
        guard case .request(let id) = selection else { return nil }
        return fork(id: id)
    }

    var selectedRequestID: UUID? {
        if case .request(let id) = selection { return id }
        return nil
    }
}

extension Folder {
    /// Every request in the folder, at any depth.
    var requestCount: Int {
        items.reduce(0) { total, node in
            switch node {
            case .request: total + 1
            case .folder(let folder): total + folder.requestCount
            }
        }
    }
}

// MARK: - Actions shared by the sidebar and the menus

enum ShellActions {
    // MARK: Creating

    static func newFolder(_ model: AppModel) {
        guard let target = model.newFolderTarget else {
            model.inform("A folder lives in a collection. Select a collection or a folder first.")
            return
        }
        newFolder(model, inCollection: target.collectionID, parent: target.folderID)
    }

    static func newRequest(_ model: AppModel, inCollection collectionID: UUID, folder folderID: UUID?) {
        ShellState.shared.expand(collection: collectionID, folder: folderID)
        model.addRequest(RequestItem(), toCollection: collectionID, folder: folderID)
    }

    static func newFolder(_ model: AppModel, inCollection collectionID: UUID, parent folderID: UUID?) {
        ShellState.shared.expand(collection: collectionID, folder: folderID)
        model.newFolder(inCollection: collectionID, parent: folderID)
    }

    // MARK: Deleting

    /// Deletes a folder at once when it holds no request; asks first otherwise.
    static func deleteFolder(_ folder: Folder, model: AppModel) {
        let count = folder.requestCount
        if count == 0 {
            model.deleteNode(folder.id)
        } else {
            ShellState.shared.pendingDelete = .folder(
                id: folder.id, name: folder.name, requestCount: count, forkCount: model.forkCount(in: folder.items)
            )
        }
    }

    /// Deletes a request at once unless it has forks, which would go with it.
    static func deleteRequest(_ requestID: UUID, name: String, model: AppModel) {
        let forks = model.forks(of: requestID).count
        if forks == 0 {
            model.deleteNode(requestID)
        } else {
            ShellState.shared.pendingDelete = .request(id: requestID, name: name, forkCount: forks)
        }
    }

    static func deleteCollection(_ collection: Collection, model: AppModel) {
        let count = collection.allRequests.count
        if count == 0 {
            model.deleteCollection(collection.id)
        } else {
            ShellState.shared.pendingDelete = .collection(
                id: collection.id, name: collection.name, requestCount: count,
                forkCount: model.forkCount(in: collection.items)
            )
        }
    }

    /// Asks first: the variables and secrets of an environment cannot be told from its row.
    static func deleteEnvironment(_ environment: BeeCore.Environment) {
        ShellState.shared.pendingDelete = .environment(id: environment.id, name: environment.name)
    }

    static func confirm(_ pending: ShellState.PendingDelete, model: AppModel) {
        switch pending {
        case .collection(let id, _, _, _): model.deleteCollection(id)
        case .folder(let id, _, _, _), .request(let id, _, _): model.deleteNode(id)
        case .environment(let id, _): model.deleteEnvironment(id)
        case .fork(let id, _): model.discardFork(id)
        }
    }

    /// Shows what merging a fork would change. Locked, Bee cannot tell what a fork changed in a secret: it says
    /// so instead of opening a review that could not be acted on.
    static func reviewMerge(of fork: RequestFork, model: AppModel) {
        guard !model.isVaultLocked else {
            model.fail("Your data is locked, so Bee cannot tell what this fork changed. Unlock it, then merge.")
            return
        }
        ShellState.shared.mergingFork = fork.id
    }

    /// Discards a fork at once when it changed nothing; asks first otherwise.
    static func discardFork(_ fork: RequestFork, model: AppModel) {
        // With the data locked, a fork that only changed a secret looks unchanged: ask anyway.
        if fork.changedParts.isEmpty, !model.isVaultLocked {
            model.discardFork(fork.id)
        } else {
            ShellState.shared.pendingDelete = .fork(id: fork.id, name: fork.name)
        }
    }

    // MARK: Import

    static func importFromPanel(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.title = "Import"
        panel.prompt = "Import"
        panel.message = "Choose Postman exports or Bee archives."
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls, model: model)
    }

    /// Imports each file. One notice tells what was added; each file that could not be imported has its own.
    @discardableResult
    static func importFiles(_ urls: [URL], model: AppModel) -> Bool {
        let files = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "json" }
        guard !files.isEmpty else {
            model.fail("Bee imports .json files: Postman exports and Bee archives. Drop one of those.")
            return false
        }
        var added: [String] = []
        defer { if !added.isEmpty { model.inform(added.joined(separator: " ")) } }
        for url in files {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                added.append(try model.importData(data))
            } catch let error as ImportError {
                model.fail("“\(url.lastPathComponent)” was not imported. \(error.localizedDescription)")
            } catch {
                model.fail(
                    "Bee could not read “\(url.lastPathComponent)”: \(error.localizedDescription) Check the file, then try again."
                )
            }
        }
        return !added.isEmpty
    }

    static func importCurlFromClipboard(_ model: AppModel) {
        let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            model.fail("The clipboard holds no text. Copy a cURL command, then try again.")
            return
        }
        do {
            try model.importCurl(text)
            model.inform("Created a draft from the cURL command.")
        } catch {
            model.fail(
                "The clipboard does not hold a cURL command Bee can read. Copy a command that starts with “curl”, then try again."
            )
        }
    }

    // MARK: Export

    static func exportSelectedCollection(_ model: AppModel) {
        guard let id = model.selectedCollectionID else {
            model.inform("Select a collection to export it.")
            return
        }
        exportCollection(id, model: model)
    }

    static func exportCollection(_ collectionID: UUID, model: AppModel) {
        guard let collection = model.collection(id: collectionID) else { return }
        export(named: collection.name, kind: "collection", model: model) {
            try model.exportData(forCollection: collectionID)
        }
    }

    static func exportEnvironment(_ environmentID: UUID, model: AppModel) {
        guard let environment = model.environment(id: environmentID) else { return }
        export(named: environment.name, kind: "environment", model: model) {
            try model.exportData(forEnvironment: environmentID)
        }
    }

    private static func export(named name: String, kind: String, model: AppModel, data: () throws -> Data?) {
        let panel = NSSavePanel()
        panel.title = "Export \(kind)"
        panel.prompt = "Export"
        panel.message = "Secret values are not written to the file."
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = CollectionFolder.fileName(for: name)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let content = try data() else { return }
            try content.write(to: url, options: .atomic)
            model.inform("Exported the \(kind) “\(name)” to \(url.lastPathComponent), without its secrets.")
        } catch {
            model.fail(
                "Bee could not export “\(name)”: \(error.localizedDescription) Choose another location, then try again."
            )
        }
    }
}
