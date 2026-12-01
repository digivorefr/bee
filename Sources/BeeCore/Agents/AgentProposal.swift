import Foundation

/// A change an agent proposes to a request (`propose_change`), checked against what only the person may
/// change: where the request is sent, its secrets and the credentials of its authorization.
public enum AgentProposal {
    /// The longest address a proposal may write, in characters: the person reads it on one line.
    public static let addressLimit = 2000
    /// The longest header value a proposal may write, in characters.
    public static let headerLimit = 4000
    /// The most a proposal may write in all (address, body, headers), in bytes.
    public static let sizeLimit = 1024 * 1024
    /// The most headers a proposal may set, and the most it may turn off.
    public static let headerCountLimit = 100
    /// The most forks a request may have when an agent proposes a new one.
    public static let forksPerRequest = 10

    /// Why a proposal is refused. `description` says it to the agent.
    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        case tooManyForks
        case tooLarge
        case notOneLine
        case unknownMethod(String)
        case secretParameter(String)
        case authorizationParameter(String)
        case otherDestination
        case authorizationHeader(String)
        case secretHeader(String)
        case secretNotUsed([String])

        public var description: String {
            switch self {
            case .tooManyForks:
                "This request already has \(AgentProposal.forksPerRequest) forks. Revise one you proposed (propose_change with its identifier), or the person has to merge or discard some first."
            case .tooLarge:
                "The proposal is too large for Bee."
            case .notOneLine:
                "An address, a method and a header hold no line break, no tab and no hidden character, and stay short: \(AgentProposal.addressLimit) characters for an address, \(AgentProposal.headerLimit) for a header."
            case .unknownMethod(let method):
                "Bee does not send the method \(AgentReader.oneLine(method, limit: 20))."
            case .secretParameter(let name):
                "The parameter \(name) holds a secret: only the person can change it. Write it as it is listed, or leave it out."
            case .authorizationParameter(let name):
                "The parameter \(name) is the one the authorization sets: only the person can set it."
            case .otherDestination:
                "Only the person can change where a request is sent (its scheme, host and port). Propose the rest."
            case .authorizationHeader(let name):
                "The header \(name) carries the authorization: only the person can set it."
            case .secretHeader(let name):
                "The header \(name) holds a secret: only the person can change it."
            case .secretNotUsed(let names):
                "This request does not use \(names.count == 1 ? "the variable" : "the variables") "
                    + names.map { "{{\(AgentReader.oneLine($0, limit: 80))}}" }.joined(separator: ", ")
                    + ", which \(names.count == 1 ? "is" : "are") secret: only the person can put a secret in a request."
            }
        }
    }

    /// The names, lowercased, under which an authorization sends a credential: the headers (the
    /// authorization header, cookies, an API key's) and the query parameters (an API key's). A header or a
    /// parameter of that name would take the credential's place. `item` is the request or a fork of
    /// `original`, which has its place in `collection`.
    public static func credentialNames(
        for item: RequestItem, original: RequestItem, in collection: Collection
    ) -> (headers: Set<String>, parameters: Set<String>) {
        var headers: Set<String> = ["authorization", "proxy-authorization", "cookie"]
        var parameters: Set<String> = []
        let folders = collection.ancestry(of: original.id) ?? []
        for auth in [item.auth, original.auth, collection.auth] + folders.map(\.auth) where auth.kind == .apiKey {
            let name = auth.apiKeyName.trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { continue }
            if auth.apiKeyLocation == .query { parameters.insert(name) } else { headers.insert(name) }
        }
        return (headers, parameters)
    }

    /// `item` with the proposal applied, or why it is refused.
    ///
    /// - Parameters:
    ///   - arguments: those of `propose_change`: `method`, `url`, `headers` (name to value), `remove_headers`, `body`.
    ///   - item: the request the proposal starts from: the original, or a fork the agent proposed earlier.
    ///   - original: the request of the collection.
    ///   - collection: the collection that holds the original, for the authorization it inherits.
    ///   - scopes: every variable the request may draw on, to tell which are secret.
    ///   - forkCount: how many forks the original has.
    ///   - revises: true when the agent revises a fork it proposed, which adds none.
    public static func apply(
        _ arguments: JSONValue, to item: RequestItem, original: RequestItem, in collection: Collection,
        among scopes: [Variable], forkCount: Int, revises: Bool
    ) -> Result<RequestItem, Refusal> {
        // Forks are the person's to review one by one: an agent does not pile them up.
        guard revises || forkCount < forksPerRequest else { return .failure(.tooManyForks) }
        let headers = arguments["headers"]?.object ?? [:]
        let removed = (arguments["remove_headers"]?.array ?? []).compactMap(\.string)
        let size = (arguments["url"]?.string?.utf8.count ?? 0) + (arguments["body"]?.string?.utf8.count ?? 0)
            + headers.reduce(0) { $0 + $1.key.utf8.count + ($1.value.string?.utf8.count ?? 0) }
        guard size <= sizeLimit, headers.count <= headerCountLimit, removed.count <= headerCountLimit else {
            return .failure(.tooLarge)
        }
        // The person reads an address and a header on one line when asked to send them: neither holds a
        // line break or a character that hides, and neither is longer than can be read.
        func plain(_ text: String?, upTo limit: Int) -> Bool {
            guard let text else { return true }
            return text.count <= limit && AgentReader.oneLine(text, limit: limit) == text
        }
        guard plain(arguments["url"]?.string, upTo: addressLimit), plain(arguments["method"]?.string, upTo: 20),
              headers.allSatisfy({ plain($0.key, upTo: 200) && plain($0.value.string, upTo: headerLimit) })
        else { return .failure(.notOneLine) }
        let credentials = credentialNames(for: item, original: original, in: collection)

        var changed = item
        if let method = arguments["method"]?.string {
            guard let known = HTTPMethod(rawValue: method.uppercased()) else { return .failure(.unknownMethod(method)) }
            changed.method = known
        }
        if let url = arguments["url"]?.string {
            let parts = URLTemplate.split(url)
            changed.url = parts.base
            changed.queryParams = URLTemplate.merge(parsed: parts.params, into: item.queryParams)
            changed.pathVariables = PathVariables.storedRows(for: parts.base, from: item.pathVariables)
            for row in changed.queryParams where !item.queryParams.contains(where: { $0.id == row.id && $0.key == row.key && $0.value == row.value }) {
                // A parameter that holds a secret is the person's: an agent writes it as it is listed, or
                // leaves it out. So is the one the authorization sets.
                guard !row.isSecret else { return .failure(.secretParameter(row.key)) }
                guard !credentials.parameters.contains(row.key.trimmingCharacters(in: .whitespaces).lowercased()) else {
                    return .failure(.authorizationParameter(row.key))
                }
            }
        }
        // A request carries the person's secrets to its host: where it is sent is theirs to change, in
        // the proposal as in a fork of theirs it starts from.
        guard AgentReader.origin(of: changed.url) == AgentReader.origin(of: original.url) else {
            return .failure(.otherDestination)
        }
        if let body = arguments["body"]?.string {
            changed.body.mode = .raw
            changed.body.raw = body
        }
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            guard let text = value.string else { continue }
            guard !credentials.headers.contains(name.trimmingCharacters(in: .whitespaces).lowercased()) else {
                return .failure(.authorizationHeader(name))
            }
            if let index = changed.headers.firstIndex(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame }) {
                guard !changed.headers[index].isSecret else { return .failure(.secretHeader(name)) }
                changed.headers[index].value = text
                changed.headers[index].isEnabled = true
            } else {
                changed.headers.append(KeyValue(key: name, value: text))
            }
        }
        // Turned off, not deleted: a merge then says so, and the value stays where the person put it.
        for name in removed {
            for index in changed.headers.indices where changed.headers[index].key.caseInsensitiveCompare(name) == .orderedSame {
                changed.headers[index].isEnabled = false
            }
        }
        // A secret is the person's to place: a proposal does not point a request at one it does not use.
        let misplaced = AgentReader.secretsOutOfPlace(in: changed, original: original, among: scopes)
        guard misplaced.isEmpty else { return .failure(.secretNotUsed(misplaced)) }
        return .success(changed)
    }
}
