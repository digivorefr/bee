import BeeCore
import Foundation

extension AppModel {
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
        closeSession(forkID)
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
        closeSession(forkID)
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
        closeSession(forkID)
        mutate { workspace in
            workspace.removeFork(forkID)
            guard let index = workspace.collections.firstIndex(where: { $0.id == collection.id }) else { return }
            workspace.collections[index].insert(.request(item), inFolder: folderID)
        }
        selection = .request(item.id)
    }

    /// After requests were deleted: their forks go with them.
    func removeForks(ofRequestsIn nodes: [CollectionNode]) {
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
        for fork in removed { closeSession(fork.id) }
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
}
