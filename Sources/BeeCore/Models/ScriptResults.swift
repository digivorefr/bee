import Foundation

public struct TestResult: Identifiable, Hashable, Sendable, Codable {
    public var id: UUID
    public var name: String
    public var passed: Bool
    /// Failure reason; `nil` when the test passed.
    public var message: String?

    public init(id: UUID = UUID(), name: String, passed: Bool, message: String? = nil) {
        self.id = id
        self.name = name
        self.passed = passed
        self.message = message
    }
}

public enum ConsoleLevel: String, Sendable, Codable, CaseIterable {
    case log, info, warn, error
}

public struct ConsoleEntry: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var date: Date
    public var level: ConsoleLevel
    public var message: String
    /// Where the line comes from, e.g. "Pre-request · Get user".
    public var source: String

    public init(id: UUID = UUID(), date: Date = Date(), level: ConsoleLevel, message: String, source: String = "") {
        self.id = id
        self.date = date
        self.level = level
        self.message = message
        self.source = source
    }
}
