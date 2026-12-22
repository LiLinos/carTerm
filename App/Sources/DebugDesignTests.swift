#if DEBUG
import AppKit
import SessionCore
import TerminalEngine

/// Debug-only checks of how carTerm looks and feels. Their window stays behind everything
/// else and never takes the keyboard; the app pictures it there itself, which needs no
/// permission (Scripts/dev/selftest.sh).
@MainActor
enum DebugDesignTests {
    static let all: [String: (MainWindowController) async -> Void] = [
        "chrome": chrome,
        "focus": focus,
        "tmuxZoom": tmuxZoom,
    ]

    static func log(_ s: String) {
        let name = UserDefaults.standard.string(forKey: "selfTest") ?? ""
        appLog.info("SELFTEST \(name, privacy: .public): \(s, privacy: .public)")
    }

    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// The real pixels of one of our windows, wherever it is, as `<name>.png` in the folder
    /// given with `-selfTestPictures`. (ScreenCaptureKit would ask for screen recording; this
    /// call does not for an app's own windows, but is no longer in the SDK.)
    @discardableResult
    static func picture(_ w: NSWindow, _ name: String) async -> NSBitmapImageRep? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        w.displayIfNeeded()
        await pause(0.35)
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { log("no picture call"); return nil }
        // .optionIncludingWindow; .boundsIgnoreFraming | .bestResolution
        guard let image = unsafeBitCast(f, to: Create.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 | 1 << 3)?.takeRetainedValue() else {
            log("no picture of \(name)"); return nil
        }
        let rep = NSBitmapImageRep(cgImage: image)
        if let dir = UserDefaults.standard.string(forKey: "selfTestPictures") {
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        return rep
    }

    /// The window at the back, `size` large.
    static func place(_ c: MainWindowController, _ size: NSSize) -> NSWindow {
        TerminalEngine.coveredWindowsDrawForTests = true
        let w = c.window!
        let screen = (w.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        w.setFrame(NSRect(x: screen.minX + 20, y: screen.maxY - size.height - 20, width: size.width, height: size.height), display: true)
        w.orderBack(nil)
        return w
    }

    /// Drags tab `i` sideways with events sent through the window, which leave the real mouse alone.
    static func drag(_ bar: TabBarView, _ c: MainWindowController, from i: Int, by dx: CGFloat) async {
        guard let w = c.window, let p = bar.tabCentreForTests(i) else { return }
        func send(_ t: NSEvent.EventType, _ x: CGFloat) {
            NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1).map { w.sendEvent($0) }
        }
        let center = c.centerForTests
        let id = center.sessions[i].id
        TabBarView.buttonHeldForTests = true
        send(.leftMouseDown, p.x)
        for step in 1...6 { send(.leftMouseDragged, p.x + dx * CGFloat(step) / 6); await pause(0.03) }
        send(.leftMouseUp, p.x + dx)
        TabBarView.buttonHeldForTests = false
        await pause(0.3)
        log("dragged tab \(i) by \(Int(dx)) pt: now at \(center.sessions.firstIndex { $0.id == id } ?? -1); held at the left end for 1 s:")
        // Held at the end of the strip: the row goes on under it.
        guard let j = center.sessions.firstIndex(where: { $0.id == id }), let q = bar.tabCentreForTests(j) else { return }
        let edge = bar.convert(NSPoint(x: bar.leadingInset + 6, y: 0), to: nil).x
        TabBarView.buttonHeldForTests = true
        send(.leftMouseDown, q.x)
        send(.leftMouseDragged, (q.x + edge) / 2)
        send(.leftMouseDragged, edge)
        await pause(1)
        send(.leftMouseUp, edge)
        TabBarView.buttonHeldForTests = false
        await pause(0.3)
        log("  now at \(center.sessions.firstIndex { $0.id == id } ?? -1), in view: \(bar.tabFrameForTests(center.sessions.firstIndex { $0.id == id } ?? 0).map { !$0.hidden && $0.tab.minX >= $0.seen.minX - 0.5 } ?? false)")
        bar.onMove?(id, i)
        await pause(0.2)
    }

