import BeeCore
import Foundation
import Observation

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

    /// Puts `newItem` in place without telling the model: it comes from the model.
    func replaceItem(_ newItem: RequestItem) {
        let handler = onChange
        onChange = nil
        item = newItem
        onChange = handler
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
