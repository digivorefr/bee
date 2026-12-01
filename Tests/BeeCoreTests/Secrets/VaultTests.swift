import CryptoKit
import Foundation
import Security
import Synchronization
import Testing
@testable import BeeCore

/// The envelope of `secrets.vault`, as the file says it.
private struct VaultEnvelope: Codable {
    var version: Int
    var algorithm: String
    var sealed: Data

    static func read(_ url: URL) throws -> VaultEnvelope {
        try JSONDecoder().decode(VaultEnvelope.self, from: Data(contentsOf: url))
    }

    func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url)
    }
}

/// The envelope of a sealed document.
private struct SealedEnvelope: Codable {
    var format: String
    var version: Int
    var algorithm: String
    var sealed: Data
}

/// A Keychain that refuses the key: every load is denied. Counts what it is asked to store.
private final class DeniedKeyProvider: VaultKeyProvider {
    private let stores = Mutex(0)

    var storeCount: Int { stores.withLock { $0 } }

    func loadKey() throws -> Data? { throw VaultError.accessDenied }

    func storeKey(_ key: Data) throws { stores.withLock { $0 += 1 } }

    func deleteKey() throws {}
}

@Suite struct EncryptedFileVaultTests {
    private let secretValue = "s3cr3t-plaintext-value"

    @Test func roundTripAcrossInstances() throws {
        let directory = try TemporaryDirectory()
        let provider = InMemoryKeyProvider()
        let first = UUID()
        let second = UUID()
        let vault = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: provider)
        try vault.setSecret(secretValue, for: first)
        try vault.setSecret("other-value", for: second)

        // The key was generated on first use and handed to the provider.
        #expect(try provider.loadKey()?.count == 32)

