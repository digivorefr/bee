import Foundation

/// What was sent, safe to persist: the request in template form (secret values are never encoded)
/// and facts about the exchange with every secret value redacted.
public struct HistoryEntry: Identifiable, Hashable, Sendable, Codable {
    public var id: UUID
    public var date: Date
    public var request: RequestItem
    /// The saved request this entry was sent from, when there is one.
    public var sourceRequestID: UUID?
    public var collectionName: String?
    public var environmentName: String?
    /// The address actually called, secrets redacted.
    public var resolvedURL: String
    public var statusCode: Int?
    public var statusText: String?
    public var duration: TimeInterval?
    public var size: Int?
    public var errorMessage: String?
    /// Absent in entries kept before 1.4.1.
    public var failure: RunFailure?

    /// True when the person stopped the exchange.
    public var wasCancelled: Bool {
        failure == .cancelled || (failure == nil && errorMessage == TransportError.cancelled.errorDescription)
    }

    public init(
        id: UUID = UUID(), date: Date = Date(), request: RequestItem, sourceRequestID: UUID? = nil,
        collectionName: String? = nil, environmentName: String? = nil, resolvedURL: String = "",
        statusCode: Int? = nil, statusText: String? = nil, duration: TimeInterval? = nil,
        size: Int? = nil, errorMessage: String? = nil, failure: RunFailure? = nil
    ) {
        self.id = id
        self.date = date
        self.request = request
        self.sourceRequestID = sourceRequestID
        self.collectionName = collectionName
        self.environmentName = environmentName
        self.resolvedURL = resolvedURL
        self.statusCode = statusCode
        self.statusText = statusText
        self.duration = duration
        self.size = size
        self.errorMessage = errorMessage
        self.failure = failure
    }
}
