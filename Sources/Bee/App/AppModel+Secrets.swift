import AppKit
import BeeCore
import Foundation

// MARK: - Secrets

extension AppModel {
    /// Once: every plain variable named like a credential that holds a value of its own becomes a secret,
    /// and the person is told which. Earlier versions left a variable plain unless it was marked by hand.
    func secureCredentialVariables() {
        guard !settings.securedCredentialVariables, !isVaultLocked else { return }
        settings.securedCredentialVariables = true
        var secured: [String] = []
        mutate { secured = $0.secureCredentialVariables() }
        guard !secured.isEmpty else { return }
        let names = secured.joined(separator: ", ")
        inform(secured.count == 1
            ? "A variable named like a credential is a secret now, its value in the vault: \(names)."
            : "\(secured.count) variables named like credentials are secrets now, their values in the vault: \(names).")
    }

    /// Turning a secret back into a plain value would draw it. Unless the person just authenticated,
    /// the value is cleared instead, so unticking "secret" can never be a way to read one. A value that is
    /// only `{{placeholders}}` draws nothing: it stays, as the lock lets it go without asking.
    func guardingSecrets(in item: RequestItem, previous: RequestItem) -> RequestItem {
        guard !isRevealAuthorized else { return item }
        let wasSecret = previous.secretSlots()
        let downgraded = Set(wasSecret.keys).subtracting(item.secretSlots().keys).filter { id in
            Self.drawsASecret(wasSecret[id] ?? "")
        }
        guard !downgraded.isEmpty else { return item }
        var item = item
        func clear(_ rows: inout [KeyValue]) {
            for index in rows.indices where downgraded.contains(rows[index].id) { rows[index].value = "" }
        }
        clear(&item.pathVariables)
        clear(&item.queryParams)
        clear(&item.headers)
        clear(&item.body.urlEncoded)
        for index in item.body.formData.indices where downgraded.contains(item.body.formData[index].id) {
            item.body.formData[index].value = ""
        }
        return item
    }

    func guardingSecrets(in variables: [Variable], previous: [Variable]) -> [Variable] {
        guard !isRevealAuthorized else { return variables }
        let wasSecret = Set(previous.filter { $0.isSecret && Self.drawsASecret($0.value) }.map(\.id))
        return variables.map { variable in
            guard wasSecret.contains(variable.id), !variable.isSecret else { return variable }
            var variable = variable
            variable.value = ""
            return variable
        }
    }

    /// True when showing the value would show a secret: it is not empty, and not only `{{placeholders}}`.
    private static func drawsASecret(_ value: String) -> Bool {
        !value.isEmpty && !TemplateEngine.isPlaceholderOnly(value)
    }

    /// Copies text to the clipboard, a secret as `SecretClipboard` keeps it, and says so with `notice`, which
    /// never holds a secret.
    func copy(_ text: String, isSecret: Bool = false, saying notice: String) {
        inform(notice)
        clipboard.copy(text, isSecret: isSecret)
    }

    /// Removes a copied secret from the clipboard if nothing replaced it since.
    func clearCopiedSecret() {
        clipboard.clearCopiedSecret()
    }
}

/// The clipboard as Bee writes to it. A secret stays on this Mac (no Universal Clipboard), is marked concealed
/// in the same write (clipboard managers skip it), and is removed after a minute or when Bee quits, if it is
/// still there.
final class SecretClipboard {
    private static let lifetime: Duration = .seconds(60)
    private var clearTask: Task<Void, Never>?
    /// Change count of the pasteboard right after a secret was copied; `nil` when none is there.
    private var copiedSecretChangeCount: Int?

    func copy(_ text: String, isSecret: Bool) {
        let pasteboard = NSPasteboard.general
        clearTask?.cancel()
        copiedSecretChangeCount = nil
        guard isSecret else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return
        }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setString(text, forType: .string)
        pasteboard.writeObjects([item])
        copiedSecretChangeCount = pasteboard.changeCount
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            guard !Task.isCancelled else { return }
            self?.clearCopiedSecret()
        }
    }

    /// Removes a copied secret from the clipboard if nothing replaced it since.
    func clearCopiedSecret() {
        guard let changeCount = copiedSecretChangeCount else { return }
        copiedSecretChangeCount = nil
        if NSPasteboard.general.changeCount == changeCount { NSPasteboard.general.clearContents() }
    }
}