    /// The three columns and the bottom panel, whatever the last window showed.
    static func showPanels(_ c: MainWindowController) {
        if c.zoomed != nil { c.setZoom(nil) }
        if c.filesForTests.view.isHidden { c.toggleFilesPanel(nil) }
        if c.sessionsForTests.view.isHidden { c.toggleSessionsPanel(nil) }
        if c.centerForTests.dock.view.isHidden { c.toggleBottomDock(nil) }
    }

    static func views<V: NSView>(_ type: V.Type, in v: NSView?) -> [V] {
        guard let v else { return [] }
        return ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { views(type, in: $0) }
    }

    /// ⌥⌘↩ in a tmux window's tab: tmux's own zoom, from here and from the shell. With
    /// `-selfTestTmuxSocket <name>`, a server of the test's own.
    static func tmuxZoom(_ c: MainWindowController) async {
        _ = place(c, NSSize(width: 1300, height: 760))
        guard MainWindowController.tmuxSocket != nil else { log("needs a socket of its own"); return }
        let center = c.centerForTests
        c.attachTmux(session: "zoomtest", on: nil)
        for _ in 0..<60 where center.active?.tmuxWindow == nil { await pause(0.1) }
        guard let tab = center.active, tab.tmuxWindow != nil else { log("not attached"); return }
        await pause(0.8)
        c.splitRight(nil); await pause(0.6)
        c.splitDown(nil); await pause(0.8)
        func panes() -> String {
            tab.tmuxPanes.sorted { $0.key < $1.key }.map { id, p in
                let g = p.surfaceForTests?.gridSize
                return "\(g?.cols ?? 0)x\(g?.rows ?? 0)\(p.view.isHiddenOrHasHiddenAncestor ? " hidden" : "")\(id == tab.tmuxPane ? "*" : "")"
            }.joined(separator: ", ")
        }
        let split = panes()
        c.toggleEnlarged(nil); await pause(0.7)
        log("panes \(split); one alone: \(panes()); mark \(center.hiddenByEnlarging)")
        // The program in it is told the same size.
        tab.tmuxActive?.surfaceForTests?.typeText("clear; stty size", pressReturn: true); await pause(0.5)
        log("stty in it: \((tab.tmuxActive?.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").first { $0.first?.isNumber == true } ?? "?")")
        await picture(c.window!, "tmux-zoom")
        // Another tab and back: the others stay away.
        center.openTab(nil); await pause(0.4); center.select(tab.id); await pause(0.4)
        log("after a look at another tab: \(panes())")
        c.toggleEnlarged(nil); await pause(0.7)
        log("all again: \(panes() == split ? "as before" : panes())")
        tab.tmuxActive?.surfaceForTests?.typeText("tmux resize-pane -Z", pressReturn: true); await pause(0.7)
        log("zoomed by a command in the shell: \(panes())")
        center.gotoPane(.direction(.left)); await pause(0.7)
        log("to the pane on the left: \(panes())")
        tab.tmuxActive?.surfaceForTests?.typeText("tmux kill-server", pressReturn: true); await pause(0.6)
        log("done")
    }

    /// Focus mode: panels come up over the terminal, which never changes its size, and go again;
    /// then one split area alone. (§13 聚焦模式里的面板, 只放大当前区域)
    static func focus(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1500, height: 860))
        let center = c.centerForTests
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        guard let tab = center.active, let term = tab.surfaceForTests else { log("no terminal"); return }
        if c.zoomed != .terminal { c.setZoom(.terminal) }
        await pause(0.5)
        // The shell counts how often it is told of a new size.
        term.typeText("n=0; TRAPWINCH() { n=$((n+1)) }; clear; cat \(UserDefaults.standard.string(forKey: "selfTestSample") ?? "/etc/hosts")", pressReturn: true)
        await pause(0.6)
        func now() -> String { "\(term.gridSize.cols)x\(term.gridSize.rows)" }
        let grid = now()
        func keyboard() -> String {
            guard let r = w.firstResponder as? NSView else { return "nowhere" }
            return r.isDescendant(of: c.filesForTests.view) ? "files" : r.isDescendant(of: c.sessionsForTests.view) ? "sessions"
                : r.isDescendant(of: center.dock.view) ? "dock" : r.isDescendant(of: center.view) ? "terminal" : "\(type(of: r))"
        }
        func state() -> String { "\(c.peek.map { "\($0)" } ?? "-")/\(keyboard())\(now() == grid ? "" : " SIZE \(now())")\(c.zoomed == .terminal ? "" : " LEFT FOCUS MODE")" }
        func key(_ code: UInt16, _ text: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                             context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }
        let actions: [(String, () -> Void)] = [
            ("files", { c.toggleFilesPanel(nil) }), ("git", { c.toggleGitPane(nil) }), ("sessions", { c.toggleSessionsPanel(nil) }),
            ("sessions by ⌘O", { c.focusSessions(nil) }), ("dock", { c.toggleBottomDock(nil) }), ("transfers", { c.showTransfers(nil) }),
            ("sender", { c.showSender(nil) }), ("history", { c.showHistory(nil) }), ("forwards", { c.showForwards(nil) }),
        ]
        for (name, act) in actions {
            act()
            await pause(0.25)
            let open = state()
            if ["files", "sessions", "history"].contains(name) { await picture(w, "peek-\(name)") }
            let esc = c.endsPeek(key(53, "\u{1b}"))
            await pause(0.15)
            let after = state()
            act(); await pause(0.1); act(); await pause(0.15)
            log("\(name): \(open); Esc \(esc ? "taken" : "passed on"): \(after); its key twice: \(state())")
        }
        // From one to another without closing; a filter being typed keeps its Esc.
        c.toggleFilesPanel(nil); await pause(0.15); c.showHistory(nil); await pause(0.2)
        log("files, then history: \(state()); files panel \(c.filesForTests.view.isHidden ? "away" : "still there")")
        c.showLocalShell(nil); await pause(1)
        log("local shell in the dock: \(state()); Esc \(c.endsPeek(key(53, "\u{1b}")) ? "taken" : "is the shell's")")
        // A click beside the panel.
        let q = center.view.convert(NSPoint(x: center.view.bounds.midX, y: center.view.bounds.midY + 60), to: nil)
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(with: t, location: q, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1).map { NSApp.postEvent($0, atStart: false) }
        }
        await pause(0.3)
        log("click on the terminal: \(state())")
        // Something that opens a tab.
        c.focusSessions(nil); await pause(0.2)
        center.openTab(nil); await pause(0.4)
        log("a tab opened from the sessions panel: \(state()), tabs \(center.sessions.count)")
        center.select(tab.id); await pause(0.2)
        // A program (MCP) shows a file: the keyboard stays.
        c.showFilesForTests(takingKeyboard: false); await pause(0.2)
        log("asked for by a program: \(state())")
        c.zoomFilesPanel(nil); await pause(0.2)
        log("made full: panel \(Int(c.filesForTests.view.frame.width)) of \(Int(w.frame.width)) pt, \(state())")
        c.zoomFilesPanel(nil); c.closePeek(); await pause(0.2)
        term.typeText("clear; echo told $n times", pressReturn: true)
        await pause(0.5)
        log("the shell was \((term.visibleTextForTests ?? "").split(separator: "\n").first { $0.hasPrefix("told") } ?? "?"); grid at first \(grid), now \(now())")
        c.toggleFilesPanel(nil); await pause(0.2)
        c.toggleZoom(nil); await pause(0.3)
        log("⇧⌘↩ with the files panel up: zoom \(c.zoomed.map { "\($0)" } ?? "off"), files \(c.filesForTests.view.isHidden ? "hidden" : "beside the terminal"), \(keyboard()), grid \(now())")
        await picture(w, "columns")

        // One area alone.
        c.setZoom(.terminal)
        c.splitRight(nil); await pause(0.8)
        c.splitDown(nil); await pause(0.8)
        let groups = center.groupsForTests
        func grids() -> String { groups.map { g in
            guard let n = g.active?.surfaceForTests?.gridSize else { return "?" }
            return "\(n.cols)x\(n.rows)" + (g.view.isHiddenOrHasHiddenAncestor ? " hidden" : "")
        }.joined(separator: ", ") }
        let split = grids()
        c.toggleEnlarged(nil); await pause(0.4)
        log("three areas \(split); one alone: \(grids()); mark: \(center.hiddenByEnlarging)")
        await picture(w, "enlarged")
        c.toggleEnlarged(nil); await pause(0.4)
        log("all again: \(grids() == split ? "as before" : grids())")
        c.toggleEnlarged(nil); await pause(0.2)
        center.gotoPane(.direction(.left)); await pause(0.4)
        log("moving to the area on the left from the enlarged one: \(grids() == split ? "all shown" : grids()), keyboard in area \(groups.firstIndex { $0 === center.focusedGroupForTests } ?? -1)")
        log("done")
    }

    /// Tab strip, dividers, forms, and the colours of old output after a theme change.
    static func chrome(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1180, height: 620))
        let center = c.centerForTests
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        let first = center.active
        if let sample = UserDefaults.standard.string(forKey: "selfTestSample") {
            _ = first?.typeInTerminal("clear; cat \(sample)")
            await pause(0.8)
        }
        // Dividers: one device pixel left of the terminal area and one right of it.
        func dividers(_ rep: NSBitmapImageRep?) -> String {
            guard let rep, let content = w.contentView else { return "-" }
            let scale = CGFloat(rep.pixelsWide) / w.frame.width
            return views(ThinSplitView.self, in: content).flatMap { sp -> [String] in
                guard sp.subviews.count > 1 else { return [] }
                let a = sp.convert(sp.subviews[0].frame, to: nil)
                let p = sp.isVertical ? NSPoint(x: a.maxX + 0.25, y: a.midY - 40) : NSPoint(x: a.midX, y: a.minY - 0.25)
                let x = Int(p.x * scale), y = Int((w.frame.height - p.y) * scale)
                guard let col = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), !sp.subviews[1].isHidden, !sp.subviews[0].isHidden else { return [] }
                let hex = String(format: "%02x%02x%02x", Int(col.redComponent * 255), Int(col.greenComponent * 255), Int(col.blueComponent * 255))
                return ["\(sp.isVertical ? "vertical" : "horizontal") \(hex) layer=\(sp.layer?.backgroundColor?.components?.prefix(3).map { String(format: "%02x", Int($0 * 255)) }.joined() ?? "-")"]
            }.joined(separator: ", ")
        }
        showPanels(c)
        await pause(0.6)
        let before = Palette.currentTheme
        for id in ["carterm-dark", "carterm-light", "solarized-dark", "dracula"] {
            let theme = TerminalTheme.builtIn.first { $0.id == id } ?? before
            Palette.update(theme: theme)
            var config = AppContext.shared.terminalConfig(AppContext.shared.settings.preferences)
            config.theme = theme
            TerminalEngine.shared.apply(config: config)
            c.window?.appearance = Palette.current.appearance
            await pause(0.3)
            let rep = await picture(w, "theme-\(id)")
            let want = Palette.current.separator.usingColorSpace(.sRGB)!
            log("\(id): separator \(String(format: "%02x%02x%02x", Int(want.redComponent * 255), Int(want.greenComponent * 255), Int(want.blueComponent * 255))); \(dividers(rep))")
        }
        Palette.update(theme: before)
        TerminalEngine.shared.apply(config: AppContext.shared.terminalConfig(AppContext.shared.settings.preferences))
        c.window?.appearance = nil

        // The strip: many tabs, each selected in turn, at two widths.
        for _ in 0..<13 { center.openTab(nil); await pause(0.05) }
        let bar = center.groups[0].bar
        for width in [1180.0, 700.0] {
            _ = place(c, NSSize(width: width, height: 620))
            await pause(0.4)
            var bad: [Int] = []
            for i in center.sessions.indices {
                center.select(center.sessions[i].id)
                await pause(0.2)
                guard let f = bar.tabFrameForTests(i) else { bad.append(i); continue }
                if f.hidden || f.tab.minX < f.seen.minX - 0.5 || f.tab.maxX > f.seen.maxX + 0.5 { bad.append(i) }
            }
            let shown = center.sessions.indices.filter { bar.tabFrameForTests($0)?.hidden == false }.count
            center.select(center.sessions[6].id)
            await pause(0.4)
            log("window \(Int(w.frame.width)), strip \(Int(bar.bounds.width)) pt: \(center.sessions.count) tabs of \(Int(bar.tabWidthForTests)) pt, \(shown) in view; selected ones not fully in view: \(bad); at the seventh: \(bar.overflowForTests)")
            await drag(bar, c, from: 6, by: 130)
            await picture(w, "strip-\(Int(width))")
            if width == 700 { showPanels(c) }
        }
        _ = place(c, NSSize(width: 1180, height: 620))

        // Forms: a label and its control share a baseline.
        func baselines(_ win: NSWindow) -> [String] {
            views(NSGridView.self, in: win.contentView).flatMap { g -> [String] in
                (0..<g.numberOfRows).compactMap { r -> String? in
                    guard !g.row(at: r).isHidden, g.numberOfColumns > 1, let l = g.cell(atColumnIndex: 0, rowIndex: r).contentView as? NSTextField, !l.stringValue.isEmpty,
                          var v = g.cell(atColumnIndex: 1, rowIndex: r).contentView else { return nil }
                    while let s = v as? NSStackView, let f = s.arrangedSubviews.first { v = f }
                    func base(_ v: NSView) -> CGFloat { g.convert(NSPoint(x: 0, y: v.isFlipped ? v.firstBaselineOffsetFromTop : v.bounds.height - v.firstBaselineOffsetFromTop), from: v).y }
                    let d = abs(base(l) - base(v))
                    return d > 1 ? "\(l.stringValue) \(String(format: "%.1f", d))" : nil
                }
            }
        }
        if let app = NSApp.delegate as? AppDelegate {
            app.showPreferences(nil)
            if let prefs = app.preferencesForTests, let pw = prefs.window {
                pw.orderBack(nil)
                for i in prefs.tabTitles.indices {
                    prefs.selectTab(i)
                    await pause(0.35)
                    log("settings \(prefs.tabTitles[i]): off by more than 1 pt: \(baselines(pw))")
                    await picture(pw, "settings-\(i)")
                }
                pw.close()
            }
        }
        ConnectionSheet.present(in: w) { _, _ in }
        await pause(0.8)
        if let sheet = w.attachedSheet {
            let buttons = views(NSButton.self, in: sheet.contentView).filter { [L("取消"), L("连接")].contains($0.title) }
                .map { "\($0.title) \(Int($0.convert($0.bounds, to: nil).minX))…\(Int($0.convert($0.bounds, to: nil).maxX))" }
            log("sheet \(Int(sheet.frame.width)) pt wide: \(buttons); off by more than 1 pt: \(baselines(sheet))")
            await picture(sheet, "sheet")
            w.endSheet(sheet)
        }
        log("done")
    }
}
#endif
