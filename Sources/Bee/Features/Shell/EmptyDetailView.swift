import SwiftUI

/// The page when nothing is selected.
struct EmptyDetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Text("Select a request in the sidebar, or start with a new one.")
                .font(Theme.text())
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: Theme.Space.s) {
                Button("New request") { model.newRequest() }
                Button("Import…") { ShellActions.importFromPanel(model) }
            }
            .buttonStyle(OutlineButtonStyle())
        }
        .padding(Theme.Layout.pageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .bottomTrailing) { CombField() }
        .clipped()
    }
}
