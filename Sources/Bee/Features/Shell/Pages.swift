import BeeCore
import SwiftUI

// MARK: - Page furniture

/// A document page: one scrolling column inset from the edges. Section chevrons and row
/// checkboxes hang in the gutter; everything else starts after it.
private struct DocumentPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                content
            }
            .padding(Theme.Layout.pageInset)
            .frame(maxWidth: ShellMetrics.pageMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private extension View {
    /// Starts after the gutter, in line with section headings.
    func afterGutter() -> some View { padding(.leading, Theme.Layout.gutter) }
}

/// The name of the page, editable in place. Its outline shows while it is pointed at or edited.
private struct NameHeadline: View {
    @Binding var name: String
    let label: String
    @FocusState private var isFocused: Bool
    @ViewState private var isHovered = false

    var body: some View {
        TextField(label, text: $name)
            .textFieldStyle(.plain)
            .font(Theme.text(Theme.Size.headline, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .focused($isFocused)
            .padding(.horizontal, Theme.Space.s)
            .padding(.vertical, Theme.Space.xs)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
                    .strokeBorder(isFocused ? Theme.focus : Theme.outline, lineWidth: isFocused ? 2 : 1)
                    .opacity(isFocused || isHovered ? 1 : 0)
            )
            .padding(.horizontal, -Theme.Space.s)
            .onHover { isHovered = $0 }
            .accessibilityLabel(label)
    }
}

private struct Caption: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.text(Theme.Size.caption))
            .foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SecretsCaption: View {
    var body: some View {
        Caption(
            "Secrets are encrypted on this Mac with a key kept in your Keychain. "
                + "They are never written to collection files, history or exports."
        )
    }
}

private struct QuietSummary: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.text())
            .foregroundStyle(Theme.inkSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

private struct NotesField: View {
    @Binding var notes: String
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Notes")
                .font(Theme.text(Theme.Size.caption))
                .foregroundStyle(Theme.inkSecondary)
            TextField("Add notes", text: $notes, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.text())
                .foregroundStyle(Theme.ink)
                .lineLimit(2...12)
                .focused($isFocused)
                .padding(.horizontal, Theme.Space.s)
                .padding(.vertical, Theme.Space.s)
                .outlined(isFocused: isFocused)
                .accessibilityLabel("Notes")
        }
    }
}

/// The parts of a collection or folder page.
private enum PagePart: Hashable {
    case variables, authorization, preRequestScript, postResponseScript
}

private func variablesSummary(_ variables: [Variable]) -> String {
    let names = variables.map(\.name).filter { !$0.isEmpty }
    return names.isEmpty ? "None" : names.joined(separator: ", ")
}

// MARK: - Environment

struct EnvironmentPageView: View {
    @Environment(AppModel.self) private var model
    let environmentID: UUID

    var body: some View {
        if let environment = model.environment(id: environmentID) {
            let isActive = model.workspace.activeEnvironmentID == environmentID
            // Read from the model each time, and written back at once.
            let edited = Binding(
                get: { model.environment(id: environmentID) ?? environment },
                set: { model.updateEnvironment($0) }
            )
            DocumentPage {
                Group {
                    HStack(alignment: .center, spacing: Theme.Space.m) {
                        NameHeadline(name: edited.name, label: "Environment name")
                        Spacer(minLength: Theme.Space.m)
                        if isActive {
                            Text("Active")
                                .font(Theme.text())
                                .foregroundStyle(Theme.inkSecondary)
                        } else {
                            Button("Make active") { model.setActiveEnvironment(environmentID) }
                                .buttonStyle(OutlineButtonStyle())
                        }
                    }
                    VariablesTable(
                        variables: edited.variables,
                        context: VariableContext(environment: environment.variables, globals: model.workspace.globals)
                    )
                    SecretsCaption()
                }
                .afterGutter()
            }
        } else {
            EmptyDetailView()
        }
    }
}

// MARK: - Globals

struct GlobalsPageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DocumentPage {
            Group {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Globals")
                        .font(Theme.text(Theme.Size.headline, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Caption("Variables every request can use, whatever the active environment.")
                }
                VariablesTable(
                    variables: Binding(get: { model.workspace.globals }, set: { model.updateGlobals($0) }),
                    context: VariableContext(
                        environment: model.workspace.activeEnvironment?.variables ?? [],
                        globals: model.workspace.globals
                    )
                )
                SecretsCaption()
            }
            .afterGutter()
        }
    }
}