        let reopened = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: provider)
        #expect(!reopened.isUnlocked)
        #expect(try reopened.secret(for: first) == secretValue)
        #expect(try reopened.allSecrets() == [first: secretValue, second: "other-value"])
        #expect(reopened.isUnlocked)
    }

    @Test func fileNeverHoldsPlaintext() throws {
        let directory = try TemporaryDirectory()
        let vault = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: makeKeyProvider())
        let id = UUID()
        try vault.setSecret(secretValue, for: id)

        let data = try Data(contentsOf: directory.file("secrets.vault"))
        #expect(!data.contains(secretValue))
        #expect(!data.contains(Data(secretValue.utf8).base64EncodedString()))
        #expect(!data.contains(id.uuidString))
        let envelope = try JSONDecoder().decode(VaultEnvelope.self, from: data)
        #expect(envelope.version == 1)
        #expect(envelope.algorithm == "AES-256-GCM")
        // Nonce (12 bytes) and tag (16 bytes) around the ciphertext.
        #expect(envelope.sealed.count > 12 + 16)
    }

    @Test func wrongKeyIsCorrupted() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        try EncryptedFileVault(fileURL: url, keyProvider: makeKeyProvider()).setSecret(secretValue, for: UUID())
        let before = try Data(contentsOf: url)

        let other = EncryptedFileVault(fileURL: url, keyProvider: makeKeyProvider())
        #expect(throws: VaultError.corrupted) { try other.unlock() }
        #expect(!other.isUnlocked)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func existingFileWithoutKeyIsKeyMissingAndUntouched() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        let provider = InMemoryKeyProvider()
        try EncryptedFileVault(fileURL: url, keyProvider: provider).setSecret(secretValue, for: UUID())
        let before = try Data(contentsOf: url)
        try provider.deleteKey()

        let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
        #expect(throws: VaultError.keyMissing) { try vault.unlock() }
        #expect(throws: VaultError.keyMissing) { try vault.setSecret("new", for: UUID()) }
        #expect(throws: VaultError.keyMissing) { try vault.replaceAll([:]) }
        // No key was generated over the existing vault, and the file is intact.
        #expect(try provider.loadKey() == nil)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func tamperedFileIsCorrupted() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        let provider = makeKeyProvider()
        try EncryptedFileVault(fileURL: url, keyProvider: provider).setSecret(secretValue, for: UUID())

        // Flip one bit of the sealed payload.
        var envelope = try VaultEnvelope.read(url)
        envelope.sealed[20] ^= 0x01
        try envelope.write(to: url)
        let tampered = try Data(contentsOf: url)

        let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
        #expect(throws: VaultError.corrupted) { try vault.allSecrets() }
        #expect(try Data(contentsOf: url) == tampered)

        // An unreadable envelope is reported, never reset.
        try Data("not a vault".utf8).write(to: url)
        #expect(throws: VaultError.corrupted) { try vault.unlock() }
        #expect(try Data(contentsOf: url) == Data("not a vault".utf8))
    }

    @Test func relabelledEnvelopeIsCorrupted() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        let provider = makeKeyProvider()
        try EncryptedFileVault(fileURL: url, keyProvider: provider).setSecret(secretValue, for: UUID())
        let original = try VaultEnvelope.read(url)
        var newer = original
        newer.version = 2
        var otherAlgorithm = original
        otherAlgorithm.algorithm = "AES-128-GCM"
        for relabelled in [newer, otherAlgorithm] {
            try relabelled.write(to: url)
            #expect(throws: VaultError.corrupted) {
                try EncryptedFileVault(fileURL: url, keyProvider: provider).unlock()
            }
        }
        // Written back as it was, it opens: only the label made it fail.
        try original.write(to: url)
        try EncryptedFileVault(fileURL: url, keyProvider: provider).unlock()
    }

    @Test func aVaultWhoseContentIsNotIdentifiersToValuesIsCorrupted() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        let provider = makeKeyProvider()
        let key = SymmetricKey(data: try #require(try provider.loadKey()))
        // Sealed as the vault seals, under its key and label: only the plaintext is wrong.
        func write(_ plaintext: Data) throws {
            let box = try AES.GCM.seal(plaintext, using: key, authenticating: Data("bee.vault/v1/AES-256-GCM".utf8))
            try VaultEnvelope(version: 1, algorithm: "AES-256-GCM", sealed: try #require(box.combined)).write(to: url)
        }
        let id = UUID()
        try write(try JSONEncoder().encode([id.uuidString: secretValue]))
        #expect(try EncryptedFileVault(fileURL: url, keyProvider: provider).allSecrets() == [id: secretValue])

        for plaintext in [
            try JSONEncoder().encode([id.uuidString: secretValue, "not-an-identifier": "value"]),
            try JSONEncoder().encode([secretValue]),
            Data("not json".utf8),
        ] {
            try write(plaintext)
            let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
            #expect(throws: VaultError.corrupted) { try vault.unlock() }
            #expect(!vault.isUnlocked)
        }
    }

    @Test func aStoredKeyOfAnotherLengthIsCorruptedAndKept() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        try EncryptedFileVault(fileURL: url, keyProvider: makeKeyProvider()).setSecret(secretValue, for: UUID())
        let before = try Data(contentsOf: url)
        for count in [0, 16, 31, 33, 64] {
            let stored = Data(repeating: 7, count: count)
            let provider = InMemoryKeyProvider(key: stored)
            let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
            #expect(throws: VaultError.corrupted) { try vault.unlock() }
            #expect(throws: VaultError.corrupted) { try vault.seal(Data("x".utf8), context: "a.json") }
            #expect(!vault.isUnlocked)
            #expect(try provider.loadKey() == stored)
        }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func aDeniedKeyLeavesTheVaultLockedAndItsFileUntouched() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        try EncryptedFileVault(fileURL: url, keyProvider: makeKeyProvider()).setSecret(secretValue, for: UUID())
        let before = try Data(contentsOf: url)
        let identity = try fileIdentity(url)

        let provider = DeniedKeyProvider()
        let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
        #expect(throws: VaultError.accessDenied) { try vault.unlock() }
        #expect(throws: VaultError.accessDenied) { try vault.allSecrets() }
        #expect(throws: VaultError.accessDenied) { try vault.setSecret("new", for: UUID()) }
        #expect(throws: VaultError.accessDenied) { try vault.replaceAll([:]) }
        #expect(throws: VaultError.accessDenied) { try vault.seal(Data("x".utf8), context: "a.json") }
        #expect(throws: VaultError.accessDenied) { try vault.open(Data("x".utf8), context: "a.json") }
        #expect(!vault.isUnlocked)
        #expect(provider.storeCount == 0)
        #expect(try Data(contentsOf: url) == before)
        #expect(try fileIdentity(url) == identity)

        // Without a vault file, a denied key creates neither the file nor a new key.
        let absent = directory.file("other/secrets.vault")
        let empty = EncryptedFileVault(fileURL: absent, keyProvider: provider)
        #expect(throws: VaultError.accessDenied) { try empty.seal(Data("x".utf8), context: "a.json") }
        #expect(throws: VaultError.accessDenied) { try empty.setSecret("new", for: UUID()) }
        #expect(!empty.isUnlocked)
        #expect(!FileManager.default.fileExists(atPath: absent.path))
        #expect(provider.storeCount == 0)
    }

    // MARK: Sealed documents

    @Test func sealsAndOpensADocumentBoundToItsName() throws {
        let directory = try TemporaryDirectory()
        let provider = makeKeyProvider()
        let vault = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: provider)
        let document = Data("{\"token\":\"sk-document\"}".utf8)
        let sealed = try vault.seal(document, context: "collections/API.json")
        #expect(SealedDocument.isSealed(sealed))
        #expect(!sealed.contains("sk-document"))
        #expect(try vault.open(sealed, context: "collections/API.json") == document)
        #expect(throws: VaultError.corrupted) { try vault.open(sealed, context: "collections/Other.json") }

        // Another instance with the same key opens it; a vault with another key does not.
        let same = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: provider)
        #expect(try same.open(sealed, context: "collections/API.json") == document)
        let other = EncryptedFileVault(fileURL: directory.file("other/secrets.vault"), keyProvider: makeKeyProvider())
        #expect(throws: VaultError.corrupted) { try other.open(sealed, context: "collections/API.json") }
    }

    @Test func sealCreatesTheVaultFileWhenAbsent() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        let provider = InMemoryKeyProvider()
        let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        _ = try vault.seal(Data("document".utf8), context: "a.json")
        // The file says a key exists: a lost key is never silently replaced while sealed files remain.
        let envelope = try VaultEnvelope.read(url)
        #expect(envelope.version == 1 && envelope.algorithm == "AES-256-GCM")
        #expect(try provider.loadKey()?.count == 32)
        #expect(try permissions(of: url) == 0o600)
        #expect(try EncryptedFileVault(fileURL: url, keyProvider: provider).allSecrets().isEmpty)

        // Present, it is left alone.
        let identity = try fileIdentity(url)
        _ = try vault.seal(Data("again".utf8), context: "b.json")
        #expect(try fileIdentity(url) == identity)
    }

    @Test func afterTheKeyIsDeletedNothingIsSealedOrOpenedAndNoKeyIsMade() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        let provider = InMemoryKeyProvider()
        let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
        let sealed = try vault.seal(Data("document".utf8), context: "a.json")
        let before = try Data(contentsOf: url)
        try provider.deleteKey()
        vault.lock()

        for current in [vault, EncryptedFileVault(fileURL: url, keyProvider: provider)] {
            #expect(throws: VaultError.keyMissing) { try current.seal(Data("other".utf8), context: "a.json") }
            #expect(throws: VaultError.keyMissing) { try current.open(sealed, context: "a.json") }
            #expect(!current.isUnlocked)
        }
        #expect(try provider.loadKey() == nil)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func fileAndDirectoryPermissions() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.url.appendingPathComponent("data", isDirectory: true)
        let url = folder.appendingPathComponent("secrets.vault")
        try EncryptedFileVault(fileURL: url, keyProvider: makeKeyProvider()).setSecret(secretValue, for: UUID())
        #expect(try permissions(of: url) == 0o600)
        #expect(try permissions(of: folder) == 0o700)
        // No temporary file is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["secrets.vault"])
    }

    @Test func lockForgetsThenReadsUnlockAgain() throws {
        let directory = try TemporaryDirectory()
        let vault = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: makeKeyProvider())
        let id = UUID()
        try vault.setSecret(secretValue, for: id)
        #expect(vault.isUnlocked)
        vault.lock()
        #expect(!vault.isUnlocked)
        #expect(try vault.secret(for: id) == secretValue)
        #expect(vault.isUnlocked)
        try vault.unlock()
        #expect(vault.isUnlocked)
    }

    @Test func removalOrphansAndUnchangedWrites() throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("secrets.vault")
        let vault = EncryptedFileVault(fileURL: url, keyProvider: makeKeyProvider())
        let kept = UUID()
        let dropped = UUID()
        try vault.setSecret("kept-value", for: kept)
        try vault.setSecret("dropped-value", for: dropped)

        try vault.replaceAll([kept: "kept-value", UUID(): ""])
        #expect(try vault.allSecrets() == [kept: "kept-value"])

        // Same content: the file is not rewritten.
        let identity = try fileIdentity(url)
        try vault.replaceAll([kept: "kept-value"])
        try vault.setSecret("kept-value", for: kept)
        try vault.setSecret(nil, for: dropped)
        #expect(try fileIdentity(url) == identity)

        // Same plaintext sealed twice gives different bytes: the nonce is fresh on every write.
        let sealedOnce = try Data(contentsOf: url)
        try vault.setSecret("changed", for: kept)
        try vault.setSecret("kept-value", for: kept)
        #expect(try Data(contentsOf: url) != sealedOnce)

        try vault.setSecret("", for: kept)
        #expect(try vault.allSecrets().isEmpty)
    }

    @Test func concurrentAccess() throws {
        let directory = try TemporaryDirectory()
        let provider = InMemoryKeyProvider()
        let url = directory.file("secrets.vault")
        let vault = EncryptedFileVault(fileURL: url, keyProvider: provider)
        let ids = (0..<40).map { _ in UUID() }
        DispatchQueue.concurrentPerform(iterations: ids.count) { index in
            try? vault.setSecret("value-\(index)", for: ids[index])
            _ = try? vault.allSecrets()
            if index % 10 == 0 { vault.lock() }
        }
        let expected = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, "value-\($0)") })
        #expect(try vault.allSecrets() == expected)
        #expect(try EncryptedFileVault(fileURL: url, keyProvider: provider).allSecrets() == expected)
    }
}

