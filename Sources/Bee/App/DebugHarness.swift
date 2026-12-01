#if DEBUG
import AppKit
import BeeCore
import SwiftUI

/// Drives the application without a person, for visual checks during development. Debug builds only.
///
/// `BEE_DATA_DIR=<dir>` makes the data throwaway (sealed with a key kept in that folder, no Keychain, no prompts).
/// `BEE_SCENARIO="step;step;…"` runs steps in order once the workspace is loaded:
///
///     select:<request name>      collection:<name>   folder:<name>   environment:<name>
///     globals   history   none   activate:<environment name>
///     send                       wait:<seconds>
///     url:<address>              begin (sends without waiting for the response)
///     add:<request section>      open:<request section>     close:<request section>
///     ropen:<response section>   rclose:<response section>
///     layout:beside|below        appearance:light|dark      size:<width>x<height>
///     snapshot:<png path>        sidebarshot:<png path>     quit
///     click:<x>,<y>   doubleclick:<x>,<y>   type:<text>   selectall   key:return|tab|escape|delete   focus
///     cmd:<key>   windowshot:<png path>   front
///     menu:<menu item title>     shot:<window title>|<png path>
///     raw:<body text, \n for a line break>      probe:<samples> (logs the geometry of each editor over time)
///     updatecheck   updateinstall   updatephase (logs where the update stands)
///     unlock (asks the Keychain again)   unlocktwice (twice at once, as two quick clicks do)   vault (logs its state)
///     fork (forks the selected request)   selectfork:<fork name>   mergesheet   forkmerge   forkdiscard
///     sheetshot:<png path> (the sheet attached to the main window)   delete (the selected request)
///     keepfork (turns the selected fork into a request)
///     agents:read|run|propose (opens every collection to agents)   agentquestion (logs the question on screen)
///     agentanswer:deny|once|untilquit (answers it)                 agentlog (logs what agents did)
///     agentwait (until a question is on screen)   agentsoff   waitfile:<path> (until the file exists)
///     order:collections|environments,manual|az|za   sidebarorder (logs both lists as shown)
///     dropcollection:<name>><target name>   dropenvironment:<name>><target name> (as a drop does)
///     movecollection:<name>,up|down   moveenvironment:<name>,up|down (as the menu does)
///     dragbegin|dragdrop:collections|environments|nodes,<name>|end   draghover:collections|environments,<name>|end
///     dragcancel (a drag in flight, as the sidebar's rows see it; a request or folder hovers with nodehover)
///     nodehover:<row name>,<fraction of its height> (a request or folder dragged over that row)
///     movenode:<name>,up|down (as the menu does)   tree:<collection name> (logs what it holds, in order)
///     requestorder:<collection name>,manual|az|za   shown:<collection name> (logs its rows as shown)
///
/// `BEE_UPDATE_FEED=<url>` and `BEE_UPDATE_PUBLIC_KEY=<base64>` point the updater at a local feed.
/// `BEE_AGENT_SOCKET=<path>` puts the agents' socket there instead of the data folder; give the relay
/// (`bee-mcp`) the same variable. `BEE_AGENT_AUTOALLOW=1` answers every question of an agent with Allow,
/// once, without showing it.
///
/// Clicks and shortcuts reach SwiftUI controls only when the app is frontmost: start it with
/// `open -n dist/Bee.app --env BEE_SCENARIO=… --env BEE_HARNESS_LOG=<file>`.
///
/// Sections use the raw values of `RequestSection` and `ResponseSection`. `snapshot` renders the
/// window (the glass sidebar comes out blank); `sidebarshot` renders the sidebar alone on paper.
enum DebugHarness {
    static func runIfRequested(model: AppModel) {
        guard let scenario = ProcessInfo.processInfo.environment["BEE_SCENARIO"], !scenario.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            for step in scenario.split(separator: ";") {
                await perform(step.trimmingCharacters(in: .whitespaces), model: model)
            }
        }
    }

    private static func perform(_ step: String, model: AppModel) async {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let command = parts.first ?? ""
        let argument = parts.count > 1 ? parts[1] : ""
        switch command {
        case "select":
            let drafts = model.workspace.scratchRequests
            let saved = model.workspace.collections.flatMap(\.allRequests)
            if let request = (saved + drafts).first(where: { $0.name == argument }) {
                model.selection = .request(request.id)
            } else {
                log("no request named \(argument)")
            }
        case "collection":
            if let collection = model.workspace.collections.first(where: { $0.name == argument }) {
                model.selection = .collection(collection.id)
            }
        case "folder":
            for collection in model.workspace.collections {
                if let folder = firstFolder(named: argument, in: collection.items) {
                    model.selection = .folder(folder.id)
                }
            }
        case "environment":
            if let environment = model.workspace.environments.first(where: { $0.name == argument }) {
                model.selection = .environment(environment.id)
            }
        case "activate":
            model.setActiveEnvironment(model.workspace.environments.first { $0.name == argument }?.id)
        case "globals":
            model.selection = .globals
        case "history":
            model.selection = .history
        case "none":
            model.selection = nil
        case "send":
            guard let session = currentSession(model) else { return log("send: no request selected") }
            model.send(session)
            let deadline = Date().addingTimeInterval(25)
            while session.isSending, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
        case "url":
            currentSession(model)?.item.url = argument
        case "begin":
            guard let session = currentSession(model) else { return log("begin: no request selected") }
            model.send(session)
        case "wait":
            try? await Task.sleep(for: .seconds(Double(argument) ?? 1))
        case "add":
            if let section = RequestSection(rawValue: argument) { currentSession(model)?.add(section) }
        case "open":
            if let section = RequestSection(rawValue: argument) {
                currentSession(model)?.expandedRequestSections.insert(section)
            }
        case "close":
            if let section = RequestSection(rawValue: argument) {
                currentSession(model)?.expandedRequestSections.remove(section)
            }
        case "ropen":
            if let section = ResponseSection(rawValue: argument) {
                currentSession(model)?.expandedResponseSections.insert(section)
            }
        case "rclose":
            if let section = ResponseSection(rawValue: argument) {
                currentSession(model)?.expandedResponseSections.remove(section)
            }
        case "layout":
            if let layout = ResponseLayout(rawValue: argument) { model.settings.responseLayout = layout }
        case "appearance":
            NSApp.appearance = NSAppearance(named: argument == "dark" ? .darkAqua : .aqua)
        case "size":
            let numbers = argument.split(separator: "x").compactMap { Double($0) }
            if numbers.count == 2, let window = mainWindow() {
                window.setContentSize(NSSize(width: numbers[0], height: numbers[1]))
            }
        case "snapshot":
            try? await Task.sleep(for: .milliseconds(350))
            snapshot(to: argument)
        case "click", "doubleclick":
            // Window points from the top-left corner (a snapshot pixel divided by the backing scale).
            let numbers = argument.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == 2, let window = mainWindow() else { return log("click: bad arguments") }
            // The harness app is never frontmost, so events are handed straight to the view under
            // the point instead of going through the window (which would only try to activate).
            let location = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
            guard let frame = window.contentView?.superview, let target = frame.hitTest(location) else {
                return log("click: nothing at \(argument)")
            }
            func event(_ type: NSEvent.EventType, _ clickCount: Int) -> NSEvent? {
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1
                )
            }
            // Launched with `open`, the app is frontmost and its window is key: real events through
            // the queue reach everything, SwiftUI controls included.
            let isFrontmost = NSApp.isActive && window.isKeyWindow
            for clickCount in 1...(command == "doubleclick" ? 2 : 1) {
                guard let down = event(.leftMouseDown, clickCount), let up = event(.leftMouseUp, clickCount) else { continue }
                if isFrontmost {
                    NSApp.postEvent(down, atStart: false)
                    NSApp.postEvent(up, atStart: false)
                    // Space the clicks of a double-click as a hand would.
                    try? await Task.sleep(for: .milliseconds(90))
                } else {
                    // A text view tracks the mouse in a nested loop: its mouse-up must already be queued.
                    NSApp.postEvent(up, atStart: false)
                    if target.acceptsFirstResponder { window.makeFirstResponder(target) }
                    target.mouseDown(with: down)
                    target.mouseUp(with: up)
                }
            }
            log("clicked \(type(of: target)) frontmost: \(isFrontmost)")
            try? await Task.sleep(for: .milliseconds(250))
        case "type":
            // Inserts text where the caret is, as typing would.
            guard let responder = mainWindow()?.firstResponder as? NSTextView else {
                return log("type: no text view has focus")
            }
            responder.insertText(argument, replacementRange: responder.selectedRange())
        case "selectall":
            (mainWindow()?.firstResponder as? NSText)?.selectAll(nil)
        case "key":
            let codes: [String: UInt16] = ["return": 36, "tab": 48, "escape": 53, "delete": 51]
            guard let code = codes[argument], let window = mainWindow() else { return log("key: unknown \(argument)") }
            let characters = ["return": "\r", "tab": "\t", "escape": "\u{1B}", "delete": "\u{7F}"][argument] ?? ""
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                ) {
                    window.sendEvent(event)
                }
            }
        case "cmd":
            // A ⌘ shortcut, e.g. `cmd:n`, `cmd:shift+n`, `cmd:delete`, `cmd:,`.
            var flags: NSEvent.ModifierFlags = [.command]
            var key = argument
            if key.hasPrefix("shift+") {
                flags.insert(.shift)
                key.removeFirst("shift+".count)
            }
            let special: [String: (String, UInt16)] = ["delete": ("\u{7F}", 51), "return": ("\r", 36)]
            let (characters, code) = special[key] ?? (key, 0)
            if let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code
            ) {
                NSApp.sendEvent(event)
            }
            try? await Task.sleep(for: .milliseconds(300))
        case "windowshot":
            // Snapshots whichever window is key (the Settings window, for instance).
            try? await Task.sleep(for: .milliseconds(350))
            snapshot(to: argument, window: NSApp.keyWindow)
        case "front":
            // Asks to become the frontmost application, so that clicks go through the event queue.
            NSApp.activate(ignoringOtherApps: true)
            mainWindow()?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(500))
            log("front: active \(NSApp.isActive) key \(mainWindow()?.isKeyWindow ?? false)")
        case "menu":
            // Chooses a menu bar item by its title, wherever it is.
            func find(_ title: String, in menu: NSMenu?) -> (NSMenu, Int)? {
                guard let menu else { return nil }
                for (index, item) in menu.items.enumerated() {
                    if item.title == title, !item.hasSubmenu { return (menu, index) }
                    if let found = find(title, in: item.submenu) { return found }
                }
                return nil
            }
            guard let (menu, index) = find(argument, in: NSApp.mainMenu) else { return log("menu: no item titled \(argument)") }
            menu.performActionForItem(at: index)
            try? await Task.sleep(for: .milliseconds(600))
        case "shot":
            // Snapshots the window with the given title.
            let parts = argument.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let window = NSApp.windows.first(where: { $0.title == parts[0] }) else {
                let titles = NSApp.windows.filter(\.isVisible).map(\.title).joined(separator: ", ")
                return log("shot: no window titled \(parts.first ?? ""); open: \(titles)")
            }
            try? await Task.sleep(for: .milliseconds(350))
            snapshot(to: parts[1], window: window)
        case "raw":
            guard let session = currentSession(model) else { return log("raw: no request selected") }
            session.item.body.mode = .raw
            session.item.body.raw = argument.replacingOccurrences(of: "\\n", with: "\n")
        case "probe":
            // One line per sample: for each editor, its height, the width its text has, whether its
            // scroller shows, and how many rows the text is laid out on.
            var previous = ""
            for sample in 0..<(Int(argument) ?? 20) {
                var editors: [String] = []
                func visit(_ view: NSView) {
                    if let code = view as? CodeContainerView, code.textView.isEditable {
                        var rows = 0
                        if let layout = code.textView.layoutManager, let container = code.textView.textContainer {
                            let glyphs = layout.glyphRange(for: container)
                            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in rows += 1 }
                        }
                        let scroller = code.scrollView.verticalScroller.map { !$0.isHidden } ?? false
                        editors.append("h=\(Int(code.frame.height)) w=\(Int(code.scrollView.contentSize.width)) doc=\(Int(code.textView.frame.height)) scroller=\(scroller) rows=\(rows)")
                    }
                    view.subviews.forEach(visit)
                }
                if let root = mainWindow()?.contentView { visit(root) }
                let line = editors.joined(separator: " | ")
                if line != previous { log("probe \(sample): \(line)") }
                previous = line
                try? await Task.sleep(for: .milliseconds(40))
            }
        case "fork":
            guard case .request(let id) = model.selection, model.forkRequest(id) != nil else { return log("fork: nothing to fork") }
        case "selectfork":
            guard let fork = model.workspace.forks.first(where: { $0.name == argument }) else { return log("no fork named \(argument)") }
            model.selection = .request(fork.id)
        case "mergesheet":
            guard let fork = model.selectedFork else { return log("mergesheet: no fork selected") }
            ShellState.shared.mergingFork = fork.id
            try? await Task.sleep(for: .milliseconds(700))
        case "sheetshot":
            guard let sheet = mainWindow()?.attachedSheet else { return log("sheetshot: no sheet") }
            try? await Task.sleep(for: .milliseconds(350))
            snapshot(to: argument, window: sheet)
        case "delete":
            guard case .request(let id) = model.selection else { return log("delete: no request selected") }
            model.deleteNode(id)
        case "keepfork":
            guard let fork = model.selectedFork else { return log("keepfork: no fork selected") }
            model.keepForkAsRequest(fork.id)
        case "forkmerge":
            guard let fork = model.selectedFork else { return log("forkmerge: no fork selected") }
            ShellState.shared.mergingFork = nil
            model.mergeFork(fork.id)
        case "forkdiscard":
            guard let fork = model.selectedFork else { return log("forkdiscard: no fork selected") }
            model.discardFork(fork.id)
        case "agents":
            model.settings.agentAccess = AgentAccess(rawValue: argument) ?? .propose
            model.settings.agentCollections = model.workspace.collections.map(\.id)
            model.settings.agentsEnabled = true
            log("agents: listening \(model.agents.isListening)")
        case "agentsoff":
            model.settings.agentsEnabled = false
        case "order":
            let parts = argument.split(separator: ",").map(String.init)
            let orders: [String: ListOrder] = ["manual": .manual, "az": .nameAscending, "za": .nameDescending]
            guard parts.count == 2, let order = orders[parts[1]] else { return log("order: bad arguments") }
            if parts[0] == "collections" { model.settings.collectionOrder = order } else { model.settings.environmentOrder = order }
        case "sidebarorder":
            log("collections: \(model.shownCollections.map(\.name).joined(separator: " | "))")
            log("environments: \(model.shownEnvironments.map(\.name).joined(separator: " | "))")
        case "dropcollection", "dropenvironment":
            let names = argument.split(separator: ">").map(String.init)
            guard names.count == 2 else { return log("\(command): bad arguments") }
            if command == "dropcollection" {
                let all = model.workspace.collections
                guard let dragged = all.first(where: { $0.name == names[0] }), let target = all.first(where: { $0.name == names[1] })
                else { return log("dropcollection: no such collection") }
                model.moveCollection(dragged.id, toPlaceOf: target.id)
            } else {
                let all = model.workspace.environments
                guard let dragged = all.first(where: { $0.name == names[0] }), let target = all.first(where: { $0.name == names[1] })
                else { return log("dropenvironment: no such environment") }
                model.moveEnvironment(dragged.id, toPlaceOf: target.id)
            }
        case "dragbegin", "draghover", "dragdrop":
            // As the sidebar's rows call the shell state during a drag.
            let parts = argument.split(separator: ",", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return log("\(command): bad arguments") }
            let shell = ShellState.shared
            if parts[0] == "nodes" {
                let nodes = model.workspace.collections.flatMap { collection in
                    collection.allRequests.map { ($0.id, $0.name) } + folders(in: collection.items).map { ($0.id, $0.name) }
                }
                switch command {
                case "dragbegin":
                    guard let id = nodes.first(where: { $0.1 == parts[1] })?.0 else { return log("dragbegin: nothing named \(parts[1])") }
                    shell.pickUp(.nodes, id, watchingMouse: false)
                case "dragdrop":
                    log("drop: \(shell.dropNode(in: model))")
                    try? await Task.sleep(for: .milliseconds(400))
                default:
                    log("draghover: nodes take nodehover")
                }
                return
            }
            let list: ShellState.Picked.List = parts[0] == "collections" ? .collections : .environments
            let shown = list == .collections ? model.shownCollections.map { ($0.id, $0.name) } : model.shownEnvironments.map { ($0.id, $0.name) }
            guard let id = parts[1] == "end" ? shown.last?.0 : shown.first(where: { $0.1 == parts[1] })?.0 else {
                return log("\(command): nothing named \(parts[1])")
            }
            switch command {
            case "dragbegin":
                shell.pickUp(list, id, watchingMouse: false)
            case "draghover":
                shell.hover(list, over: id, isOver: true, order: shown.map(\.0)) { SidebarView.lastRow(of: $0, model: model) }
                log("landing: \(landingText(model))")
            default:
                log("drop: \(shell.drop(list) { list == .collections ? model.moveCollection($0, toPlaceOf: id) : model.moveEnvironment($0, toPlaceOf: id) })")
                try? await Task.sleep(for: .milliseconds(400))
            }
        case "movenode":
            let parts = argument.split(separator: ",").map(String.init)
            let nodes = model.workspace.collections.flatMap { $0.allRequests.map { ($0.id, $0.name) } + folders(in: $0.items).map { ($0.id, $0.name) } }
            guard parts.count == 2, let id = nodes.first(where: { $0.1 == parts[0] })?.0 else { return log("movenode: bad arguments") }
            model.moveNode(id, by: parts[1] == "up" ? -1 : 1)
        case "requestorder":
            let parts = argument.split(separator: ",").map(String.init)
            let orders: [String: ListOrder] = ["manual": .manual, "az": .nameAscending, "za": .nameDescending]
            guard parts.count == 2, let order = orders[parts[1]],
                  let collection = model.workspace.collections.first(where: { $0.name == parts[0] }) else { return log("requestorder: bad arguments") }
            model.setRequestOrder(order, of: collection.id)
        case "shown":
            // A collection's rows as the sidebar shows them.
            guard let collection = model.workspace.collections.first(where: { $0.name == argument }) else { return log("shown: no such collection") }
            let rows = SidebarView.treeRows(model: model).filter { $0.collectionID == collection.id && $0.depth > 0 }
            log("shown: " + rows.map { row -> String in
                let name = switch row.content {
                case .collection(let collection): collection.name
                case .folder(let folder): folder.name + "/"
                case .request(let request): request.name
                case .fork(let fork): "fork " + fork.name
                }
                return String(repeating: "  ", count: row.depth - 1) + name
            }.joined(separator: " | "))
        case "tree":
            guard let collection = model.workspace.collections.first(where: { $0.name == argument }) else { return log("tree: no such collection") }
            func lines(_ nodes: [CollectionNode], depth: Int) -> [String] {
                nodes.flatMap { node -> [String] in
                    switch node {
                    case .request(let request): [String(repeating: "  ", count: depth) + request.name]
                    case .folder(let folder): [String(repeating: "  ", count: depth) + folder.name + "/"] + lines(folder.items, depth: depth + 1)
                    }
                }
            }
            log("tree: " + lines(collection.items, depth: 0).joined(separator: " | "))
        case "nodehover":
            // A request or a folder over the row of this name, the pointer at this fraction of its height.
            let parts = argument.split(separator: ",").map(String.init)
            guard parts.count == 2, let fraction = Double(parts[1]) else { return log("nodehover: bad arguments") }
            let shell = ShellState.shared
            if let collection = model.workspace.collections.first(where: { $0.name == parts[0] }) {
                shell.hoverNode(over: collection.id, at: fraction, as: .collection, in: model)
            } else if let fork = model.workspace.forks.first(where: { $0.name == parts[0] }) {
                shell.hoverNode(over: fork.id, at: fraction, as: .fork(original: fork.originID), in: model)
            } else if let collection = model.workspace.collections.first(where: { collection in folders(in: collection.items).contains { $0.name == parts[0] } }),
                      let folder = folders(in: collection.items).first(where: { $0.name == parts[0] }) {
                shell.hoverNode(over: folder.id, at: fraction, as: .folder(collection: collection.id), in: model)
            } else if let request = model.workspace.collections.lazy.flatMap(\.allRequests).first(where: { $0.name == parts[0] }) {
                shell.hoverNode(over: request.id, at: fraction, as: .request, in: model)
            } else {
                return log("nodehover: nothing named \(parts[0])")
            }
            log("landing: \(landingText(model))")
        case "dragcancel":
            ShellState.shared.putDown()
        case "movecollection", "moveenvironment":
            let parts = argument.split(separator: ",").map(String.init)
            guard parts.count == 2 else { return log("\(command): bad arguments") }
            let step = parts[1] == "up" ? -1 : 1
            if command == "movecollection", let found = model.workspace.collections.first(where: { $0.name == parts[0] }) {
                model.moveCollection(found.id, by: step)
            } else if let found = model.workspace.environments.first(where: { $0.name == parts[0] }) {
                model.moveEnvironment(found.id, by: step)
            }
        case "agentwait":
            let deadline = Date().addingTimeInterval(15)
            while model.agents.question == nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        case "waitfile":
            let deadline = Date().addingTimeInterval(30)
            while !FileManager.default.fileExists(atPath: argument), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        case "agentquestion":
            guard let question = model.agents.question else { return log("agent question: none") }
            log("agent question: \(question.title) | \(question.detail.replacingOccurrences(of: "\n", with: " / "))")
            if let content = question.content { log("agent question shows: \(content.replacingOccurrences(of: "\n", with: " / "))") }
        case "agentanswer":
            guard let question = model.agents.question else { return log("agentanswer: no question") }
            // As a person would: once the question has settled on screen.
            try? await Task.sleep(for: .milliseconds(900))
            model.agents.resolve(question.id, argument == "deny" ? .deny : argument == "untilquit" ? .untilQuit : .once)
        case "agentlog":
            for entry in model.agents.activity.reversed() { log("agent: \(entry.program) \(entry.tool) \(entry.outcome)") }
        case "updatecheck":
            await model.updates.check()
        case "updateinstall":
            await model.updates.install()
        case "updatephase":
            switch model.updates.phase {
            case .idle: log("update: idle")
            case .checking: log("update: checking")
            case .upToDate: log("update: up to date")
            case .available(let release): log("update: available \(release.version) blocker: \(model.updates.installBlocker(for: release) ?? "none")")
            case .installing(_, let step): log("update: installing, \(step.description)")
            case .installed(let release): log("update: installed \(release.version)")
            case .failed(let message, _): log("update: failed, \(message)")
            }
        case "focus":
            let window = mainWindow()
            log("first responder: \(String(describing: window?.firstResponder)) key: \(window?.isKeyWindow ?? false) active: \(NSApp.isActive)")
        case "sidebarshot":
            await sidebarSnapshot(to: argument, model: model)
        case "unlock":
            await model.retryVaultUnlock()
        case "unlocktwice":
            async let first: Void = model.retryVaultUnlock()
            async let second: Void = model.retryVaultUnlock()
            _ = await (first, second)
        case "vault":
            let counts = "\(model.workspace.collections.count) collections, \(model.workspace.environments.count) environments"
            log("vault: \(model.isVaultLocked ? "locked" : "unlocked"), \(counts)")
        case "quit":
            AppDelegate.quit()
        default:
            log("unknown step \(step)")
        }
        // Let SwiftUI settle between steps.
        try? await Task.sleep(for: .milliseconds(150))
    }

    private static func currentSession(_ model: AppModel) -> RequestSession? {
        guard case .request(let id) = model.selection else { return nil }
        return model.session(for: id)
    }

    private static func firstFolder(named name: String, in nodes: [CollectionNode]) -> Folder? {
        for node in nodes {
            guard case .folder(let folder) = node else { continue }
            if folder.name == name { return folder }
            if let nested = firstFolder(named: name, in: folder.items) { return nested }
        }
        return nil
    }

    private static func folders(in nodes: [CollectionNode]) -> [Folder] {
        nodes.flatMap { node -> [Folder] in
            guard case .folder(let folder) = node else { return [] }
            return [folder] + folders(in: folder.items)
        }
    }

    /// The mark a drag in flight draws, in words.
    private static func landingText(_ model: AppModel) -> String {
        guard let landing = ShellState.shared.landing else { return "none" }
        let names = model.workspace.collections.flatMap { collection in
            [(collection.id, collection.name)] + collection.allRequests.map { ($0.id, $0.name) } + folders(in: collection.items).map { ($0.id, $0.name) }
        } + model.workspace.forks.map { ($0.id, $0.name) } + model.workspace.environments.map { ($0.id, $0.name) }
        return "\(landing.mark) \(names.first { $0.0 == landing.row }?.1 ?? "?")"
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) }
    }

    /// Renders the window's own view tree to a PNG. Needs no screen recording permission;
    /// system materials (glass, vibrancy) may render flat.
    private static func snapshot(to path: String, window: NSWindow? = nil) {
        guard let window = window ?? mainWindow(), let view = window.contentView?.superview ?? window.contentView else {
            return log("snapshot: no window")
        }
        window.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return log("snapshot: no bitmap")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            return log("snapshot: no PNG data")
        }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            log("snapshot written to \(path)")
        } catch {
            log("snapshot failed: \(error.localizedDescription)")
        }
    }

    /// Renders the sidebar alone in an off-screen window, since system glass does not snapshot.
    private static func sidebarSnapshot(to path: String, model: AppModel) async {
        let size = NSSize(width: 280, height: 760)
        let host = NSHostingView(rootView: SidebarView().environment(model).background(Theme.paper))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
                log("sidebar snapshot written to \(path)")
            }
        }
        window.orderOut(nil)
    }

    /// Writes to standard error, and to `BEE_HARNESS_LOG` when set (an app started with `open`
    /// has no terminal).
    private static func log(_ message: String) {
        let line = Data("[harness] \(message)\n".utf8)
        FileHandle.standardError.write(line)
        guard let path = ProcessInfo.processInfo.environment["BEE_HARNESS_LOG"] else { return }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        }
    }
}
#endif
