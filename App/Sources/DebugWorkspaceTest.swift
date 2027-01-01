#if DEBUG
import AppKit
import SessionCore
import TerminalEngine

/// Several workspaces in a window (technical-design.md §13 工作区): `-selfTest workspaces`,
/// `-selfTest workspacesTmux -selfTestTmuxSocket <name>` with a tmux server of the test's own, and
/// `-selfTest workspacesDefault -selfTestAgentSSHFile <config with agents-server>`.
extension DebugDesignTests {
    /// Pictures: the name with a dot in a split window, its menu (up for a moment), the sheet
    /// that asks for a name. `-selfTestRepo <dir>`: where the tabs are.
    static func workspacesLook(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1240, height: 720)), center = c.centerForTests
        let repo = UserDefaults.standard.string(forKey: "selfTestRepo") ?? NSHomeDirectory(), prefix = UserDefaults.standard.string(forKey: "selfTestName") ?? "look"
        c.setZoom(.terminal)
        for s in center.sessions.dropFirst() { center.closeTab(s.id, quietly: true) }
        let first = center.active ?? center.openTab(nil)
        await pause(0.8)
        _ = first.typeInTerminal("cd \(repo); clear", focus: false)
        center.rename(center.workspace, "商城重构")        // l10n: ignore
        for (name, tabs) in [("训练", 3), (nil, 1), ("论文实验 baseline-ablation-2026 第二轮复现", 2)] as [(String?, Int)] {        // l10n: ignore
            center.addWorkspace(name)
            while center.workspace.sessions.count < tabs { center.openTab(nil, startDirectory: repo, atEnd: true) }
            await pause(0.4)
        }
        await pause(0.8)
        _ = center.workspaces[1].sessions[0].typeInTerminal("printf '\\e]2;claude\\a\\e]7501;state=blocked:kind=permission\\a'; sleep 60", focus: false)
        _ = center.workspaces[2].sessions[0].typeInTerminal("printf '\\e]2;npm run build\\a\\e]7501;state=done\\a'; sleep 60", focus: false)
        center.go(to: center.workspaces[0])
        c.splitRight(nil)
        await pause(0.8)
        _ = center.active?.typeInTerminal("cd \(repo)/src; clear; ls -1p; cat ../README.md")
        _ = first.typeInTerminal("git --no-pager log --oneline -8; git status -sb", focus: false)
        await pause(1.2)
        await picture(w, "\(prefix)-window")
        log("the app is in front: \(NSApp.isActive)")
        // The menu runs a loop of its own: a timer in it takes the picture and closes it.
        nonisolated(unsafe) let menu = center.workspaceMenu()
        let known = Set(own())
        let t = Timer(timeInterval: 0.35, repeats: false) { _ in
            MainActor.assumeIsolated {
                for n in own() where !known.contains(n) { photograph(n, "\(prefix)-menu") }
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        if let b = center.groups[0].bar.workspace { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: b) }
        c.newWorkspace(nil)
        await pause(1)
        if let s = w.attachedSheet { log("sheet: \(views(NSTextField.self, in: s.contentView).map(\.stringValue).filter { !$0.isEmpty })"); await picture(s, "\(prefix)-sheet"); w.endSheet(s, returnCode: .cancel) } else { log("no sheet") }
        log("done: \(center.workspaces.map(\.title))")
    }

    /// This app's windows on the screen, menus too.
    private static func own() -> [CGWindowID] {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.filter { $0[kCGWindowOwnerPID as String] as? pid_t == getpid() }.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
    }

    private static func photograph(_ n: CGWindowID, _ name: String) {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(f, to: Create.self)(.null, 1 << 3, n, 1 | 1 << 3)?.takeRetainedValue(),
              let dir = UserDefaults.standard.string(forKey: "selfTestPictures") else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    static func workspacesTmux(_ c: MainWindowController) async {
        _ = place(c, NSSize(width: 1100, height: 640))
        guard let socket = MainWindowController.tmuxSocket else { log("needs a socket of its own"); return }
        let center = c.centerForTests
        CenterViewController.secondsToUndo = 2
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(0.8)
        let first = center.workspace!
        func shape() -> String {
            center.workspaces.map { x in let s = "\(x.title) \(x.sessions.map { $0.tmuxWindow == nil ? "shell" : "window" })\(x.buried.isEmpty ? "" : " gateway")"; return x === center.workspace ? "[\(s)]" : s }.joined(separator: ", ")
        }
        func tmux(_ line: String) async -> String {
            let out = await Task.detached {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", "PATH=/opt/homebrew/bin:/usr/local/bin:$PATH tmux -L \(socket) \(line) 2>&1"]
                p.standardOutput = pipe
                guard (try? p.run()) != nil else { return "did not start" }
                return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
            }.value
            await pause(0.8)
            return out
        }
        center.addWorkspace("tmux")
        c.attachTmux(session: "work", on: nil)
        for _ in 0..<60 where center.active?.tmuxWindow == nil { await pause(0.1) }
        await pause(0.6)
        log("attached: \(shape())")
        let second = center.workspace!
        center.go(to: first)
        _ = await tmux("new-window -t work:")
        log("a window made there meanwhile: \(shape())")
        center.go(to: second); c.closeWorkspace(nil)
        log("closed: \(shape())"); c.reopenClosedTab(nil); await pause(0.3)
        log("taken back: \(shape())")
        center.go(to: second); c.closeWorkspace(nil); await pause(2.8)
        log("closed for good: \(shape()); tmux still has \(await tmux("ls -F '#{session_name} #{session_windows} attached #{session_attached}'"))")
        c.reopenClosedTab(nil); await pause(2)
        log("opened again: \(shape())")
        if let w = center.workspaces.first(where: { $0 !== first }) { center.go(to: w) }
        center.go(to: first)
        _ = await tmux("kill-session -t work"); await pause(0.8)
        log("the session ended out of sight: \(shape())")
        // One window each, closed one after the other.
        center.addWorkspace("tmux 2")
        c.attachTmux(session: "more", on: nil)
        for _ in 0..<60 where center.active?.tmuxWindow == nil { await pause(0.1) }
        await pause(0.6)
        center.active?.tmuxActive?.surfaceForTests?.typeText("exit", pressReturn: true); await pause(1.2)
        log("its last shell left, in front: \(shape())")
        _ = await tmux("kill-server")
    }

    /// The one called default, and that what programs open goes there (§14).
    static func workspacesDefault(_ c: MainWindowController) async {
        _ = place(c, NSSize(width: 1000, height: 560))
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let center = c.centerForTests
        CenterViewController.secondsToUndo = 0.5
        var prefs = AppContext.shared.settings.preferences
        prefs.agentEnabled = true
        AppContext.shared.updatePreferences(prefs)
        await AgentService.shared.readyForTests()
        guard let agent = Program("claude-code") else { log("no agent socket of this app"); return }
        defer { agent.end() }
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(0.8)
        /// Workspaces with their tabs, the one in front in brackets; then the name in the corner.
        func shape(_ c: CenterViewController? = nil) -> String {
            let c = c ?? center
            return c.workspaces.map { x in let s = "\(x.title) #\(x.number) \(x.sessions.map { $0.target?.value ?? $0.tabTitle })"; return x === c.workspace ? "[\(s)]" : s }.joined(separator: ", ")
                + " “\(c.groups.compactMap { $0.bar.workspace?.shownForTests }.joined())”"
        }
        func ask(_ tool: String, _ args: [String: JSONValue]) async -> String {
            let r = await agent.call(tool, args)
            await pause(0.4)
            return r.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\n", with: "⏎")
        }

        log("a window: \(shape())")
        log("a program's, the only workspace: \(await ask("open_terminal", ["host": "local", "title": "log 1"])) \(shape())")
        // As it was on the author's Mac: the project first, and one that was called default by hand.
        let project = center.workspace!
        center.rename(project, "carTerm")
        center.addWorkspace("default")
        if center.workspace.sessions.isEmpty { center.openTab(nil) }
        await pause(0.6)
        log("the first renamed, a new one called default: \(shape())")
        center.go(to: project)
        let server = "agents-server"
        log("connected for a command, out of sight: \((await ask("run_command", ["host": .string(server), "command": "echo reached"])).contains("reached")) \(shape())")
        log("shown: \(await ask("open_terminal", ["host": "local", "title": "log 2"])) \(shape())")
        app.showPreviousTab(nil)
        log("⇧⌘U: \(shape())")
        log("a file: \(await ask("open_file", ["host": "local", "path": "/etc/hosts"])) \(shape())")

        // It goes with its last tab, and comes again.
        c.closeWorkspace(nil)
        await pause(0.8)
        log("closed: \(shape())")
        log("another: \(await ask("open_terminal", ["host": "local", "title": "log 3"])) \(shape())")
        center.go(to: project)
        c.reopenClosedTab(nil)
        await pause(1)
        log("the closed one opened again as well: \(shape())")
        center.rename(center.workspaces[0], "agents")
        log("renamed, then one for the folder of a file: \(shape())")
        for s in center.sessions where s.target != nil { center.closeTab(s.id, quietly: true) }
        log("\(await ask("show_in_files", ["host": .string(server), "path": "~"])) \(shape())")
        center.addWorkspace(nil)
        log("a new one without a name: \(shape())")
        center.rename(center.workspace, "default")
        log("called default as well: \(shape())")

        // As an earlier carTerm saved it.
        func space(_ name: String?, _ number: Int?) -> SavedSpace {
            SavedSpace(groups: [SavedGroup(tabs: [SavedTab(host: nil, directory: "/tmp")], active: 0)], layout: .group(0), focused: 0, name: name, number: number)
        }
        for spaces in [[space("carTerm", 1), space("default", 2)], [space(nil, 1), space(nil, 2)], [space(nil, 2), space("carTerm", 3)], [space(nil, nil)]] {
            let w = app.makeWindow()
            _ = place(w, NSSize(width: 600, height: 300))
            _ = w.restore(SavedWindow(frame: nil, spaces: spaces, front: 0)!)
            await pause(0.4)
            log("saved as \(spaces.map { "\($0.name ?? "-") #\($0.number ?? 0)" }): \(shape(w.centerForTests)); saved now \((w.savedWindow?.spaces ?? []).map { "\($0.name ?? "-") #\($0.number ?? 0)" })")
            for s in w.sessionControllers { w.centerForTests.closeTab(s.id, quietly: true) }
            w.window?.close()
        }
        log("done")
    }

    static func workspaces(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1180, height: 740)), center = c.centerForTests
        guard let app = NSApp.delegate as? AppDelegate else { return }
        CenterViewController.secondsToUndo = 3
        if center.sessions.isEmpty { center.openTab(nil) }
        c.setZoom(.terminal)
        await pause(1)
        func shown() -> String { center.groups.compactMap { $0.bar.workspace?.shownForTests }.joined(separator: " + ") }
        /// Workspaces with their areas' tab counts; the one in front in brackets.
        func shape(_ c: CenterViewController? = nil) -> String {
            let c = c ?? center
            return c.workspaces.map { x in let s = "\(x.title) \(x.groups.map { String($0.sessions.count) }.joined(separator: "|"))"; return x === c.workspace ? "[\(s)]" : s }.joined(separator: ", ")
        }
        func keyboard() -> String {
            guard let r = w.firstResponder as? NSView else { return "nowhere" }
            guard let s = center.sessions.first(where: { r.isDescendant(of: $0.view) }) else { return "\(type(of: r))" }
            return "\(center.workspaces.first { $0.sessions.contains { $0 === s } }?.title ?? "?") tab \(s === center.active ? "in front" : "NOT in front")"
        }
        func now() -> String { "\(shape()); name “\(shown())”; keyboard: \(keyboard())" }
        func run(_ s: SessionViewController?, _ t: String) { _ = s?.typeInTerminal(t, focus: false) }
        func pid(_ s: SessionViewController) -> pid_t {
            pid_t((s.surfaceForTests?.visibleTextForTests ?? "").components(separatedBy: "\n").last { $0.hasSuffix(" marker") }?.split(separator: " ").first ?? "") ?? 0
        }
        func alive(_ p: pid_t) -> Bool { p > 0 && kill(p, 0) == 0 }

        log("one: \(now())")
        let first = center.workspace!
        center.rename(first, "商城")        // l10n: ignore
        center.split(nil, .right); center.split(nil, .down); center.openTab(nil)
        await pause(1)
        run(first.groups[0].active, "cd /usr/share; ls | head -20"); run(first.groups[2].active, "cd /tmp")
        log("the only one, named and split: \(now())")
        let areas = first.groups.map { NSStringFromRect(first.tree.frame(of: $0)) }

        center.addWorkspace("训练")        // l10n: ignore
        if center.workspace.sessions.isEmpty { center.openTab(nil) }
        await pause(1)
        let second = center.workspace!
        log("a second: \(now())")
        log("the first out of sight: \(first.sessions.allSatisfy { $0.view.isHiddenOrHasHiddenAncestor }), line of status in the strip in front \(center.groups[0].bar.status != nil), only there \(first.groups.allSatisfy { $0.bar.status == nil && $0.bar.workspace == nil })")
        center.split(nil, .down)
        await pause(0.8)
        run(second.groups[0].active, "seq 1 12")
        // A program in the first asks for something.
        run(first.groups[1].active, "printf '\\e]2;claude\\a\\e]7501;state=blocked:kind=question\\a'; echo $$ marker; sleep 300")
        await pause(0.8)
        log("one waits in the first: \(now()); tip “\(center.groups[0].bar.workspace?.toolTip?.components(separatedBy: "\n").last ?? "")”")
        log("menu: " + center.workspaceMenu().items.map { $0.isSeparatorItem ? "—" : ($0.state == .on ? "✓" : "") + ($0.attributedTitle?.string ?? $0.title).replacingOccurrences(of: "\t", with: " → ") + (ShortcutCenter.combo(key: $0.keyEquivalent, mask: $0.keyEquivalentModifierMask).map { " " + $0.display } ?? "") }.joined(separator: " | "))
        await picture(w, "workspaces-second")

        // The window changes its size meanwhile: the first is right when it is back.
        w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 1000, height: 640)), display: true); await pause(0.3)
        let smaller = first.groups[0].active?.surfaceForTests?.gridSize.cols ?? 0
        w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 1180, height: 740)), display: true); await pause(0.3)
        c.previousWorkspace(nil)
        log("size followed out of sight: \(smaller) → \(first.groups[0].active?.surfaceForTests?.gridSize.cols ?? 0) columns")
        log("back: \(now()); areas as before \(first.groups.map { NSStringFromRect(first.tree.frame(of: $0)) } == areas)")
        await picture(w, "workspaces-first")
        c.nextWorkspace(nil); log("next: \(now())")
        c.nextWorkspace(nil); log("next, around the end: \(now())")

        if let t = center.active?.surfaceForTests {
            for (code, ch) in [(UInt16(33), "["), (30, "]")] {
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                         characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!
                let item = ShortcutCenter.shared.entries.first { $0.item != nil && ShortcutCenter.shared.combo(for: $0) == ShortcutCenter.combo(from: e) }
                log("⌃⌘\(ch): left to the menu \(!t.isBindingForTests(e)), there it is “\(item?.title ?? "nothing")”")
            }
        }
        log("the sender to this window: \(center.dock.onSend?("true", .window, true) ?? -1) of \(center.sessions.count); to all \(center.dock.onSend?("true", .all, true) ?? -1)")

        // ⌘U goes to the tab that waits, wherever it is.
        center.go(to: second)
        app.showWaitingTab(nil)
        log("⌘U: \(now()), the tab that waits \(center.active?.waiting != nil)")
        app.showPreviousTab(nil)
        log("⇧⌘U: \(now())")

        // The keyboard is in the area it was in.
        center.go(to: first); center.select(first.groups[2].sessions[0].id)
        center.go(to: second); center.go(to: first)
        log("there and back: area \(first.groups.firstIndex { $0 === center.focusedGroup } ?? -1), tab \(center.focusedGroup?.sessions.firstIndex { $0 === center.active } ?? -1); \(keyboard())")

        // One area alone belongs to its workspace.
        c.toggleEnlarged(nil); let alone = center.hiddenByEnlarging
        center.go(to: second); let there = center.hiddenByEnlarging
        center.go(to: first); let again = center.hiddenByEnlarging
        c.toggleEnlarged(nil)
        log("one area alone: \(alone) away, in the other workspace \(there), back \(again), then \(center.hiddenByEnlarging)")

        // Closed, and taken back with everything in it.
        let program = pid(first.groups[1].sessions[0]), tabs = first.sessions.map(\.id), layout = first.tree.layout
        c.closeWorkspace(nil)
        log("closed: \(now()); its program alive \(alive(program)); “\(center.statusTextForTests)”; tabs of the window \(center.sessions.count)")
        await pause(0.5)
        c.reopenClosedTab(nil)
        log("taken back: \(now()); same tabs \(first.sessions.map(\.id) == tabs), alive \(alive(program))")
        await pause(3)
        log("after the time for it: alive \(alive(program)), \(shape())")
        c.closeWorkspace(nil)
        await pause(3.6)
        log("closed for good: alive \(alive(program)), \(shape())")
        c.reopenClosedTab(nil)
        await pause(1.5)
        log("opened again: \(now()); same layout \(center.workspace.tree.layout == layout), new tabs \(center.workspace.sessions.allSatisfy { !tabs.contains($0.id) }), folders \(center.workspace.sessions.map { $0.currentDirectory ?? "-" })")

        // With its last tab a workspace goes, by hand or by itself, in front or not.
        center.addWorkspace(nil)
        if center.workspace.sessions.isEmpty { center.openTab(nil) }
        await pause(1)
        log("a third without a name: \(now())")
        c.closeTab(nil)
        log("its only tab closed: \(now())")
        c.reopenClosedTab(nil)
        await pause(0.2)
        log("the tab back: \(now())")
        let third = center.workspace!
        center.go(to: second)
        run(third.sessions.first, "exit")
        await pause(1)
        log("its shell ended out of sight: \(now())")
        center.addWorkspace("一个名字很长很长的工作区，长到放不下")        // l10n: ignore
        if center.workspace.sessions.isEmpty { center.openTab(nil) }
        await pause(0.8)
        run(center.active, "exit")
        await pause(1)
        log("and in front: \(now())")

        // The name against the panels and in a narrow window.
        center.addWorkspace("一个名字很长很长的工作区，长到放不下")        // l10n: ignore
        if center.workspace.sessions.isEmpty { center.openTab(nil) }
        for _ in 0..<3 { center.openTab(nil, atEnd: true, select: false) }
        run(first.sessions.first, "printf '\\a'")
        await pause(0.8)
        showPanels(c)
        await pause(0.6)
        log("three columns: name \(center.groups[0].bar.workspace.map { NSStringFromRect($0.frame) } ?? "-") in a strip of \(Int(center.groups[0].bar.bounds.width)), tabs \(Int(center.groups[0].bar.tabWidthForTests)) pt")
        await picture(w, "workspaces-columns")
        c.setZoom(.terminal)
        w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 640, height: 480)), display: true); await pause(0.5)
        await picture(w, "workspaces-narrow")
        w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 1180, height: 740)), display: true); await pause(0.3)
        // Over the whole window: the file panel; a workspace is brought to light.
        c.setZoom(.files); c.nextWorkspace(nil); await pause(0.3)
        log("from the files panel over all: terminal seen \(!center.view.isHiddenOrHasHiddenAncestor), \(now())")

        // Saved, and opened as the next launch would.
        guard let saved = c.savedWindow, let data = try? JSONEncoder().encode(saved), let read = try? JSONDecoder().decode(SavedWindow.self, from: data) else { log("not saved"); return }
        let other = app.makeWindow()
        _ = place(other, NSSize(width: 1000, height: 600))
        let ok = other.restore(read)
        await pause(2)
        log("saved: \(shape())\nrestored \(ok): \(shape(other.centerForTests))")
        log("the same: \(other.savedWindow?.spaces.map(\.layout) == saved.spaces.map(\.layout)), folders \(other.savedWindow?.tabs.map(\.directory) == saved.tabs.map(\.directory)); its name “\(other.centerForTests.groups[0].bar.workspace?.shownForTests ?? "")”")
        let all = c.sessionControllers
        c.window?.close()
        await pause(0.5)
        log("window closed: programs left \(all.filter(\.isRunning).count)")
    }
}
#endif
