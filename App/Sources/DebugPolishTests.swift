#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Self-tests of the small improvements of 2026-12-27 (technical-design.md §13 小毛病一轮).
extension DebugDesignTests {
    /// What stands on the terminal's screen.
    static func screen(_ s: SessionViewController) -> [String] {
        (s.surfaceForTests?.visibleTextForTests ?? "").components(separatedBy: "\n")
    }

    /// Cleared lines stay away when the window's width changes (§4.4 清屏), and what a killed
    /// program left on is taken back (§4.7).
    static func cleared(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1200, height: 640)), center = c.centerForTests
        c.setZoom(.terminal)
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.4)
        guard let s = center.active, let surface = s.surfaceForTests else { log("no tab"); return }
        let wide = w.frame
        func widths(_ what: String) async {
            var seen: [String] = []
            for width in [1200.0, 1020, 720, 1200, 900, 1200] {
                var f = wide; f.size.width = width
                w.setFrame(f, display: true)
                await pause(0.45)
                seen.append("\(Int(width)):\(screen(s).filter { $0.contains("old line") }.count)")
            }
            log("\(what): old lines on screen by width \(seen.joined(separator: " "))")
        }
        let print = "for i in {1..13}; do printf 'old line %02d %0170d\\n' $i 0; done"
        for (name, clear) in [("⌘K", { surface.runBindingAction("clear_screen") }), ("clear", { surface.typeText("clear", pressReturn: true) }),
                              ("⌃L", { surface.press(TerminalKey("ctrl+l")!) })] as [(String, () -> Void)] {
            surface.typeText(print, pressReturn: true)
            await pause(0.5)
            clear()
            await pause(0.5)
            await widths(name)
            surface.runBindingAction("clear_screen")
            await pause(0.3)
        }
        /// Moves the mouse over the terminal: with the reports left on, that types.
        func line(after command: String) async -> String {
            surface.typeText(command, pressReturn: true)
            await pause(0.7)
            for i in 0..<4 {
                if let e = NSEvent.mouseEvent(with: .mouseMoved, location: surface.view.convert(NSPoint(x: 200 + 30 * i, y: 200), to: nil), modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 0, pressure: 0) { surface.view.mouseMoved(with: e) }
            }
            await pause(0.3)
            return screen(s).last { !$0.allSatisfy(\.isWhitespace) } ?? ""
        }
        log("after a killed program with the mouse: \(await line(after: "sh -c 'printf \"\\033[?1003h\\033[?1006h\\033[?25l\\033[>1u\"; kill -9 $$'"))")
        log("after a killed full-screen program: \(await line(after: "sh -c 'printf \"\\033[?1049h\\033[?1003h\\033[?1006h\"; kill -9 $$'")); other screen: \(surface.isAlternateScreen)")
        log("still on with `cat` in front: \(await line(after: "printf '\\033[?1003h'; cat").debugDescription)")
        surface.press(TerminalKey("ctrl+c")!)
        await pause(0.4)
    }

    /// A click on the command line moves the shell's cursor there (§13 点击移动光标): Chinese
    /// text, the end, a grey suggestion, several lines, a prompt of two rows, bash.
    static func clicks(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1000, height: 640)), center = c.centerForTests
        c.setZoom(.terminal)
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.4)
        guard let s = center.active, let surface = s.surfaceForTests else { log("no tab"); return }
        w.makeFirstResponder(surface.view)
        /// Clicks on the `n`th cell of the last row that contains `text` (or that far beside it).
        func click(_ text: String, _ cells: Int = 0, row below: Int = 0, count: Int = 1, flags: NSEvent.ModifierFlags = []) async {
            let rows = screen(s)
            guard let y = rows.lastIndex(where: { $0.contains(text) }), let r = rows[y].range(of: text) else { log("not on screen: \(text)"); return }
            let column = rows[y][..<r.lowerBound].reduce(0) { $0 + TerminalLink.cellWidth($1) } + cells
            let p = surface.view.convert(surface.pointForTests(row: y + below, column: column), to: nil)
            for (t, f) in [(NSEvent.EventType.leftMouseDown, surface.view.mouseDown), (.leftMouseUp, surface.view.mouseUp)] {
                if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: count, pressure: 1) { f(e) }
            }
            await pause(0.25)
        }
        func line(_ from: Int = 1) -> String { screen(s).filter { !$0.allSatisfy(\.isWhitespace) }.suffix(from).joined(separator: " ⏎ ") }
        func type(_ t: String) async { surface.typeText(t, pressReturn: false); await pause(0.25) }
        func clear() async { surface.press(TerminalKey("ctrl+u")!); await pause(0.2) }

        await type("echo 你好，世界 abc def")  // l10n: ignore
        await click("世"); await type("1")  // l10n: ignore
        log("on 世: \(line())")  // l10n: ignore
        await click("界", 1); await type("2")  // l10n: ignore
        log("on the right half of 界: \(line())")  // l10n: ignore
        await click("def", 30); await type("3")
        log("far to the right: \(line())")
        await click("echo"); await type("4")
        log("on echo: \(line())")
        await click("def", 0, row: 4); await type("5")
        log("below: \(line())")
        await click("demo@macbook"); await type("6")
        log("on the prompt: \(line())")
        await click("abc", 0, count: 1, flags: .shift); await type("7")
        log("with ⇧, which selects: \(line())")
        await clear()
        // What zsh-autosuggestions does: grey text after what is typed.
        surface.typeText("sug() { POSTDISPLAY=' --suggested text' }; zle -N zle-line-pre-redraw sug; clear", pressReturn: true)
        await pause(0.5)
        await type("git status")
        await click("suggested"); await type("!")
        log("on a suggestion: \(line())")
        await click("status"); await type("?")
        log("on status: \(line())")
        await click("suggested", 40); await type("+")
        log("past the suggestion: \(line())")
        await clear()
        surface.typeText("zle -D zle-line-pre-redraw; clear; echo above it; print -z $'for i in 一二三 四五六; do\\n  echo $i done\\ndone'", pressReturn: true)  // l10n: ignore
        await pause(0.6)
        await click("$i done", 3); await type("X")
        log("in the second of three lines: \(line(3))")
        await click("四"); await type("Y")  // l10n: ignore
        log("in the first: \(line(3))")
        await click("above it", 0); await type("Z")
        log("above the command, nothing: \(line(3))")
        surface.press(TerminalKey("ctrl+c")!)
        await pause(0.3)
        // Two rows, and no mark at the end of the prompt.
        if let theme = UserDefaults.standard.string(forKey: "selfTestTheme") {
            surface.typeText("clear; POWERLEVEL9K_DISABLE_CONFIGURATION_WIZARD=true POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=(dir newline prompt_char); source '\(theme)'; clear", pressReturn: true)
            await pause(1.2)
            await type("echo 你好，世界 abc def")  // l10n: ignore
            await click("世"); await type("1")  // l10n: ignore
            log("powerlevel10k, on 世: \(line(2))")  // l10n: ignore
            await click("def", 30); await type("3")
            log("powerlevel10k, far to the right: \(line(2))")
            await click("~"); await type("4")
            log("powerlevel10k, on its first row: \(line(2))")
            surface.press(TerminalKey("ctrl+c")!)
            await pause(0.3)
        }
        // Output is no command line.
        surface.typeText("clear; seq 3; sleep 1", pressReturn: true)
        await pause(0.4)
        await click("2"); await pause(1)
        log("while a command runs: \(line(4))")

        // bash with the servers' script: arrow keys.
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-clicks.bash")
        try? ServerIntegration.script(for: .bash).write(to: script, atomically: true, encoding: .utf8)
        surface.typeText("clear; PS1='demo@server:~$ ' bash --norc --noprofile", pressReturn: true)
        await pause(0.8)
        surface.typeText("export LANG=zh_CN.UTF-8; source \(script.path); clear", pressReturn: true)
        await pause(0.6)
        await type("echo 你好，世界 abc")  // l10n: ignore
        await click("世"); await type("1")  // l10n: ignore
        log("bash, on 世: \(line())")  // l10n: ignore
        await click("demo@server"); await type("2")
        log("bash, on the prompt: \(line())")
        await click("abc", 20); await type("3")
        log("bash, far to the right: \(line())")
        surface.typeText("", pressReturn: true)
        await pause(0.3)
        surface.typeText("exit", pressReturn: true)
        await pause(0.3)
        try? FileManager.default.removeItem(at: script)
    }

    /// The mouse on the `n`th cell from where `text` last stands in a terminal: the events a
    /// click there is, or a movement.
    static func mouse(_ surface: TerminalSurface, _ text: String, _ cells: Int = 0, flags: NSEvent.ModifierFlags = [], move: Bool = false) async {
        let rows = (surface.visibleTextForTests ?? "").components(separatedBy: "\n")
        guard let w = surface.view.window, let y = rows.lastIndex(where: { $0.contains(text) }), let r = rows[y].range(of: text) else { log("not on screen: \(text)"); return }
        let column = rows[y][..<r.lowerBound].reduce(0) { $0 + TerminalLink.cellWidth($1) } + cells
        let p = surface.view.convert(surface.pointForTests(row: y, column: column), to: nil)
        let steps: [(NSEvent.EventType, (NSEvent) -> Void)] = [(.mouseMoved, surface.view.mouseMoved)] + (move ? [] : [(.leftMouseDown, surface.view.mouseDown), (.leftMouseUp, surface.view.mouseUp)])
        for (t, f) in steps {
            if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: move ? 0 : 1, pressure: move ? 0 : 1) { f(e) }
            await pause(0.15)
        }
    }

    /// Links that programs make (OSC 8), in a tab and in the dock's shell (§13 终端里的链接).
    static func links(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1100, height: 700)), center = c.centerForTests
        Links.answerForTests = false
        defer { Links.answerForTests = nil }
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        c.setZoom(nil)
        center.showDock(.localShell)
        await pause(1.2)
        guard let tab = center.active?.surfaceForTests, let dock = center.dock.shellForTests.surfaceForTests else { log("no terminals"); return }
        let made = [("https://github.com.evil.example/login", "https://github.com/login"), ("https://github.com/ghostty-org/ghostty/pull/12", "PR #12"),
                    ("mailto:someone@example.com", "write"), ("vscode://file/srv/a.c:3", "editor"), ("nobody-has-this://x", "nothing"),
                    ("ssh://deploy@web.example.com:2222", "server"), ("ssh://git@github.com/a/b.git", "repository"), ("file:///usr/share", "folder")]
        for (name, surface) in [("tab", tab), ("dock", dock)] {
            surface.typeText("clear; " + made.map { "printf '\\033]8;;%s\\033\\\\%s\\033]8;;\\033\\\\\\n' '\($0.0)' '\($0.1)'" }.joined(separator: "; ") + "; echo https://example.com/plain; echo /usr/share/dict; echo /no/such/file.txt", pressReturn: true)
            await pause(0.8)
            await mouse(surface, "PR #12", 2, flags: .command, move: true)
            log("\(name), ⌘ over a link: \(views(LinkHint.self, in: w.contentView).map(\.textForTests))")
            await picture(w, "links-\(name)")
            await mouse(surface, "/usr/share/dict", 3, flags: .command, move: true)
            log("\(name), ⌘ over a plain path: \(views(LinkHint.self, in: w.contentView).map(\.textForTests))")
            for (_, text) in made + [("", "example.com/plain"), ("", "/usr/share/dict"), ("", "/no/such/file.txt")] {
                Links.askedForTests = []; Links.openedForTests = []
                await mouse(surface, text, 1, flags: .command)
                await pause(0.35)
                let files = c.filesForTests.currentDirForTests ?? "-"
                log("\(name) \(text): opened \(Links.openedForTests.map(\.absoluteString)) asked \(Links.askedForTests.map { $0.replacingOccurrences(of: "\n", with: " / ") }) files at \(files) not found: \(HintBar.notFoundBar(in: surface.view.superview ?? surface.view) != nil)")
            }
            surface.typeText("clear", pressReturn: true)
        }
        Links.answerForTests = true
        let n = center.sessions.count
        Links.open("ssh://nobody@127.0.0.1:1", in: w) { _ in }
        await pause(0.5)
        log("ssh:// confirmed: \(center.sessions.count - n) more tab, “\(center.active?.tabTitle ?? "-")”")
    }

    /// Undo in text fields, the dock shell's shortcuts, the text's size in new tabs, lists,
    /// the empty page, what quitting says (§13 小毛病一轮).
    static func smallThings(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1100, height: 700)), center = c.centerForTests
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        c.setZoom(nil)
        // Undo where libghostty is not in front.
        if let field = views(NSSearchField.self, in: w.contentView).first ?? views(NSTextField.self, in: w.contentView).first(where: \.isEditable) {
            w.makeFirstResponder(field)
            if let e = field.currentEditor() as? NSTextView {
                e.insertText("abc", replacementRange: e.selectedRange())
                e.breakUndoCoalescing()
                e.insertText(" def", replacementRange: e.selectedRange())
                var seen = [e.string]
                for s in ["undo:", "undo:", "redo:"] { _ = w.firstResponder?.tryToPerform(Selector((s)), with: nil); await pause(0.1); seen.append(e.string) }
                log("undo in a text field: \(seen) allowed \(e.allowsUndo)")
                e.string = ""
                field.stringValue = ""
            }
        }
        // The size of the text.
        guard let first = center.active, let surface = first.surfaceForTests else { log("no terminal"); return }
        let usual = surface.fontSize
        surface.runBindingAction("increase_font_size:3")
        await pause(0.2)
        center.openTab(nil)
        await pause(0.6)
        let second = center.active?.surfaceForTests?.fontSize ?? 0
        center.split(nil, .right)
        await pause(0.6)
        let third = center.active?.surfaceForTests?.fontSize ?? 0
        center.active?.reconnect()
        await pause(0.6)
        let again = center.active?.surfaceForTests?.fontSize ?? 0
        center.active?.surfaceForTests?.runBindingAction("reset_font_size")
        await pause(0.2)
        log("text size: usual \(usual), larger \(surface.fontSize), new tab \(second), split \(third), reconnected \(again), ⌘0 \(center.active?.surfaceForTests?.fontSize ?? 0)")
        // Shortcuts in the dock's shell.
        center.showDock(.localShell)
        await pause(1)
        guard let dock = center.dock.shellForTests.surfaceForTests else { log("no dock"); return }
        func press(_ s: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags) async -> String {
            w.makeFirstResponder(dock.view)
            let tabs = center.sessions.count
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                           context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) else { return "" }
            let taken = w.performKeyEquivalent(with: e)
            await pause(0.5)
            let r = w.firstResponder as? NSView
            let at = r.map { $0.isDescendant(of: dock.view) ? "dock" : $0 is NSTextView ? "text" : center.active.map { s in r!.isDescendant(of: s.view) } == true ? "tab" : "elsewhere" } ?? "-"
            return "\(taken ? "taken" : "not taken"), \(center.sessions.count - tabs) tabs, front \(center.sessions.firstIndex { $0 === center.active } ?? -1), dock \(center.dock.view.isHidden ? "folded" : "shown"), keyboard \(at)"
        }
        log("dock ⌘T: \(await press("t", 17, .command))")
        log("dock ⌘1: \(await press("1", 18, .command))")
        log("dock ⌘D: \(await press("d", 2, .command))")
        log("dock ⌘]: \(await press("]", 30, .command))")
        log("dock ⌘W: \(await press("w", 13, .command)); the shell goes on: \(center.dock.shellForTests.surfaceForTests === dock)")
        center.showDock(.localShell)
        await pause(0.4)
        log("dock ⇧⌘P: \(await press("p", 35, [.command, .shift])), palette \(NSApp.windows.contains { $0 is NSPanel && $0.isVisible })")
        CommandPalette.shared.close()
        // Lists and words.
        for page in [BottomDockViewController.Page.sender, .history] {
            center.showDock(page)
            await pause(0.4)
            let cells = views(TextCell.self, in: center.dock.view).prefix(2).map { "\(Int($0.label.frame.midY * 2))/\(Int($0.bounds.height))" }
            log("\(page): middle of the text ×2 / row height \(cells)")
            await picture(w, "small-\(page)")
        }
        log("quit: \(CloseConfirmation.detail("…", of: center.sessions).replacingOccurrences(of: "\n", with: " | "))")
        for s in center.sessions { center.closeTab(s.id) }
        await pause(0.6)
        await picture(w, "small-empty")
    }

    /// A tab's own name: a double click, Return, Esc, a click elsewhere, the menu; closed and
    /// opened again, saved, and in a tmux session's window (§13 标签改名).
    static func tabNames(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1100, height: 600)), center = c.centerForTests
        c.setZoom(.terminal)
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1)
        guard let first = center.active, let bar = center.groups.first?.bar else { log("no tab"); return }
        let i = { center.sessions.firstIndex { $0 === first } ?? 0 }
        func click(_ p: NSPoint, twice: Bool = false) async {
            for n in 1...(twice ? 2 : 1) {
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: n, pressure: 1).map { w.sendEvent($0) }
                }
            }
            await pause(0.25)
        }
        func key(_ s: String, _ code: UInt16) async {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                             context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code).map { w.sendEvent($0) }
            await pause(0.25)
        }
        func write(_ s: String) { (bar.editorForTests?.currentEditor() as? NSTextView).map { $0.insertText(s, replacementRange: $0.selectedRange()) } }
        func say(_ what: String) {
            let r = w.firstResponder as? NSView
            log("\(what): “\(first.tabTitle)” editing \(bar.editorForTests != nil) keyboard \(r.map { v in center.sessions.contains { v.isDescendant(of: $0.view) } } == true ? "terminal" : "\(r.map { String(describing: type(of: $0)) } ?? "-")") window “\(w.title)”")
        }
        say("before")
        await click(bar.tabCentreForTests(i())!, twice: true)
        // What AppKit leaves out of the title bar's drag region (a drag there selects text).
        let free = ([bar.editorForTests, bar.editorForTests?.currentEditor()] as [NSView?]).compactMap { $0 }.map { (v: NSView) -> String in
            "\(type(of: v)) \((v.value(forKey: "_opaqueRectForWindowMoveWhenInTitlebar") as? NSValue)?.rectValue.size ?? .zero) movable \(v.mouseDownCanMoveWindow)"
        }
        log("the field: \(free) selected \(bar.editorForTests?.currentEditor()?.selectedRange.length ?? 0) of \(bar.editorForTests?.stringValue.count ?? 0)")
        write("训练 A：resnet50 第三轮")  // l10n: ignore
        await picture(w, "name-editing")
        await key("\r", 36)
        say("Return")
        await click(bar.tabCentreForTests(i())!, twice: true); write("something else"); await key("\u{1B}", 53)
        say("Esc")
        await click(bar.tabCentreForTests(i())!, twice: true); write("by a click"); first.focus(); await pause(0.2)
        say("a click in the terminal")
        log("menu: \((bar.menuForTests(i())?.items ?? []).map { $0.isSeparatorItem ? "—" : $0.title + ($0.isEnabled ? "" : " (off)") })")
        first.surfaceForTests?.typeText("cd /usr/share/dict", pressReturn: true)
        await pause(0.5)
        center.openTab(nil, atEnd: true); await pause(0.4)
        center.duplicate(first); await pause(1.2)
        log("duplicated: \(center.sessions.map(\.tabTitle)) in \(center.active?.currentDirectory ?? "-")")
        // From another tab, a double click only goes there.
        await click(bar.tabCentreForTests(i())!, twice: true)
        say("a double click from another tab")
        log("saved: \(center.savedState(frame: nil)?.spaces.flatMap(\.tabs).map { $0.name ?? "-" } ?? [])")
        center.requestCloseTab(first.id); await pause(0.3)
        center.reopenClosedTab(); await pause(0.3)
        log("closed and back: \(center.sessions.map(\.tabTitle))")
        let others = bar.menuForTests(i())?.items.first { $0.title == L("关闭其他标签页") }
        _ = others?.target?.perform(others!.action, with: others)
        await pause(0.4)
        log("others closed: \(center.sessions.map(\.tabTitle)) says “\(center.statusTextForTests)”")
        await click(bar.tabCentreForTests(i())!, twice: true); write(""); bar.editorForTests?.currentEditor()?.string = ""; await key("\r", 36)
        say("emptied")
        guard MainWindowController.tmuxSocket != nil else { log("no tmux socket: that part left out"); return }
        c.attachTmux(session: "names", on: nil)
        for _ in 0..<60 where center.active?.tmuxWindow == nil { await pause(0.1) }
        guard let t = center.active, let controller = t.tmuxWindow?.controller else { log("not attached"); return }
        await pause(0.6)
        func names() async -> String {
            let r = await TimedProcess.run("/bin/sh", ["-c", "PATH=/opt/homebrew/bin:$PATH \(MainWindowController.tmuxBinary) -L '\(MainWindowController.tmuxSocket!)' list-windows -F '#{window_name} / #{@carterm-name} / #{automatic-rename}'"], timeout: 2)
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        log("tmux, before: “\(t.tabTitle)”, there \(await names())")
        t.rename("日志 #1 it's"); await pause(0.5)  // l10n: ignore
        log("tmux, named: “\(t.tabTitle)”, there \(await names())")
        t.tmuxActive?.surfaceForTests?.typeText("tmux rename-window other", pressReturn: true); await pause(0.6)
        log("tmux, renamed in tmux: “\(t.tabTitle)”, there \(await names())")
        controller.detach(); await pause(1)
        log("tmux, left: \(center.sessions.map(\.tabTitle))")
        c.attachTmux(session: "names", on: nil)
        for _ in 0..<60 where center.active?.tmuxWindow == nil { await pause(0.1) }
        await pause(0.5)
        log("tmux, attached again: \(center.sessions.map(\.tabTitle)) in front a window \(center.active?.tmuxWindow != nil)")
        center.active?.rename(nil); await pause(1.2)
        log("tmux, automatic again: “\(center.active?.tabTitle ?? "-")”, there \(await names())")
        center.active?.tmuxActive?.surfaceForTests?.typeText("tmux kill-server", pressReturn: true); await pause(0.6)
        log("done")
    }

    /// The scroll bar: not there while output goes on at the end, there while scrolling and
    /// under the mouse, dragged to both ends, away over a full-screen program (§13 滚动条).
    static func scrollBar(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1000, height: 640)), center = c.centerForTests
        c.setZoom(.terminal)
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        guard let s = center.active, let surface = s.surfaceForTests, let bar = views(TerminalScrollBar.self, in: s.view).first else { log("no tab"); return }
        func say(_ what: String) {
            let p = surface.position
            log("\(what): shown \(bar.isShown) alpha \(String(format: "%.1f", bar.alphaValue)), knob \(Int(bar.knobForTests.height)) of \(Int(bar.bounds.height)), first row \(p?.top ?? -1) of \((p?.total ?? 0) - surface.rowMetrics.rows)")
        }
        func mouse(_ t: NSEvent.EventType, _ y: CGFloat) {
            let p = bar.convert(NSPoint(x: bar.bounds.midX, y: y), to: nil)
            NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map { e in
                switch t {
                case .leftMouseDown: bar.mouseDown(with: e)
                case .leftMouseDragged: bar.mouseDragged(with: e)
                default: bar.mouseUp(with: e)
                }
            }
        }
        say("empty")
        surface.typeText("for i in {1..3000}; do echo line $i; done", pressReturn: true)
        await pause(0.15); say("while it prints")
        await pause(1); say("printed")
        surface.runBindingAction("scroll_page_up"); surface.runBindingAction("scroll_page_up"); await pause(0.25)
        say("two pages up")
        await picture(w, "scrollbar")
        await pause(1.4); say("a moment later")
        surface.runBindingAction("scroll_page_up"); await pause(0.2)
        let k = bar.convert(bar.knobForTests, from: nil)
        mouse(.leftMouseDown, k.midY); mouse(.leftMouseDragged, 40); await pause(0.2)
        await picture(w, "scrollbar-held")
        mouse(.leftMouseDragged, -50); await pause(0.2); say("dragged past the top")
        log("the first line is there: \(screen(s).contains { $0.hasPrefix("line 1 ") || $0 == "line 1" })")
        mouse(.leftMouseDragged, 5000); mouse(.leftMouseUp, 5000); await pause(0.2); say("dragged past the bottom")
        surface.typeText("echo the end", pressReturn: true); await pause(0.4)
        log("the view goes on with the output: \(screen(s).contains { $0.hasPrefix("the end") })")
        mouse(.leftMouseDown, bar.bounds.midY); mouse(.leftMouseUp, bar.bounds.midY); await pause(0.2); say("a click in the middle")
        surface.typeText("less /usr/share/dict/words", pressReturn: true); await pause(0.7); say("in less")
        surface.typeText("q", pressReturn: false); await pause(1.6); say("after it")
    }

    /// Cursor, ligatures, how much history a terminal keeps and what that costs at an
    /// update, and the settings pages with them (§16.1).
    static func switches(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1000, height: 640)), center = c.centerForTests, app = AppContext.shared
        c.setZoom(.terminal)
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        guard let surface = center.active?.surfaceForTests else { log("no tab"); return }
        func set(_ change: (inout AppPreferences) -> Void) async {
            var p = app.settings.preferences
            change(&p)
            app.updatePreferences(p)
            await pause(0.4)
        }
        func footprint() -> Int {
            var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) { p in
                p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
            }
            return Int(info.phys_footprint) / 1_000_000
        }
        surface.typeText("echo '-> != => === >= www'", pressReturn: true); await pause(0.4)
        await picture(w, "switches-0")
        await set { $0.ligatures = false; $0.cursorShape = "bar"; $0.cursorBlink = false }
        await picture(w, "switches-1")
        await set { $0.ligatures = true; $0.cursorShape = "underline" }
        await picture(w, "switches-2")
        await set { $0.cursorShape = "block"; $0.cursorBlink = true }
        for mb in UserDefaults.standard.bool(forKey: "selfTestLong") ? [1, 50, 250, 500] : [1, 50] {
            await set { $0.historyMB = mb }
            center.openTab(nil); await pause(1.2)
            guard let s = center.active?.surfaceForTests else { log("no tab"); return }
            let had = footprint(), start = ContinuousClock.now
            s.typeText("seq -f 'line %.0f of src/components/dashboard/widgets/chart-container.tsx, changed' 1 \(max(3000, mb * 1000))", pressReturn: true)
            var last = -1
            // At its limit the count stands still while more comes.
            while let p = s.position, p.total != last || !(s.visibleTextForTests ?? "").contains("line \(max(3000, mb * 1000)) of"), start.duration(to: .now) < .seconds(40) {
                last = p.total
                await pause(0.3)
            }
            log("\(mb) MB: \(last) rows at \(s.rowMetrics.columns) columns after \(start.duration(to: .now)), \(footprint() - had) MB more")
            if let x = await s.costForTests() { log("  an update: \(x.bytes / 1_000_000) MB, \(x.get) to get, \(x.show) to show") }
            let still = surface.position?.total ?? 0
            log("  the first tab: \(still) rows")
        }
        await set { $0.openedSchemes = [] }
        let pw = PreferencesWindowController()
        func page(_ i: SettingsPage, _ name: String) async {
            pw.select(i)
            guard let win = pw.window else { return }
            win.setFrameOrigin(w.frame.origin)
            win.order(.above, relativeTo: w.windowNumber); await pause(0.5)
            log("\(name): \(win.title) \(Int(win.frame.width))x\(Int(win.frame.height))")
            await picture(win, name)
        }
        await page(.look, "settings-looks"); await page(.terminal, "settings-terminal")
        await set { $0.openedSchemes = ["vscode", "zed"] }
        pw.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        await page(.terminal, "settings-links")
        pw.window?.orderOut(nil)
    }

    /// What other apps and the Finder hand over, and the help menu (§13 与系统配合).
    static func fromOutside(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1000, height: 640)), center = c.centerForTests
        guard let app = NSApp.delegate as? AppDelegate else { return }
        await pause(1)
        func say(_ what: String) async {
            await pause(1.2)
            log("\(what): \(center.sessions.map { $0.isLocal ? $0.currentDirectory ?? "-" : $0.displayName }) asked \(Links.askedForTests)")
            Links.askedForTests = []
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("carterm outside \(ProcessInfo.processInfo.processIdentifier)")
        let folder = base.appendingPathComponent("实验 记录/第 3 轮's"), file = folder.appendingPathComponent("train.log")   // l10n: ignore
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("x\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: base) }
        Links.answerForTests = false
        await say("before")
        app.application(NSApp, open: [folder]); await say("a folder")
        app.application(NSApp, open: [file, folder, base.appendingPathComponent("gone")]); await say("a file, its folder and one that is gone")
        app.application(NSApp, open: [URL(string: "ssh://root@10.0.0.9:2222")!, URL(string: "ssh://other")!]); await say("two ssh:// links, refused")
        app.application(NSApp, open: [URL(string: "ssh://-oProxyCommand=x/")!, URL(string: "https://example.com")!]); await say("a bad one and a web page")
        // As the Finder calls it.
        let board = NSPasteboard(name: NSPasteboard.Name("dev.carterm.selftest"))
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/usr/share/dict") as NSURL])
        let how = NSSelectorFromString("openInCarTerm:userData:error:")
        log("the Finder's service: provider \(NSApp.servicesProvider is AppDelegate) answers \((NSApp.servicesProvider as? NSObject)?.responds(to: how) ?? false)")
        var none = NSString()
        app.openInCarTerm(board, userData: "", error: &none); await say("the Finder's service")
        board.releaseGlobally()

        log("help menu: \(NSApp.helpMenu?.items.map(\.title) ?? []) of \(NSApp.mainMenu?.items.map { $0.submenu?.title ?? "-" } ?? [])")
        Links.openedForTests = []
        app.showGuide(nil); app.showReleases(nil); app.reportProblem(nil)
        log("they lead to \(Links.openedForTests.map(\.absoluteString))")
        app.showShortcuts(nil); await pause(0.4)
        log("shortcuts: \(app.preferences?.window?.title ?? "-") page \(app.preferences?.pageForTests.rawValue ?? "-")")
        app.preferences?.select(.general); await pause(0.5)
        if let p = app.preferences?.window { p.setFrameOrigin(w.frame.origin); p.order(.above, relativeTo: w.windowNumber); await pause(0.3); await picture(p, "settings-general"); p.orderOut(nil) }
    }

    /// Kept passwords (§5.4): from both sheets, following a connection's name, and given when
    /// ssh asks. `-selfTestKeychain <file> -selfTestAgentSSHFile <config>`: a keychain and a
    /// server made for the test.
    static func passwords(_ c: MainWindowController) async {
        let ctx = AppContext.shared, store = ctx.passwords
        guard UserDefaults.standard.string(forKey: "selfTestKeychain") != nil else { log("needs -selfTestKeychain"); return }
        let w = place(c, NSSize(width: 1000, height: 640)), center = c.centerForTests
        await pause(0.8)
        func sheet(_ editing: String?, _ name: String, _ change: (MachineForm) -> Void) async {
            if let editing { MachineSettings.present(editing) } else { MachineSettings.presentNew(in: w) { _ in } }
            await pause(0.5)
            guard let s = MachineSettings.currentForTests, let sw = MachineSettings.windowForTests else { log("no sheet"); return }
            change(s)
            await pause(0.2)
            await picture(sw, "pw-" + name)
            log("\(name): password field “\(s.passwordForTests.field.placeholderString ?? "")” enabled \(s.passwordForTests.field.isEnabled)")
            s.pressOKForTests()
            await pause(0.4)
            log("  kept \(store.names().sorted().map { "\($0)=\(store.password(for: $0) ?? "?")" }); sheet \(MachineSettings.currentForTests?.stateForTests ?? "closed")")
            MachineSettings.endForTests()
            await pause(0.3)
        }
        await sheet(nil, "new") { $0.setFieldsForTests(host: "root@10.0.1.31:2222", name: "gpu-1"); $0.setPasswordForTests("first 密码") }   // l10n: ignore
        await sheet("gpu-1", "rename") { $0.setFieldsForTests(name: "gpu-one") }
        await sheet("gpu-one", "replace") { $0.setPasswordForTests("second") }
        await sheet("gpu-one", "delete") { views(NSButton.self, in: $0.passwordForTests).first?.performClick(nil) }
        await sheet(nil, "unsaved") { $0.setFieldsForTests(host: "root@10.0.1.32", name: "gpu-2"); $0.setPasswordForTests("x"); $0.setSavedForTests(false) }

        func settings(_ alias: String, _ password: String?) async {
            MachineSettings.present(alias)
            await pause(0.6)
            guard let sw = MachineSettings.windowForTests, let row = views(PasswordRow.self, in: sw.contentView).first else { log("settings of \(alias): no password"); MachineSettings.endForTests(); return }
            log("settings of \(alias): “\(row.field.placeholderString ?? "")” shown \(!row.isHiddenOrHasHiddenAncestor)")
            if let password { MachineSettings.currentForTests?.setPasswordForTests(password) }
            // The window server gives no picture of an alert: drawn again from its views.
            if let v = sw.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds), let dir = UserDefaults.standard.string(forKey: "selfTestPictures") {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/pw-settings-\(alias.replacingOccurrences(of: ":", with: "-")).png"))
            }
            views(NSButton.self, in: sw.contentView).first { $0.title == L("保存") }?.performClick(nil)
            await pause(0.6)
            MachineSettings.endForTests()
        }
        await settings("pw-first", "S3cret 密码\\\"1")   // l10n: ignore
        await settings("pw-first", nil)
        await settings("docker:web", nil)
        for (n, p) in [("pw-hop", "hop pass"), ("pw-through", "S3cret 密码\\\"1"), ("pw-otp", "otp pass"), ("pw-wrong", "an old one")] { try? store.save(p, for: n) }   // l10n: ignore
        log("kept: \(store.names().sorted())")

        func login(_ name: String, _ typed: [(String, String)] = []) async {
            guard let t = ctx.target(for: name) else { return }
            let began = Date()
            center.openTab(t)
            guard let s = center.active else { return }
            var typed = typed
            for _ in 0..<80 {
                await pause(0.1)
                let text = screen(s).joined(separator: "\n")
                if let (q, a) = typed.first, text.contains(q) { typed.removeFirst(); s.surfaceForTests?.typeText(a, pressReturn: true) }
                if typed.isEmpty, text.contains("$ "), s.connectionState == .ready { break }
            }
            let took = Date().timeIntervalSince(began)
            await pause(0.4)
            log("\(name): \(s.connectionState) after \(String(format: "%.1f", took)) s; hint shown \(s.keyHintShownForTests); \(screen(s).filter { !$0.allSatisfy(\.isWhitespace) })")
        }
        await login("pw-first", [("(yes/no", "yes")])
        await login("pw-through")
        await login("pw-otp", [("Verification code:", "123456")])
        await login("pw-wrong", [("password:", "right-one")])
        await picture(w, "pw-refused")
        await login("pw-plain", [("password:", "plain-one")])
        // The server hangs up; the tab again, nothing to type.
        if let s = center.sessions.first(where: { $0.displayName == "pw-through" }) {
            s.surfaceForTests?.typeText("drop", pressReturn: true)
            await pause(1.5)
            log("hung up: \(s.connectionState), over \(s.ended.map { "\($0)" } ?? "no")")
            center.select(s.id); await pause(0.4); await picture(w, "pw-over")
            s.reconnect()
            await pause(1.5)
            log("reconnected: \(s.connectionState), over \(s.ended.map { "\($0)" } ?? "no"); \(screen(s).filter { !$0.allSatisfy(\.isWhitespace) })")
        }
    }
}
#endif
