import BeeCore
import SwiftUI

/// The variables of an environment, a collection or the globals, in the rows of every name/value table.
/// A secret value is never drawn; making it plain again asks for authentication first.
struct VariablesTable: View {
    @Environment(AppModel.self) private var model
    @Binding private var variables: [Variable]
    private let context: VariableContext?
    /// Rows added here whose lock the person has not set: their name decides it.
    @ViewState private var undecided: Set<UUID> = []
    @FocusState private var focusedName: UUID?

    init(variables: Binding<[Variable]>, context: VariableContext? = nil) {
        _variables = variables
        self.context = context
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !variables.isEmpty {
                TableCaptions(columns: [("Variable", ShellMetrics.variableNameColumn), ("Value", nil)])
            }
            ForEach(variables) { variable in
                VariableRow(
                    variable: $variables.element(variable),
                    context: context ?? model.variableContext(collectionID: nil),
                    isUndecided: undecided.contains(variable.id),
                    focusedName: $focusedName,
                    onToggleSecret: { undecided.remove(variable.id) },
                    onRemove: { remove(variable.id) }
                )
            }
            TableAddLine(title: "Add variable") { add() }
        }
    }

    private func add() {
        let variable = Variable()
        undecided.insert(variable.id)
        variables.append(variable)
        // The row exists on the next pass; focus it then.
        Task { focusedName = variable.id }
    }

    private func remove(_ id: UUID) {
        undecided.remove(id)
        variables.removeAll { $0.id == id }
    }
}

// MARK: - Row

private struct VariableRow: View {
    @Environment(AppModel.self) private var model
    @Binding var variable: Variable
    let context: VariableContext
    /// True while the person has not set the lock: the name decides it.
    let isUndecided: Bool
    let focusedName: FocusState<UUID?>.Binding
    let onToggleSecret: () -> Void
    let onRemove: () -> Void

    var body: some View {
        TableRow(
            isEnabled: $variable.isEnabled, itemName: variable.name.isEmpty ? "variable" : "variable \(variable.name)",
            isSecret: variable.isSecret,
            toggleSecret: {
                onToggleSecret()
                SecretSealing.toggle($variable.isSecret, value: variable.value, model: model)
            },
            remove: onRemove
        ) {
            TextField("Name", text: nameBinding)
                .textFieldStyle(.plain)
                .font(Theme.mono())
                .foregroundStyle(Theme.ink)
                .focused(focusedName, equals: variable.id)
                .accessibilityLabel("Variable name")
                .frame(width: ShellMetrics.variableNameColumn, alignment: .leading)
            ValueCell("Value", text: $variable.value, isSecret: variable.isSecret, context: context)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A new variable named like a credential starts as a secret.
    private var nameBinding: Binding<String> {
        Binding(
            get: { variable.name },
            set: { name in
                var updated = variable
                if isUndecided {
                    updated.isSecret = SecretSealing.isSecret(named: name, wasSecret: updated.isSecret, value: updated.value)
                }
                updated.name = name
                variable = updated
            }
        )
    }
}
