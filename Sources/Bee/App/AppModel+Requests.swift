import BeeCore
import Foundation

extension AppModel {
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
}
