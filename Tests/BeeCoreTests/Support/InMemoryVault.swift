import CryptoKit
import Foundation
import Synchronization
@testable import BeeCore

/// A vault that keeps values in memory only. Files are sealed for real, with a key
/// every in-memory vault of the process shares: what one seals, another opens.
final class InMemoryVault: SecretVault {
    private static let processKey = SymmetricKey(size: .bits256)

    private let storage: Mutex<[UUID: String]>

    init(secrets: [UUID: String] = [:]) {
        storage = Mutex(secrets.filter { !$0.value.isEmpty })
    }

    func seal(_ plaintext: Data, context: String) throws -> Data {
        try SealedDocument.seal(plaintext, with: Self.processKey, context: context)
    }

    func open(_ sealed: Data, context: String) throws -> Data {
        try SealedDocument.open(sealed, with: Self.processKey, context: context)
    }

    func secret(for id: UUID) throws -> String? {
        storage.withLock { $0[id] }
    }

    func setSecret(_ value: String?, for id: UUID) throws {
        storage.withLock { secrets in
            if let value, !value.isEmpty {
                secrets[id] = value
            } else {
                secrets[id] = nil
            }
        }
    }

    func replaceAll(_ secrets: [UUID: String]) throws {
        let kept = secrets.filter { !$0.value.isEmpty }
        storage.withLock { $0 = kept }
    }

    func allSecrets() throws -> [UUID: String] {
        storage.withLock { $0 }
    }
}

/// Keeps the vault key in memory only.
final class InMemoryKeyProvider: VaultKeyProvider {
    private let storage: Mutex<Data?>

    init(key: Data? = nil) {
        storage = Mutex(key)
    }

    func loadKey() throws -> Data? {
        storage.withLock { $0 }
    }

    func storeKey(_ key: Data) throws {
        storage.withLock { $0 = key }
    }

    func deleteKey() throws {
        storage.withLock { $0 = nil }
    }
}
