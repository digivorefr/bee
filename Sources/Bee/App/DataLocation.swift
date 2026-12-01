import BeeCore
import Foundation

#if DEBUG
/// The key of a throwaway data folder (debug harness), in a file of that folder: never the Keychain.
private struct ThrowawayKeyProvider: VaultKeyProvider {
    let file: URL

    func loadKey() throws -> Data? {
        FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    }

    func storeKey(_ key: Data) throws {
        // Never over a key already there: data sealed with it would no longer open.
        try key.write(to: file, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: file.path)
    }

    func deleteKey() throws {
        try? FileManager.default.removeItem(at: file)
    }
}
#endif

/// Where the application keeps its data, and the vault that seals it.
struct DataLocation {
    var dataDirectory: URL
    var vault: any SecretVault
    /// True when the data is throwaway (debug harness): no Keychain, no authentication prompts.
    var isEphemeral: Bool

    static func resolve() -> DataLocation {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["BEE_DATA_DIR"], !path.isEmpty {
            // Sealed for real, with a key kept in that folder instead of the Keychain: the data stays
            // readable from one run to the next, and no prompt comes up.
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            let vault = EncryptedFileVault(
                fileURL: directory.appendingPathComponent("secrets.vault"),
                keyProvider: ThrowawayKeyProvider(file: directory.appendingPathComponent("throwaway.key"))
            )
            return DataLocation(dataDirectory: directory, vault: vault, isEphemeral: true)
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let directory = support.appendingPathComponent("Bee", isDirectory: true)
        let vault = EncryptedFileVault(
            fileURL: directory.appendingPathComponent("secrets.vault"), keyProvider: KeychainKeyProvider()
        )
        return DataLocation(dataDirectory: directory, vault: vault, isEphemeral: false)
    }
}
