#if DEBUG
import AppKit
import SessionCore
import TerminalEngine

/// `-selfTest tmuxStatus -selfTestTmux <tmux> [-selfTestClaude <script>]` (technical-design.md
/// §5.9, tmux 3.9): what a program in tmux says it is doing, in a plain tab and in the
/// integration's, over a detach. On a server of its own (`-L cartermstatus -f /dev/null`).
extension DebugDesignTests {
    static func tmuxStatus(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1100, height: 640)), center = c.centerForTests
        guard let bin = UserDefaults.standard.string(forKey: "selfTestTmux") else { log("needs -selfTestTmux"); return }
        c.setZoom(.terminal)
        let tmux = "\(bin) -L cartermstatus -f /dev/null", dir = NSTemporaryDirectory() + "carterm-tmux-status"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Asks as Claude Code does (the status first, then DA1), and reports only when it was answered.
        try? #"""
        #!/bin/bash
        stty raw -echo; printf '\e]7501;?\e\\\e[c'
        a=; while IFS= read -rsn1 -t 2 ch; do a+=$ch; [ "$ch" = c ] && break; done; stty sane
        case "$a" in *7501*) echo asked: yes;; *) echo asked: no; exec cat;; esac
        while read -r s m; do printf '\e]7501;state=%s:app=claude-code:msg=%s\e\\' "$s" "$(printf %s "$m" | base64)"; done
        """#.write(toFile: dir + "/agent", atomically: true, encoding: .utf8)
        chmod(dir + "/agent", 0o755)
        func state(_ s: SessionViewController?) -> String { s?.programStatus.map { "\($0.state?.rawValue ?? "clear") \($0.app ?? "-") “\($0.message ?? "")”" } ?? "nothing" }
        func words(_ s: SessionViewController?) -> String { ((s?.tmuxActive ?? s)?.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").joined(separator: "⏎") }

        let plain = center.active ?? center.openTab(nil)
        await pause(0.8)
        plain.typeInTerminal("\(tmux) new -s work", focus: false); await pause(1.2)
        plain.typeInTerminal("clear; \(dir)/agent", focus: false); await pause(1.2)
        log("1 plain: \(words(plain))")
        plain.typeInTerminal("working", focus: false); await pause(0.6)
        log("1 at work: \(state(plain))")
        plain.typeInTerminal("blocked run: make test?", focus: false); await pause(0.6)
        log("1 asks: \(state(plain))")
        // Another window of tmux in front, and back.
        plain.surfaceForTests?.typeText("\u{2}c", pressReturn: false); await pause(0.9)
        log("1 another window: \(state(plain))")
        plain.surfaceForTests?.typeText("\u{2}p", pressReturn: false); await pause(0.6)
        log("1 back: \(state(plain))")
        plain.surfaceForTests?.typeText("\u{2}d", pressReturn: false); await pause(0.8)
        log("1 detached: \(state(plain))")

        // The integration, to the same session: the report was long ago.
        plain.typeInTerminal("clear; \(tmux) -CC attach -t work", focus: false)
        for _ in 0..<50 where !center.sessions.contains(where: { $0.tmuxWindow != nil }) { await pause(0.1) }
        await pause(1.5)
        func panes() -> [SessionViewController] { center.sessions.filter { $0.tmuxWindow != nil } }
        log("2 attached: \(panes().map { state($0) })")
        guard let tab = panes().first(where: { $0.programStatus != nil }) ?? panes().first else { log("no tmux tab"); return }
        center.select(tab.id); await pause(0.4)
        tab.typeInTerminal("done all green", focus: false); await pause(0.6)
        log("2 goes on: \(state(tab))")
        tab.typeInTerminal("working", focus: false); await pause(0.6)
        log("2 and on: \(state(tab))")
        await picture(w, "tmux-status")
        if let run = UserDefaults.standard.string(forKey: "selfTestClaude"), let other = panes().first(where: { $0 !== tab }) {
            center.select(other.id)
            other.typeInTerminal("clear; \(run)", focus: false); await pause(7)
            log("3 Claude Code: \(state(other)); \(words(other).prefix(300))")
            other.typeInTerminal("hello", focus: false)
            for _ in 0..<12 { await pause(0.25); if other.programStatus?.state == .working { break } }
            log("3 asked something: \(state(other))"); await pause(4)
            log("3 later: \(state(other)); \(words(other).suffix(300))")
            await picture(w, "tmux-status-claude")
        }
        plain.surfaceForTests?.typeText("", pressReturn: false)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "\(tmux) kill-server"]
        try? p.run(); await pause(0.8)
    }
}
#endif
