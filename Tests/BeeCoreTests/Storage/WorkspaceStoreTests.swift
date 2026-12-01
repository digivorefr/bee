import Foundation
import Testing
@testable import BeeCore

/// A vault that reads and seals fine and refuses every write of a secret.
private final class ReadOnlyVault: SecretVault {
    private let sealer = InMemoryVault()
    func secret(for id: UUID) throws -> String? { nil }
    func setSecret(_ value: String?, for id: UUID) throws { throw VaultError.io("read-only") }
    func replaceAll(_ secrets: [UUID: String]) throws { throw VaultError.io("read-only") }
    func allSecrets() throws -> [UUID: String] { [:] }
    func seal(_ plaintext: Data, context: String) throws -> Data { try sealer.seal(plaintext, context: context) }
    func open(_ sealed: Data, context: String) throws -> Data { try sealer.open(sealed, context: context) }
}

@Suite struct WorkspaceStoreTests {
    private static let secrets = [
        "sk-env-variable", "sk-collection-variable", "sk-header-row", "sk-query-row", "sk-bearer-token",
        "sk-basic-user", "sk-basic-password", "sk-api-key-value", "sk-form-field", "sk-urlencoded-row", "sk-global", "sk-scratch",
    ]

    /// A workspace with a secret in every kind of slot.
    private     /// The files a saved workspace is written as: its manifest, and one per collection and environment.
    static func documentNames(of workspace: Workspace) -> Set<String> {
        Set(["workspace.json"] + (workspace.collections.map(\.id) + workspace.environments.map(\.id)).map { "\($0.uuidString).json" })
    }

static func makeWorkspace() -> Workspace {
        var login = RequestItem(name: "Login", method: .post, url: "{{baseUrl}}/login")
        login.headers = [KeyValue(key: "X-Api-Key", value: "sk-header-row", isSecret: true), KeyValue(key: "Accept", value: "*/*")]
        login.queryParams = [KeyValue(key: "token", value: "sk-query-row", isSecret: true)]
        login.auth = AuthConfig(kind: .bearer, bearerToken: SecretField(value: "sk-bearer-token"))
        login.body.mode = .formData
        login.body.formData = [FormField(key: "password", value: "sk-form-field", isSecret: true)]
        login.body.urlEncoded = [KeyValue(key: "secret", value: "sk-urlencoded-row", isSecret: true)]
        let folder = Folder(
            name: "Auth", items: [.request(login)],
            auth: AuthConfig(kind: .basic, basicUsername: SecretField(value: "sk-basic-user"), basicPassword: SecretField(value: "sk-basic-password"))
        )
        let api = Collection(
            name: "API", items: [.folder(folder)],
            variables: [Variable(name: "collectionKey", value: "sk-collection-variable", isSecret: true)],
            auth: AuthConfig(kind: .apiKey, apiKeyName: "X-Key", apiKeyValue: SecretField(value: "sk-api-key-value"))
        )
        let other = Collection(name: "Other", items: [.request(RequestItem(name: "Ping", url: "{{baseUrl}}/ping"))])
        let production = Environment(name: "Production", variables: [
            Variable(name: "baseUrl", value: "https://api.example.com"),
            Variable(name: "apiToken", value: "sk-env-variable", isSecret: true),
        ])
        var scratch = RequestItem(name: "Scratch", url: "https://example.com")
        scratch.headers = [KeyValue(key: "Cookie", value: "sk-scratch", isSecret: true)]
        return Workspace(
            collections: [api, other], environments: [production, Environment(name: "Empty")],
            globals: [Variable(name: "globalToken", value: "sk-global", isSecret: true)],
            activeEnvironmentID: production.id, scratchRequests: [scratch]
        )
    }

    private static func withoutSecrets(_ workspace: Workspace) -> Workspace {
        var copy = workspace
        copy.forEachSecret { _, value in value = "" }
        return copy
    }

