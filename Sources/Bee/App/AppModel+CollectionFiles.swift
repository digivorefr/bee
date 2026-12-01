import BeeCore
import Foundation

// MARK: - Collection files

extension AppModel {
    /// Where each collection has its file: the folder chosen in the settings, `~/Documents/Bee` otherwise.
    var collectionsFolderURL: URL {
        if storage.isEphemeral { return storage.dataDirectory.appendingPathComponent("Shared", isDirectory: true) }
        if let path = settings.collectionsFolder, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return documents.appendingPathComponent("Bee", isDirectory: true)
    }

    /// The identifiers a collection file cannot give to a request of its own: forks and one-off requests.
    var identifiersOutsideCollections: Set<UUID> {
        Set(workspace.forks.map(\.id)).union(workspace.scratchRequests.map(\.id))
    }

    func writeCollectionFiles() async {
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
}
