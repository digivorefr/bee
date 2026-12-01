import BeeCore
import Foundation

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

// MARK: - Selection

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

    /// Forgets the selection once what it names is gone.
    func repairSelection() {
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
}