// MARK: - Collection and folder

/// What a collection and a folder share on their page: a name, notes, and the authorization and scripts that
/// every request under them takes.
protocol ScriptedNode {
    var name: String { get set }
    var notes: String { get set }
    var auth: AuthConfig { get set }
    var preRequestScript: String { get set }
    var postResponseScript: String { get set }
}

extension Collection: ScriptedNode {}
extension Folder: ScriptedNode {}

/// The page of a collection or a folder: its name and notes, the variables of a collection, then the
/// authorization and the scripts of every request under it.
struct ScriptedNodePage<Node: ScriptedNode>: View {
    /// Read from the model each time, and written back at once (the model keeps the items of the node).
    @Binding private var node: Node
    /// The variables of a collection; `nil` for a folder, which has none.
    private let variables: Binding<[Variable]>?
    private let nameLabel: String
    /// False for a collection, which has no parent to inherit an authorization from.
    private let allowsInherit: Bool
    private let scriptsCaption: String
    private let context: VariableContext
    @ViewState private var expanded: Set<PagePart>
    @ViewState private var isSeeded = false

    private init(
        node: Binding<Node>, variables: Binding<[Variable]>?, nameLabel: String, allowsInherit: Bool,
        scriptsCaption: String, context: VariableContext
    ) {
        _node = node
        self.variables = variables
        self.nameLabel = nameLabel
        self.allowsInherit = allowsInherit
        self.scriptsCaption = scriptsCaption
        self.context = context
        _expanded = ViewState(initialValue: variables == nil ? [.authorization] : [.variables, .authorization])
    }

    var body: some View {
        DocumentPage {
            Group {
                NameHeadline(name: $node.name, label: nameLabel)
                NotesField(notes: $node.notes)
            }
            .afterGutter()

            if let variables {
                let current = variables.wrappedValue
                DocumentSection(
                    "Variables", count: current.isEmpty ? nil : current.count, isExpanded: $expanded.contains(.variables)
                ) {
                    QuietSummary(variablesSummary(current))
                } content: {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        VariablesTable(variables: variables, context: context)
                        SecretsCaption()
                    }
                }
            }

            DocumentSection("Authorization", isExpanded: $expanded.contains(.authorization)) {
                QuietSummary(AuthEditor.summary(of: node.auth))
            } content: {
                AuthEditor(auth: $node.auth, allowsInherit: allowsInherit, context: context)
            }

            DocumentSection("Pre-request script", isExpanded: $expanded.contains(.preRequestScript)) {
                QuietSummary(RequestText.length(ofScript: node.preRequestScript))
            } content: {
                CodeEditor(text: $node.preRequestScript, language: .javascript, context: context)
            }

            DocumentSection("Post-response script", isExpanded: $expanded.contains(.postResponseScript)) {
                QuietSummary(RequestText.length(ofScript: node.postResponseScript))
            } content: {
                CodeEditor(text: $node.postResponseScript, language: .javascript, context: context)
            }

            Caption(scriptsCaption)
                .afterGutter()
        }
        .onAppear {
            guard !isSeeded else { return }
            isSeeded = true
            if !node.preRequestScript.isEmpty { expanded.insert(.preRequestScript) }
            if !node.postResponseScript.isEmpty { expanded.insert(.postResponseScript) }
        }
    }
}

extension ScriptedNodePage where Node == Collection {
    init(collection: Collection, model: AppModel) {
        let id = collection.id
        let node = Binding(get: { model.collection(id: id) ?? collection }, set: { model.updateCollection($0) })
        self.init(
            node: node, variables: node.variables, nameLabel: "Collection name", allowsInherit: false,
            scriptsCaption: "These scripts run for every request in this collection, before the request's own scripts.",
            context: model.variableContext(collectionID: id)
        )
    }
}

extension ScriptedNodePage where Node == Folder {
    init(folder: Folder, model: AppModel) {
        let id = folder.id
        self.init(
            node: Binding(get: { model.folder(id: id) ?? folder }, set: { model.updateFolder($0) }),
            variables: nil, nameLabel: "Folder name", allowsInherit: true,
            scriptsCaption: "These scripts run for every request in this folder, after the collection's and before the request's own.",
            context: model.variableContext(collectionID: model.workspace.collection(containing: id)?.id)
        )
    }
}
