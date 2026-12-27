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
}
#endif
