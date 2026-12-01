import Foundation
import Testing
@testable import BeeCore

/// What an agent may not change in a request it proposes a change to (README, Agents).
@Suite struct AgentProposalTests {
    private let token = Variable(name: "token", value: "s3cret-token", isSecret: true)
    private let plain = Variable(name: "page", value: "2")

    /// One request for the whole test: the collection and the proposal must name the same one.
    private let original = RequestItem(
        name: "List", method: .get, url: "https://api.x.test:8443/items",
        queryParams: [KeyValue(key: "key", value: "abc", isSecret: true), KeyValue(key: "q", value: "1")],
        headers: [KeyValue(key: "X-Session", value: "{{token}}", isSecret: true), KeyValue(key: "Accept", value: "*/*")]
    )

    private func propose(
        _ arguments: [String: JSONValue], to item: RequestItem? = nil, collection: Collection? = nil,
        forkCount: Int = 0, revises: Bool = false
    ) -> Result<RequestItem, AgentProposal.Refusal> {
        let collection = collection ?? Collection(name: "API", items: [.request(original)])
        return AgentProposal.apply(
            .object(arguments), to: item ?? original, original: original, in: collection,
            among: [token, plain], forkCount: forkCount, revises: revises
        )
    }

    private func refusal(_ result: Result<RequestItem, AgentProposal.Refusal>) -> AgentProposal.Refusal? {
        if case .failure(let refusal) = result { refusal } else { nil }
    }

