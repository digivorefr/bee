import AppKit
import BeeCore
import SwiftUI

/// The settings window: how requests are sent, the layout, the history and the secrets.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    private static let timeoutRange: ClosedRange<TimeInterval> = 1...600
    private static let historyRange = 1...10_000

    var body: some View {
        if model.isVaultLocked {
            // Locked, the settings could not be opened: what would show is the defaults, and nothing is saved.
            Form {
                Section("Secrets") {
                    vaultRow
                    dataFolderRow
                }
            }
            .formStyle(.grouped)
            .frame(width: ShellMetrics.settingsWidth)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            settingsForm
        }
    }

    private var settingsForm: some View {
        @Bindable var model = model
        return Form {
            Section("Requests") {
                NumberStepperRow(
                    "Timeout", value: $model.settings.timeout, unit: "seconds", fieldLabel: "Timeout",
                    range: Self.timeoutRange, step: 5, format: .number.precision(.fractionLength(0...1))
                )
                Toggle("Follow redirects", isOn: $model.settings.followRedirects)
                Toggle("Verify TLS certificates", isOn: $model.settings.verifyTLS)
            }

            Section("Layout") {
                Picker("Response", selection: $model.settings.responseLayout) {
                    Text("Beside the request").tag(ResponseLayout.beside)
                    Text("Below the request").tag(ResponseLayout.below)
                }
                .pickerStyle(.radioGroup)
            }

            Section("History") {
                NumberStepperRow(
                    "Keep the last", value: $model.settings.historyLimit, unit: "requests",
                    fieldLabel: "Requests kept in history", range: Self.historyRange, step: 50, format: .number
                )
            }

            Section("Collections") {
                PathValueRow("Folder", path: (model.collectionsFolderURL.path as NSString).abbreviatingWithTildeInPath) {
                    Button("Choose…") { chooseCollectionsFolder() }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.collectionsFolderURL])
                    }
                }
                Text("Each collection has a file there, in Postman's format, kept up to date: send it as it is, or drop a file in to see its collection. Secrets and the values of variables are never written in it. A new folder is used the next time Bee opens.")
                    .font(Theme.text(Theme.Size.caption))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            AgentSettingsSection()

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $model.settings.checksForUpdates)
                Text("Once a day, Bee asks GitHub which version is the latest. Nothing about you or your requests is sent.")
                    .font(Theme.text(Theme.Size.caption))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Secrets") {
                Toggle(
                    "Require Touch ID or password to reveal a secret",
                    isOn: $model.settings.requireAuthenticationToReveal
                )
                vaultRow
                dataFolderRow
            }
        }
        .formStyle(.grouped)
        .frame(width: ShellMetrics.settingsWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var vaultRow: some View {
        LabeledContent("Vault") {
            VStack(alignment: .trailing, spacing: Theme.Space.s) {
                Text(vaultDescription)
                    .foregroundStyle(Theme.inkSecondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                if model.isVaultLocked {
                    Button(model.isUnlocking ? "Unlocking…" : "Unlock") { Task { await model.retryVaultUnlock() } }
                        .disabled(model.isUnlocking)
                }
            }
        }
    }

    private var dataFolderRow: some View {
        PathValueRow("Data folder", path: dataFolderPath) {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([model.environment.dataDirectory])
            }
        }
    }

    private func chooseCollectionsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.collectionsFolderURL
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.settings.collectionsFolder = url.path
    }

    private var vaultDescription: String {
        if model.environment.isEphemeral {
            return "Temporary. Your data is encrypted with a key kept in its folder, not in your Keychain."
        }
        switch model.vaultState {
        case .unlocked:
            return "Unlocked. Your collections, environments, history, settings and secrets are encrypted on this Mac with a key kept in your Keychain."
        case .locked(let reason):
            return "Locked. \(reason)"
        }
    }

    private var dataFolderPath: String {
        (model.environment.dataDirectory.path as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: - Rows

/// A number in a settings row, typed or stepped, kept within its range, its unit after it.
struct NumberStepperRow<Value: Strideable, Format: ParseableFormatStyle>: View
    where Format.FormatInput == Value, Format.FormatOutput == String {
    private let title: String
    @Binding private var value: Value
    private let unit: String
    /// The name of the number itself, for accessibility.
    private let fieldLabel: String
    private let range: ClosedRange<Value>
    private let step: Value.Stride
    private let format: Format

    init(
        _ title: String, value: Binding<Value>, unit: String, fieldLabel: String,
        range: ClosedRange<Value>, step: Value.Stride, format: Format
    ) {
        self.title = title
        _value = value
        self.unit = unit
        self.fieldLabel = fieldLabel
        self.range = range
        self.step = step
        self.format = format
    }

    var body: some View {
        let clamped = Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) })
        LabeledContent(title) {
            HStack(spacing: Theme.Space.s) {
                TextField(fieldLabel, value: clamped, format: format)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: Theme.Space.xxl * 2)
                Text(unit).foregroundStyle(Theme.inkSecondary)
                Stepper(fieldLabel, value: clamped, in: range, step: step)
                    .labelsHidden()
            }
        }
    }
}

/// A path in a settings row: in the wire voice, shortened in its middle, selectable, the buttons that act on it under it.
struct PathValueRow<Buttons: View>: View {
    private let title: String
    private let path: String
    private let lineLimit: Int
    private let buttons: Buttons

    init(_ title: String, path: String, lineLimit: Int = 2, @ViewBuilder buttons: () -> Buttons) {
        self.title = title
        self.path = path
        self.lineLimit = lineLimit
        self.buttons = buttons()
    }

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: Theme.Space.s) {
                Text(path)
                    .font(Theme.mono(Theme.Size.caption))
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(lineLimit)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
                HStack(spacing: Theme.Space.s) {
                    buttons
                }
            }
        }
    }
}
