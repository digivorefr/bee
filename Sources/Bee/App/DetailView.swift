import BeeCore
import SwiftUI

/// Routes the sidebar selection to its page.
struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.selection {
            case .request(let id):
                if let session = model.session(for: id) {
                    RequestWorkspaceView(session: session)
                        .id(id)
                } else {
                    EmptyDetailView()
                }
            case .folder(let id):
                if let folder = model.folder(id: id) {
                    ScriptedNodePage(folder: folder, model: model).id(id)
                } else {
                    EmptyDetailView()
                }
            case .collection(let id):
                if let collection = model.collection(id: id) {
                    ScriptedNodePage(collection: collection, model: model).id(id)
                } else {
                    EmptyDetailView()
                }
            case .environment(let id):
                EnvironmentPageView(environmentID: id).id(id)
            case .globals:
                GlobalsPageView()
            case .history:
                HistoryPageView()
            case nil:
                EmptyDetailView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.paper)
    }
}
