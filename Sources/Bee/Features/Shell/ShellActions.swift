import AppKit
import BeeCore
import SwiftUI

/// What the sidebar, the menus and the pages do alike: create, delete after asking when it matters, import, export.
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
