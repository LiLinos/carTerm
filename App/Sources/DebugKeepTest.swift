#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Programs that outlive carTerm (technical-design.md §20), over four launches of the app
/// (`-selfTestPhase`): `leave` fills tabs and is told to go (SIGTERM), `back` finds them and
/// is killed, `again` finds them after that and quits as a user would, `after` finds nothing.
/// With `-selfTestSettled 0.5` a run counts as one that lasted; without, `again` leaves out
/// what the terminals showed. `-selfTestAgentSSHFile <ssh config>` with a host `keep-server`:
/// ssh tabs, a port forwarding and the files panel too; `-selfTestMCPClient <script>`: a
/// program that keeps asking `CarTerm --mcp`, as Claude Code does.
///
/// With the service (§23.8; `-selfTestStays YES` runs the four above on it as well): `stay`
/// quits as ⌘Q does and leaves the programs running, `stayed` finds them some seconds later and
/// quits for good. `-selfTestCrash YES`: `stay` ends without a word instead. `asks`: pictures
/// of the question at ⌘Q and of the setting.
extension DebugDesignTests {
    private static var home: String { DemoMode.home ?? NSTemporaryDirectory() }
    private static var scratch: String { home + "/keep" }

    static func keep(_ front: MainWindowController) async {
        // The one with all the tabs, whichever is in front.
        let c = ((NSApp.delegate as? AppDelegate)?.windowsInOrder ?? []).max { $0.sessionControllers.count < $1.sessionControllers.count } ?? front
        let center = c.centerForTests
        switch UserDefaults.standard.string(forKey: "selfTestPhase") ?? "leave" {
        case "leave": await keepLeave(c, center)
        case "back": await keepBack(c, center, killed: false)
        case "again": await keepBack(c, center, killed: true)
        case "update", "restart": await keepUpdate(c, center)
        case "updated": await keepUpdated(c, center)
        case "gaps": await keepGaps(c, center)
        case "stay": await keepStay(c, center)
        case "stayed": await keepStayed(c, center)
        case "asks": await keepAsks(c, center)
        // For Scripts/dev/install.sh: a tab, and time to be replaced.
        case "wait": _ = place(c, NSSize(width: 700, height: 400)); c.newLocalTab(nil); await pause(20)
        default: log("tabs: \(center.sessions.map(\.tabTitle)), with programs of before: \(center.sessions.filter { $0.surfaceForTests?.isAdoptedForTests == true }.count)")
        }
    }

    private static func tab(_ center: CenterViewController, _ name: String) -> SessionViewController? {
        center.sessions.first { $0.surfaceForTests?.text(history: true)?.contains("tab-\(name)") == true } 
    }

