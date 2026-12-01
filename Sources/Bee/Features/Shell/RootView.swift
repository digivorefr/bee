import BeeCore
import SwiftUI

/// The window: the sidebar and the page of what is selected, or what says the data is locked or being opened.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Locked, nothing was opened: an empty workspace would look like data lost, and work done in it would be.
        if model.isVaultLocked {
            VaultLockedView()
                .focusedSceneValue(\.shellFocus, model.shellFocus)
        } else if !model.isLoaded {
            OpeningView()
        } else {
            workspace
        }
    }

    private var workspace: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(
                    min: ShellMetrics.sidebarMinWidth, ideal: ShellMetrics.sidebarIdealWidth,
                    max: ShellMetrics.sidebarMaxWidth
                )
        } detail: {
            DetailView()
                .overlay(alignment: .bottom) { NoticeBanner() }
                // Only its buttons answer a question: when one question takes the place of another, the sheet
                // going away says nothing of the next one.
                .sheet(item: Binding(get: { model.agents.question }, set: { _ in })) { question in
                    AgentQuestionSheet(question: question).environment(model)
                }
                // A question of an agent takes the window's one sheet: the review steps aside and comes back after.
                .sheet(isPresented: Binding(
                    get: { ShellState.shared.mergingFork != nil && model.agents.question == nil },
                    set: { if !$0, model.agents.question == nil { ShellState.shared.mergingFork = nil } }
                )) {
                    if let forkID = ShellState.shared.mergingFork {
                        ForkMergeSheet(forkID: forkID).environment(model)
                    }
                }
                .background(Theme.paper)
                .navigationTitle(model.selectionTitle)
                .navigationSubtitle(model.selectionBreadcrumb)
                .focusedSceneValue(\.shellFocus, model.shellFocus)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) { EnvironmentMenu() }
                }
        }
    }
}

// MARK: - Environment capsule

/// The one toolbar control: which environment requests are sent with.
private struct EnvironmentMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let active = model.workspace.activeEnvironment
        let activeName = active?.name ?? "None"
        Menu {
            Picker("Environment", selection: activeBinding) {
                ForEach(model.shownEnvironments) { environment in
                    Text(environment.name).tag(Optional(environment.id))
                }
                Text("No environment").tag(UUID?.none)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if let active {
                Divider()
                Button("Edit \(active.name)") { model.selection = .environment(active.id) }
            }
        } label: {
            Text("\(Text("Environment").foregroundStyle(Theme.inkSecondary))  \(Text(activeName).fontWeight(.semibold))")
                .font(Theme.text())
                .foregroundStyle(Theme.ink)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, Theme.Space.m)
        .help("Environment used to send requests")
        .accessibilityLabel("Environment")
        .accessibilityValue(activeName)
    }

    private var activeBinding: Binding<UUID?> {
        Binding(
            get: { model.workspace.activeEnvironmentID },
            set: { model.setActiveEnvironment($0) }
        )
    }
}

// MARK: - Banners

/// The whole window while the data is locked: why, and the way to unlock it.
private struct VaultLockedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Image(systemName: "lock")
                .font(Theme.text(Theme.Size.headline))
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityHidden(true)
            VStack(spacing: Theme.Space.s) {
                Text("Your data is locked")
                    .font(Theme.text(Theme.Size.headline, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(model.vaultLockReason ?? "")
                    .font(Theme.text())
                    .foregroundStyle(Theme.ink)
                Text("Everything Bee keeps is encrypted with a key in your Keychain. Nothing is opened, changed or saved until Bee has it.")
                    .font(Theme.text(Theme.Size.caption))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: ShellMetrics.lockedTextWidth)
            Button(model.isUnlocking ? "Unlocking…" : "Unlock") {
                Task { await model.retryVaultUnlock() }
            }
            .buttonStyle(OutlineButtonStyle())
            .disabled(model.isUnlocking)
        }
        .padding(Theme.Layout.pageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .bottomTrailing) { CombField() }
        .background(Theme.paper)
        .overlay(alignment: .bottom) { NoticeBanner() }
        .clipped()
    }
}

/// The window while Bee reads its data. Said only when that takes a moment, as when the Keychain asks first:
/// a launch that is quick shows nothing in between.
private struct OpeningView: View {
    @ViewState private var isShown = false

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            ProgressView()
                .controlSize(.small)
            Text("Opening your data…")
                .font(Theme.text())
                .foregroundStyle(Theme.inkSecondary)
        }
        .opacity(isShown ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .bottomTrailing) { CombField() }
        .background(Theme.paper)
        .clipped()
        .task {
            try? await Task.sleep(for: ShellMetrics.openingDelay)
            isShown = true
        }
    }
}

/// The current notice, at the bottom of the page. A message leaves by itself; an error stays
/// until it is dismissed or replaced.
private struct NoticeBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let notice = model.notice {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    if notice.kind == .error {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.negative)
                            .accessibilityLabel("Error")
                    }
                    Text(notice.message)
                        .font(Theme.text())
                        .foregroundStyle(Theme.ink)
                        .lineLimit(4)
                        .textSelection(.enabled)
                    if notice.action == .showUpdate {
                        Button("See update") {
                            model.dismissNotice(notice.id)
                            openWindow(id: UpdateModel.windowID)
                        }
                        .buttonStyle(OutlineButtonStyle())
                    }
                    if model.notices.count > 1 {
                        Text("1 of \(model.notices.count)")
                            .font(Theme.text(Theme.Size.caption))
                            .foregroundStyle(Theme.inkSecondary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                    Button {
                        model.dismissNotice(notice.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(Theme.text(Theme.Size.caption, weight: .medium))
                            .frame(width: Theme.Space.l, height: Theme.Space.l)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)
                .background(Theme.tokenGround, in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
                .padding(.horizontal, Theme.Layout.pageInset)
                .padding(.bottom, Theme.Space.l)
                .frame(maxWidth: ShellMetrics.pageMaxWidth)
                .accessibilityElement(children: .contain)
            }
        }
        .task(id: model.notice?.id) {
            guard let notice = model.notice, notice.kind == .info, notice.action == nil else { return }
            try? await Task.sleep(for: ShellMetrics.noticeLifetime)
            if !Task.isCancelled { model.dismissNotice(notice.id) }
        }
    }
}

// MARK: - Empty page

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