    @Test func aProposalChangesWhatItNames() throws {
        let changed = try propose([
            "method": .string("post"),
            "url": .string("https://api.x.test:8443/items/{{page}}?key=\(URLTemplate.mask)&q=2"),
            "headers": .object(["Content-Type": .string("application/json"), "accept": .string("application/json")]),
            "remove_headers": .array([.string("X-Missing")]),
            "body": .string("{\"page\": {{page}}}"),
        ]).get()
        #expect(changed.method == .post)
        #expect(changed.url == "https://api.x.test:8443/items/{{page}}")
        // The secret row written as it is listed keeps its value; the other takes the new one.
        #expect(changed.queryParams.map(\.value) == ["abc", "2"])
        #expect(changed.headers.map { "\($0.key): \($0.value)" } == [
            "X-Session: {{token}}", "Accept: application/json", "Content-Type: application/json",
        ])
        #expect(changed.body.mode == .raw)
        #expect(changed.body.raw == "{\"page\": {{page}}}")
    }

    @Test func aRemovedHeaderIsTurnedOffNotDeleted() throws {
        let changed = try propose(["remove_headers": .array([.string("ACCEPT")])]).get()
        let accept = try #require(changed.headers.first { $0.key == "Accept" })
        #expect(!accept.isEnabled)
        #expect(accept.value == "*/*")
    }

    @Test func aRequestDoesNotPileUpForks() {
        #expect(refusal(propose([:], forkCount: AgentProposal.forksPerRequest)) == .tooManyForks)
        #expect(refusal(propose([:], forkCount: AgentProposal.forksPerRequest, revises: true)) == nil)
    }

    @Test func aProposalTooLargeIsRefused() {
        #expect(refusal(propose(["body": .string(String(repeating: "x", count: AgentProposal.sizeLimit + 1))])) == .tooLarge)
        let headers = (0...AgentProposal.headerCountLimit).map { ("X-H\($0)", JSONValue.string("v")) }
        #expect(refusal(propose(["headers": .object(Dictionary(uniqueKeysWithValues: headers))])) == .tooLarge)
    }

    @Test func anAddressAMethodOrAHeaderStaysOnOneReadableLine() {
        #expect(refusal(propose(["url": .string("https://api.x.test:8443/a\nb")])) == .notOneLine)
        #expect(refusal(propose(["url": .string("https://api.x.test:8443/\u{202E}gpj")])) == .notOneLine)
        #expect(refusal(propose(["headers": .object(["X-A": .string("a\tb")])])) == .notOneLine)
        #expect(refusal(propose(["method": .string(String(repeating: "G", count: 21))])) == .notOneLine)
        let long = "https://api.x.test:8443/" + String(repeating: "a", count: AgentProposal.addressLimit)
        #expect(refusal(propose(["url": .string(long)])) == .notOneLine)
    }

    @Test func anUnknownMethodIsRefused() {
        #expect(refusal(propose(["method": .string("FETCH")])) == .unknownMethod("FETCH"))
    }

    @Test func aSecretParameterIsThePersons() {
        #expect(refusal(propose(["url": .string("https://api.x.test:8443/items?key=other&q=1")])) == .secretParameter("key"))
    }

    @Test func theParameterOfAnAPIKeyIsThePersons() {
        let collection = Collection(
            name: "API", items: [.folder(Folder(name: "Keys", items: [.request(original)], auth: AuthConfig(kind: .apiKey, apiKeyName: "Api_Key", apiKeyLocation: .query)))]
        )
        let result = propose(["url": .string("https://api.x.test:8443/items?key=\(URLTemplate.mask)&q=1&api_key=mine")], collection: collection)
        #expect(refusal(result) == .authorizationParameter("api_key"))
    }

    @Test(arguments: ["http://api.x.test:8443/items", "https://other.test:8443/items", "https://api.x.test/items", "https://api.x.test:9443/items"])
    func whereARequestIsSentIsThePersons(_ address: String) {
        #expect(refusal(propose(["url": .string(address)])) == .otherDestination)
    }

    @Test(arguments: ["Authorization", " cookie ", "Proxy-Authorization"])
    func theHeadersOfTheAuthorizationAreThePersons(_ name: String) {
        #expect(refusal(propose(["headers": .object([name: .string("x")])])) == .authorizationHeader(name))
    }

    @Test func theHeaderOfAnInheritedAPIKeyIsThePersonsInAForkToo() {
        let collection = Collection(
            name: "API", items: [.folder(Folder(name: "F", items: [.request(original)], auth: AuthConfig(kind: .inherit)))],
            auth: AuthConfig(kind: .apiKey, apiKeyName: "X-Api-Key", apiKeyLocation: .header)
        )
        // A fork is not in the collection: its original's place tells what it inherits.
        var fork = original
        fork.id = UUID()
        let result = propose(["headers": .object(["x-api-key": .string("x")])], to: fork, collection: collection)
        #expect(refusal(result) == .authorizationHeader("x-api-key"))
    }

    @Test func aHeaderThatHoldsASecretIsThePersons() {
        #expect(refusal(propose(["headers": .object(["x-session": .string("other")])])) == .secretHeader("x-session"))
    }

    @Test func aSecretGoesOnlyWhereTheRequestAlreadySendsIt() {
        // Never used by the request.
        #expect(refusal(propose(["url": .string("https://api.x.test:8443/items?key=\(URLTemplate.mask)&q={{token}}")])) == .secretNotUsed(["token"]))
        // Used in a header, moved to the body.
        #expect(refusal(propose(["body": .string("{{token}}")])) == .secretNotUsed(["token"]))
        // A plain variable may go anywhere.
        #expect(refusal(propose(["body": .string("{{page}}")])) == nil)
    }

    @Test func everyRefusalSaysWhatToDo() {
        let refusals: [AgentProposal.Refusal] = [
            .tooManyForks, .tooLarge, .notOneLine, .unknownMethod("X"), .secretParameter("k"), .authorizationParameter("k"),
            .otherDestination, .authorizationHeader("h"), .secretHeader("h"), .secretNotUsed(["a"]), .secretNotUsed(["a", "b"]),
        ]
        for refusal in refusals { #expect(!refusal.description.isEmpty) }
        #expect(AgentProposal.Refusal.secretNotUsed(["a", "b"]).description.contains("the variables {{a}}, {{b}}, which are secret"))
    }
}