    private static func keepLeave(_ c: MainWindowController, _ center: CenterViewController) async {
        let w = place(c, NSSize(width: 1300, height: 760))
        showPanels(c)
        c.toggleFilesPanel(nil)
        c.toggleSessionsPanel(nil)
        try? FileManager.default.removeItem(atPath: scratch)
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let sample = UserDefaults.standard.string(forKey: "selfTestSample") ?? "/etc/services"
        func open(_ name: String, _ lines: String...) async -> SessionViewController? {
            c.newLocalTab(nil); await pause(0.5)
            guard let s = center.active else { return nil }
            s.typeInTerminal("# tab-\(name)")
            for l in lines { await pause(0.15); s.typeInTerminal(l) }
            return s
        }
        // Prints without end.
        _ = await open("count", "i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done")
        // Text of every kind, and something typed but not sent.
        let styles = #"printf '\e[1mbold\e[0m \e[3mitalic\e[0m \e[4:3mcurly\e[0m \e[7minverse\e[0m \e[9mstruck\e[0m \e[38;2;200;100;50mtrue\e[0m \e[48;5;60;97mback\e[0m \e]8;;https://x.dev/a\e\\\\link\e]8;;\e\\\\ 中文 é 👩‍💻\n'"#        // l10n: ignore
        if let t = await open("text", "cat \(sample)", "seq 1 300 | tr '\\n' ' '; echo", styles, "error() { echo 'error: no such file'; }; error; cd /usr/share") {
            await pause(0.3); t.typeInTerminal("echo 'not sent", pressReturn: false)
        }
        // Full-screen programs.
        _ = await open("less", "less \(sample)")
        if let t = center.active { await pause(0.3); t.typeInTerminal(" ", pressReturn: false) }
        _ = await open("vim", "/usr/bin/vim -Nu NONE -i NONE -n \(scratch)/written.txt")
        if let t = center.active { await pause(0.4); t.typeInTerminal("ihello", pressReturn: false) }
        if let t = server { await keepServer(c, center, t) }
        if let f = UserDefaults.standard.string(forKey: "selfTestMCPClient") {
            let env = AgentService.shared.environment(tab: "selftest").map { "\($0.key)='\($0.value)'" }.sorted().joined(separator: " ")
            _ = await open("mcp", "\(env) python3 -I \(f) \(Bundle.main.executablePath ?? "")")
        }
        // Modes: mouse, keyboard protocol, a region that scrolls, an own cursor.
        _ = await open("modes", #"printf '\e[>5u\e[?1002h\e[?1006h\e[?1h\e[3;9r\e[5 q\e[33;1m\e[6;12Hhere'; cat"#)
        if let id = center.active?.id { center.moveToNewGroupForTests(id, widerBy: 40) }
        // A workspace out of sight, split.
        let first = center.workspace!
        center.addWorkspace("第二个")        // l10n: ignore
        _ = await open("behind", "i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done")
        center.split(nil, .right); await pause(0.5)
        center.active?.typeInTerminal("cd /usr/lib")
        center.go(to: first)
        c.centerForTests.dock.show(.localShell)
        await pause(0.6)
        c.centerForTests.dock.shellForTests.surfaceForTests?.typeText("echo in the dock", pressReturn: true)
        // A host edited while it is connected is there twice when the state is written.
        for port in ["1", "2"] { if let t = try? SSHTarget("edited", options: ["-p", port]) { _ = AppContext.shared.registry.forwards(for: t) } }
        QuickTerminal.shared.startForTests()
        let phone = DeviceTabs.shared.open(nil, TerminalGrid(columns: 47, rows: 51))
        // Another window, behind.
        if let app = NSApp.delegate as? AppDelegate {
            let other = app.makeWindow()
            _ = place(other, NSSize(width: 700, height: 400))
            other.newLocalTab(nil); await pause(0.6)
            other.centerForTests.active?.typeInTerminal("echo in the other window")
        }
        QuickTerminal.shared.session?.typeInTerminal("echo in the quick terminal")
        phone?.typeInTerminal("echo on a phone, $COLUMNS columns", focus: false)
        await pause(0.8)
        log("tabs: \(center.sessions.map(\.tabTitle)); groups \(center.groups.map(\.sessions.count)); windows \(windows()); \(spaces(center))")
        for (i, s) in center.sessions.enumerated() {
            center.select(s.id); await pause(0.4)
            await picture(w, "keep-\(i)-before")
            log("tab \(i): \(s.surfaceForTests?.gridForTests ?? ""), times \(s.gutterForTests)")
        }
        if let t = tab(center, "text") { center.select(t.id) }
        await pause(1.2)
        log("folders: \(folders())")
        log("told to go")
        kill(getpid(), SIGTERM)
        await pause(8)
        log("still here")
    }

    private static var server: SSHTarget? {
        UserDefaults.standard.string(forKey: "selfTestAgentSSHFile") == nil ? nil : AppContext.shared.target(for: "keep-server")
    }
    private static let forwarded = PortForward.local(22424, to: "127.0.0.1", 22422)

    private static func keepServer(_ c: MainWindowController, _ center: CenterViewController, _ t: SSHTarget) async {
        for (i, line) in ["i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done", "cd /usr/share"].enumerated() {
            c.connect(to: t)
            for _ in 0..<60 where center.active?.stateText != L("已连接") { await pause(0.1) }
            await pause(0.6)
            center.active?.typeInTerminal("# tab-server\(i + 1)"); await pause(0.2)
            center.active?.typeInTerminal(line)
        }
        let why = await AppContext.shared.registry.forwards(for: t).add(forwarded)
        await pause(1.5)
        log("server: \(center.sessions.filter { $0.target == t }.map(\.stateText)); forwarding \(why ?? "runs"): \(await greeting())")
        // A file of the server that is open in an app of this Mac (the server is this Mac).
        for p in [note.remote, note.local] { try? FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true) }
        try? "first\n".write(toFile: note.remote, atomically: false, encoding: .utf8)
        try? "first\n".write(toFile: note.local, atomically: false, encoding: .utf8)
        func stamp(_ p: String) -> (Date, Int) {
            let a = try? FileManager.default.attributesOfItem(atPath: p)
            return (a?[.modificationDate] as? Date ?? .distantPast, a?[.size] as? Int ?? 0)
        }
        let r = stamp(note.remote), l = stamp(note.local)
        EditSync.shared.restore([.init(host: t.value, remote: note.remote, local: note.local, remoteTime: UInt32(r.0.timeIntervalSince1970),
                                       remoteSize: UInt64(r.1), localTime: l.0, localSize: l.1)])
    }
    private static var note: (remote: String, local: String) {
        ((UserDefaults.standard.string(forKey: "selfTestAgentSSHFile")! as NSString).deletingLastPathComponent + "/home/note.txt", scratch + "/note.txt")
    }

