import Foundation
@testable import BeeCore

extension Data {
    func contains(_ text: String) -> Bool {
        range(of: Data(text.utf8)) != nil
    }
}

/// A random 256-bit key and the provider that holds it. Never the Keychain.
func makeKeyProvider() -> InMemoryKeyProvider {
    InMemoryKeyProvider(key: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
}