@Suite struct KeyProviderTests {
    @Test func inMemoryProviderStoresAndDeletes() throws {
        let provider = InMemoryKeyProvider()
        #expect(try provider.loadKey() == nil)
        try provider.storeKey(Data([1, 2, 3]))
        #expect(try provider.loadKey() == Data([1, 2, 3]))
        try provider.deleteKey()
        #expect(try provider.loadKey() == nil)
    }

    /// Pure status mapping: no Keychain call is made.
    @Test func keychainStatusMapping() {
        #expect(KeychainKeyProvider.error(for: errSecUserCanceled) == .accessDenied)
        #expect(KeychainKeyProvider.error(for: errSecAuthFailed) == .accessDenied)
        guard case .keychain(let status, let message) = KeychainKeyProvider.error(for: errSecDuplicateItem) else {
            Issue.record("Expected a keychain error")
            return
        }
        #expect(status == errSecDuplicateItem)
        #expect(!message.isEmpty)
    }

    @Test func inMemoryVaultSemantics() throws {
        let vault = InMemoryVault()
        let id = UUID()
        try vault.setSecret("value", for: id)
        #expect(try vault.secret(for: id) == "value")
        try vault.replaceAll([UUID(): ""])
        #expect(try vault.allSecrets().isEmpty)
    }

