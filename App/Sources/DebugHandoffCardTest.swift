#if DEBUG
import AppKit
import SessionCore
import TerminalEngine

/// `-selfTest handoffCard -selfTestAgentDir <dir>` (technical-design.md §14.8 加一句意见、攒几条一起交):
/// pieces of a diff and of a log, a word about each, given to an agent in one go.
extension DebugDesignTests {
    static func handoffCard(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1240, height: 760)), center = c.centerForTests
        guard let dir = UserDefaults.standard.string(forKey: "selfTestAgentDir") else { log("needs -selfTestAgentDir"); return }
        let board = NSPasteboard(name: .init("carterm-handoff-test"))
        QuickPick.board = board
        defer { board.releaseGlobally() }
        c.setZoom(.terminal)
        func shown(_ s: SessionViewController) -> String { (s.surfaceForTests?.text(history: true) ?? "?").split(separator: "\n").joined(separator: "⏎") }
        func card() -> String { AgentHandoff.card.map { "\($0.linesForTests)" } ?? "none" }
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                 context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code).map { NSApp.postEvent($0, atStart: false) }
            }
        }
        func select(_ s: SessionViewController, _ rows: ClosedRange<Int>, to column: Int = 60) async {
            guard let t = s.surfaceForTests else { return }
            func send(_ kind: NSEvent.EventType, _ p: NSPoint) {
                NSEvent.mouseEvent(with: kind, location: t.view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1).map {
                    // To the view itself: a window behind keeps the first click for itself.
                    guard let v = t.view.hitTest(t.view.superview!.convert($0.locationInWindow, from: nil)) else { return }
                    switch kind { case .mouseMoved: v.mouseMoved(with: $0); case .leftMouseDown: v.mouseDown(with: $0); case .leftMouseDragged: v.mouseDragged(with: $0); default: v.mouseUp(with: $0) }
                }
            }
            send(.mouseMoved, t.pointForTests(row: rows.lowerBound, column: 0)); await pause(0.05)
            send(.leftMouseDown, t.pointForTests(row: rows.lowerBound, column: 0)); await pause(0.08)
            for r in rows { send(.leftMouseDragged, t.pointForTests(row: r, column: column / 2)); await pause(0.04) }
            send(.leftMouseDragged, t.pointForTests(row: rows.upperBound, column: column)); await pause(0.04)
            send(.leftMouseUp, t.pointForTests(row: rows.upperBound, column: column)); await pause(0.15)
        }
        func row(_ s: SessionViewController, _ words: String) -> Int? {
            guard let t = s.surfaceForTests else { return nil }
            return (0..<t.rowMetrics.rows).last { t.visibleRow($0).contains(words) }
        }

        let shell = center.active ?? center.openTab(nil)
        await pause(0.8)
        let agent = center.openTab(nil, remoteCommand: "\(dir)/bin/claude fix-discount \(dir)/say-card", startDirectory: dir)
        await pause(0.8)
        center.select(shell.id)
        _ = shell.typeInTerminal("cd \(dir)/projects/shop", focus: false); await pause(0.5)
        _ = shell.typeInTerminal("clear", focus: false); await pause(0.4)
        _ = shell.typeInTerminal("git --no-pager diff", focus: false); await pause(1)

        // 1. Two lines of the diff, with a word, kept.
        guard let r = row(shell, "roundHalfEven") else { log("no diff: \(shown(shell).suffix(300))"); return }
        await select(shell, r - 1...r)
        shell.handToAgent(nil); await pause(0.4)
        AgentHandoff.card?.typeForTests("这里要四舍六入五成双，和后台的对账结果保持一致；负数的折扣也要测一下，别只测正数。")        // l10n: ignore
        await pause(0.2)
        log("1 card: \(card()); prompt \(shell.handoff?.prompt.split(separator: "\n").first ?? "-")")
        await picture(w, "card-one")
        key("\r", 36, .shift); await pause(0.5)
        log("1 kept: \(AgentHandoff.pile.count), card \(card()); strip \(center.statusForTests.leftTextForTests); keyboard in the terminal \(w.firstResponder === shell.surfaceForTests?.view || (w.firstResponder as? NSView)?.isDescendant(of: shell.view) == true)")

        // 2. The same selection still stands: only what was kept. Then a line of another file near the bottom.
        shell.handToAgent(nil); await pause(0.3)
        log("2 nothing new selected: \(card())")
        await picture(w, "card-kept")
        key("\u{1B}", 53); await pause(0.3)
        log("2 Esc: card \(card()), kept \(AgentHandoff.pile.count)")
        if let r = row(shell, "MAX_ITEMS") { await select(shell, r...r) }
        shell.handToAgent(nil); await pause(0.3)
        AgentHandoff.card?.typeForTests("why 500?")
        await pause(0.2)
        log("2 another: \(card())")
        await picture(w, "card-two")
        key("\r", 36, .shift); await pause(0.4)

        // 3. A command's output without a word, dropped again, and all of it given.
        _ = shell.typeInTerminal("clear", focus: false); await pause(0.4); _ = shell.typeInTerminal("ls no-such-file", focus: false); await pause(0.7)
        if let r = row(shell, "No such file") { await select(shell, r...r) }
        shell.handToAgent(nil); await pause(0.2); key("\r", 36, .shift); await pause(0.4)
        log("3 kept: \(AgentHandoff.pile.count)")
        shell.handToAgent(nil); await pause(0.2)
        log("3 list: \(card())")
        AgentHandoff.card?.dropForTests(2); await pause(0.2)
        log("3 dropped one: \(card())")
        key("\r", 36); await pause(0.9)
        log("3 given: at the agent \(center.active === agent), kept \(AgentHandoff.pile.count): \(shown(agent))")
        await picture(w, "card-given")

        // 4. ⌘L twice is what ⌘L was; without a selection it stands by the cursor.
        center.select(shell.id); await pause(0.3)
        _ = shell.typeInTerminal("clear", focus: false); await pause(0.4); _ = shell.typeInTerminal("seq 1 3", focus: false); await pause(0.6)
        shell.handToAgent(nil); await pause(0.3)
        log("4 the last output: \(card())")
        await picture(w, "card-output")
        AgentHandoff.card?.handToAgent(nil); await pause(0.6)
        log("4 twice: at the agent \(center.active === agent), its end \(shown(agent).suffix(60))")

        // 5. Narrow, and at the very bottom of the screen.
        center.select(shell.id)
        _ = place(c, NSSize(width: 560, height: 420)); await pause(0.4)
        _ = shell.typeInTerminal("seq 1 60", focus: false); await pause(0.6)
        if let r = row(shell, "59") { await select(shell, r - 2...r, to: 6) }
        shell.handToAgent(nil); await pause(0.3)
        await picture(w, "card-narrow")
        log("5 at the bottom: \(card()), inside \(AgentHandoff.card.map { shell.view.bounds.contains($0.frame) } ?? false)")
        AgentHandoff.card?.close()
    }
}
#endif
