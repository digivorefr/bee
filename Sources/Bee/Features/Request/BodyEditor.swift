import BeeCore
import SwiftUI

// MARK: - Format

/// The choices of the Body format pop-up; the five raw languages share the raw mode.
enum BodyFormat: Hashable, CaseIterable {
    case json, text, xml, html, javascript, urlEncoded, multipart, file, graphQL

    var title: String {
        switch self {
        case .json: "JSON"
        case .text: "Text"
        case .xml: "XML"
        case .html: "HTML"
        case .javascript: "JavaScript"
        case .urlEncoded: "Form URL-encoded"
        case .multipart: "Multipart form"
        case .file: "File"
        case .graphQL: "GraphQL"
        }
    }

    init(_ body: RequestBody) {
        switch body.mode {
        case .none, .raw:
            switch body.rawLanguage {
            case .json: self = .json
            case .text: self = .text
            case .xml: self = .xml
            case .html: self = .html
            case .javascript: self = .javascript
            }
        case .urlEncoded: self = .urlEncoded
        case .formData: self = .multipart
        case .binary: self = .file
        case .graphQL: self = .graphQL
        }
    }

    /// Switches the body to this format. The content of the other formats is kept.
    func apply(to body: inout RequestBody) {
        switch self {
        case .json: body.mode = .raw; body.rawLanguage = .json
        case .text: body.mode = .raw; body.rawLanguage = .text
        case .xml: body.mode = .raw; body.rawLanguage = .xml
        case .html: body.mode = .raw; body.rawLanguage = .html
        case .javascript: body.mode = .raw; body.rawLanguage = .javascript
        case .urlEncoded: body.mode = .urlEncoded
        case .multipart: body.mode = .formData
        case .file: body.mode = .binary
        case .graphQL: body.mode = .graphQL
        }
    }

    static var options: [RequestPopUpOption<BodyFormat>] {
        allCases.map { RequestPopUpOption(value: $0, title: $0.title) }
    }
}

// MARK: - Editor

/// The body in its current format.
struct BodyEditor: View {
    @Environment(AppModel.self) private var model
    @Binding private var content: RequestBody
    private let context: VariableContext

    init(body: Binding<RequestBody>, context: VariableContext) {
        _content = body
        self.context = context
    }

    var body: some View {
        switch content.mode {
        case .none:
            EmptyView()
        case .raw:
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                CodeEditor(text: $content.raw, language: CodeLanguage(content.rawLanguage), context: context)
                if content.rawLanguage == .json {
                    Button("Format") { format() }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(!canFormat)
                        .opacity(canFormat ? 1 : Theme.Opacity.faded)
                        .help("Indent the JSON with two spaces; {{variables}} stay as they are")
                }
            }
        case .urlEncoded:
            KeyValueTable(rows: $content.urlEncoded, noun: "field", context: context)
        case .formData:
            FormFieldTable(rows: $content.formData, context: context)
        case .binary:
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.s) {
                    TemplateField("Path of the file to send", text: $content.binaryPath, context: context)
                    Button("Choose…") {
                        if let path = RequestFileChooser.choose() { content.binaryPath = path }
                    }
                    .buttonStyle(OutlineButtonStyle())
                }
                Text("The file is sent as it is.").requestCaption()
            }
        case .graphQL:
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text("Query").requestCaption()
                CodeEditor(text: $content.graphQLQuery, language: .graphql, context: context)
                Text("Variables")
                    .requestCaption()
                    .padding(.top, Theme.Space.s)
                CodeEditor(
                    text: $content.graphQLVariables, language: .json, context: context,
                    minHeight: Theme.Space.xxl * 2
                )
            }
        }
    }

    /// True when formatting would change the text (it is JSON and not yet tidy).
    private var canFormat: Bool {
        guard content.raw.utf8.count <= JSONIndenter.liveCheckLimit else { return true }
        guard let formatted = JSONIndenter.indent(content.raw) else { return false }
        return formatted != content.raw
    }

    private func format() {
        if let formatted = JSONIndenter.indent(content.raw) {
            content.raw = formatted
        } else {
            model.inform("The body is not valid JSON, so it was left as it is.")
        }
    }

    /// The resting summary: the body folded into one line, or how many fields it has.
    static func summary(of body: RequestBody) -> (wire: String?, words: String?) {
        switch body.mode {
        case .none:
            return (nil, "None")
        case .raw:
            let line = RequestText.folded(body.raw)
            return line.isEmpty ? (nil, "Empty") : (line, nil)
        case .urlEncoded:
            return (nil, Wording.counted(body.urlEncoded.count, "field", "fields"))
        case .formData:
            return (nil, Wording.counted(body.formData.count, "field", "fields"))
        case .binary:
            let name = (body.binaryPath as NSString).lastPathComponent
            return name.isEmpty ? (nil, "No file") : (name, nil)
        case .graphQL:
            let line = RequestText.folded(body.graphQLQuery)
            return line.isEmpty ? (nil, "Empty") : (line, nil)
        }
    }
}
