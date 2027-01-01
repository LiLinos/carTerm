#if DEBUG
import AppKit
import SessionCore
import SSHControl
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
        "pick": pick,
        "settingsFiles": settingsFiles,
        "keep": keep,
        "background": background,
        "onServer": onServer,
        "tmuxStatus": tmuxStatus,
        "handoffCard": handoffCard,
        "agents": agents,
        "agentWork": agentWork,
        "agentSetup": agentSetup,
        "agentAsks": agentAsks,
        "scripts": scripts,
        "handoff": handoff,
        "waiting": waiting,
        "closing": closing,
        "strip": strip,
        "workspaces": workspaces,
        "workspacesDefault": workspacesDefault,
        "workspacesTmux": workspacesTmux,
        "workspacesLook": workspacesLook,
        "lines": lines,
        "menus": menus,
        "look": look,
        "design": design,
        "segments": segments,
        "ports": ports,
        "promptWidth": promptWidth,
        "blocks": blocks,
        "motion": motion,
        "filesWidth": filesWidth,
        "cleared": cleared,
        "clicks": clicks,
        "links": links,
        "smallThings": smallThings,
        "tabNames": tabNames,
        "scrollBar": scrollBar,
        "switches": switches,
        "fromOutside": fromOutside,
        "passwords": passwords,
        "download": download,
        "newer": newer,
        "web": web,
        "machines": machines,
        "hub": hub, "hubJoin": hubJoin, "byAddress": byAddress, "byAddressUse": byAddressUse,
        "linked": linked, "linkedLive": linkedLive, "linkedHand": linkedHand, "linkedHandLive": linkedHandLive, "linkedMachines": linkedMachines,
    ]

    /// The file list's columns against its panel, after every way the panel gets a width.
    static func filesWidth(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1400, height: 860)), center = c.centerForTests, files = c.filesForTests
        c.setZoom(nil)
        if center.active == nil { center.openTab(nil) }
        if files.view.isHidden { c.toggleFilesPanel(nil) }
        await pause(2)
        // The rows as they are drawn, before anything asks the list for its layout.
        var shot = 0
        func say(_ s: String) async {
            await pause(0.4)
            let drawn = files.drawnRowForTests
            shot += 1
            await picture(w, "files-\(String(format: "%02d", shot))")
            let x = files.columnFitForTests
            func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
            for t in tables(files.view) + tables(c.sessionsForTests.view) + tables(center.dock.view) where !t.isHiddenOrHasHiddenAncestor && !(t is NSOutlineView) {
                let clip = Int(t.enclosingScrollView?.contentView.bounds.width ?? 0), columns = Int(t.tableColumns.filter { !$0.isHidden }.reduce(0) { $0 + $1.width + t.intercellSpacing.width })
                if abs(clip - columns) > 6 || abs(clip - Int(t.frame.width)) > 1 { log("  \(type(of: t.delegate as Any)) list \(clip) table \(Int(t.frame.width)) columns \(columns)") }
            }
            log("\(shot) \(s): panel \(Int(files.view.frame.width)) list \(x.clip) drawn \(drawn) past the edge \(x.overflow) \(x.shown)")
        }
        if UserDefaults.standard.bool(forKey: "selfTestMouse") { files.useLegacyScrollerForTests() }
        center.active?.surfaceForTests?.typeText("cd /usr/lib", pressReturn: true)
        await pause(1.5)
        // A tree opened level by level, down to names wider than the panel.
        let deep = NSTemporaryDirectory() + "carterm-widths"
        var at = deep
        for d in ["src", "main", "java", "com", "example", "a-rather-long-package-name", "implementation"] { at += "/" + d }
        try? FileManager.default.createDirectory(atPath: at, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: at + "/AbstractSingletonProxyFactoryBeanConfigurationTest.java", contents: Data())
        defer { try? FileManager.default.removeItem(atPath: deep) }
        c.setFilesPanelWidthForTests(300)
        center.active?.surfaceForTests?.typeText("cd " + deep, pressReturn: true)
        await pause(1.5)
        await say("closed")
        for i in 1...7 { files.expandLastFolderForTests(); await pause(0.2); if i % 2 == 1 { await say("opened to \(i)") } }
        files.collapseFirstFolderForTests(); await say("closed again")
        if UserDefaults.standard.bool(forKey: "selfTestTree") { log("done"); return }
        await say("start")
        c.setFilesPanelWidthForTests(420); await say("420 wide")
        c.toggleFilesPanel(nil); c.toggleFilesPanel(nil); await say("hidden and back")
        c.toggleZoom(nil); await pause(0.3); c.toggleFilesPanel(nil); await say("over the terminal")
        c.zoomFilesPanel(nil); await say("over all of it")
        c.zoomFilesPanel(nil); await say("its side again")
        c.toggleFilesPanel(nil); await pause(0.2); c.toggleZoom(nil); await say("beside the terminal")
        c.setZoom(.files); await say("the window's"); c.setZoom(nil); await say("beside again")
        w.setContentSize(NSSize(width: 760, height: 860)); await say("a narrow window")
        w.setContentSize(NSSize(width: 1400, height: 860)); await say("a wide one")
        files.setShowingGit(true); c.setFilesPanelWidthForTests(260); await pause(0.2); files.setShowingGit(false); await say("another width while Git showed")
        center.active?.surfaceForTests?.typeText("cd " + (UserDefaults.standard.string(forKey: "selfTestRepository") ?? "~"), pressReturn: true)
        await pause(1.5)
        files.setShowingGit(true); await pause(1.5); await say("Git")
        for i in 1...3 { c.toggleFilesPanel(nil); c.toggleSessionsPanel(nil); await pause(0.1); c.toggleFilesPanel(nil); c.toggleSessionsPanel(nil); await say("Git, away and back \(i)") }
        c.setZoom(.terminal); await pause(0.2); c.toggleGitPane(nil); await say("Git over the terminal"); c.zoomFilesPanel(nil); await say("over all of it"); c.zoomFilesPanel(nil); await say("its side again")
        c.setZoom(nil); await say("Git beside the terminal")
        files.setShowingGit(false); await say("files again")
        log("done")
    }

    /// Commands in the left column, and the line of the command above a long output (§4.9).
    static func blocks(_ c: MainWindowController) async {
        place(c, NSSize(width: 1200, height: 760))
        c.setZoom(UserDefaults.standard.bool(forKey: "selfTestFocus") ? .terminal : nil)
        if c.centerForTests.active == nil { c.centerForTests.openTab(nil) }
        await pause(2.5)
        guard let tab = c.centerForTests.active, let s = tab.surfaceForTests else { log("FAILED: no tab"); return }
        func run(_ t: String, _ wait: Double = 0.5) async { s.typeText(t, pressReturn: false); await pause(0.15); s.typeText("", pressReturn: true); await pause(wait) }
        await run("echo one; echo two")
        log("one: \(tab.marksForTests)")
        await run("ls /no/such/directory")
        log("two: \(tab.marksForTests)")
        await run("cd /usr/lib")
        await run("ls -l /usr/bin; (exit 2)", 0.8)
        // Sent at once with its Return.
        s.typeText("ls -l /usr/lib /usr/share", pressReturn: true); await pause(0.8)
        await run("cd ~")
        let w = c.window!
        func bar(_ what: String) async { await pause(0.3); _ = await picture(w, "blocks-\(what)"); log("\(what): bar \(tab.commandBarForTests); \(tab.marksForTests)") }
        await bar("end")
        s.runBindingAction("scroll_page_lines:-60"); await bar("second")
        let at = s.position!
        s.runBindingAction("scroll_to_row:\(at.top - 400)"); await bar("first")
        tab.quickPick(nil); log("picking: bar \(tab.commandBarForTests)"); tab.quickPick(nil); log("picked: bar \(tab.commandBarForTests)")
        tab.previousFailure(nil); await bar("failure")
        tab.previousFailure(nil); await bar("failure-before")
        tab.previousFailure(nil); await bar("none")
        s.runBindingAction("scroll_to_top"); await bar("top")
        // The numbers of commands: what each printed.
        for (row, m) in tab.commandRowsForTests { tab.clickCommandForTests(row); await pause(0.1); log("clicked \(m): \((s.selectedTextForTests ?? "-").split(separator: "\n").count) lines “\((s.selectedTextForTests ?? "-").prefix(24))…”"); if row == 0 { _ = await picture(w, "blocks-selected") } }
        // The mouse finds the number of a command and nothing else in the column; then the bar.
        let content = w.contentView!, v = tab.view, m = s.rowMetrics
        func press(_ x: CGFloat, row: Int) -> String {
            let p = v.convert(NSPoint(x: x, y: v.isFlipped ? 2 + m.top + (CGFloat(row) + 0.5) * m.cellHeight : v.bounds.height - 2 - m.top - (CGFloat(row) + 0.5) * m.cellHeight), to: nil)
            guard let hit = content.superview?.hitTest(p) else { return "nothing" }
            if hit is LineGutterView || hit is CommandLineBar, let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { hit.mouseDown(with: e) }
            return "\(type(of: hit))"
        }
        log("mouse: command \(press(60, row: 0)), \((s.selectedTextForTests ?? "-").count) selected; other line \(press(60, row: 1)); terminal \(press(300, row: 0))")
        s.runBindingAction("scroll_to_row:300"); await pause(0.3)
        log("on the bar: \(press(300, row: 0)), then at row \(s.position?.top ?? -1), bar \(tab.commandBarForTests)")
        // In the middle of a command that runs.
        s.runBindingAction("scroll_to_bottom")
        await run("seq 300; sleep 4", 0.6)
        s.runBindingAction("scroll_page_lines:-40"); await bar("running")
        log("done")
    }

    /// How each change of the layout arrives on screen: the window filmed from outside the main
    /// thread, and every frame that differs from the one before, with how much of the terminal,
    /// of the time column and of the rest it changes.
    static func motion(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1400, height: 860)), center = c.centerForTests
        c.setZoom(nil)
        if center.active == nil { center.openTab(nil) }
        if center.dock.view.isHidden { center.setDockHidden(false) }
        center.showDock(.history)
        await pause(2.5)
        guard let s = center.active?.surfaceForTests else { log("no terminal"); return }
        s.typeText("ls -la /usr/bin | head -300", pressReturn: true)
        await pause(1)
        func wanted(_ name: String) -> Bool { UserDefaults.standard.string(forKey: "selfTestOnly").map { $0.split(separator: ",").contains { $0 == name } } ?? true }
        func film(_ name: String, _ seconds: Double = 0.9, _ act: () async -> Void) async {
            guard wanted(name) else { return }
            let f = Film(window: UInt32(w.windowNumber))
            f.start()
            await pause(0.15)
            let t = f.now
            await act()
            let took = f.now - t
            await pause(seconds)
            f.stop()
            // Where the terminal is by now.
            guard let v = center.active?.surfaceForTests?.view, let content = w.contentView else { return }
            var r = content.convert(v.bounds, from: v)
            if !content.isFlipped { r.origin.y = content.bounds.height - r.maxY }
            log("\(name): \(f.count) frames, the call took \(Int(took * 1000)) ms\n" + f.report(terminal: r, size: content.bounds.size, from: t, name: name))
        }
        await film("focus-on") { c.toggleZoom(nil) }
        await film("files-over") { c.toggleFilesPanel(nil) }
        await film("files-away") { c.toggleFilesPanel(nil) }
        if wanted("palette") {
            c.showCommandPalette(nil)
            var seen: [String] = []
            for _ in 0..<12 { seen.append(String(format: "%.2f", CommandPalette.shared.alphaForTests ?? -1)); await pause(0.012) }
            log("palette: alpha \(seen.joined(separator: " "))")
            CommandPalette.shared.close()
        }
        await film("dock-over") { c.toggleBottomDock(nil) }
        await film("dock-away") { c.toggleBottomDock(nil) }
        if wanted("turn-round") {
            // Pressed again before it is out, and other ways it can be interrupted.
            func at(_ what: String) { log("  \(what): peek \(c.peek.map { "\($0)" } ?? "-"), files \(c.filesForTests.view.superview.map { "\(type(of: $0))" } ?? "-") hidden \(c.filesForTests.view.isHidden), keyboard \((w.firstResponder).map { "\(type(of: $0))" } ?? "-")") }
            await film("turn-round") { c.toggleFilesPanel(nil); await pause(0.25); c.toggleFilesPanel(nil); at("away"); await pause(0.05); c.toggleFilesPanel(nil); at("again") }
            c.toggleFilesPanel(nil); await pause(0.03); c.toggleSessionsPanel(nil); at("another one"); await pause(0.3); at("then")
            c.toggleSessionsPanel(nil); await pause(0.03); c.toggleZoom(nil); at("out of focus mode"); await pause(0.3); at("then")
            c.toggleZoom(nil); await pause(0.3)
        }
        await film("focus-off") { c.toggleZoom(nil) }
        await film("dock-hide") { c.toggleBottomDock(nil) }
        await film("dock-show") { c.toggleBottomDock(nil) }
        await film("files-hide") { c.toggleFilesPanel(nil) }
        await film("files-show") { c.toggleFilesPanel(nil) }
        await film("drag", 0.5) {
            for i in 0...60 { c.setFilesPanelWidthForTests(252 + 6 * CGFloat(i < 30 ? i : 60 - i)); await pause(0.016) }
        }
        await film("find") { center.active?.terminalFind(nil) }
        w.makeFirstResponder(s.view)
        await film("scroll", 0.4) {
            for i in 0..<45 {
                guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(i < 30 ? 24 : 8), wheel2: 0, wheel3: 0) else { return }
                if let n = NSEvent(cgEvent: e) { s.view.scrollWheel(with: n) }
                await pause(0.016)
            }
        }
        await film("new-tab", 1.2) { center.openTab(nil) }
        await film("other-tab") { if let f = center.sessions.first { center.select(f.id) } }
        log("done")
    }

    /// One window's pictures, as fast as they can be had, small and grey.
    private final class Film: @unchecked Sendable {
        static let width = 700
        private let window: UInt32
        private let t0 = ProcessInfo.processInfo.systemUptime
        private var frames: [(t: Double, h: Int, px: [UInt8])] = []
        private var running = true
        private let lock = NSLock(), ended = DispatchSemaphore(value: 0)
        init(window: UInt32) { self.window = window }
        var now: Double { ProcessInfo.processInfo.systemUptime - t0 }
        var count: Int { lock.withLock { frames.count } }

        func start() {
            typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
            let create = unsafeBitCast(f, to: Create.self)
            let t = Thread { [self] in
                while lock.withLock({ running }) {
                    let at = now
                    // .boundsIgnoreFraming | .nominalResolution
                    if let i = create(.null, 1 << 3, window, 1 | 1 << 4)?.takeRetainedValue() {
                        let h = Self.width * i.height / i.width
                        var px = [UInt8](repeating: 0, count: Self.width * h)
                        px.withUnsafeMutableBytes { b in
                            let g = CGContext(data: b.baseAddress, width: Self.width, height: h, bitsPerComponent: 8, bytesPerRow: Self.width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                            g?.interpolationQuality = .low
                            g?.draw(i, in: CGRect(x: 0, y: 0, width: Self.width, height: h))
                        }
                        // Now and then the window server hands out an empty picture.
                        if px.contains(where: { $0 != 0 }) { lock.withLock { frames.append((at, h, px)) } }
                    }
                    let rest = 1.0 / 60 - (now - at)
                    if rest > 0 { Thread.sleep(forTimeInterval: rest) }
                }
                ended.signal()
            }
            t.qualityOfService = .userInitiated
            t.start()
        }
        func stop() { lock.withLock { running = false }; ended.wait() }

        func report(terminal r: CGRect, size: CGSize, from t: Double, name: String) -> String {
            let k = CGFloat(Self.width) / size.width
            let x0 = Int(r.minX * k), x1 = Int(r.maxX * k), y0 = Int(r.minY * k), y1 = Int(r.maxY * k), g0 = x0 - Int(100 * k)
            var out: [String] = []
            for (a, b) in zip(frames, frames.dropFirst()) where a.h == b.h && a.px != b.px {
                var n = (terminal: 0, column: 0, rest: 0)
                for y in 0..<b.h { for x in 0..<Self.width {
                    let i = y * Self.width + x
                    guard abs(Int(a.px[i]) - Int(b.px[i])) > 10 else { continue }
                    if y >= y0, y < y1, x >= x0, x < x1 { n.terminal += 1 }
                    else if y >= y0, y < y1, x >= g0, x < x0 { n.column += 1 } else { n.rest += 1 }
                } }
                guard n.terminal + n.column + n.rest > 12 else { continue }
                out.append("  \(Int((b.t - t) * 1000)) ms: terminal \(n.terminal) column \(n.column) rest \(n.rest)")
                if let dir = UserDefaults.standard.string(forKey: "selfTestPictures"), out.count <= 12 {
                    var px = b.px
                    px.withUnsafeMutableBytes { p in
                        let g = CGContext(data: p.baseAddress, width: Self.width, height: b.h, bitsPerComponent: 8, bytesPerRow: Self.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                        guard let i = g?.makeImage() else { return }
                        try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?
                            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("motion-\(name)-\(String(format: "%02d", out.count)).png"))
                    }
                }
            }
            if name == "drag" || name == "scroll" {
                // One continuous movement: how long each picture of the terminal stood.
                var shown: [Double] = []
                for (a, b) in zip(frames, frames.dropFirst()) where a.h == b.h && a.px != b.px {
                    // The blinking cursor alone is no movement.
                    let n = (y0..<y1).reduce(0) { n, y in n + (x0..<(x0 + (x1 - x0) / 2)).count { abs(Int(a.px[y * Self.width + $0]) - Int(b.px[y * Self.width + $0])) > 10 } }
                    if n > 100 { shown.append(b.t) }
                }
                let gaps = zip(shown, shown.dropFirst()).map { Int(($1 - $0) * 1000) }.sorted()
                return "  \(shown.count) pictures, each stood \(gaps.isEmpty ? 0 : gaps[gaps.count / 2]) ms in the middle, \(gaps.last ?? 0) ms at most"
            }
            return out.isEmpty ? "  nothing changed" : out.joined(separator: "\n")
        }
    }

    /// Width changes at a prompt (§4.4), in a tab and in the dock's local shell: none may
    /// leave a copy of the prompt behind. The demo home has a prompt as wide as the terminal
    /// (powerlevel10k, two rows); `-demoIntegration YES` marks it. `-selfTestPhase leave`, then
    /// `back`: the same after an update, with the shells of before (§20); `-selfTestWidth`:
    /// the window comes back another size.
    static func promptWidth(_ c: MainWindowController) async {
        let phase = UserDefaults.standard.string(forKey: "selfTestPhase"), asked = UserDefaults.standard.double(forKey: "selfTestWidth")
        let w = place(c, NSSize(width: phase == "back" && asked > 0 ? asked : 1300, height: 860)), center = c.centerForTests
        if phase == "back" { log("shells of before: \([center.active?.surfaceForTests, center.dock.shellForTests.surfaceForTests].map { $0?.isAdoptedForTests == true })") }
        c.setZoom(nil)
        if center.active == nil { center.openTab(nil) }
        center.showDock(.localShell)
        await pause(3.5)
        guard let tab = center.active?.surfaceForTests, let dock = center.dock.shellForTests.surfaceForTests else { log("no terminals"); return }
        let both = [("tab", tab), ("dock", dock)]
        func say(_ s: String, full: Bool = false) {
            for (name, t) in both {
                let lines = (t.visibleTextForTests ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
                log("\(s): \(name) \(t.gridSize.cols)x\(t.gridSize.rows) firsts \(lines.filter { $0.contains("╭") }.count) lasts \(lines.filter { $0.contains("╰") }.count) lines \(lines.count)")
                if full { log("  " + lines.map { String($0.prefix(150)) }.joined(separator: "\n  ")) }
            }
        }
        func resize(_ widths: [CGFloat], every s: Double) async {
            for x in widths { w.setContentSize(NSSize(width: x, height: 860)); await pause(s) }
            await pause(0.8)
        }
        let narrower = Array(stride(from: CGFloat(1300), through: 800, by: -10)), wider = Array(narrower.reversed())
        say("before", full: true)
        log("column: \(center.active?.gutterForTests ?? "-")")
        await picture(w, "prompt-0")
        if phase == "leave" {
            if UserDefaults.standard.bool(forKey: "selfTestCrash") { await pause(1); log("killed"); kill(getpid(), SIGKILL) }
            // `-selfTestTyped`: what the shells have run, or are at, by then; nothing: a first prompt.
            let typed = UserDefaults.standard.string(forKey: "selfTestTyped") ?? ""
            if !typed.isEmpty { for (_, t) in both { t.typeText(typed, pressReturn: true) } }
            await pause(0.6)
            await resize([1200], every: 0); await resize([1300], every: 0)
            say("told to go", full: true)
            log("rows \(both.map { $0.1.marksForTests.promptRows })")
            kill(getpid(), SIGTERM)
            await pause(8)
        }
        if phase == "back", UserDefaults.standard.string(forKey: "selfTestTyped")?.contains("sleep") == true {
            for (_, t) in both { t.typeText("\u{3}") }
            await pause(0.6); say("the program ended", full: true)
        }
        await resize([800], every: 0); say("one step narrower", full: true)
        await picture(w, "prompt-step")
        log("column: \(center.active?.gutterForTests ?? "-")")
        await resize([1300], every: 0); say("one step wider")
        await resize(narrower, every: 0.016); say("dragged narrower", full: true)
        await picture(w, "prompt-1")
        await resize(wider, every: 0.016); say("dragged wider")
        log("column: \(center.active?.gutterForTests ?? "-")")
        await picture(w, "prompt-3")
        for (_, t) in both { t.typeText("echo one; echo two", pressReturn: true) }
        await pause(0.6); say("after a command", full: true)
        await resize(narrower, every: 0.016); say("dragged narrower")
        await resize(wider, every: 0.016); say("dragged wider", full: true)
        for (_, t) in both { t.typeText("ls -la /usr/bin | head -60", pressReturn: true) }
        await pause(0.6)
        await resize(narrower + wider + narrower, every: 0.016); say("full screen, dragged thrice", full: true)
        log("column: \(center.active?.gutterForTests ?? "-")")
        await picture(w, "prompt-2")
        log("done")
    }

    /// The port page (§5.7) on made-up servers: what its lines say, everything by keyboard
    /// and by button, its form, at three widths and in both themes.
    static func ports(_ c: MainWindowController) async {
        final class Runner: SSHRunner, @unchecked Sendable {
            var refuse = "", listens = ""
            func run(_ a: [String]) async -> SSHRunResult {
                if a.contains(where: { $0.contains("ss -Hltnp") }) { return SSHRunResult(status: 0, stdout: listens) }
                if a.contains("forward"), !refuse.isEmpty, a.contains(where: { $0.contains(refuse) }) {
                    return SSHRunResult(status: 255, stderr: "mux_client_forward: forwarding request failed: Port forwarding failed\r\n")
                }
                return SSHRunResult(status: 0)
            }
        }
        let w = place(c, NSSize(width: 1300, height: 760)), center = c.centerForTests, page = center.dock.forwards
        let runner = Runner(), store = AppContext.shared.settings
        func l(_ a: String, _ p: Int, _ name: String?) -> String { "LISTEN 0 511 \(a):\(p) 0.0.0.0:*" + (name.map { " users:((\"\($0)\",pid=9,fd=20))" } ?? "") }
        runner.listens = [l("0.0.0.0", 22, "sshd"), l("[::]", 22, "sshd"), l("127.0.0.53%lo", 53, nil), l("127.0.0.1", 45173, "node"), l("[::1]", 45173, "node"),
                          l("0.0.0.0", 45432, "postgres"), l("*", 48888, "jupyter-lab-with-a-long-process-name"), l("100.95.104.32", 48384, "syncthing"),
                          l("0.0.0.0", 49000, nil)].joined(separator: "\n")
        guard let t = try? SSHTarget("web-02") else { return }
        let conn = HostConnection(target: t, controlPath: "/nowhere/%C", runner: runner)
        store.setHostSettings(HostSettings(forwards: [SavedForward(.local(46006, 46006)), SavedForward(PortForward(kind: .dynamic, listenPort: 41080), autoStart: true),
                                                      SavedForward(PortForward(kind: .remote, listenPort: 49001, host: "localhost", hostPort: 3000))]), for: "web-02")
        let m = PortForwards(target: t, controlPath: "/nowhere/%C", runner: runner, store: store, connection: conn)
        var opened: [String] = []
        page.openedForTests = { opened.append($0.absoluteString) }
        if center.active == nil { center.openTab(nil) }
        c.setZoom(nil)
        await pause(1)
        center.showDock(.forwards)
        await pause(0.3)
        log("a local tab: page has the keyboard \((w.firstResponder as? NSView)?.isDescendant(of: page) == true)")
        page.bind(m, isLocal: false)
        await pause(0.2)
        log("not connected: \(page.noteForTests)")
        conn.send(.checkSucceeded)
        center.showDock(.forwards)
        page.setVisible(true)
        await pause(0.4)
        func field(_ s: String) {
            w.makeFirstResponder(page.fieldForTests)
            page.fieldForTests.currentEditor()?.string = ""
            (page.fieldForTests.currentEditor() as? NSTextView)?.insertText(s, replacementRange: NSRange(location: 0, length: 0))
        }
        func key(_ code: UInt16, _ text: String, _ mods: NSEvent.ModifierFlags = []) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                     context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            if mods.contains(.command) { log("⌘\(text) taken: \(w.performKeyEquivalent(with: e))") } else { w.sendEvent(e) }
        }
        func say(_ s: String) { log(s + "\n    " + page.linesForTests.joined(separator: "\n    ")) }
        say("connected (\(page.noteForTests)):")
        await picture(w, "ports-1")
        field("45173"); say("typed 45173:")
        key(36, "\r"); await pause(0.2); say("Return:")
        log("typed text left: '\(page.fieldForTests.stringValue)'; keyboard still in the field: \(page.fieldForTests.currentEditor() === w.firstResponder)")
        page.pasteboard = NSPasteboard(name: NSPasteboard.Name("carterm-test"))
        key(8, "c", .command); log("copied: \(page.pasteboard.string(forType: .string) ?? "-"); note: \(page.noteForTests)")
        key(36, "\r"); await pause(0.1); log("Return again opens: \(opened)")
        field("45173"); key(36, "\r"); await pause(0.2); log("45173 a second time: opened \(opened.count), forwards \(m.items.map(\.forward.text))")
        field("48"); say("typed 48:")
        field("post"); say("typed post:"); key(36, "\r"); await pause(0.2)
        runner.refuse = "45999"
        field("db:45999"); say("typed db:45999:"); await picture(w, "ports-2")
        key(36, "\r"); await pause(0.2); say("refused by ssh:")
        await picture(w, "ports-3")
        // The list by keyboard: down, stop, up again.
        page.tableForTests.deselectAll(nil)
        key(125, "\u{F701}"); key(51, "\u{7f}")
        if let i = page.rowsForTests.firstIndex(where: { $0.item?.forward.hostPort == 45173 }) {
            page.tableForTests.selectRowIndexes([i], byExtendingSelection: false)
            key(51, "\u{7f}"); await pause(0.2); say("⌫ on 45173 (keyboard in the list: \(w.firstResponder === page.tableForTests)):")
            page.pressForTests("启动", row: i); await pause(0.2)                    // l10n: ignore
            log("its button starts it: \(m.items.first { $0.forward.hostPort == 45173 }?.state == .running)")
        }
        page.tableForTests.selectRowIndexes([0], byExtendingSelection: false)
        key(126, "\u{F700}"); log("↑ on the first line: in the field \(page.fieldForTests.currentEditor() === w.firstResponder)")
        key(53, "\u{1b}"); await pause(0.1); log("Esc: in the terminal \((w.firstResponder as? NSView).map(TerminalEngine.isTerminal) == true)")
        for width in [900, 680] as [CGFloat] {
            w.setContentSize(NSSize(width: width, height: 700)); await pause(0.2); await picture(w, "ports-\(Int(width))")
            log("window \(Int(width)): dock \(Int(center.dock.view.frame.width)), page \(Int(page.frame.width)) in \(Int(page.superview?.frame.width ?? 0)), list \(Int(page.tableForTests.superview?.frame.width ?? 0)), line \(Int(page.tableForTests.tableColumns[0].width)) of \(Int(page.tableForTests.frame.width)); the split shows \(Int(center.dock.view.superview?.frame.width ?? 0)), centre \(Int(center.view.frame.width)) at \(Int(center.view.convert(center.view.bounds, to: nil).maxX))")
        }
        w.setContentSize(NSSize(width: 1300, height: 760))
        // The menu of a line: what it offers, and what two of its items do.
        func index(_ port: Int) -> Int { page.rowsForTests.firstIndex { $0.destination?.port == port } ?? -1 }
        func choose(_ title: String, _ port: Int) {
            let menu = page.menuForTests(row: index(port))
            guard let i = menu.items.firstIndex(where: { $0.title == title }) else { log("no \(title)"); return }
            menu.performActionForItem(at: i)
        }
        for port in [45432, 45999, 48888] { log("menu of \(port): \(page.menuForTests(row: index(port)).items.map { $0.isSeparatorItem ? "-" : $0.title })") }
        choose(L("连接后自动启动"), 45432); choose(L("删除"), 45999); await pause(0.3)              // l10n: ignore
        log("45432 starts by itself: \(m.items.first { $0.forward.hostPort == 45432 }?.autoStart == true); 45999 gone: \(index(45999) < 0)")
        choose(L("转发并打开"), 48888); await pause(0.3)                                          // l10n: ignore
        log("forward and open: \(opened.last ?? "-")")
        // The form: a target that cannot be, then a good one with the port left to carTerm.
        page.newForwardForTests(); await pause(0.5)
        func fields(_ v: NSView) -> [NSTextField] { v.subviews.flatMap { (($0 as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + fields($0) } }
        func press(_ title: String) { if let v = w.attachedSheet?.contentView { buttons(v).first { $0.title == title }?.performClick(nil) } }
        func buttons(_ v: NSView) -> [NSButton] { v.subviews.flatMap { (($0 as? NSButton).map { [$0] } ?? []) + buttons($0) } }
        func fill(_ host: String, _ port: String) {
            guard let v = w.attachedSheet?.contentView else { log("no form"); return }
            let f = fields(v)
            f.first { $0.stringValue == "localhost" || $0.stringValue.contains(";") }?.stringValue = host
            f.first { $0.placeholderString == L("例如 3000") }?.stringValue = port        // l10n: ignore
        }
        if let v = w.attachedSheet?.contentView, let dir = UserDefaults.standard.string(forKey: "selfTestPictures"), let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)       // a sheet of a window at the back has no picture of its own
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ports-form.png"))
        }
        fill("a;b", "80"); press(L("启动")); await pause(0.6)                               // l10n: ignore
        log("a bad address: the form is \(w.attachedSheet == nil ? "gone" : "back"), it holds \(w.attachedSheet?.contentView.map { fields($0).map(\.stringValue) } ?? [])")
        fill("cache", "46379"); press(L("启动")); await pause(0.6)                          // l10n: ignore
        log("then: form \(w.attachedSheet == nil ? "gone" : "still there"), last \(m.items.last.map { "\($0.forward.text) \($0.state)" } ?? "-")")
        var p = store.preferences; let theme = p.themeID
        p.themeID = "carterm-light"; AppContext.shared.updatePreferences(p); await pause(0.4); await picture(w, "ports-light")
        p.themeID = theme; AppContext.shared.updatePreferences(p)
        c.setZoom(.terminal); await pause(0.2); c.showForwards(nil); await pause(0.4)
        log("over a maximised terminal: in the field \(page.fieldForTests.currentEditor() === w.firstResponder)")
        await picture(w, "ports-focus")
        _ = c.endsPeek(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        await pause(0.2); log("Esc: panel \(c.peek == nil ? "away" : "still there"), in the terminal \((w.firstResponder as? NSView).map(TerminalEngine.isTerminal) == true)")
        conn.send(.checkFailed); await pause(0.1); c.setZoom(nil); page.setVisible(true); await pause(0.3)
        say("connection lost (\(page.noteForTests)):")
        page.bind(nil, isLocal: true)
    }

    /// The settings as text files (§16.4): written, followed live however they are changed,
    /// a broken one, and (with `-selfTestPhase launch`) found when the app starts.
    static func settingsFiles(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1300, height: 760))
        let ctx = AppContext.shared, files = SettingsFiles.shared, center = c.centerForTests
        guard let home = DemoMode.home, files.folder.path.hasPrefix(home) else { log("not the demo's folder: stopped"); return }
        let settings = files.folder.appendingPathComponent("settings.json"), hosts = files.folder.appendingPathComponent("hosts.json")
        func text(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "none" }
        func oneLine(_ s: String) -> String { s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") }
        /// How long until `done`.
        func wait(_ done: () -> Bool) async -> String {
            let t0 = ContinuousClock.now
            while !done() { if ContinuousClock.now - t0 > .seconds(3) { return "never" }; await pause(0.01) }
            return "after \(Int((ContinuousClock.now - t0) / .milliseconds(1))) ms"
        }
        var p: AppPreferences { ctx.settings.preferences }
        func preferencesWindow() async -> PreferencesWindowController {
            let pw = PreferencesWindowController()
            pw.window?.orderBack(nil)
            await pause(0.3)
            return pw
        }
        if UserDefaults.standard.string(forKey: "selfTestPhase") == "launch" {
            log("found at launch: on \(files.isOn), theme \(p.themeID), size \(p.fontSize), hosts \(ctx.settings.savedHosts.map(\.name)), bookmarks \(ctx.settings.bookmarks(for: SettingsStore.localBookmarksKey)), problems \(files.problems)")
            log("quick commands: \(ctx.settings.quickCommands.map(\.name)); this Mac's own were added to the file: \(text(settings).contains("df -h"))")
            log("menu: ⌃⌘Y is \(NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == "y" && $0.keyEquivalentModifierMask == [.command, .control] }?.title ?? "nothing")")
            files.setOn(false)
            return
        }
        log("before: on \(files.isOn), there \(FileManager.default.fileExists(atPath: files.folder.path))")
        let off = await preferencesWindow()
        await picture(off.window!, "settings-files-off")
        off.close()
        files.setOn(true)
        log("settings.json: \(oneLine(text(settings)))")
        log("hosts.json: \(oneLine(text(hosts)))")
        let on = await preferencesWindow()
        await picture(on.window!, "settings-files-on")
        // Set in the app.
        var q = p
        q.useRsync = false
        ctx.updatePreferences(q)
        log("set in the app: in the file \(await wait { text(settings).contains("useRsync") })")
        // In place, as `>` and some editors do; with a comment.
        try? Data(text(settings).replacingOccurrences(of: "\"useRsync\": false", with: "\"useRsync\": false, // slow disk\n  \"fontSize\": 17").utf8).write(to: settings)
        log("written in place: in effect \(await wait { p.fontSize == 17 }), status “\(center.statusTextForTests)”")
        // Replaced, as vim and git do; through a link into a repository.
        let repo = URL(fileURLWithPath: home).appendingPathComponent("dotfiles")
        try? FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let real = repo.appendingPathComponent("carterm.json")
        try? FileManager.default.removeItem(at: real)
        try? FileManager.default.moveItem(at: settings, to: real)
        try? FileManager.default.createSymbolicLink(at: settings, withDestinationURL: real)
        await pause(0.6)
        let before = Palette.current.isDark
        try? FileManager.default.removeItem(at: real)
        try? Data("{ \"theme\": \"carterm-light\", \"useRsync\": false, // slow disk\n  \"shortcuts\": { \"newLocalTab\": \"ctrl+cmd+y\", \"fly\": \"cmd+y\" } }".utf8).write(to: real)
        log("replaced behind a link: in effect \(await wait { p.themeID == "carterm-light" }); dark \(before) → \(Palette.current.isDark), size \(p.fontSize), status “\(center.statusTextForTests)”")
        await picture(on.window!, "settings-files-unknown")
        q = p
        q.gitMarks = false
        ctx.updatePreferences(q)
        log("set in the app: in the repository \(await wait { text(real).contains("gitMarks") }); still a link \((try? FileManager.default.destinationOfSymbolicLink(atPath: settings.path)) != nil), comment kept \(text(real).contains("// slow disk")), the unknown one kept \(text(real).contains("fly"))")
        // A new connection, from the file and from the app.
        try? Data("{\n  \"web-09\": {\n    \"hostName\": \"10.0.9.9\",\n    \"color\": \"red\"\n  }\n}\n".utf8).write(to: hosts, options: .atomic)
        log("a connection in the file: in the app \(await wait { ctx.settings.savedHosts.map(\.name) == ["web-09"] }), colour \(ctx.settings.hostSettings(for: "web-09").color?.rawValue ?? "none")")
        ctx.settings.addBookmark("/srv/shop", name: "店", for: "web-09")        // l10n: ignore
        log("a bookmark in the app: in the file \(await wait { text(hosts).contains("/srv/shop") }): \(oneLine(text(hosts)))")
        // Broken.
        let good = text(hosts)
        try? Data(good.replacingOccurrences(of: "\"10.0.9.9\",", with: "\"10.0.9.9\"").utf8).write(to: hosts)
        log("broken: said \(await wait { !files.problems.isEmpty && files.problems.contains { $0.contains("hosts.json") } }): \(files.problems)")
        log("status “\(center.statusTextForTests)”; the connection is still there \(ctx.settings.savedHosts.count == 1)")
        await picture(on.window!, "settings-files-broken")
        await picture(w, "settings-files-window")
        files.edit()
        await pause(0.5)
        log("the edit button opens: \(center.active?.editingFile.map { ($0 as NSString).lastPathComponent } ?? "nothing")")
        await picture(w, "settings-files-edit")
        try? Data(good.utf8).write(to: hosts)
        log("right again: \(await wait { !files.problems.contains { $0.contains("hosts.json") } })")
        files.setOn(false)
        q = p
        q.fontSize = 9
        ctx.updatePreferences(q)
        await pause(0.4)
        log("off: the file is left alone \(!text(real).contains("9")), and still there \(text(real) != "none")")
        on.close()
    }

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
        w.displayIfNeeded()
        await pause(0.35)
        return snap(w.windowNumber, name)
    }
    @discardableResult
    static func snap(_ window: Int, _ name: String) -> NSBitmapImageRep? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { log("no picture call"); return nil }
        // .optionIncludingWindow; .boundsIgnoreFraming | .bestResolution
        guard let image = unsafeBitCast(f, to: Create.self)(.null, 1 << 3, UInt32(window), 1 | 1 << 3)?.takeRetainedValue() else {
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

    /// ⌘U, ⇧⌘U and the waiting tabs in the palette (§13 跳到在等你的标签).
    static func waiting(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1300, height: 760))
        let center = c.centerForTests
        guard let app = NSApp.delegate as? AppDelegate else { return }
        while center.sessions.count < 6 { center.openTab(nil, atEnd: true) }
        await pause(1.5)
        let s = center.sessions
        func name(_ x: SessionViewController?) -> String { s.firstIndex { $0 === x }.map { "tab \($0)" } ?? "-" }
        center.select(s[4].id)
        center.select(s[0].id)
        // A program's own reports (OSC 7501), as Claude Code sends them; the title says which.
        func report(_ i: Int, _ title: String, _ state: String) {
            _ = s[i].typeInTerminal("printf '\\e]2;\(title)\\a'; printf '\\e]7501;state=\(state)\\a'; sleep 60", focus: false)
        }
        report(1, "claude · 重构登录模块", "done")        // l10n: ignore
        await pause(0.4)
        report(2, "claude · api/orders 的分页", "blocked:kind=permission")        // l10n: ignore
        await pause(0.4)
        report(3, "npm run build", "error")
        report(5, "claude · migrate-db", "blocked:kind=question")
        await pause(1)
        log("states: " + s.map { "\($0.waiting.map { String($0.rank) } ?? "-")" }.joined(separator: " "))
        if let t = s[0].surfaceForTests {
            func key(_ mods: NSEvent.ModifierFlags) -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                 characters: "u", charactersIgnoringModifiers: "u", isARepeat: false, keyCode: 32)!
            }
            log("left to the menu: ⌘U \(!t.isBindingForTests(key(.command))), ⇧⌘U \(!t.isBindingForTests(key([.command, .shift])))")
        }
        CommandPalette.shared.show(in: c)
        await pause(0.3)
        log("palette: " + CommandPalette.shared.shownForTests.prefix(6).map { "\($0.title) (\($0.detail))" }.joined(separator: " | "))
        if let p = w.childWindows?.first { await picture(p, "waiting-palette") }
        CommandPalette.shared.close()
        await picture(w, "waiting-tabs")
        var way: [String] = []
        for _ in 0..<5 { app.showWaitingTab(nil); way.append(name(center.active)); await pause(0.1) }
        log("⌘U five times: \(way)")
        app.showPreviousTab(nil)
        let back = name(center.active)
        app.showPreviousTab(nil)
        log("⇧⌘U: \(back), again: \(name(center.active))")
        // From a panel that fills the window.
        c.setZoom(.files)
        app.showWaitingTab(nil)
        log("from the files panel over all: \(name(center.active)), terminal seen \(!center.view.isHiddenOrHasHiddenAncestor)")
        c.setZoom(nil)
        for x in s { _ = x.surfaceForTests?.typeText("\u{3}") }
    }

    /// A tab closed with its program, and taken back (§13 关标签不再问).
    static func closing(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1300, height: 760))
        let center = c.centerForTests
        CenterViewController.secondsToUndo = 3
        let a = center.sessions.first ?? center.openTab(nil), b = center.openTab(nil)
        center.openTab(nil)
        await pause(1.5)
        log("three at their prompts: running \(center.runningCount)")
        center.requestCloseTab(center.sessions[2].id)
        log("an idle one closed: \(center.sessions.count) tabs, status “\(center.statusTextForTests)”")
        _ = b.typeInTerminal("cd /tmp; echo $$ marker; sleep 300", focus: false)
        await pause(0.8)
        let screen = b.surfaceForTests?.visibleTextForTests ?? ""
        let shell = pid_t(screen.components(separatedBy: "\n").first { $0.hasSuffix(" marker") }?.split(separator: " ").first ?? "") ?? 0
        func alive() -> Bool { shell > 0 && kill(shell, 0) == 0 }
        log("a program in the second: running \(center.runningCount), alive \(alive())")
        center.requestCloseTab(b.id)
        log("closed: \(center.sessions.count) tabs, sheet \(w.attachedSheet != nil), in front the first \(center.active === a), alive \(alive()), status “\(center.statusTextForTests)”")
        await picture(w, "closing-notice")
        await pause(1)
        c.reopenClosedTab(nil)
        await pause(0.3)
        log("back: the same \(center.active === b) at \(center.sessions.firstIndex { $0 === b } ?? -1), alive \(alive()), screen as it was \(b.surfaceForTests?.visibleTextForTests == screen), keyboard in it \(w.firstResponder === b.surfaceForTests?.view)")
        await pause(2.5)
        log("after the time it was closed for: still there \(center.sessions.contains { $0 === b }), alive \(alive())")
        center.requestCloseTab(b.id)
        await pause(3.6)
        log("closed for good: alive \(alive())")
        c.reopenClosedTab(nil)
        await pause(1.2)
        log("opened again: new \(center.active !== b), in \(center.active?.currentDirectory ?? "-")")
        // Quitting, or the window closed, takes a closed one along.
        let d = center.active!
        _ = d.typeInTerminal("sleep 301", focus: false)
        await pause(0.6)
        center.requestCloseTab(d.id)
        center.closeAll()
        await pause(0.3)
        log("window closed right after: its program ended \(!d.isRunning)")
    }

    /// 12 % CPU, and so much memory and disk in use.
    static func load(_ mem: Double, _ disk: Int) -> ServerLoad? {
        ServerSample.parse("@load\n0.52 0.31 0.20 1/200 999\n@mem\nMemTotal: 16000000 kB\nMemAvailable: \(Int(16_000_000 * (1 - mem))) kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n@cpupercent\n12\n").map {
            var s = $0; s.diskUsedPercent = disk
            return ServerLoad(s, previous: nil, seconds: 3)
        }
    }

    /// The window's top row: the panels' buttons in its corners, what there is to say at the
    /// end of the tab strip, in focus mode as in three columns (§13 窗口顶上一行).
    static func strip(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1180, height: 740))
        let center = c.centerForTests, status = center.statusForTests
        if c.zoomed != nil { c.setZoom(nil) }
        showPanels(c)
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1)
        guard let term = center.active?.surfaceForTests else { return }
        /// Where the buttons are, and whether each is what a click there would meet.
        func places() -> String {
            c.switchesForTests.map { b in
                let r = b.convert(b.bounds, to: nil), hit = w.contentView?.superview?.hitTest(NSPoint(x: r.midX, y: r.midY))
                return "\(Int(r.midX)),\(Int(w.frame.height - r.midY))" + (hit === b ? "" : " covered by \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
            }.joined(separator: " ") + " lit \(c.switchesLitForTests.map { $0 ? "1" : "0" }.joined())"
        }
        func keys() -> String { (w.firstResponder as? NSView)?.isDescendant(of: term.view) == true ? "keyboard in the terminal" : "keyboard in \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing")" }
        func now() -> String { "\(keys()), tab \(Int(center.tabBarForTests?.tabWidthForTests ?? 0)) pt, “\(status.shownForTests)” \(Int(status.frame.width)) pt; \(places())" }
        func say() { status.updateLoad(load(0.41, 40)); status.updateForwards([]); status.updateRight("") }
        say(); await pause(0.1)
        log("a tab's tooltip: \(center.tabBarForTests?.tooltipsForTests.first ?? "none")")
        log("three columns: \(now())")
        await picture(w, "strip-columns")
        let rows = term.gridSize.rows
        c.switchesForTests[3].performClick(nil); await pause(0.6); say(); await pause(0.1)
        log("focus mode: \(now()); rows \(rows) → \(term.gridSize.rows)")
        await picture(w, "strip-focus")
        /// As the mouse would, through the app's event queue: a press outside a panel that
        /// lies over the terminal puts it away before the button hears of it.
        func click(_ b: NSButton) {
            let r = b.convert(b.bounds, to: nil)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: r.midX, y: r.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) else { continue }
                NSApp.postEvent(e, atStart: false)
            }
        }
        // Each button brings its panel over the terminal, and puts it away.
        for (i, n) in ["files", "dock", "sessions"].enumerated() {
            click(c.switchesForTests[i]); await pause(0.5)
            log("\(n) over it: \(c.peek.map { "\($0)" } ?? "none"); \(places())")
            if i == 0 { await picture(w, "strip-peek") }
            click(c.switchesForTests[i]); await pause(0.4)
            log("  again: \(c.peek.map { "\($0)" } ?? "none"), \(keys())")
        }
        c.switchesForTests[3].performClick(nil); await pause(0.4)
        status.updateRight("传输 2 个 · 3.1 MB/s"); status.updateForwards(["8080 → web-02:80", "5432"])        // l10n: ignore
        for n in [3, 5, 8] {
            while center.sessions.count < n { center.openTab(nil, atEnd: true, select: false) }
            await pause(0.4)
            status.updateLoad(load(0.95, 96)); status.updateRight("传输 2 个 · 3.1 MB/s"); status.updateForwards(["8080 → web-02:80", "5432"])        // l10n: ignore
            await pause(0.1)
            log("\(n) tabs: \(now())")
            await picture(w, "strip-\(n)-tabs")
        }
        c.say("快速选取：按字母拷贝，⇧ 加字母打开，esc 取消", for: 0.8)        // l10n: ignore
        await picture(w, "strip-notice")
        log("a notice: \(now())")
        await pause(0.8)
        // A panel that fills the window has the line in its own row.
        c.setZoom(.files); await pause(0.4)
        status.updateRight("传输 2 个 · 3.1 MB/s"); await pause(0.1)        // l10n: ignore
        log("files alone: \(now())")
        await picture(w, "strip-files")
        c.setZoom(.dock); await pause(0.4)
        status.updateRight("传输 2 个 · 3.1 MB/s"); await pause(0.1)        // l10n: ignore
        log("dock alone: \(now())")
        await picture(w, "strip-dock")
        c.setZoom(nil); await pause(0.3)
        c.toggleSessionsPanel(nil); c.splitRight(nil); await pause(0.8); say(); await pause(0.1)
        log("split, no sessions: the line is in area \(center.groupsForTests.firstIndex { $0.bar.status != nil } ?? -1) of \(center.groupsForTests.count); \(now())")
        await picture(w, "strip-split")
        c.toggleEnlarged(nil); await pause(0.4)
        log("one area alone: \(now())")
        c.toggleEnlarged(nil)
        c.toggleSessionsPanel(nil)
        w.setContentSize(NSSize(width: 700, height: 500)); await pause(0.4)
        log("a narrow window: \(now())")
        await picture(w, "strip-narrow")
    }

    /// Whole lines picked with the arrow keys (§13 按键盘选整行).
    static func lines(_ c: MainWindowController) async {
        QuickPick.board = NSPasteboard(name: .init("dev.carterm.selftest"))
        let board = QuickPick.board, w = place(c, NSSize(width: 1300, height: 760)), center = c.centerForTests
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        guard let tab = center.active, let term = tab.surfaceForTests else { log("no terminal"); return }
        c.setZoom(.terminal)
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = [], _ text: String = "\u{F700}") -> Bool {
            QuickPick.current?.keyForTests(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: w.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!) ?? false
        }
        func now() -> String { QuickPick.current?.linesForTests.map { "\($0.count): \($0.first?.prefix(40) ?? "")…\($0.last?.suffix(20) ?? "")" } ?? "-" }
        term.typeText("clear; cat \(UserDefaults.standard.string(forKey: "selfTestSample") ?? "/etc/hosts")", pressReturn: true)
        await pause(0.6)
        tab.quickPick(nil)
        _ = key(126)
        log("↑: \(now())")
        _ = key(126); _ = key(126, .shift); _ = key(126, .shift)
        log("↑ ⇧↑ ⇧↑: \(now()), status “\(center.statusTextForTests)”")
        await picture(w, "lines")
        _ = key(36, [], "\r")
        log("↩: \(board.string(forType: .string)?.components(separatedBy: "\n") ?? []), gone \(QuickPick.current == nil), “\(center.statusTextForTests)”")
        // Into the history, a cut line on the way, and the end of it.
        term.typeText("clear; printf '\\e[3J'; for i in {1..60}; do echo row $i; done; printf 'x%.0s' {1..400}; echo; seq 5", pressReturn: true)
        await pause(0.8)
        tab.quickPick(nil)
        _ = key(126)
        for _ in 0..<5 { _ = key(126, .shift) }
        log("six up: \(now().prefix(60))")
        let top = term.visibleRow(0)
        var n = 0
        let t0 = ContinuousClock.now
        for _ in 0..<80 { _ = key(126, .shift); n += 1; await pause(0.016) }
        await pause(0.2)
        log("⇧↑ held \(n) times in \(Int((ContinuousClock.now - t0) / .milliseconds(1))) ms: \(now()); view from “\(top)” to “\(term.visibleRow(0))”")
        await picture(w, "lines-history")
        _ = key(8, .command, "c")
        await pause(0.2)
        let got = board.string(forType: .string)?.components(separatedBy: "\n") ?? []
        log("⌘C: \(got.count) lines, the cut one whole \(got.contains(String(repeating: "x", count: 400))), rows in order \(got.filter { $0.hasPrefix("row") } == (1...60).map { "row \($0)" }.suffix(got.filter { $0.hasPrefix("row") }.count)); view back at “\(term.visibleRow(0))”")
        // Nothing with a letter: lines at once.
        term.typeText("clear; echo plain words", pressReturn: true); await pause(0.5)
        tab.quickPick(nil)
        log("nothing to letter: \(now()); esc \(key(53, [], "\u{1b}")), gone \(QuickPick.current == nil)")
    }

    /// The 会话 menu for a local tab, and an address typed into the palette (§13 菜单与连接入口).
    static func menus(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1300, height: 760)), center = c.centerForTests
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1)
        guard let bar = NSApp.mainMenu else { return }
        for m in bar.items.compactMap(\.submenu) {
            m.delegate?.menuNeedsUpdate?(m)
            let seen = m.items.filter { !$0.isHidden && !$0.isSeparatorItem }
            log("\(m.title): \(seen.count) items, away \(m.items.filter { $0.isHidden && !$0.isSeparatorItem }.map(\.title)); double lines \(zip(m.items.filter { !$0.isHidden }, m.items.filter { !$0.isHidden }.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem })")
        }
        log("still in the shortcuts: \(ShortcutCenter.shared.entries.filter { $0.title.contains("tmux") }.map(\.title))")
        let p = CommandPalette.shared
        p.show(in: c)
        for q in ["deploy@10.0.1.12", "ops@web-02:2222", "ssh -p 2222 -J bastion ops@web-02", "web", "a@", "@", "x@-oProxyCommand=id", "tmux"] {
            p.typeForTests(q)
            log("“\(q)”: \(p.shownForTests.prefix(3).map(\.title))")
        }
        p.typeForTests("deploy@10.0.1.12")
        await pause(0.2)
        if let x = w.childWindows?.first { await picture(x, "menus-address") }
        p.typeForTests("deploy@localhost:1")
        p.runSelectedForTests()
        await pause(0.6)
        log("connected: a tab for \(center.active?.target?.value ?? "-"), saved \(AppContext.shared.settings.savedHosts.contains { $0.name.contains("localhost") })")
        guard let shell = bar.items[1].submenu else { return }
        shell.delegate?.menuNeedsUpdate?(shell)
        log("on a server: away \(shell.items.filter { $0.isHidden && !$0.isSeparatorItem }.map(\.title))")
        if let a = center.active { center.closeTab(a.id) }
    }

    /// The same few pictures each time the interface's looks change, for comparing.
    static func look(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1240, height: 720)), center = c.centerForTests
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        let repo = UserDefaults.standard.string(forKey: "selfTestRepo") ?? NSHomeDirectory(), sample = UserDefaults.standard.string(forKey: "selfTestSample") ?? "/etc/hosts"
        showPanels(c)
        let first = center.active
        let others = [center.openTab(nil, startDirectory: repo + "/src"), center.openTab(nil, startDirectory: repo + "/deploy")]
        if let first { center.select(first.id) }
        await pause(1)
        // The demo's shell has no integration of its own.
        let marks = "source '\(Bundle.main.resourcePath ?? "")/ghostty/shell-integration/zsh/carterm-integration'; clear"
        others[1].surfaceForTests?.typeText(marks, pressReturn: true)
        first?.surfaceForTests?.typeText("cd \(repo); " + marks, pressReturn: true)
        await pause(0.7)
        others[1].surfaceForTests?.typeText("top", pressReturn: true)
        for (line, wait) in [("cat \(sample); false", 1.3), ("ls", 1.2), ("grep -c nothing README.md", 0.5), ("seq 3", 0.5), ("true", 0.4)] {
            first?.surfaceForTests?.typeText(line, pressReturn: true)
            await pause(wait)
        }
        center.showDock(.localShell)
        await pause(1.2)
        log("tabs: \(center.sessions.map(\.tabTitle)); status “\(center.statusTextForTests)”")
        log("column: \(first?.gutterForTests ?? "-")")
        log("files bar: \(views(PanelHeader.self, in: w.contentView).map { $0.visibleButtonsForTests.count })")
        let before = Palette.currentTheme
        for id in ["carterm-dark", "carterm-light"] {
            let theme = TerminalTheme.builtIn.first { $0.id == id } ?? before
            Palette.update(theme: theme)
            var config = AppContext.shared.terminalConfig(AppContext.shared.settings.preferences)
            config.theme = theme
            TerminalEngine.shared.apply(config: config)
            w.appearance = Palette.current.appearance
            center.showDock(.localShell)
            await pause(0.3)
            await picture(w, "look-\(id)")
            center.showDock(.history)
            // Text in one of the filters, the way it is when typing.
            let filter = views(FlatSearchField.self, in: w.contentView).last
            filter?.stringValue = "deploy 部署 gpq" // l10n: ignore
            if let filter { w.makeFirstResponder(filter) }
            await pause(0.3)
            await picture(w, "look-\(id)-history")
            filter?.stringValue = ""
            CommandPalette.shared.show(in: c)
            CommandPalette.shared.typeForTests("w")
            await pause(0.3)
            if let x = w.childWindows?.first { await picture(x, "look-\(id)-palette") }
            CommandPalette.shared.close()
        }
        Palette.update(theme: before)
        TerminalEngine.shared.apply(config: AppContext.shared.terminalConfig(AppContext.shared.settings.preferences))
        w.appearance = nil
        // The program ends: the tab is its folder again; a branch switched to shows.
        others[1].surfaceForTests?.typeText("q", pressReturn: false)
        first?.surfaceForTests?.typeText("git switch -q -c feature/look 2>/dev/null || git switch -q feature/look", pressReturn: true)
        await pause(1.6)
        log("after: \(center.sessions.map(\.tabTitle)); status “\(center.statusTextForTests)”")
        // A program that names its tab, and leaves without taking the name along.
        first?.surfaceForTests?.typeText("printf '\\e]2;Named by a program\\a'; sleep 1", pressReturn: true)
        await pause(0.7)
        let during = first?.tabTitle ?? "-"
        await pause(1.2)
        log("named “\(during)”, then “\(first?.tabTitle ?? "-")”")
        // Another width cuts the lines elsewhere: times, numbers and results go with them.
        log("three columns: \(center.active?.marksForTests ?? "-"); \(center.active?.gutterForTests ?? "-")")
        c.setZoom(.terminal)
        await pause(0.4)
        await picture(w, "look-focus")
        log("focus mode: \(center.active?.marksForTests ?? "-"); \(center.active?.gutterForTests ?? "-")")
        c.setZoom(nil); await pause(0.6)
        log("and back: \(center.active?.marksForTests ?? "-"); \(center.active?.gutterForTests ?? "-")")
        c.setZoom(.terminal); await pause(0.4)
        // Cleared: no mark stays on the prompt. Then more than the screen holds.
        first?.surfaceForTests?.typeText("clear", pressReturn: true)
        await pause(0.4)
        log("cleared: \(first?.marksForTests ?? "-")")
        first?.surfaceForTests?.typeText("seq 200; false", pressReturn: true)
        await pause(0.8)
        first?.surfaceForTests?.typeText("true", pressReturn: true)
        await pause(0.4)
        log("at the end: \(first?.marksForTests ?? "-")")
        if let t = first?.surfaceForTests {
            let t0 = ContinuousClock.now
            for _ in 0..<1000 { _ = t.position }
            log("position \(t.position.map { "\($0)" } ?? "-"), asked in \(String(format: "%.1f", (ContinuousClock.now - t0) / .microseconds(1000))) µs")
        }
        first?.surfaceForTests?.runBindingAction("scroll_to_top")
        await pause(0.5)
        log("at the top: \(first?.marksForTests ?? "-")")
    }

    /// The day's work in focus mode, then the three columns: what a change of colours and
    /// spacing is judged by. `-selfTestRepo <dir>` holds the demo project.
    static func design(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1180, height: 740)), center = c.centerForTests
        let repo = UserDefaults.standard.string(forKey: "selfTestRepo") ?? NSHomeDirectory()
        if center.sessions.isEmpty { center.openTab(nil) }
        let first = center.active
        await pause(1.6)
        center.openTab(nil, startDirectory: repo + "/src")
        center.openTab(nil, startDirectory: repo + "/docs")
        if let first { center.select(first.id) }
        c.setZoom(.terminal)
        await pause(0.8)
        first?.surfaceForTests?.typeText("cd \(repo); clear", pressReturn: true)
        await pause(0.6)
        for line in ["git --no-pager log --oneline --decorate -5", "ls -la", "cat logs/api.log", "python3 tests/check.py", "for i in 1 2 3 4 5 6; do printf \"\\e[3${i}m colour $i \\e[9${i}mbright $i \\e[0m\"; done; echo"] {
            first?.surfaceForTests?.typeText(line, pressReturn: true)
            await pause(0.6)
        }
        first?.surfaceForTests?.typeText("git status", pressReturn: false)
        await pause(0.3)
        await picture(w, "design-focus")
        if UserDefaults.standard.bool(forKey: "selfTestFocus") {
            // A program that colours the whole screen, with a bar at the bottom like vim's.
            first?.surfaceForTests?.typeText("\u{15}printf '\\e[?1049h\\e[48;5;236m\\e[2J\\e[HA whole screen of its own'; printf \"\\e[${LINES};1H\\e[48;5;24m%-${COLUMNS}s\" ' NORMAL  main.py'; sleep 3; printf '\\e[?1049l'", pressReturn: true)
            await pause(1)
            await picture(w, "design-screen")
            return
        }
        log("grid \(first?.surfaceForTests.map { "\($0.rowMetrics)" } ?? "-")")
        CommandPalette.shared.show(in: c)
        CommandPalette.shared.typeForTests("s")
        await pause(0.35)
        await picture(w, "design-palette-window")
        if let x = w.childWindows?.first { await picture(x, "design-palette") }
        CommandPalette.shared.close()
        c.zoomFilesPanel(nil)
        await pause(0.6)
        await picture(w, "design-peek")
        c.closePeek()
        await pause(0.3)
        showPanels(c)
        center.showDock(.localShell)
        await pause(1.4)
        await picture(w, "design-panels")
        if let light = TerminalTheme.builtIn.first(where: { $0.id == "carterm-light" }) {
            let before = Palette.currentTheme
            Palette.update(theme: light)
            var config = AppContext.shared.terminalConfig(AppContext.shared.settings.preferences)
            config.theme = light
            TerminalEngine.shared.apply(config: config)
            w.appearance = Palette.current.appearance
            await pause(0.4)
            await picture(w, "design-panels-light")
            c.setZoom(.terminal)
            await pause(0.4)
            await picture(w, "design-focus-light")
            Palette.update(theme: before)
            TerminalEngine.shared.apply(config: AppContext.shared.terminalConfig(AppContext.shared.settings.preferences))
            w.appearance = nil
        }
    }

    /// Each command and its output as one (§4.9 输出分段), and whether the bands stay on their
    /// lines while the terminal scrolls: pictures taken from another thread meanwhile.
    static func segments(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1180, height: 740)), repo = UserDefaults.standard.string(forKey: "selfTestRepo") ?? NSHomeDirectory()
        c.setZoom(.terminal)
        if c.centerForTests.active == nil { c.centerForTests.openTab(nil) }
        await pause(2.5)
        guard let tab = c.centerForTests.active, let s = tab.surfaceForTests else { log("FAILED: no tab"); return }
        func run(_ t: String, _ wait: Double = 0.35) async { s.typeText(t, pressReturn: false); await pause(0.08); s.typeText("", pressReturn: true); await pause(wait) }
        await run("cd \(repo); clear")
        for t in ["git --no-pager log --oneline --decorate -5", "ls -la", "cat logs/api.log", "python3 tests/check.py"] { await run(t) }
        s.typeText("git status", pressReturn: false)
        await pause(0.4)
        c.centerForTests.statusForTests.updateLoad(load(0.41, 40))
        await picture(w, "segments")
        c.toggleFilesPanel(nil); await pause(0.4)
        await picture(w, "segments-peek")
        c.toggleFilesPanel(nil); await pause(0.3)
        s.typeText("\u{15}", pressReturn: false)
        // Short ones that print nothing, one cut at the edge, one that failed, one that runs.
        for t in ["clear", "cd src", "cd ..", "true", "false", "echo 这条命令很长，长到终端的右边放不下，要折到下一行去：$(seq 1 4 | tr '\\n' ' ') and then some more words so that it surely takes two rows of this window or even three", "ls /no/such/dir"] { await run(t) }        // l10n: ignore
        await run("seq 5; sleep 3; echo later", 0.5)
        await picture(w, "segments-short")
        await pause(3)
        await picture(w, "segments-ended")
        if !UserDefaults.standard.bool(forKey: "selfTestScroll") {
            // A mark for each host: the tabs as they would be, and the list.
            c.setZoom(nil)
            showPanels(c)
            await pause(0.4)
            if let g = c.centerForTests.groups.first, let me = g.sessions.first {
                func item(_ n: String, _ connected: Bool? = true) -> TabBarView.Item {
                    .init(id: UUID(), title: n, subtitle: "", connected: connected, mark: AppContext.shared.hostMark(n), color: AppContext.shared.hostColor(try? SSHTarget(n))?.nsColor)
                }
                g.bar.update(items: [.init(id: me.id, title: "shop", subtitle: ""), item("web-02"), item("db-prod"), item("gpu-box"), item("nas", false)], selected: me.id)
            }
            c.centerForTests.statusForTests.updateLoad(load(0.41, 40))
            await picture(w, "marks")
        }
        guard UserDefaults.standard.bool(forKey: "selfTestScroll") else { return }
        s.typeText("\u{15}", pressReturn: false)
        for i in 0..<26 { await run("seq \(3 + i % 5)", 0.12) }
        await pause(0.4)
        let dir = UserDefaults.standard.string(forKey: "selfTestPictures") ?? NSTemporaryDirectory(), number = UInt32(w.windowNumber)
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let shots = Task.detached { () -> [CGImage] in
            let create = unsafeBitCast(f, to: Create.self)
            return (0..<40).compactMap { _ in usleep(9_000); return create(.null, 1 << 3, number, 1 | 1 << 3)?.takeRetainedValue() }
        }
        for i in 0..<120 { s.runBindingAction("scroll_page_lines:\((i / 40) % 2 == 0 ? -2 : 2)"); await pause(0.016) }
        for (i, image) in await shots.value.enumerated() {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "scroll-%02d.png", i)))
        }
        await picture(w, "segments-scrolled")
        log("done")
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

    /// ⌘J and ⇧⌘C (§13 快速选取, 拷贝上一条命令的输出).
    static func pick(_ c: MainWindowController) async {
        QuickPick.board = NSPasteboard(name: .init("dev.carterm.selftest"))
        let board = QuickPick.board
        let w = place(c, NSSize(width: 1300, height: 760))
        let center = c.centerForTests
        if center.sessions.isEmpty { center.openTab(nil) }
        await pause(1.2)
        guard let tab = center.active, let term = tab.surfaceForTests else { log("no terminal"); return }
        c.setZoom(.terminal)
        func key(_ code: UInt16, _ text: String, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                             context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }
        log("left to the menu: ⌘J \(!term.isBindingForTests(key(38, "j", .command))), ⇧⌘C \(!term.isBindingForTests(key(8, "C", [.command, .shift])))")
        term.typeText("clear; cat \(UserDefaults.standard.string(forKey: "selfTestSample") ?? "/etc/hosts")", pressReturn: true)
        await pause(0.6)
        tab.quickPick(nil)
        guard let q = QuickPick.current else { log("no letters"); return }
        log("letters: " + q.labelsForTests.map { "\($0.label) \($0.text)" }.joined(separator: " | "))
        await pause(0.2)
        await picture(w, "pick")
        // A letter copies; so does it with a Russian layout, and the terminal gets nothing.
        let row = term.cursorRow
        let two = q.labelsForTests.first { $0.text.hasPrefix("https://") }
        if let l = two?.label { for ch in l { _ = q.choose(ch, opening: false) } }
        log("copied: \(board.string(forType: .string) ?? "-"), letters gone \(QuickPick.current == nil), status “\(center.statusTextForTests)”")
        tab.quickPick(nil)
        log("ф on the A key: \(QuickPick.current?.keyForTests(key(0, "ф")) ?? false), copied \(board.string(forType: .string) ?? "-")")
        // ⇧ opens (a URL is only noted in a self-test).
        tab.quickPick(nil)
        if let q = QuickPick.current, let l = two?.label { for ch in l { _ = q.choose(ch, opening: true) } }
        log("opened: \(Links.openedForTests.map(\.absoluteString))")
        tab.quickPick(nil)
        let esc = QuickPick.current?.keyForTests(key(53, "\u{1b}")) ?? false
        log("esc: taken \(esc), gone \(QuickPick.current == nil); cursor moved \(term.cursorRow != row)")
        // Output waits, and goes on after.
        term.typeText("clear; for i in {1..60}; do echo https://x.dev/$i; sleep 0.02; done", pressReturn: true)
        await pause(0.5)
        tab.quickPick(nil)
        let a = term.visibleTextForTests, held = QuickPick.current?.labelsForTests.count ?? 0
        await pause(0.5)
        let b = term.visibleTextForTests
        c.window?.makeFirstResponder(term.view)
        _ = QuickPick.current?.keyForTests(key(53, "\u{1b}"))
        await pause(1.2)
        log("while picking (\(held) letters) the screen stood still: \(a == b); then it went on: \(term.visibleTextForTests != b)")

        // The last output.
        func last(_ command: String, _ wait: Double = 0.5) async -> String {
            if !command.isEmpty { term.typeText(command, pressReturn: true); await pause(wait) }
            board.clearContents()
            tab.copyLastOutput(nil)
            return board.string(forType: .string) ?? "nothing"
        }
        func brief(_ s: String) -> String { let l = s.components(separatedBy: "\n"); return l.count > 4 ? "\(l.count) lines \(l.first!)…\(l.last!)" : s.count > 80 ? "\(s.count) characters" : s.replacingOccurrences(of: "\n", with: "⏎") }
        log("seq 3: \(brief(await last("seq 3")))")
        await picture(w, "last-output")
        log("no newline at the end: \(brief(await last("printf '{\"ok\":true}'")))")
        log("after cd: \(brief(await last("cd ~")))")
        log("70% at the end: \(brief(await last("echo 70%")))")
        log("after cd: \(brief(await last("cd /tmp")))")
        log("an empty line: \(brief(await last(" ")))")
        log("seq 2000: \(brief(await last("seq 2000", 0.8)))")
        log("a wrapped line: \(brief(await last("printf 'x%.0s' {1..500}; echo")))")
        log("typed ahead of a slow one: \(brief(await last("sleep 0.4; echo late", 0.15)))"); await pause(0.6)
        // The same with carTerm's marks, as in a real local tab.
        term.typeText("source '\(Bundle.main.resourcePath ?? "")/ghostty/shell-integration/zsh/carterm-integration'; clear", pressReturn: true); await pause(0.5)
        log("with marks, no newline at the end: \(brief(await last("printf '{\"ok\":true}'"))); \(term.marksForTests.known)")
        log("70% at the end: \(brief(await last("echo 70%")))")
        log("after cd: \(brief(await last("cd /tmp")))")
        log("a two-row prompt: \(brief(await last("PS1=$'\\n%~\\n> '; echo two; echo rows")))")
        log("…and in it: \(brief(await last("seq 4"))); prompt of \(term.marksForTests.promptRows) rows")
        term.typeText("seq 1 100000 | sed 's/$/ some more text to make the line longer/'", pressReturn: true); await pause(1.5)
        log("after 100000 lines: \(brief(await last(""))); status “\(center.statusTextForTests)”")
        // A shell without marks, as on a server without the integration.
        term.typeText("PS1='me@web:\\w$ ' /bin/bash --norc --noprofile", pressReturn: true); await pause(0.6)
        log("bash without marks, seq 3: \(brief(await last("seq 3")))")
        log("after cd: \(brief(await last("cd /usr")))")
        log("done")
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
                for i in SettingsPage.allCases {
                    prefs.select(i)
                    await pause(0.35)
                    log("settings \(i.rawValue): off by more than 1 pt: \(baselines(pw))")
                    await picture(pw, "settings-\(i.rawValue)")
                }
                pw.close()
            }
        }
        MachineSettings.presentNew(in: w) { _ in }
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
