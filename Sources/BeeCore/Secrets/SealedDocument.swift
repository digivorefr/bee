import CryptoKit
import Foundation

/// A file of Bee's data folder sealed with the vault key: AES-256-GCM, bound to the name of the file it
/// is written as, so a sealed file opens only as what it was written as.
///
/// Format: a JSON envelope `{"algorithm", "format", "sealed", "version"}` where `sealed` is the Base64 of
/// nonce + ciphertext + tag. The format, version, algorithm and file name are authenticated.
enum SealedDocument {
    private struct Envelope: Codable {
        var format: String
        var version: Int
        var algorithm: String
        var sealed: Data
    }

    private static let format = "bee.sealed"
    /// What every sealed file holds in clear, even cut short: how a damaged one is still told apart.
    static let marker = "\"format\":\"bee.sealed\""
    private static let version = 1
    private static let algorithm = "AES-256-GCM"

    /// True when `data` is a sealed envelope rather than a document written in clear by an earlier version.
    static func isSealed(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Envelope.self, from: data))?.format == format
    }

    static func seal(_ plaintext: Data, with key: SymmetricKey, context: String) throws -> Data {
        do {
            // No nonce is passed: CryptoKit draws a fresh random one for every seal.
            let box = try AES.GCM.seal(plaintext, using: key, authenticating: authenticatedData(context: context))
            guard let sealed = box.combined else { throw VaultError.io("\(context) could not be sealed.") }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(Envelope(format: format, version: version, algorithm: algorithm, sealed: sealed))
        } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.io("\(context) could not be sealed.")
        }
    }

    /// Throws `VaultError.corrupted` when `data` was sealed with another key, for another file, or altered.
    static func open(_ data: Data, with key: SymmetricKey, context: String) throws -> Data {
        guard
            let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
            envelope.format == format, envelope.version == version, envelope.algorithm == algorithm,
            let box = try? AES.GCM.SealedBox(combined: envelope.sealed),
            let plaintext = try? AES.GCM.open(box, using: key, authenticating: authenticatedData(context: context))
        else { throw VaultError.corrupted }
        return plaintext
    }

    private static func authenticatedData(context: String) -> Data {
        Data("\(format)/v\(version)/\(algorithm)/\(context)".utf8)
    }
}
