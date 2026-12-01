import Foundation

public enum ResponseLayout: String, Sendable, Codable, CaseIterable {
    case below, beside
}

public struct AppSettings: Hashable, Sendable, Codable {
    public var timeout: TimeInterval
    public var followRedirects: Bool
    public var verifyTLS: Bool
    /// Ask for Touch ID or the account password before a secret is revealed or copied.
    public var requireAuthenticationToReveal: Bool
    public var historyLimit: Int
    public var responseLayout: ResponseLayout
    /// The version of Bee that last ran with these settings; `nil` before the first run. Tells an update.
    public var lastRunVersion: String?
    /// Ask once a day whether a newer version is published.
    public var checksForUpdates: Bool
    /// When the last such question was answered.
    public var lastUpdateCheck: Date?
    /// The folder where each collection has its file; `nil` for the usual one (`~/Documents/Bee`).
    public var collectionsFolder: String?
    /// Let AI agents reach Bee through its MCP relay. Off unless the person turns it on.
    public var agentsEnabled: Bool
    /// The most an agent may do.
    public var agentAccess: AgentAccess
    /// The collections agents may see. None unless the person picks some.
    public var agentCollections: [UUID]
    /// The programs the person allowed to connect, by path.
    public var agentPrograms: [String]
    /// How the sidebar orders the collections and the environments.
    public var collectionOrder: ListOrder
    public var environmentOrder: ListOrder
    /// How the sidebar orders what each collection holds, by collection identifier. A collection not
    /// listed shows it as arranged. Kept on this Mac: the collection file keeps the order arranged.
    public var requestOrders: [String: ListOrder]
    /// True once the plain variables named like a credential were made secret, which is done once.
    public var securedCredentialVariables: Bool

    public init(
        timeout: TimeInterval = 30, followRedirects: Bool = true, verifyTLS: Bool = true,
        requireAuthenticationToReveal: Bool = true, historyLimit: Int = 200,
        responseLayout: ResponseLayout = .beside, lastRunVersion: String? = nil,
        checksForUpdates: Bool = true, lastUpdateCheck: Date? = nil, collectionsFolder: String? = nil,
        agentsEnabled: Bool = false, agentAccess: AgentAccess = .read, agentCollections: [UUID] = [],
        agentPrograms: [String] = [], collectionOrder: ListOrder = .manual, environmentOrder: ListOrder = .manual,
        requestOrders: [String: ListOrder] = [:], securedCredentialVariables: Bool = false
    ) {
        self.timeout = timeout
        self.followRedirects = followRedirects
        self.verifyTLS = verifyTLS
        self.requireAuthenticationToReveal = requireAuthenticationToReveal
        self.historyLimit = historyLimit
        self.responseLayout = responseLayout
        self.lastRunVersion = lastRunVersion
        self.checksForUpdates = checksForUpdates
        self.lastUpdateCheck = lastUpdateCheck
        self.collectionsFolder = collectionsFolder
        self.agentsEnabled = agentsEnabled
        self.agentAccess = agentAccess
        self.agentCollections = agentCollections
        self.agentPrograms = agentPrograms
        self.collectionOrder = collectionOrder
        self.environmentOrder = environmentOrder
        self.requestOrders = requestOrders
        self.securedCredentialVariables = securedCredentialVariables
    }

    private enum CodingKeys: String, CodingKey {
        case timeout, followRedirects, verifyTLS, requireAuthenticationToReveal, historyLimit, responseLayout
        case lastRunVersion, checksForUpdates, lastUpdateCheck, collectionsFolder
        case agentsEnabled, agentAccess, agentCollections, agentPrograms
        case collectionOrder, environmentOrder, requestOrders, securedCredentialVariables
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        timeout = try container.decodeIfPresent(TimeInterval.self, forKey: .timeout) ?? defaults.timeout
        followRedirects = try container.decodeIfPresent(Bool.self, forKey: .followRedirects) ?? defaults.followRedirects
        verifyTLS = try container.decodeIfPresent(Bool.self, forKey: .verifyTLS) ?? defaults.verifyTLS
        requireAuthenticationToReveal = try container.decodeIfPresent(Bool.self, forKey: .requireAuthenticationToReveal)
            ?? defaults.requireAuthenticationToReveal
        historyLimit = try container.decodeIfPresent(Int.self, forKey: .historyLimit) ?? defaults.historyLimit
        responseLayout = try container.decodeIfPresent(ResponseLayout.self, forKey: .responseLayout) ?? defaults.responseLayout
        lastRunVersion = try container.decodeIfPresent(String.self, forKey: .lastRunVersion)
        checksForUpdates = try container.decodeIfPresent(Bool.self, forKey: .checksForUpdates) ?? defaults.checksForUpdates
        lastUpdateCheck = try container.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
        collectionsFolder = try container.decodeIfPresent(String.self, forKey: .collectionsFolder)
        agentsEnabled = try container.decodeIfPresent(Bool.self, forKey: .agentsEnabled) ?? defaults.agentsEnabled
        agentAccess = (try? container.decodeIfPresent(AgentAccess.self, forKey: .agentAccess)) ?? defaults.agentAccess
        agentCollections = try container.decodeIfPresent([UUID].self, forKey: .agentCollections) ?? defaults.agentCollections
        agentPrograms = try container.decodeIfPresent([String].self, forKey: .agentPrograms) ?? defaults.agentPrograms
        // An order a later version adds reads as the one the person arranged.
        collectionOrder = (try? container.decodeIfPresent(ListOrder.self, forKey: .collectionOrder)) ?? defaults.collectionOrder
        environmentOrder = (try? container.decodeIfPresent(ListOrder.self, forKey: .environmentOrder)) ?? defaults.environmentOrder
        // One order a later version adds is left out, not all of them.
        let orders = (try? container.decodeIfPresent([String: String].self, forKey: .requestOrders)) ?? [:]
        requestOrders = orders.compactMapValues(ListOrder.init(rawValue:))
        securedCredentialVariables = try container.decodeIfPresent(Bool.self, forKey: .securedCredentialVariables)
            ?? defaults.securedCredentialVariables
    }
}

/// What an AI agent may be allowed to do through Bee's MCP relay, from the least to the most.
public enum AgentAccess: String, Codable, CaseIterable, Sendable, Comparable {
    /// See the collections and the requests as they are written, without any secret value.
    case read
    /// Send a request or a fork that exists, and read what came back, now or the last time, with secrets
    /// masked.
    case run
    /// Suggest a change to a request: it arrives as a fork, which the agent may send when the person
    /// agrees, and which the person merges or discards.
    case propose

    public static func < (lhs: AgentAccess, rhs: AgentAccess) -> Bool {
        allCases.firstIndex(of: lhs).map { left in allCases.firstIndex(of: rhs).map { left < $0 } ?? false } ?? false
    }
}