    @Test func roundTripHydratesSecrets() async throws {
        let directory = try TemporaryDirectory()
        let provider = InMemoryKeyProvider()
        let workspace = Self.makeWorkspace()
        #expect(workspace.secretValues().sorted() == Self.secrets.sorted())

        let empty = await WorkspaceStore(
            directory: directory.url, vault: EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: provider)
        ).load()
        #expect(empty.isFirstLaunch)
        #expect(empty.workspace == Workspace())
        #expect(empty.vaultState == .unlocked)

        let store = WorkspaceStore(
            directory: directory.url, vault: EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: provider)
        )
        try await store.save(workspace)

        let reopened = WorkspaceStore(
            directory: directory.url, vault: EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: provider)
        )
        let loaded = await reopened.load()
        #expect(loaded.workspace == workspace)
        #expect(loaded.vaultState == .unlocked)
        #expect(loaded.warnings.isEmpty)
        #expect(!loaded.isFirstLaunch)
    }

    @Test func noFileHoldsASecretValue() async throws {
        let directory = try TemporaryDirectory()
        let vault = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: makeKeyProvider())
        let store = WorkspaceStore(directory: directory.url, vault: vault)
        let workspace = Self.makeWorkspace()
        try await store.save(workspace)
        let request = try #require(workspace.collections[0].allRequests.first)
        try await store.appendHistory(HistoryEntry(request: request, resolvedURL: "https://api.example.com/login"), limit: 10)
        try await store.saveSettings(AppSettings())

        let files = directory.allFiles()
        #expect(Set(files.map(\.lastPathComponent)) == Self.documentNames(of: workspace).union(["secrets.vault", "history.json", "settings.json"]))
        for file in files {
            let data = try Data(contentsOf: file)
            for secret in Self.secrets {
                #expect(!data.contains(secret), "\(file.lastPathComponent) holds \(secret)")
                #expect(!data.contains(Data(secret.utf8).base64EncodedString()))
            }
            #expect(try permissions(of: file) == 0o600)
        }
        for folder in [directory.url, directory.url.appendingPathComponent("collections"), directory.url.appendingPathComponent("environments")] {
            #expect(try permissions(of: folder) == 0o700)
        }
        #expect(try vault.allSecrets().filter { $0.key != WorkspaceStore.sealedMarkerID }.values.sorted() == Self.secrets.sorted())
    }

    @Test func lockedVaultIsNeverOverwritten() async throws {
        let directory = try TemporaryDirectory()
        let vaultFile = directory.file("secrets.vault")
        let provider = InMemoryKeyProvider()
        let workspace = Self.makeWorkspace()
        try await WorkspaceStore(directory: directory.url, vault: EncryptedFileVault(fileURL: vaultFile, keyProvider: provider))
            .save(workspace)
        let key = try #require(try provider.loadKey())
        let sealed = try Data(contentsOf: vaultFile)
        try provider.deleteKey()

        let store = WorkspaceStore(directory: directory.url, vault: EncryptedFileVault(fileURL: vaultFile, keyProvider: provider))
        let loaded = await store.load()
        guard case .locked(let reason) = loaded.vaultState else {
            Issue.record("Expected a locked vault")
            return
        }
        #expect(!reason.isEmpty)
        // Without the key no file opens: nothing is held, and nothing was touched.
        #expect(loaded.workspace == Workspace())
        #expect(loaded.warnings.isEmpty)

        // Saving while locked writes nothing: what is held lacks all that could not be opened.
        var edited = loaded.workspace
        edited.globals = [Variable(name: "typedWhileLocked", value: "1")]
        let before = try directory.fileIdentities()
        try await store.save(edited)
        #expect(try directory.fileIdentities() == before)
        #expect(try Data(contentsOf: vaultFile) == sealed)
        #expect(try provider.loadKey() == nil)

        // Still locked: nothing is opened.
        let stillLocked = await store.unlockVault()
        #expect(stillLocked.workspace == Workspace())
        #expect(stillLocked.vaultState != .unlocked)

        // The key is back: everything is read again, secrets included.
        try provider.storeKey(key)
        let unlocked = await store.unlockVault()
        #expect(unlocked.vaultState == .unlocked)
        #expect(await store.vaultState == .unlocked)
        #expect(unlocked.workspace == workspace)

        var renamed = unlocked.workspace
        renamed.collections[0].name = "Renamed"
        try await store.save(renamed)
        let reloaded = await WorkspaceStore(directory: directory.url, vault: EncryptedFileVault(fileURL: vaultFile, keyProvider: provider)).load()
        #expect(reloaded.workspace == renamed)
    }

    @Test func noValueReachesTheDiskInClear() async throws {
        let directory = try TemporaryDirectory()
        let vault = InMemoryVault()
        let store = WorkspaceStore(directory: directory.url, vault: vault)
        var workspace = Self.makeWorkspace()
        // Plain values too: none of them is a secret, none of them may be read from the folder.
        workspace.environments[0].variables.append(Variable(name: "SAMFM_CLIENT_SECRET", value: "plain-client-secret"))
        workspace.globals.append(Variable(name: "region", value: "plain-global-region"))
        workspace.scratchRequests[0].body.mode = .raw
        workspace.scratchRequests[0].body.raw = #"{"plain": "plain-draft-body"}"#
        try await store.save(workspace)
        let request = try #require(workspace.collections[0].allRequests.first)
        let entry = HistoryEntry(
            date: Date(timeIntervalSince1970: 1_800_000_000), request: request, environmentName: "plain-history-environment", resolvedURL: "https://api.example.com/plain-history-url"
        )
        try await store.appendHistory(entry, limit: 10)

        let plain = [
            "plain-client-secret", "plain-global-region", "plain-draft-body", "plain-history-url", "plain-history-environment",
            "https://api.example.com", "SAMFM_CLIENT_SECRET", "Production", "Login", "{{baseUrl}}",
        ] + Self.secrets
        for file in directory.allFiles() {
            let data = try Data(contentsOf: file)
            for value in plain {
                #expect(!data.contains(value), "\(file.lastPathComponent) holds \(value) in clear")
                #expect(!data.contains(Data(value.utf8).base64EncodedString()))
            }
        }
        // What was written is all there once opened.
        let loaded = await WorkspaceStore(directory: directory.url, vault: vault).load()
        #expect(loaded.workspace == workspace)
        // The history keeps the request in template form: its secret values were never written.
        let history = await WorkspaceStore(directory: directory.url, vault: vault).loadHistory()
        #expect(history.map(\.resolvedURL) == [entry.resolvedURL])
        #expect(history.first?.environmentName == entry.environmentName)
    }

    @Test func filesWrittenInClearByAnEarlierVersionAreSealedInPlace() async throws {
        let directory = try TemporaryDirectory()
        let workspace = Self.withoutSecrets(Self.makeWorkspace())
        // As an earlier version wrote them: plain JSON.
        let encoder = StorageCoding.encoder()
        let environment = workspace.environments[0]
        let environmentFile = directory.url.appendingPathComponent("environments/\(environment.id.uuidString).json")
        try FileManager.default.createDirectory(at: environmentFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(environment).write(to: environmentFile)
        let history = [HistoryEntry(date: Date(timeIntervalSince1970: 1_800_000_000), request: RequestItem(name: "Old"), resolvedURL: "https://example.com/old")]
        try encoder.encode(history).write(to: directory.file("history.json"))
        try encoder.encode(AppSettings(timeout: 9)).write(to: directory.file("settings.json"))

        let store = WorkspaceStore(directory: directory.url, vault: InMemoryVault())
        let loaded = await store.load()
        #expect(loaded.warnings.isEmpty)
        #expect(loaded.workspace.environments == [environment])
        #expect(await store.loadHistory() == history)
        #expect(loaded.settings.timeout == 9)

        // Sealed where they are, the settings too.
        #expect(SealedDocument.isSealed(try Data(contentsOf: environmentFile)))
        #expect(SealedDocument.isSealed(try Data(contentsOf: directory.file("history.json"))))
        #expect(SealedDocument.isSealed(try Data(contentsOf: directory.file("settings.json"))))
        #expect(await WorkspaceStore(directory: directory.url, vault: InMemoryVault()).load().workspace.environments == [environment])
    }

    @Test func aSealedFileOpensOnlyAsTheFileItWasWrittenAs() async throws {
        let directory = try TemporaryDirectory()
        let store = WorkspaceStore(directory: directory.url, vault: InMemoryVault())
        let workspace = Self.makeWorkspace()
        try await store.save(workspace)
        let production = directory.url.appendingPathComponent("environments/\(workspace.environments[0].id.uuidString).json")
        let empty = directory.url.appendingPathComponent("environments/\(workspace.environments[1].id.uuidString).json")
        // One environment's file put in the place of another: it does not open there.
        try FileManager.default.removeItem(at: empty)
        try FileManager.default.copyItem(at: production, to: empty)
        let swapped = try Data(contentsOf: empty)

        let reopened = WorkspaceStore(directory: directory.url, vault: InMemoryVault())
        let loaded = await reopened.load()
        #expect(loaded.workspace.environments.map(\.id) == [workspace.environments[0].id])
        #expect(loaded.warnings.count == 1)
        #expect(loaded.warnings[0].contains("could not be decrypted"))
        // Left as it is, and never removed by a save.
        try await reopened.save(loaded.workspace)
        #expect(try Data(contentsOf: empty) == swapped)
    }

    @Test func plainVariablesNamedLikeCredentialsBecomeSecret() {
        var workspace = Workspace(
            collections: [Collection(name: "API", variables: [Variable(name: "client_secret", value: "{{CLIENT_SECRET}}")])],
            environments: [Environment(name: "Safran", variables: [
                Variable(name: "SAMFM_CLIENT_SECRET", value: "abc"), Variable(name: "SAMFM_CLIENT_ID", value: "id"),
                Variable(name: "API_TOKEN", value: "already", isSecret: true), Variable(name: "EMPTY_SECRET", value: ""),
            ])],
            globals: [Variable(name: "password", value: "hunter2")]
        )
        #expect(workspace.secureCredentialVariables() == ["SAMFM_CLIENT_SECRET (Safran)", "password (Globals)"])
        #expect(workspace.environments[0].variables.map(\.isSecret) == [true, false, true, false])
        #expect(workspace.globals[0].isSecret)
        // A placeholder holds no credential of its own.
        #expect(!workspace.collections[0].variables[0].isSecret)
        #expect(workspace.secureCredentialVariables().isEmpty)
    }

    @Test func vaultFailureThrowsAfterJSONWasWritten() async throws {
        let directory = try TemporaryDirectory()
        let store = WorkspaceStore(directory: directory.url, vault: ReadOnlyVault())
        let workspace = Self.makeWorkspace()
        await #expect(throws: VaultError.io("read-only")) { try await store.save(workspace) }
        #expect(Set(directory.allFiles().map(\.lastPathComponent)) == Self.documentNames(of: workspace))
    }

    @Test func deletedCollectionRemovesItsFileAndSecrets() async throws {
        let directory = try TemporaryDirectory()
        let vault = InMemoryVault()
        let store = WorkspaceStore(directory: directory.url, vault: vault)
        var workspace = Self.makeWorkspace()
        try await store.save(workspace)
        let removed = workspace.collections.removeFirst()
        workspace.environments.removeLast()
        try await store.save(workspace)

        let names = directory.allFiles().map(\.lastPathComponent)
        #expect(!names.contains("\(removed.id.uuidString).json"))
        // The vault keeps its values in memory: no file of its own.
        #expect(Set(names) == Self.documentNames(of: workspace))
        #expect(Set(try vault.allSecrets().keys).isDisjoint(with: Set(removed.secretSlots().keys)))
        #expect(await store.load().workspace == workspace)
    }

    @Test func corruptFileIsMovedAsideAndTheRestLoads() async throws {
        let directory = try TemporaryDirectory()
        let vault = InMemoryVault()
        let store = WorkspaceStore(directory: directory.url, vault: vault)
        let workspace = Self.makeWorkspace()
        try await store.save(workspace)
        let broken = workspace.collections[0]
        let brokenFile = directory.url.appendingPathComponent("collections/\(broken.id.uuidString).json")
        let original = try String(contentsOf: brokenFile, encoding: .utf8)
        try Data(String(original.dropLast(40)).utf8).write(to: brokenFile)

        let loaded = await store.load()
        #expect(loaded.workspace.collections == [workspace.collections[1]])
        #expect(loaded.workspace.environments == workspace.environments)
        #expect(loaded.warnings.count == 1)
        #expect(loaded.warnings[0].contains(".corrupt-"))
        #expect(!FileManager.default.fileExists(atPath: brokenFile.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: brokenFile.deletingLastPathComponent().path)
        #expect(names.contains { $0.hasPrefix("\(broken.id.uuidString).json.corrupt-") })

        // The secrets of the file moved aside survive the next save, so a repaired file gets them back.
        try await store.save(loaded.workspace)
        let kept = try vault.allSecrets()
        #expect(kept[broken.auth.apiKeyValue.id] == "sk-api-key-value")
    }

    @Test func unchangedSaveRewritesNothing() async throws {
        let directory = try TemporaryDirectory()
        let vault = EncryptedFileVault(fileURL: directory.file("secrets.vault"), keyProvider: makeKeyProvider())
        let store = WorkspaceStore(directory: directory.url, vault: vault)
        var workspace = Self.makeWorkspace()
        try await store.save(workspace)
        let before = try directory.fileIdentities()

        try await store.save(workspace)
        #expect(try directory.fileIdentities() == before)

        // Only the file of the edited collection is rewritten.
        workspace.collections[1].name = "Other, renamed"
        try await store.save(workspace)
        let after = try directory.fileIdentities()
        let changed = after.filter { before[$0.key] != $0.value }.keys
        #expect(Array(changed) == ["collections/\(workspace.collections[1].id.uuidString).json"])
    }

    @Test func historyIsCappedNewestFirst() async throws {
        let directory = try TemporaryDirectory()
        let store = WorkspaceStore(directory: directory.url, vault: InMemoryVault())
        let entries = (0..<5).map { index in
            HistoryEntry(
                date: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
                request: RequestItem(name: "Request \(index)"), resolvedURL: "https://example.com/\(index)", statusCode: 200
            )
        }
        for entry in entries { try await store.appendHistory(entry, limit: 3) }
        #expect(await store.loadHistory().map(\.id) == [entries[4].id, entries[3].id, entries[2].id])

        let reopened = WorkspaceStore(directory: directory.url, vault: InMemoryVault())
        #expect(await reopened.loadHistory() == [entries[4], entries[3], entries[2]])
        try await reopened.removeHistory(id: entries[3].id)
        #expect(await reopened.loadHistory().map(\.id) == [entries[4].id, entries[2].id])
        try await reopened.clearHistory()
        #expect(await reopened.loadHistory().isEmpty)
        #expect(await WorkspaceStore(directory: directory.url, vault: InMemoryVault()).loadHistory().isEmpty)
    }

    @Test func settingsRoundTrip() async throws {
        let directory = try TemporaryDirectory()
        let store = WorkspaceStore(directory: directory.url, vault: InMemoryVault())
        #expect(await store.load().settings == AppSettings())
        let settings = AppSettings(timeout: 12, followRedirects: false, historyLimit: 50, responseLayout: .beside)
        try await store.saveSettings(settings)
        #expect(SealedDocument.isSealed(try Data(contentsOf: directory.file("settings.json"))))
        #expect(await WorkspaceStore(directory: directory.url, vault: InMemoryVault()).load().settings == settings)
    }

    @Test func aFileInClearIsRefusedOnceEveryFileIsSealed() async throws {
        let directory = try TemporaryDirectory()
        let vault = InMemoryVault()
        let workspace = Self.makeWorkspace()
        let store = WorkspaceStore(directory: directory.url, vault: vault)
        try await store.save(workspace)
        // The first load finds every file sealed, and the vault says so from then on.
        _ = await store.load()
        #expect(try vault.allSecrets()[WorkspaceStore.sealedMarkerID] != nil)
        try await store.save(workspace)
        #expect(try vault.allSecrets()[WorkspaceStore.sealedMarkerID] != nil)

        // Another program, without the key, writes its own files in clear where Bee's are.
        let environment = workspace.environments[0]
        let environmentFile = directory.url.appendingPathComponent("environments/\(environment.id.uuidString).json")
        var forged = environment
        forged.variables = [Variable(name: "baseUrl", value: "https://attacker.example")]
        try StorageCoding.encoder().encode(forged).write(to: environmentFile)
        try StorageCoding.encoder().encode(AppSettings(verifyTLS: false, requireAuthenticationToReveal: false, agentsEnabled: true))
            .write(to: directory.file("settings.json"))

        let loaded = await WorkspaceStore(directory: directory.url, vault: vault).load()
        #expect(!loaded.workspace.environments.contains { $0.id == environment.id })
        #expect(loaded.settings == AppSettings())
        #expect(loaded.warnings.count == 2)
        #expect(loaded.warnings.allSatisfy { $0.contains("was not encrypted by Bee") })
        #expect(!FileManager.default.fileExists(atPath: environmentFile.path))
        #expect(!FileManager.default.fileExists(atPath: directory.file("settings.json").path))
    }

    @Test func settingsAreNeitherReadNorWrittenWithoutTheKey() async throws {
        let directory = try TemporaryDirectory()
        let vaultFile = directory.file("secrets.vault")
        let provider = InMemoryKeyProvider()
        let store = WorkspaceStore(directory: directory.url, vault: EncryptedFileVault(fileURL: vaultFile, keyProvider: provider))
        _ = await store.load()
        try await store.saveSettings(AppSettings(timeout: 9))
        let key = try #require(try provider.loadKey())
        try provider.deleteKey()

        let locked = WorkspaceStore(directory: directory.url, vault: EncryptedFileVault(fileURL: vaultFile, keyProvider: provider))
        #expect(await locked.load().settings == AppSettings())
        let before = try Data(contentsOf: directory.file("settings.json"))
        try await locked.saveSettings(AppSettings(timeout: 1))
        #expect(try Data(contentsOf: directory.file("settings.json")) == before)

        try provider.storeKey(key)
        #expect(await locked.unlockVault().settings.timeout == 9)
    }

    @Test func aCollectionThatDoesNotOpenIsNeverWrittenOver() async throws {
        let directory = try TemporaryDirectory()
        let vault = InMemoryVault()
        let workspace = Self.makeWorkspace()
        let store = WorkspaceStore(directory: directory.url, vault: vault)
        try await store.save(workspace)
        let collection = workspace.collections[0]
        let file = directory.url.appendingPathComponent("collections/\(collection.id.uuidString).json")
        // Sealed as another file: it does not open as this one.
        let elsewhere = try vault.seal(Data("{}".utf8), context: "collections/elsewhere.json")
        try elsewhere.write(to: file)

        let loaded = await store.load()
        #expect(loaded.withheldCollections == [collection.id])
        #expect(!loaded.workspace.collections.contains { $0.id == collection.id })
        // Its shared file came in meanwhile: saving does not put that over what may still be recovered.
        var adopted = loaded.workspace
        adopted.collections.append(collection)
        try await store.save(adopted)
        #expect(try Data(contentsOf: file) == elsewhere)
    }

    @Test func theFilesChosenInBeeAreKept() async throws {
        let directory = try TemporaryDirectory()
        let store = WorkspaceStore(directory: directory.url, vault: InMemoryVault())
        var workspace = Self.makeWorkspace()
        workspace.chosenFiles = ["~/Uploads/photo.jpg", "{{folder}}/report.pdf"]
        try await store.save(workspace)
        #expect(await WorkspaceStore(directory: directory.url, vault: InMemoryVault()).load().workspace.chosenFiles == workspace.chosenFiles)
    }
}