    @Test func inMemoryVaultsSealForRealWithAKeyTheyShare() throws {
        let document = Data("{\"token\":\"sk-document\"}".utf8)
        let sealed = try InMemoryVault().seal(document, context: "a.json")
        #expect(SealedDocument.isSealed(sealed))
        #expect(!sealed.contains("sk-document"))
        #expect(try InMemoryVault().open(sealed, context: "a.json") == document)
        #expect(throws: VaultError.corrupted) { try InMemoryVault().open(sealed, context: "b.json") }
        #expect(try InMemoryVault().seal(document, context: "a.json") != sealed)
    }
}

@Suite struct SealedDocumentTests {
    private let key = SymmetricKey(size: .bits256)
    private let plaintext = Data("{\"name\":\"API\",\"token\":\"sk-document\"}".utf8)
    private let context = "collections/API.json"

    private func envelope(of data: Data) throws -> SealedEnvelope {
        try JSONDecoder().decode(SealedEnvelope.self, from: data)
    }

    @Test func roundTrip() throws {
        let sealed = try SealedDocument.seal(plaintext, with: key, context: context)
        #expect(try SealedDocument.open(sealed, with: key, context: context) == plaintext)
        #expect(!sealed.contains("sk-document"))
        let envelope = try envelope(of: sealed)
        #expect(envelope.format == "bee.sealed")
        #expect(envelope.version == 1)
        #expect(envelope.algorithm == "AES-256-GCM")
        // What tells a damaged sealed file apart is in clear.
        #expect(sealed.contains(SealedDocument.marker))
        let empty = try SealedDocument.seal(Data(), with: key, context: context)
        #expect(try SealedDocument.open(empty, with: key, context: context).isEmpty)
    }