    /// What answers at the forwarded port.
    private static func greeting() async -> String {
        await Task.detached {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
            p.arguments = ["-w", "1", "127.0.0.1", "22424"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return "nc did not start" }
            let d = out.fileHandleForReading.readDataToEndOfFile()
            return d.isEmpty ? "nothing" : String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    /// A real update (a copy of this app with an id, a feed and a key of its own; its flags are
    /// in its own defaults, so the version Sparkle opens has them too): this one downloads it
    /// and is told to put it in place while programs run. `restart`: as for another language.
    private static func keepUpdate(_ c: MainWindowController, _ center: CenterViewController) async {
        let w = place(c, NSSize(width: 1100, height: 640))
        for (name, line) in [("count", "i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done"), ("vim", "/usr/bin/vim -Nu NONE -i NONE -n \(home)/updated.txt")] {
            c.newLocalTab(nil); await pause(0.6)
            center.active?.typeInTerminal("# tab-\(name)"); await pause(0.2)
            center.active?.typeInTerminal(line)
        }
        await pause(0.5); center.active?.typeInTerminal("ibefore", pressReturn: false)
        let restarts = UserDefaults.standard.string(forKey: "selfTestPhase") == "restart"
        for _ in 0..<150 where AppContext.shared.updater?.waiting == nil && !restarts { await pause(0.2) }
        log("version \(version), process \(getpid()); waiting: \(AppContext.shared.updater?.waiting ?? "nothing"); the menu says \(NSApp.mainMenu?.items.first?.submenu?.items.map(\.title).first { $0.contains("更新") || $0.contains("pdate") } ?? "nothing")")        // l10n: ignore
        await picture(w, "update-before")
        UserDefaults.standard.set("updated", forKey: "selfTestPhase")
        UserDefaults.standard.synchronize()
        // As the settings do for another language, or the menu for an update.
        if restarts { AppLanguage.relaunchOnQuit = true; NSApp.terminate(nil) } else { (NSApp.delegate as? AppDelegate)?.checkForUpdates(nil) }
        await pause(12)
        log("still here")
    }

    private static func keepUpdated(_ c: MainWindowController, _ center: CenterViewController) async {
        guard let w = c.window else { return }
        TerminalEngine.coveredWindowsDrawForTests = true
        w.orderBack(nil)
        await pause(1.5)
        log("version \(version), process \(getpid()); tabs \(center.sessions.count), adopted \(center.sessions.filter { $0.surfaceForTests?.isAdoptedForTests == true }.count); active \(NSApp.isActive)")
        await picture(w, "update-after")
        for s in center.sessions {
            guard let t = s.surfaceForTests else { continue }
            if t.isAlternateScreen {
                s.typeInTerminal(" after\u{1B}:wq"); await pause(0.4)
                log("vim wrote: \((try? String(contentsOfFile: home + "/updated.txt", encoding: .utf8)) ?? "nothing")")
            } else {
                await stopCounting(s)
                log("counted \(gaps(s))")
            }
        }
        try? FileManager.default.removeItem(atPath: home + "/updated.txt")
    }

    private static let away: [(name: String, lines: [String])] = [
        ("count", ["i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done"]),
        ("late", [#"(sleep 7; seq 1 60; echo 'error: late words'; printf '\e]2;named meanwhile\a\e[38;5;208morange\e[0m \a') & sleep 9; echo done; cd /usr/share"#]),
        ("vim", ["/usr/bin/vim -Nu NONE -i NONE -n \(scratch)/written.txt"]),
        ("draws", [#"printf '\e[?1049h\e[?25l'; for i in $(seq 1 100000); do printf "\e[H\e[2J\e[3;5Hframe \e[1m$i\e[0m of a program\e[20;1H\e[7m status 中文 \e[0m"; sleep 0.1; done"#]),        // l10n: ignore
        ("much", ["sleep 6; yes 'much too much of it, and all the same: 0123456789' | head -200000; echo the last line"]),
        ("ends", ["sleep 6; echo last words; sleep 0.2; exit 3"]),
        ("asks", [#"sleep 6; printf '\e[6n\e]11;?\a'; read -t 1 -s -d R a; echo "answer ${#a}""#]),
    ]

    private static func keepStay(_ c: MainWindowController, _ center: CenterViewController) async {
        let w = place(c, NSSize(width: 1100, height: 640))
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: scratch + "/written.txt")
        // One that carTerm starts itself: before the setting was switched on.
        KeptPrograms.shared.stays = false
        c.newLocalTab(nil); await pause(0.6)
        center.active?.typeInTerminal("# tab-own"); await pause(0.2)
        center.active?.typeInTerminal(away[0].lines[0])
        // `-selfTestRun <command>`: once for a program carTerm starts, once for one the service does.
        let extra = UserDefaults.standard.string(forKey: "selfTestRun")
        if let extra { c.newLocalTab(nil); await pause(0.6); center.active?.typeInTerminal("export BY=carterm; " + extra); await pause(0.2) }
        KeptPrograms.shared.stays = true
        if let extra { c.newLocalTab(nil); await pause(0.6); center.active?.typeInTerminal("export BY=service; " + extra) }
        for a in away {
            c.newLocalTab(nil); await pause(0.6)
            center.active?.typeInTerminal("# tab-\(a.name)"); await pause(0.2)
            for l in a.lines { center.active?.typeInTerminal(l) }
            if a.name == "vim" { await pause(0.4); center.active?.typeInTerminal("ihello", pressReturn: false) }
        }
        if let server { await keepServer(c, center, server) }
        // Neither stays: a tab's connection to tmux (the session does), and a tab closed a
        // moment ago, whose program goes on until the closing cannot be undone any more.
        if let tmux = UserDefaults.standard.string(forKey: "selfTestTmux") {
            c.newLocalTab(nil); await pause(0.6)
            center.active?.typeInTerminal("\(tmux) -f /dev/null -CC new -s keep"); await pause(1.5)
            log("tmux: \(center.sessions.filter(\.isTmux).count) windows")
        }
        c.newLocalTab(nil); await pause(0.6)
        center.active?.typeInTerminal("sleep 4321"); await pause(0.3)
        center.closeTab()
        c.centerForTests.dock.show(.localShell); await pause(0.5)
        c.centerForTests.dock.shellForTests.surfaceForTests?.typeText("i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.05; done", pressReturn: true)
        await pause(0.4)
        if let t = tab(center, "vim") { center.select(t.id) }
        await picture(w, "stay-before")
        if UserDefaults.standard.bool(forKey: "selfTestCrash") { log("killed"); kill(getpid(), SIGKILL) }
        log("quits")
        NSApp.terminate(nil)
        await pause(6)
        log("still here")
    }

    private static func keepAsks(_ c: MainWindowController, _ center: CenterViewController) async {
        let w = place(c, NSSize(width: 1100, height: 640))
        for l in ["/usr/bin/vim -Nu NONE -i NONE -n \(scratch)/written.txt", "sleep 100", "cd /usr/share"] {
            c.newLocalTab(nil); await pause(0.6)
            center.active?.typeInTerminal(l)
        }
        await pause(0.6)
        for n in [0, 3] {
            let a = CloseConfirmation.whatStays(2, transfers: n, of: center.sessions)
            // A sheet of a window at the back has no picture of its own; its text on white, then.
            a.window.appearance = NSAppearance(named: .aqua)
            a.beginSheetModal(for: w) { _ in }
            await pause(0.4)
            if let v = a.window.contentView, let dir = UserDefaults.standard.string(forKey: "selfTestPictures"), let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("asks-\(n).png"))
            }
            w.endSheet(a.window)
            await pause(0.4)
        }
        (NSApp.delegate as? AppDelegate)?.showPreferences(nil)
        if let p = (NSApp.delegate as? AppDelegate)?.preferencesForTests, let pw = p.window {
            pw.orderBack(nil)
            await pause(0.5)
            await picture(pw, "asks-setting")
        }
        KeptPrograms.shared.stays = false
        NSApp.terminate(nil)
    }

    private static func keepStayed(_ c: MainWindowController, _ center: CenterViewController) async {
        guard let w = c.window else { return }
        TerminalEngine.coveredWindowsDrawForTests = true
        w.orderBack(nil)
        await pause(1.5)
        log("tabs: \(center.sessions.map(\.tabTitle)); adopted \(center.sessions.filter { $0.surfaceForTests?.isAdoptedForTests == true }.count); own \(tab(center, "own") != nil); tmux windows \(center.sessions.filter(\.isTmux).map(\.tabTitle))")
        for (i, s) in center.sessions.enumerated() where s.target == nil {
            center.select(s.id); await pause(0.3)
            let text = s.surfaceForTests?.text(history: true) ?? "none", name = text.firstRange(of: "tab-").map { text[$0.upperBound...].prefix { $0.isLetter } } ?? "\(i)"
            await picture(w, "stayed-\(name)")
            log("\(name): \(s.surfaceForTests?.gridForTests ?? "") \(s.stateText), rows \(text.split(separator: "\n").count), times \(s.gutterForTests)")
            log("  \(end(of: s.surfaceForTests, 3)); by the second \(s.secondsForTests)")
            if s.surfaceForTests?.isAlternateScreen == true, name != "draws" {
                s.typeInTerminal(" again\u{1B}:wq"); await pause(0.4)
                log("  vim wrote: \((try? String(contentsOfFile: scratch + "/written.txt", encoding: .utf8)) ?? "nothing"); after it \(end(of: s.surfaceForTests, 2))")
            } else if text.contains("while :") {
                await stopCounting(s)
                log("  counted \(gaps(s))")
                s.typeInTerminal("echo alive $((40+2))"); await pause(0.3)
                log("  \(end(of: s.surfaceForTests, 2)), at a prompt \(s.isAtPrompt)")
            }
        }
        log("dock: \(end(of: c.centerForTests.dock.shellForTests.surfaceForTests, 2))")
        if let server { await serverIsBack(c, center, w, server, killed: false) }
        KeptPrograms.shared.stays = false
        log("quits for good")
        NSApp.terminate(nil)
    }

    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    /// ^C until the counting stops: one that comes between two `sleep`s is lost on the shell.
    private static func stopCounting(_ s: SessionViewController?) async {
        func text() -> String { s?.surfaceForTests?.text(history: false) ?? "" }
        for _ in 0..<5 {
            s?.surfaceForTests?.typeText("\u{3}"); await pause(0.4)
            let a = text(); await pause(0.1)
            if text() == a { return }
        }
        log("does not stop counting")
    }

    /// Numbers printed one after the other: which are missing, and what stands there.
    private static func gaps(_ s: SessionViewController?) -> String {
        let lines = (s?.surfaceForTests?.text(history: true) ?? "").components(separatedBy: "\n")
        var first: Int?, last: Int?, out: [String] = [], count = 0
        for (i, l) in lines.enumerated() {
            // The terminal's echo of ^C may stand before a number.
            let l = l.replacingOccurrences(of: "^C", with: "")
            guard l.hasPrefix("n"), l.hasSuffix("."), let n = Int(l.dropFirst().dropLast()) else { continue }
            count += 1
            if let m = last, n != m + 1, n != 1000 { out.append("\(m) → \(n): \(lines[max(0, i - 3)...min(lines.count - 1, i + 1)].map(\.debugDescription))") }
            first = first ?? n
            last = n
        }
        return "\(first ?? -1) … \(last ?? -1), \(count) lines, \(out.isEmpty ? "no gaps" : out.prefix(3).joined(separator: "; "))"
    }

    /// The server's tabs, forwarding, files and connection go on.
    private static func serverIsBack(_ c: MainWindowController, _ center: CenterViewController, _ w: NSWindow, _ server: SSHTarget, killed: Bool) async {
        let f = AppContext.shared.registry.forwards(for: server)
        log("server: \(center.sessions.filter { $0.target == server }.map(\.stateText)); forwarding \(f.running.map(\.spec)): \(await greeting())")
        for (i, s) in center.sessions.filter({ $0.target == server }).enumerated() {
            center.select(s.id); await pause(0.2)
            if i == 0 {
                await stopCounting(s)
                log("  counted there \(gaps(s))")
            }
            s.typeInTerminal("echo there $((40+2))"); await pause(0.4)
            log("  its shell: \((s.surfaceForTests?.text(history: false) ?? "").split(separator: "\n").suffix(2))")
            if i == 0 { s.typeInTerminal("i=1000; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done") }
        }
        c.toggleFilesPanel(nil)
        for _ in 0..<30 where c.filesForTests.outlineRoots.count < 5 { await pause(0.1) }
        log("  files: \(c.filesForTests.outlineRoots.count) in \(c.filesForTests.pathFieldForTests)")
        await picture(w, "keep-server-\(killed ? "again" : "back")")
        c.toggleFilesPanel(nil)
        let word = killed ? "third" : "second"
        try? "\(word)\n".write(toFile: note.local, atomically: false, encoding: .utf8)
        for _ in 0..<60 where (try? String(contentsOfFile: note.remote, encoding: .utf8)) != word + "\n" { await pause(0.1) }
        log("  the file saved here is there: \((try? String(contentsOfFile: note.remote, encoding: .utf8))?.debugDescription ?? "none")")
        // One more tab goes over the connection that was left.
        c.connect(to: server); await pause(1)
        log("  a new tab: \(center.active?.stateText ?? "none"), \((center.active?.surfaceForTests?.text(history: false) ?? "").split(separator: "\n").suffix(1))")
        if let id = center.active?.id { center.closeTab(id, quietly: true) }
    }

    /// Counting on a server and here while tabs are switched.
    private static func keepGaps(_ c: MainWindowController, _ center: CenterViewController) async {
        _ = place(c, NSSize(width: 1100, height: 640))
        var limit = rlimit()
        getrlimit(RLIMIT_NOFILE, &limit)
        guard let server else { return }
        let line = "i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.01; done"
        c.newLocalTab(nil); await pause(0.6)
        let here = center.active
        here?.typeInTerminal("ulimit -n"); await pause(0.3)
        log("descriptors: \(limit.rlim_cur) for carTerm, \(end(of: here?.surfaceForTests, 2)) in a tab")
        here?.typeInTerminal(line)
        c.connect(to: server)
        for _ in 0..<60 where center.active?.stateText != L("已连接") { await pause(0.1) }
        await pause(0.6)
        let there = center.active
        there?.typeInTerminal(line)
        await pause(0.5)
        let how = UserDefaults.standard.string(forKey: "selfTestHow") ?? "switch"
        for _ in 0..<60 {
            if how == "switch" { if let a = here?.id { center.select(a) }; await pause(0.1); if let b = there?.id { center.select(b) } }
            if how == "resize" { c.toggleFilesPanel(nil); await pause(0.1) }
            await pause(0.1)
        }
        for s in [here, there] { await stopCounting(s) }
        log("\(how): here \(gaps(here))")
        log("\(how): there \(gaps(there))")
    }

    private static func spaces(_ c: CenterViewController) -> String {
        "workspaces " + c.workspaces.map { ($0 === c.workspace ? "*" : "") + $0.title + " " + $0.groups.map { String($0.sessions.count) }.joined(separator: "|") }.joined(separator: ", ")
    }

    private static func windows() -> String {
        ((NSApp.delegate as? AppDelegate)?.windowsInOrder ?? []).map { w in
            "\(w.window.map { NSStringFromSize($0.frame.size) } ?? "?") with \(w.sessionControllers.count)"
        }.description
    }

    /// Text of a terminal, its last lines with something in them.
    private static func end(of s: TerminalSurface?, _ n: Int) -> [Substring] {
        Array((s?.text(history: true) ?? "none").split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }.suffix(n))
    }

    private static func folders() -> String {
        let base = home + "/.carterm"
        return ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).filter { $0.hasPrefix("run-") }.map { n in
            n + ((try? FileManager.default.contentsOfDirectory(atPath: base + "/" + n)) ?? []).sorted().description
        }.joined(separator: " ")
    }

    private static func keepBack(_ c: MainWindowController, _ center: CenterViewController, killed: Bool) async {
        guard let w = c.window else { return }
        TerminalEngine.coveredWindowsDrawForTests = true
        w.orderBack(nil)
        await pause(1)
        log("tabs: \(center.sessions.map(\.tabTitle)); groups \(center.groups.map(\.sessions.count)); shown \(center.active?.tabTitle ?? "none"); windows \(windows()); \(spaces(center)); folders: \(folders())")
        if let t = center.workspaces.dropFirst().first?.sessions.first {
            await stopCounting(t)
            log("workspace out of sight: adopted \(t.surfaceForTests?.isAdoptedForTests ?? false), counted \(gaps(t)), still out of sight \(t.view.isHiddenOrHasHiddenAncestor)")
            t.typeInTerminal("i=1000; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done", focus: false)
        }
        if let q = QuickTerminal.shared.session {
            q.typeInTerminal("echo quick again"); await pause(0.4)
            log("quick terminal: adopted \(q.surfaceForTests?.isAdoptedForTests ?? false), \(end(of: q.surfaceForTests, 4))")
        }
        for s in DeviceTabs.shared.sessions {
            s.typeInTerminal("echo phone again, $COLUMNS columns", focus: false); await pause(0.4)
            log("on a phone: adopted \(s.surfaceForTests?.isAdoptedForTests ?? false), \(s.surfaceForTests?.gridForTests ?? ""), \(end(of: s.surfaceForTests, 4))")
        }
        if let other = (NSApp.delegate as? AppDelegate)?.windowsInOrder.first(where: { $0 !== c }) {
            let s = other.centerForTests.active
            s?.typeInTerminal("echo other again"); await pause(0.4)
            log("other window: adopted \(s?.surfaceForTests?.isAdoptedForTests ?? false), \(end(of: s?.surfaceForTests, 4))")
        }
        for (i, s) in center.sessions.enumerated() {
            log("tab \(i): \(s.surfaceForTests?.gridForTests ?? "") adopted \(s.surfaceForTests?.isAdoptedForTests ?? false), directory \(s.currentDirectory ?? "none"), state \(s.stateText)")
            center.select(s.id); await pause(0.3)
            await picture(w, "keep-\(i)-\(killed ? "again" : "back")")
            log("  times: \(s.gutterForTests)")
            if let d = await s.surfaceForTests?.differenceForTests() { log("  \(d)") }
        }
        // The one that prints goes on without a gap.
        if let t = tab(center, "count") ?? center.sessions.first {
            await stopCounting(t)
            log("counted \(gaps(t))")
            t.typeInTerminal("echo alive $((40+2))"); await pause(0.3)
            log("  its shell: \((t.surfaceForTests?.text(history: false) ?? "").split(separator: "\n").suffix(2))")
            t.typeInTerminal("i=1000; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done")
        }
        for s in center.sessions where s.surfaceForTests?.isAlternateScreen == true {
            let program = s.surfaceForTests?.foregroundForTests ?? ""
            if program == "less" {
                s.typeInTerminal("q", pressReturn: false); await pause(0.4)
                log("less left: \((s.surfaceForTests?.text(history: false) ?? "").split(separator: "\n").suffix(2)), alternate \(s.surfaceForTests?.isAlternateScreen ?? true)")
                s.typeInTerminal("less /etc/services"); await pause(0.3)
            } else if program.lowercased().contains("vim") {
                s.typeInTerminal(killed ? "!\u{1B}:wq" : " again"); await pause(0.4)
                log("vim: \((s.surfaceForTests?.text(history: false) ?? "").split(separator: "\n").prefix(2)); written \((try? String(contentsOfFile: scratch + "/written.txt", encoding: .utf8)) ?? "not yet")")
            }
        }
        if let server { await serverIsBack(c, center, w, server, killed: killed) }
        if let t = tab(center, "mcp") {
            log("mcp: \((t.surfaceForTests?.text(history: true) ?? "").split(separator: "\n").filter { $0.hasPrefix("mcp ") }.suffix(4))")
        }
        let shell = c.centerForTests.dock.shellForTests
        shell.surfaceForTests?.typeText("echo dock again", pressReturn: true)
        await pause(0.4)
        log("dock: \((shell.surfaceForTests?.text(history: true) ?? "none").split(separator: "\n").filter { !$0.isEmpty }.suffix(4))")
        if !killed {
            await pause(1.5)
            log("killed")
            kill(getpid(), SIGKILL)
        }
        // One tab closed by hand: its program ends.
        if let t = tab(center, "count") ?? center.sessions.first {
            let pid = t.surfaceForTests?.leaderForTests ?? 0
            center.closeTab(t.id, quietly: true)
            await pause(1.3)
            log("closed: its program \(kill(pid, 0) == 0 ? "still runs" : "has ended") (\(pid))")
        }
    }
}
#endif
