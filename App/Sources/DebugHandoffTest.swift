#if DEBUG
import AppKit
import SessionCore
import TerminalEngine

/// `-selfTest handoff -selfTestAgentSSHFile <config with agents-server> -selfTestAgentDir <dir>
/// -demoIntegration YES` (technical-design.md §14.8): a terminal's output given to an agent,
/// background work with its source and a way to stop it, tabs that wait said in the strip.
/// `-selfTestClaude <dir>`: with a real Claude Code in that directory as well (nothing is sent).
extension DebugDesignTests {
    /// ⌘L twice.
    static func handOver(_ s: SessionViewController) { s.handToAgent(nil); AgentHandoff.card?.handToAgent(nil) }

    static func handoff(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1240, height: 700)), center = c.centerForTests, app = NSApp.delegate as! AppDelegate
        guard let dir = UserDefaults.standard.string(forKey: "selfTestAgentDir") else { log("needs -selfTestAgentDir"); return }
        let board = NSPasteboard(name: .init("carterm-handoff-test"))
        QuickPick.board = board
        defer { board.releaseGlobally() }
        var prefs = AppContext.shared.settings.preferences
        prefs.agentEnabled = true
        AppContext.shared.updatePreferences(prefs)
        await AgentService.shared.readyForTests()
        c.setZoom(.terminal)

        // A stand-in: it takes pastes as one, says what the test tells it to, and shows what it got.
        let bin = dir + "/bin", work = dir + "/projects/checkout-service"
        try? FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        func script(_ name: String, _ body: String) {
            try? ("#!/bin/bash\n" + body + "\n").write(toFile: bin + "/" + name, atomically: true, encoding: .utf8)
            chmod(bin + "/" + name, 0o755)
        }
        for n in ["claude", "codex"] {
            script(n, #"""
            printf "\e[?2004h\e]2;$1\a\e]7501;state=idle:app=\#(n)\a"
            (while sleep 0.1; do [ -f "$2" ] && { cat "$2"; rm "$2"; }; done) &
            trap 'kill %1' EXIT
            cat -v
            """#)
        }
        script("make-test", "for i in $(seq 1 6); do echo \"test case $i ... ok\"; done\necho 'src/cart/discount.go:118: undefined: roundHalfEven'\necho 'make: *** [test] Error 2'\nexit 2")
        func agent(_ name: String, _ title: String) -> SessionViewController {
            center.openTab(nil, remoteCommand: "\(bin)/\(name) '\(title)' \(dir)/say-\(title)", startDirectory: work)
        }
        func say(_ title: String, _ state: String, _ message: String? = nil) {
            let m = message.map { ":msg=" + Data($0.utf8).base64EncodedString() } ?? ""
            try? "\u{1B}]7501;state=\(state):app=claude-code\(m)\u{7}".write(toFile: dir + "/say-\(title)", atomically: true, encoding: .utf8)
        }
        func shown(_ s: SessionViewController) -> String { (s.surfaceForTests?.visibleTextForTests ?? "?").split(separator: "\n").joined(separator: "⏎") }
        func strip() -> String { "[\(center.statusForTests.leftTextForTests)] waiting “\(center.statusForTests.waitingTextForTests)”" }

        // 1. The last command's output, and a selection of it.
        let shell = center.active ?? center.openTab(nil)
        await pause(1)
        let first = agent("claude", "fix-discount")
        await pause(0.8)
        log("1 the agent's process: \(first.liveSurface?.foregroundProcess.map { "\($0.name) \($0.args)" } ?? "-")")
        center.select(shell.id)
        _ = shell.typeInTerminal("cd \(work); PATH=\(bin):$PATH; clear", focus: false)
        await pause(0.8)
        _ = shell.typeInTerminal("make-test", focus: false)
        await pause(1.2)
        handOver(shell)
        await pause(0.8)
        log("1 output → \(center.active === first ? "the agent's tab" : "NOT the agent's tab"): \(shown(first)); strip \(strip())")
        await picture(w, "handoff-given")
        app.showPreviousTab(nil)
        await pause(0.3)
        log("1 back: \(center.active === shell)")
        _ = shell.typeInTerminal("echo later", focus: false)
        await pause(0.8)
        let rows = shell.commandRowsForTests.map(\.0)
        log("1 commands on rows \(rows)")
        if let r = rows.dropFirst(rows.count > 2 ? rows.count - 2 : 0).first { shell.clickCommandForTests(r) }
        await pause(0.2)
        if let h = shell.handoff { log("1 selection: \(h.prompt.replacingOccurrences(of: "\n", with: "⏎"))") } else { log("1 selection: nothing") }

        // …and of one further up, after scrolling back to it.
        _ = shell.typeInTerminal("seq 1 90", focus: false)
        await pause(0.8)
        shell.liveSurface?.runBindingAction("scroll_to_row:0")
        await pause(0.4)
        let top = shell.liveSurface?.position?.top ?? 0
        func isIt(_ r: Int) -> Bool { shell.commandLine(above: top + r + 1).map { "\($0.command)".contains("make-test") } ?? false }
        if let r = shell.commandRowsForTests.map(\.0).first(where: isIt) {
            shell.clickCommandForTests(r)
            await pause(0.2)
            log("1 scrolled back: \(shell.handoff?.prompt.split(separator: "\n").first ?? "nothing"), \(shell.handoff?.text.split(separator: "\n").count ?? 0) lines")
        } else { log("1 scrolled back: no such row in \(shell.commandRowsForTests.map(\.0))") }
        shell.liveSurface?.runBindingAction("scroll_to_bottom")
        if let t = shell.surfaceForTests {
            let k = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                     characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37)!
            let items: [NSMenuItem] = (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }
            let there = items.filter { $0.keyEquivalent == "l" && $0.keyEquivalentModifierMask == .command }.map(\.title)
            log("1 ⌘L left to the menu: \(!t.isBindingForTests(k)); there it is \(there)")
        }

        // 2. Nothing there; an agent that waits for an answer; none at all.
        let empty = center.openTab(nil)
        await pause(1)
        handOver(empty)
        await pause(0.4)
        log("2 nothing: still here \(center.active === empty), strip \(strip())")
        say("fix-discount", "blocked:kind=permission", "approve Bash: make release VERSION=2.14.0 && kubectl rollout restart deploy/checkout")
        await pause(0.6)
        log("2 waiting: strip \(strip())")
        center.select(shell.id)
        await pause(0.2)
        board.clearContents()
        let before = shown(first)
        handOver(shell)
        await pause(0.6)
        log("2 blocked: at it \(center.active === first), pasted \(shown(first) != before), clipboard \((board.string(forType: .string) ?? "-").prefix(40).replacingOccurrences(of: "\n", with: "⏎"))…, strip \(strip())")

        // 3. Who waits, in the strip: at several widths, two of them, and gone when it is in view.
        let second = agent("codex", "docs-api")
        await pause(0.8)
        say("docs-api", "blocked:kind=question", "Which database should the new endpoint read from?")
        center.select(shell.id)
        center.say(nil, for: nil)
        await pause(0.8)
        log("3 two wait: \(strip())")
        await picture(w, "handoff-waiting")
        for width in [900, 620] as [CGFloat] {
            _ = place(c, NSSize(width: width, height: 560))
            await pause(0.4)
            log("3 at \(Int(width)): shown “\(center.statusForTests.shownForTests)”")
            await picture(w, "handoff-waiting-\(Int(width))")
        }
        _ = place(c, NSSize(width: 1240, height: 700))
        // Light, and in another workspace: still said there.
        let theme = Palette.currentTheme
        if let light = TerminalTheme.builtIn.first(where: { $0.id == "carterm-light" }) {
            Palette.update(theme: light)
            var config = AppContext.shared.terminalConfig(AppContext.shared.settings.preferences)
            config.theme = light
            TerminalEngine.shared.apply(config: config)
            w.appearance = Palette.current.appearance
        }
        let home = center.workspace!
        center.addWorkspace("训练")        // l10n: ignore
        await pause(1)
        log("3 from another workspace: \(strip())")
        await picture(w, "handoff-light")
        Palette.update(theme: theme)
        TerminalEngine.shared.apply(config: AppContext.shared.terminalConfig(AppContext.shared.settings.preferences))
        w.appearance = nil
        center.statusForTests.waiting.performClick(nil)
        await pause(0.4)
        log("3 a click there: back in the first workspace \(center.workspace === home)")
        center.select(shell.id)
        await pause(0.4)
        center.statusForTests.waiting.performClick(nil)
        await pause(0.5)
        log("3 a click goes to the first: \(center.active === first); strip \(strip())")
        say("fix-discount", "working")
        await pause(0.5)
        log("3 answered: strip \(strip())")
        center.select(second.id)
        await pause(0.4)
        log("3 the other in view: strip \(strip())")
        say("docs-api", "idle")
        await pause(0.3)

        // 4. The one used last, in this workspace first; one that has ended gets nothing.
        center.select(first.id); await pause(0.2); center.select(shell.id); await pause(0.2)
        handOver(shell)
        await pause(0.6)
        log("4 the one used last: \(center.active === first)")
        center.closeTab(first.id, quietly: true)
        center.closeTab(second.id, quietly: true)
        center.select(shell.id)
        await pause(0.5)
        board.clearContents()
        handOver(shell)
        await pause(0.5)
        log("4 none left: still here \(center.active === shell), clipboard \((board.string(forType: .string) ?? "-").count) characters, strip \(strip())")

        // 5. From a server's tab, without the shell integration.
        let host = AppContext.shared.target(for: "agents-server")!
        let remote = center.openTab(host)
        await pause(2)
        _ = remote.typeInTerminal("cd \(work) && PATH=\(bin):$PATH && PS1='deploy@web-01:\\w\\$ ' exec bash --norc --noprofile", focus: false)
        await pause(1)
        _ = remote.typeInTerminal("make-test", focus: false)
        await pause(1.5)
        log("5 the server's tab: \(shown(remote)); alternate \(remote.liveSurface?.isAlternateScreen ?? false)")
        log("5 from a server: \(remote.handoff?.prompt.replacingOccurrences(of: "\n", with: "⏎") ?? "nothing"); it is in \(await remote.directoryNow() ?? "?")")
        // An agent on the server gets it as well.
        _ = remote.typeInTerminal("claude on-the-server \(dir)/say-remote", focus: false)
        await pause(4)
        log("5 an agent there is seen: \(remote.seemsToRunAgent)")
        center.select(shell.id)
        await pause(0.3)
        handOver(shell)
        await pause(1.5)
        log("5 given to it: \(center.active === remote) \(shown(remote).suffix(120))")

        // 6. Background work: whose it is, how long it runs, and stopping it.
        let asker = agent("claude", "nightly-benchmarks")
        await pause(0.6)
        center.select(shell.id)
        guard let p = Program("claude-code", tab: asker.id.uuidString), let q = Program("codex", tab: "dock") else { log("no agent socket"); return }
        defer { p.end(); q.end() }
        let h: JSONValue = "agents-server"
        _ = await q.call("run_command", ["host": h, "command": .string("cd \(work) && ls -1 | wc -l")])
        _ = await p.call("run_command", ["host": h, "command": .string("cd \(work) && \(bin)/make-test")])
        let marker = "sleep 47.\(getpid())"
        async let long = p.call("run_command", ["host": h, "command": .string("cd \(work) && echo epoch 1/40 loss 0.8123; \(marker); echo never"), "timeout_seconds": 86_400])
        await pause(1.2)
        let list = NSWindow(contentViewController: BackgroundCommandsPopover())
        list.appearance = w.effectiveAppearance
        list.setFrameOrigin(NSPoint(x: w.frame.minX + 60, y: w.frame.minY + 60))
        list.orderBack(nil)
        await pause(1.4)
        await picture(list, "handoff-list")
        func rowsShown() -> [String] { views(NSTableView.self, in: list.contentView).first.map { t in (0..<min(3, t.numberOfRows)).map { r in (0..<t.numberOfColumns).map { BackgroundCommandsPopover.textForTests(t.view(atColumn: $0, row: r, makeIfNecessary: true)) }.joined(separator: " | ") } } ?? [] }
        for r in rowsShown() { log("6 list: \(r)") }
        func running() -> Int { (try? shellOutput("pgrep -f '\(marker)' | wc -l")).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? -1 }
        log("6 on the server before: \(running() > 0)")
        views(NSButton.self, in: list.contentView).first { $0.toolTip == L("停止这条命令") && !$0.isHidden }?.performClick(nil)
        let answer = await long
        await pause(0.6)
        log("6 the program is told: \(answer.replacingOccurrences(of: "\n", with: "⏎"))")
        log("6 on the server after: \(running())")
        for r in rowsShown().prefix(1) { log("6 list: \(r)") }
        views(NSButton.self, in: list.contentView).first { $0.title == asker.plainTitle }?.performClick(nil)
        await pause(0.4)
        log("6 the source: \(center.active === asker), list closed \(!list.isVisible)")

        // 7. A real one.
        if let at = UserDefaults.standard.string(forKey: "selfTestClaude") {
            center.closeTab(asker.id, quietly: true); center.closeTab(remote.id, quietly: true)
            let real = center.openTab(nil, startDirectory: at)
            await pause(1)
            _ = real.typeInTerminal("HOME=~\(NSUserName()) ~\(NSUserName())/.local/bin/claude --model haiku", focus: false)
            await pause(7)
            log("7 seen: \(real.seemsToRunAgent), reports \(real.programStatus?.app ?? "-") \(real.programStatus?.state?.rawValue ?? "-")")
            center.select(shell.id)
            await pause(0.3)
            handOver(shell)
            await pause(1.5)
            log("7 given: \(center.active === real)")
            await picture(w, "handoff-claude")
            log("7 reports: \(real.programStatus?.app ?? "-") \(real.programStatus?.state?.rawValue ?? "-")")
            _ = real.typeInTerminal("\u{3}", pressReturn: false, focus: false)
        }
        log("done")
    }

    private static func shellOutput(_ s: String) throws -> String {
        let p = Process(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", s]; p.standardOutput = o
        try p.run()
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}
#endif
