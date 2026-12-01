import BeeCore
import SwiftUI

// The rows every name/value table is made of: parameters, headers, form fields, path variables and variables.
// No grid lines; the enable mark hangs in the gutter, the last line adds a row.

/// Column captions in caption ink.
struct TableCaptions: View {
    /// Title and width of each column; `nil` takes the remaining width.
    let columns: [(title: String, width: CGFloat?)]

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            ForEach(columns, id: \.title) { column in
                Text(column.title)
                    .font(Theme.text(Theme.Size.caption))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: column.width, alignment: .leading)
                    .frame(maxWidth: column.width == nil ? .infinity : nil, alignment: .leading)
            }
        }
        .frame(height: Theme.Space.xl)
    }
}

/// One row: the enable mark in the gutter (shown on hover or when the row is off), the cells,
/// the lock that seals the value, and Remove on hover.
struct TableRow<Cells: View>: View {
    private let enabling: Binding<Bool>?
    private let itemName: String
    private let isSecret: Bool?
    private let toggleSecret: () -> Void
    private let remove: (() -> Void)?
    private let cells: Cells
    @ViewState private var isHovered = false

    private var isEnabled: Bool { enabling?.wrappedValue ?? true }

    /// - Parameters:
    ///   - isEnabled: `nil` when the row cannot be turned off.
    ///   - itemName: what the row is, for its controls: "header Accept", "variable".
    ///   - isSecret: `nil` when the row cannot be sealed (a file).
    ///   - remove: `nil` when the row cannot be removed.
    init(
        isEnabled: Binding<Bool>?, itemName: String, isSecret: Bool?,
        toggleSecret: @escaping () -> Void, remove: (() -> Void)?,
        @ViewBuilder cells: () -> Cells
    ) {
        enabling = isEnabled
        self.itemName = itemName
        self.isSecret = isSecret
        self.toggleSecret = toggleSecret
        self.remove = remove
        self.cells = cells()
    }

    var body: some View {
        HStack(spacing: 0) {
            if let enabling {
                GlyphButton(
                    isEnabled ? "checkmark.square" : "square",
                    label: isEnabled ? "Turn off \(itemName)" : "Turn on \(itemName)"
                ) { enabling.wrappedValue.toggle() }
                    .opacity(isHovered || !isEnabled ? 1 : 0)
            } else {
                Color.clear.frame(width: Theme.Layout.gutter)
            }
            HStack(spacing: Theme.Space.s) {
                cells
            }
            .opacity(isEnabled ? 1 : Theme.Opacity.faded)
            if let isSecret {
                GlyphButton(
                    isSecret ? "lock.fill" : "lock.open",
                    label: isSecret ? "Stop keeping \(itemName) secret" : "Keep \(itemName) secret",
                    action: toggleSecret
                )
                .opacity(isSecret || isHovered ? 1 : 0)
            }
            if let remove {
                GlyphButton("xmark", label: "Remove \(itemName)", action: remove)
                    .opacity(isHovered ? 1 : 0)
            } else {
                // The value column ends where it does in the other tables.
                Color.clear.frame(width: Theme.Layout.gutter)
            }
        }
        .frame(height: Theme.Layout.tableRow)
        // The enable mark hangs in the gutter; the row's hover area reaches over it.
        .padding(.leading, -Theme.Layout.gutter)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// The value cell of a row: sealed when it is a secret, its `{{placeholders}}` drawn as tokens otherwise.
struct ValueCell: View {
    private let placeholder: String
    @Binding private var text: String
    private let isSecret: Bool
    private let context: VariableContext

    init(_ placeholder: String, text: Binding<String>, isSecret: Bool, context: VariableContext) {
        self.placeholder = placeholder
        _text = text
        self.isSecret = isSecret
        self.context = context
    }

    var body: some View {
        if isSecret {
            SecretValueField(placeholder, text: $text, context: context, isBordered: false)
        } else {
            TemplateField(placeholder, text: $text, context: context, isBordered: false)
        }
    }
}

/// The last line of a table: `+ Add header`.
struct TableAddLine: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: "plus").font(Theme.text(Theme.Size.caption, weight: .medium))
                Text(title)
            }
            .frame(height: Theme.Layout.tableRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle())
    }
}

/// An icon-only quiet control with its accessibility label and tooltip.
struct GlyphButton: View {
    private let systemName: String
    private let label: String
    private let action: () -> Void

    init(_ systemName: String, label: String, action: @escaping () -> Void) {
        self.systemName = systemName
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(Theme.text(Theme.Size.caption))
                .frame(width: Theme.Layout.gutter, height: Theme.Layout.gutter)
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

/// The lock of a value. Sealing is immediate; unsealing would draw the value, so it asks like a reveal does.
enum SecretSealing {
    /// Seals the value, or makes it plain: at once when that draws nothing (empty, or only `{{placeholders}}`),
    /// after Touch ID or the password otherwise, never while the data is locked.
    static func toggle(_ isSecret: Binding<Bool>, value: String, model: AppModel) {
        guard isSecret.wrappedValue else {
            isSecret.wrappedValue = true
            return
        }
        guard !model.isVaultLocked else {
            model.fail("Your data is locked, so this value cannot be made plain. Unlock it, then try again.")
            return
        }
        guard !value.isEmpty, !TemplateEngine.isPlaceholderOnly(value) else {
            isSecret.wrappedValue = false
            return
        }
        Task {
            if await model.authorizeReveal() { isSecret.wrappedValue = false }
        }
    }

    /// The lock of a row whose lock the person has not set, once it is named `name`: a name like a credential
    /// seals it, another one opens it again only while it holds no value, so a value never becomes readable
    /// without the person.
    static func isSecret(named name: String, wasSecret: Bool, value: String) -> Bool {
        CredentialHeuristics.looksSensitive(name: name) || (wasSecret && !value.isEmpty)
    }
}
