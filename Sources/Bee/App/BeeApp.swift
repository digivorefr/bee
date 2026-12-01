import AppKit
import BeeCore
import SwiftUI

@main
struct BeeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var model: AppModel

    init() {
        // A program that leaves before its answer must not end Bee on the write that follows.
        signal(SIGPIPE, SIG_IGN)
        let model = AppModel()
        _model = ViewState(initialValue: model)
        AppDelegate.model = model
    }

    var body: some Scene {
        Window("Bee", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: ShellMetrics.windowMinSize.width, minHeight: ShellMetrics.windowMinSize.height)
                .task {
                    await model.load()
                    #if DEBUG
                    DebugHarness.runIfRequested(model: model)
                    #endif
                    await model.keepCheckingForUpdates()
                }
                .task { await model.keepReadingCollectionFiles() }
        }
        .defaultSize(ShellMetrics.windowDefaultSize)
        .windowToolbarStyle(.unified)
        .commands { BeeCommands(model: model) }

        Window(WhatsNew.windowTitle, id: WhatsNew.windowID) {
            WhatsNewView()
        }
        .defaultSize(ShellMetrics.whatsNewWindowDefaultSize)
        .windowResizability(.contentMinSize)

        Window(UpdateModel.windowTitle, id: UpdateModel.windowID) {
            UpdateView()
                .environment(model)
        }
        .defaultSize(ShellMetrics.updateWindowDefaultSize)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quits Bee from code, a task included. `terminate` waits for the save below, which runs on the main
    /// queue: called from a task or any block of the main queue, it would hold that queue and wait forever.
    /// Deferred to the run loop, it holds nothing. AppKit does not quit while a sheet is attached to a window:
    /// what was being reviewed or asked goes first, unanswered.
    static func quit() {
        model?.agents.withdrawQuestions()
        ShellState.shared.mergingFork = nil
        ShellState.shared.pendingDelete = nil
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    /// Flushes pending changes to disk before the process exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        model.clearCopiedSecret()
        Task {
            await model.saveNow()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
