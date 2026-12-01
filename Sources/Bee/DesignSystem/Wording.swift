import Foundation

/// Words that follow a number.
enum Wording {
    /// The number and the noun that agrees with it: "1 request", "3 requests".
    static func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count) \(count == 1 ? singular : plural)"
    }
}
