import BeeCore
import SwiftUI

// MARK: - Key-value table

/// A borderless table of name/value rows (parameters, headers, form fields): no grid lines,
/// the enable mark hangs in the gutter, the last line adds a row.
struct KeyValueTable: View {
    @Binding private var rows: [KeyValue]
    private let noun: String
    private let context: VariableContext
    private let sealsSensitiveNames: Bool

    /// - Parameters:
    ///   - noun: what a row is, lower case ("parameter", "header", "field").
    ///   - sealsSensitiveNames: a new row whose name looks like a credential defaults to secret.
    init(rows: Binding<[KeyValue]>, noun: String, context: VariableContext, sealsSensitiveNames: Bool = false) {
        _rows = rows
        self.noun = noun
        self.context = context
        self.sealsSensitiveNames = sealsSensitiveNames
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !rows.isEmpty {
                TableCaptions(columns: [("Name", RequestMetrics.nameWidth), ("Value", nil)])
            }
            ForEach(rows) { row in
                KeyValueRow(
                    row: $rows.element(row), noun: noun, context: context,
                    sealsSensitiveNames: sealsSensitiveNames
                ) {
                    rows.removeAll { $0.id == row.id }
                }
            }
            TableAddLine(title: "Add \(noun)") { rows.append(KeyValue()) }
        }
    }
}

private struct KeyValueRow: View {
    @Environment(AppModel.self) private var model
    @Binding var row: KeyValue
    let noun: String
    let context: VariableContext
    let sealsSensitiveNames: Bool
    let remove: () -> Void

    var body: some View {
        TableRow(
            isEnabled: $row.isEnabled, itemName: row.key.isEmpty ? noun : "\(noun) \(row.key)",
            isSecret: row.isSecret, toggleSecret: { SecretSealing.toggle($row.isSecret, value: row.value, model: model) },
            remove: remove
        ) {
            TemplateField("Name", text: nameBinding, context: context, isBordered: false)
                .frame(width: RequestMetrics.nameWidth, alignment: .leading)
            ValueCell("Value", text: $row.value, isSecret: row.isSecret, context: context)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Typing a name that looks like a credential seals the row while its lock is not decided: it is plain,
    /// has no value yet, and was not named like a credential.
    private var nameBinding: Binding<String> {
        Binding(
            get: { row.key },
            set: { newKey in
                var updated = row
                if sealsSensitiveNames, !updated.isSecret, updated.value.isEmpty,
                   !CredentialHeuristics.looksSensitive(name: updated.key) {
                    updated.isSecret = SecretSealing.isSecret(named: newKey, wasSecret: false, value: updated.value)
                }
                updated.key = newKey
                row = updated
            }
        )
    }
}

// MARK: - Path variables table

/// The values of the `:name` segments of the address. The rows follow the address: a name is read
/// here, never typed. An empty value shows, as its placeholder, the variable it then takes.
struct PathVariablesTable: View {
    @Binding private var stored: [KeyValue]
    private let address: String
    private let context: VariableContext

    /// - Parameter rows: the rows kept with the request (only the ones that say something).
    init(rows: Binding<[KeyValue]>, address: String, context: VariableContext) {
        _stored = rows
        self.address = address
        self.context = context
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TableCaptions(columns: [("Name", RequestMetrics.nameWidth), ("Value", nil)])
            ForEach(PathVariables.rows(for: address, from: stored), id: \.key) { row in
                PathVariableRow(row: binding(for: row), context: context)
            }
        }
    }

    /// A binding by name: a row exists on the page before it is kept with the request.
    private func binding(for row: KeyValue) -> Binding<KeyValue> {
        Binding(
            get: { PathVariables.rows(for: address, from: stored).first { $0.key == row.key } ?? row },
            set: { updated in
                var rows = PathVariables.rows(for: address, from: stored)
                guard let index = rows.firstIndex(where: { $0.key == updated.key }) else { return }
                rows[index] = updated
                stored = PathVariables.storedRows(for: address, from: rows)
            }
        )
    }
}

private struct PathVariableRow: View {
    @Environment(AppModel.self) private var model
    @Binding var row: KeyValue
    let context: VariableContext

    var body: some View {
        TableRow(
            isEnabled: nil, itemName: "path variable \(row.key)", isSecret: row.isSecret,
            toggleSecret: { SecretSealing.toggle($row.isSecret, value: row.value, model: model) }, remove: nil
        ) {
            Text(row.key)
                .font(Theme.mono())
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: RequestMetrics.nameWidth, alignment: .leading)
                .help(row.key)
            ValueCell("{{\(row.key)}}", text: $row.value, isSecret: row.isSecret, context: context)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Value of \(row.key)")
        }
    }
}

// MARK: - Multipart table

/// The rows of a multipart form: each is a text (optionally secret) or a file chosen from disk.
struct FormFieldTable: View {
    @Binding private var rows: [FormField]
    private let context: VariableContext

    init(rows: Binding<[FormField]>, context: VariableContext) {
        _rows = rows
        self.context = context
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !rows.isEmpty {
                TableCaptions(columns: [
                    ("Name", RequestMetrics.nameWidth), ("Kind", FormFieldRow.kindWidth), ("Value", nil),
                ])
            }
            ForEach(rows) { row in
                FormFieldRow(row: $rows.element(row), context: context) {
                    rows.removeAll { $0.id == row.id }
                }
            }
            TableAddLine(title: "Add field") { rows.append(FormField()) }
        }
    }
}

private struct FormFieldRow: View {
    static let kindWidth = Theme.Space.xxl * 2

    @Environment(AppModel.self) private var model
    @Binding var row: FormField
    let context: VariableContext
    let remove: () -> Void

    var body: some View {
        TableRow(
            isEnabled: $row.isEnabled, itemName: row.key.isEmpty ? "field" : "field \(row.key)",
            isSecret: row.kind == .text ? row.isSecret : nil,
            toggleSecret: { SecretSealing.toggle($row.isSecret, value: row.value, model: model) }, remove: remove
        ) {
            TemplateField("Name", text: $row.key, context: context, isBordered: false)
                .frame(width: RequestMetrics.nameWidth, alignment: .leading)
            RequestPopUp(
                "Kind", selection: kindBinding,
                options: [
                    RequestPopUpOption(value: FormField.Kind.text, title: "Text"),
                    RequestPopUpOption(value: FormField.Kind.file, title: "File"),
                ],
                isOutlined: false
            )
            .frame(width: Self.kindWidth, alignment: .leading)
            Group {
                switch row.kind {
                case .text:
                    ValueCell("Value", text: $row.value, isSecret: row.isSecret, context: context)
                case .file:
                    HStack(spacing: Theme.Space.s) {
                        if row.value.isEmpty {
                            Text("No file").font(Theme.text()).foregroundStyle(Theme.inkTertiary)
                        } else {
                            Text((row.value as NSString).lastPathComponent)
                                .font(Theme.mono())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(row.value)
                        }
                        Button("Choose…") {
                            if let path = RequestFileChooser.choose() { row.value = path }
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A text and a file path are different things: the value does not survive a change of kind.
    private var kindBinding: Binding<FormField.Kind> {
        Binding(
            get: { row.kind },
            set: { kind in
                guard kind != row.kind else { return }
                var updated = row
                updated.kind = kind
                updated.value = ""
                if kind == .file { updated.isSecret = false }
                row = updated
            }
        )
    }
}