    @Test func anotherContextOrKeyIsCorrupted() throws {
        let sealed = try SealedDocument.seal(plaintext, with: key, context: context)
        #expect(throws: VaultError.corrupted) { try SealedDocument.open(sealed, with: key, context: "collections/Other.json") }
        #expect(throws: VaultError.corrupted) { try SealedDocument.open(sealed, with: key, context: "") }
        #expect(throws: VaultError.corrupted) {
            try SealedDocument.open(sealed, with: SymmetricKey(size: .bits256), context: context)
        }
    }

    @Test func anAlteredEnvelopeIsCorrupted() throws {
        let original = try envelope(of: SealedDocument.seal(plaintext, with: key, context: context))
        var alterations: [SealedEnvelope] = []
        func altered(_ change: (inout SealedEnvelope) -> Void) {
            var copy = original
            change(&copy)
            alterations.append(copy)
        }
        altered { $0.format = "bee.other" }
        altered { $0.version = 2 }
        altered { $0.version = 0 }
        altered { $0.algorithm = "AES-128-GCM" }
        altered { $0.sealed[$0.sealed.startIndex + 20] ^= 0x01 }
        altered { $0.sealed = $0.sealed.dropLast() }
        altered { $0.sealed = $0.sealed.prefix(12) }
        altered { $0.sealed = Data() }
        for envelope in alterations {
            let data = try JSONEncoder().encode(envelope)
            #expect(throws: VaultError.corrupted) { try SealedDocument.open(data, with: key, context: context) }
        }
        // Encoded again unaltered, it opens: each failure is the alteration's.
        #expect(try SealedDocument.open(JSONEncoder().encode(original), with: key, context: context) == plaintext)
    }

    @Test func truncatedDataIsCorrupted() throws {
        let sealed = try SealedDocument.seal(plaintext, with: key, context: context)
        for length in [0, 1, sealed.count / 2, sealed.count - 1] {
            #expect(throws: VaultError.corrupted) { try SealedDocument.open(sealed.prefix(length), with: key, context: context) }
        }
    }

    @Test func twoSealsOfTheSamePlaintextDiffer() throws {
        let first = try SealedDocument.seal(plaintext, with: key, context: context)
        let second = try SealedDocument.seal(plaintext, with: key, context: context)
        #expect(first != second)
        // A fresh nonce each time.
        #expect(try envelope(of: first).sealed.prefix(12) != envelope(of: second).sealed.prefix(12))
        #expect(try SealedDocument.open(first, with: key, context: context) == plaintext)
        #expect(try SealedDocument.open(second, with: key, context: context) == plaintext)
    }

    @Test func plainJSONIsNotSealed() throws {
        #expect(SealedDocument.isSealed(try SealedDocument.seal(plaintext, with: key, context: context)))
        #expect(!SealedDocument.isSealed(plaintext))
        #expect(!SealedDocument.isSealed(Data("{}".utf8)))
        #expect(!SealedDocument.isSealed(Data("[]".utf8)))
        #expect(!SealedDocument.isSealed(Data()))
        #expect(!SealedDocument.isSealed(Data("not json".utf8)))
        let foreign = SealedEnvelope(format: "other", version: 1, algorithm: "AES-256-GCM", sealed: Data([1, 2, 3]))
        #expect(!SealedDocument.isSealed(try JSONEncoder().encode(foreign)))
        // The vault file is no sealed document either.
        let vault = VaultEnvelope(version: 1, algorithm: "AES-256-GCM", sealed: Data([1, 2, 3]))
        #expect(!SealedDocument.isSealed(try JSONEncoder().encode(vault)))
    }
}
