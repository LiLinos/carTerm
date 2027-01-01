#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// `-selfTest byAddress -selfTestPage <address> -selfTestPageProgram <stands for carterm-service,
/// with a keychain of the test's own> -selfTestPageCode <command that has digits shown there and
/// says them> [-selfTestPageDrop <command: this Mac is forgotten there>] [-selfTestPageCut
/// <command: the connection breaks>] [-selfTestTailscale <stand-in>]` (technical-design.md §23.13):
/// a machine without ssh is joined by the address of its page, used, forgotten.
extension DebugDesignTests {
    static func byAddress(_ c: MainWindowController) async {
        func given(_ k: String) -> String? { UserDefaults.standard.string(forKey: k) }
        guard let address = given("selfTestPage"), let program = given("selfTestPageProgram"), let coder = given("selfTestPageCode") else { return log("not all given") }
        ServicePage.program = program
        let center = c.centerForTests, w = place(c, NSSize(width: 1180, height: 700)), servers = ServerPrograms.shared, ctx = AppContext.shared
        func until(_ what: String, _ seconds: Double = 15, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.05) }
            log("\(what): \(f()), after \(String(format: "%.2f", Date().timeIntervalSince(from))) s")
        }
        func sh(_ line: String) async -> String { await TimedProcess.run("/bin/sh", ["-c", line], timeout: 40).stdout }
        func digits() async -> String { String(await sh(coder).filter(\.isNumber).suffix(6)) }
        func text(_ s: SessionViewController?) -> String { s?.surfaceForTests?.text(history: true) ?? "" }
        func sheet() -> String { PageJoin.currentForTests?.saidForTests ?? HubJoin.currentForTests?.saidForTests ?? "-" }
        Hub.shared.set(nil)
        c.setZoom(nil)
        if c.sessionsForTests.view.isHidden { c.showSessionsForTests() }
        if center.active == nil { center.openTab(nil) }
        await pause(0.6)
        log("menu: \(HubMove.menu(in: w) { _ in }.items.map { $0.isSeparatorItem ? "—" : $0.title })")

        // The sheet: those that are found, one of them chosen, then what is typed.
        PageJoin.show(in: w)
        await pause(0.2)
        log("at first: \(sheet())")
        await until("found") { sheet().contains("build-box") }
        await pause(0.3)
        log("says \(sheet())")
        PageJoin.currentForTests?.chooseForTests("desk-pc")
        PageJoin.currentForTests?.typeForTests("482 913")
        await pause(0.2)
        log("chosen: \(sheet())")
        if let s = w.attachedSheet { await picture(s, "page-join") }
        PageJoin.currentForTests?.typeForTests("https://127.0.0.1:1", "111111")
        PageJoin.currentForTests?.goForTests()
        await until("not there") { !sheet().contains("- |") && sheet().contains(L("连不上它。它开着吗？两边的 Tailscale 都连着吗？")) }
        log("says \(sheet())")
        PageJoin.currentForTests?.typeForTests(address, "111111")
        PageJoin.currentForTests?.goForTests()
        await until("no digits there") { PageJoin.currentForTests?.saidForTests.contains(L("那边没有在等：点一下“配对新设备”，用它显示的数字。")) == true }
        var code = await digits()
        PageJoin.currentForTests?.typeForTests(code == "111111" ? "111112" : "111111")
        PageJoin.currentForTests?.goForTests()
        await until("wrong digits") { PageJoin.currentForTests?.saidForTests.contains(L("数字不对。")) == true }
        if let s = w.attachedSheet { await picture(s, "page-wrong") }

        // Not wanted after all.
        PageJoin.currentForTests?.typeForTests(String(code.prefix(3)) + " " + code.suffix(3))
        PageJoin.currentForTests?.goForTests()
        await until("what it brings") { HubJoin.currentForTests != nil }
        await pause(0.4)
        log("says \(sheet())")
        if let s = w.attachedSheet { await picture(s, "page-hub"); w.endSheet(s) }
        await pause(1.5)
        log("given up: \(ctx.settings.savedHosts.map(\.name)), on \(Hub.shared.names.first ?? "-"); it knows this Mac \(await sh("\(program) at \(address) who"))")

        // Wanted.
        PageJoin.show(in: w)
        code = await digits()
        PageJoin.currentForTests?.typeForTests(address, code)
        PageJoin.currentForTests?.goForTests()
        await until("what it brings") { HubJoin.currentForTests != nil }
        HubJoin.currentForTests?.joinForTests()
        await until("joined", 30) { HubJoin.currentForTests == nil }
        guard let name = Hub.shared.names.first, let t = ctx.target(for: name) else { return log("not joined") }
        await until("heard") { HubLogins.shared.last > .distantPast }
        log("on \(name), \(t.page?.address ?? "-"), ours \(Hub.shared.isOurs(name)), others \(Hub.shared.others[name] ?? 0); found \(servers.found[t].map { "\($0.system) \($0.version) \($0.terminals.count)" } ?? "-"); list \(ctx.hostAliases())")

        // A tab of it.
        let windows = servers.found[t]?.system == "windows"
        let began = Date()
        center.openTab(t)
        let s = center.active
        await until("a prompt") { text(s).contains(windows ? "PS " : "$ ") }
        log("tab \(s?.stateText ?? "-"), kept there \(s?.isOnServer == true), live \(s?.isLive == true), \(String(format: "%.2f", Date().timeIntervalSince(began))) s; summary \(s?.summary ?? "-")")
        s?.typeInTerminal(windows ? "cd C:\\Windows; echo \"at-$PWD\"" : "cd '/usr/share'; echo at-$PWD", focus: false)
        await until("typed") { text(s).contains(windows ? "at-C:\\Windows" : "at-/usr/share") }
        if c.filesForTests.view.isHidden { c.toggleFilesPanel(nil) }
        await until("files follow") { c.filesForTests.currentDirForTests == (windows ? "/C:/Windows" : "/usr/share") && c.filesForTests.displayNamesForTests.count > 3 }
        await pause(0.5)
        log("files: \(c.filesForTests.displayNamesForTests.prefix(6)), path \(c.filesForTests.crumbTitlesForTests)")
        await until("load") { !center.statusForTests.loadTextForTests.isEmpty }
        log("load: \(center.statusForTests.loadTextForTests)")
        log("of it \(Machines.count(on: name)), by the service \(HubMove.kept(name))")
        s?.typeInTerminal(windows ? "ping -t 127.0.0.1" : "sleep 300", focus: false)
        await pause(1.5)
        log("in front \(await s?.foregroundProgram().map { "\($0.name) \($0.args) prompt \($0.atPrompt)" } ?? "-"), title “\(s?.tabTitle ?? "")”")
        await picture(w, "page-tab")
        s?.surfaceForTests?.press(TerminalKey("ctrl+c")!)
        await pause(0.5)
        s?.typeInTerminal("echo still-here", focus: false)
        await until("typed") { text(s).contains("\nstill-here") }
        if let cut = given("selfTestPageCut") {
            _ = await sh(cut)
            // Typed while there is no line: it comes when there is one again.
            await pause(0.3)
            s?.typeInTerminal("echo cut-$((40+2))", focus: false)
            await until("goes on after the cut, with what was typed meanwhile", 20) { text(s).contains("\ncut-42") }
            log("cut: \(s?.barMessageForTests ?? "no bar"), live \(s?.isLive == true)")
        }

        // It is asked what it has.
        let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        holder.isReleasedWhenClosed = false
        holder.contentViewController = HubPopover(Hub.shared.names.first ?? Machines.mac)
        holder.orderBack(nil); await pause(0.5); await picture(holder, "page-popover"); holder.close()
        MachineSettings.present(name)
        await pause(0.4)
        if let s = MachineSettings.windowForTests { await picture(s, "page-settings"); MachineSettings.endForTests() }

        // It forgets this Mac: the tab says so, and goes on after new digits.
        if let drop = given("selfTestPageDrop") {
            _ = await sh(drop)
            await until("forgotten") { s?.barMessageForTests != nil }
            await pause(0.5)
            log("bar “\(s?.barMessageForTests ?? "")”, still kept there \(s?.isOnServer == true)")
            await picture(w, "page-forgotten")
            PageJoin.again(t, in: w)
            await pause(0.3)
            log("says \(sheet())")
            code = await digits()
            PageJoin.currentForTests?.typeForTests(code)
            if let s = w.attachedSheet { await picture(s, "page-again") }
            PageJoin.currentForTests?.goForTests()
            await until("goes on", 20) { s?.isRunning == true && s?.isLive == true && text(s).contains("still-here") }
            log("machines \(ctx.settings.savedHosts.map(\.name))")
        }

        // Another name, back to this Mac, gone from the list.
        if var h = ctx.savedHost(named: name) {
            h.name = "office"
            ctx.settings.saveHost(h, replacing: name)
            Hub.shared.renamed(name, "office")
        }
        // Its list may be on its way meanwhile.
        servers.tellHub()
        Task { await HubLogins.shared.tell(t) }
        await pause(0.1)
        if var h = ctx.savedHost(named: "office") {
            h.name = "desk"
            ctx.settings.saveHost(h, replacing: "office")
            Hub.shared.renamed("office", "desk")
        }
        await pause(1.5)
        log("renamed: on \(Hub.shared.names.first ?? "-"), \(Hub.shared.names.first.flatMap(Hub.shared.target)?.page?.address ?? "-"); machines \(ctx.settings.savedHosts.map(\.name))")
        Hub.shared.set(nil)
        await pause(1)
        log("this Mac has it: the tab goes on \(s?.isLive == true); machines \(ctx.settings.savedHosts.map(\.name))")
        for x in center.sessions where x.target != nil { center.closeTab(x.id, quietly: true) }
        await pause(1.5)
        log("closed: machines \(ctx.settings.savedHosts.map(\.name)), it has \(await sh("\(program) at \(address) list"))")
        ctx.remove("desk")
        await pause(1.5)
        log("removed: \(ctx.settings.savedHosts.map(\.name)); it knows this Mac \(await sh("\(program) at \(address) who"))")
    }
}

/// `-selfTest byAddressUse` with the same, and `-selfTestPageFolder <a folder there that is the
/// test's>`: what a tab, the files, Git, the ports and agents do on such a machine. With
/// `-selfTestPhase leave` a tab is left there; `back` finds it again.
extension DebugDesignTests {
    static func byAddressUse(_ c: MainWindowController) async {
        func given(_ k: String) -> String? { UserDefaults.standard.string(forKey: k) }
        guard let address = given("selfTestPage"), let program = given("selfTestPageProgram"), let coder = given("selfTestPageCode"), let dir = given("selfTestPageFolder") else { return log("not all given") }
        ServicePage.program = program
        let center = c.centerForTests, w = place(c, NSSize(width: 1180, height: 700)), ctx = AppContext.shared, files = c.filesForTests, only = given("selfTestOnly")
        func until(_ what: String, _ seconds: Double = 15, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.05) }
            log("\(what): \(f()), after \(String(format: "%.2f", Date().timeIntervalSince(from))) s")
        }
        func sh(_ line: String) async -> String { await TimedProcess.run("/bin/sh", ["-c", line], timeout: 60).stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
        func flat(_ s: String) -> String { s.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "⏎") }
        func text(_ s: SessionViewController?) -> String { s?.surfaceForTests?.text(history: true) ?? "" }
        func does(_ part: String) -> Bool { only.map { $0.contains(part) } ?? true }
        func finish(_ be: RemoteBackend?) async {
            for x in center.sessions where x.target != nil { center.closeTab(x.id, quietly: true) }
            await pause(1.5)
            // On Windows a folder that a shell stands in cannot go.
            _ = await be?.runScript(#"rm -rf -- "$1""#, arguments: [dir])
            log("closed: it has \(await sh("\(program) at \(address) list"))")
            ctx.remove("pc")
            await pause(1)
        }
        if given("selfTestPhase") == "back" {
            // The launch before this one has opened them.
            await until("tabs", 20) { center.sessions.count { $0.isLive == true && $0.isRunning } == 3 }
            await pause(2)
            log("tabs \(center.sessions.map { "“\($0.tabTitle)”\($0.isOnServer ? " kept" : "") \($0.currentDirectory ?? "-")\($0.barMessageForTests.map { " bar “\($0)”" } ?? "")" })")
            let counting = center.sessions.first { text($0).contains("n5.") }
            log("counted \(counted(text(counting)))")
            await pause(1)
            log("a second later \(counted(text(counting)))")
            for x in center.sessions { center.select(x.id); await pause(0.6); await picture(w, "back-\(center.sessions.firstIndex { $0 === x } ?? 9)") }
            for x in center.sessions where x !== counting { log("shows \(flat(String(text(x).suffix(260))))") }
            return await finish(files.backendForTests as? RemoteBackend)
        }
        Hub.shared.set(nil)
        c.setZoom(nil)
        AppContext.shared.settings.saveHost(SavedHost(name: "pc", hostName: address, service: "x"))
        let digits = String(await sh(coder).filter(\.isNumber).suffix(6))
        log("paired: \(await sh("\(program) at \(address) pair \(digits) Test \(WebAccess.shared.macID); echo $?"))")
        guard let t = ctx.target(for: "pc") else { return log("no machine") }
        center.openTab(t)
        let s = center.active
        if files.view.isHidden { c.toggleFilesPanel(nil) }
        await until("a prompt") { text(s).contains("PS ") || text(s).contains("$ ") }
        let windows = text(s).contains("PS ")
        await until("files") { files.backendForTests?.home != nil && files.displayNamesForTests.count > 1 }
        guard let be = files.backendForTests as? RemoteBackend, let home = be.home else { return log("no files") }
        if let x = w.attachedSheet { log("over it: \(views(NSTextField.self, in: x.contentView).map(\.stringValue)) \(views(NSButton.self, in: x.contentView).map(\.title))") }
        log("home \(home): \(files.displayNamesForTests.prefix(12)); title “\(s?.tabTitle ?? "")”, plain “\(s?.plainTitle ?? "")”")

        // An alert waits for somebody: read, and away.
        func over() { for x in w.sheets { log("over the window: \(views(NSTextField.self, in: x.contentView).map(\.stringValue).filter { !$0.isEmpty })"); w.endSheet(x) } }
        if does("files") { await fileWork(dir, be, files, windows); over() }
        if UserDefaults.standard.string(forKey: "selfTestOnly")?.contains("bare") == true {
            // Windows without Git: what needs a shell says so, a text opens in an app of this Mac.
            try? await be.mkdir(dir); try? await be.createFile(dir + "/notes 中.txt")
            files.setFollowForTests(false); files.navigate(to: dir); await pause(0.7)
            FileOpener.openedForTests = []
            let had = center.sessions.count
            c.editForTests(dir + "/notes 中.txt", sudo: false)
            await until("opened here") { !FileOpener.openedForTests.isEmpty }
            log("\(FileOpener.openedForTests), \(center.sessions.count - had) more tabs"); over()
            files.selectForTests(dir + "/notes 中.txt"); files.computeSizeForTests(); await pause(1); over()
            await files.compressForTests([dir + "/notes 中.txt"], as: "a.zip"); await pause(1); over()
            await files.search("notes", in: dir); await pause(0.3); over()
            log("copied: \(await be.copyItems([(dir + "/notes 中.txt", dir + "/b.txt")]) ?? "ok"); exit \(await sh("\(program) at \(address) exec 'ls'; echo $?"))")
            center.openTab(s!.target, remoteCommand: RemoteEditor.command(for: dir + "/notes 中.txt"), title: "x")
            let e = center.active
            await until("its command ended") { e?.isRunning == false }
            log("in a tab: \(flat(text(e)))")
            await picture(w, "use-bare")
            if let e { center.closeTab(e.id, quietly: true) }
            center.select(s!.id)
            files.toggleGit(nil); await pause(1.5)
            await picture(w, "use-bare-git"); over()
            files.toggleGit(nil)
            try? await be.delete(dir)
        }
        if does("editor") {
            // Our editor tab, by Git's shell on Windows; and one that only shows.
            _ = await be.runScript(#"mkdir -p "$1" && printf 'line one\nline two\nline three\n' > "$1/notes 中.txt""#, arguments: [dir])
            files.setFollowForTests(false); files.navigate(to: dir); await pause(0.5)
            c.editForTests(dir + "/notes 中.txt", sudo: false)
            await until("the editor") { center.active?.editingFile != nil && text(center.active).contains("line two") }
            let e = center.active
            log("editor: \(flat(String(text(e).prefix(160)))); title “\(e?.tabTitle ?? "")”")
            await picture(w, "use-editor")
            if let e { center.closeTab(e.id, quietly: true) }
            await pause(1)
            log("closed: it has \(await sh("\(program) at \(address) list | tr ',' '\\n' | grep -c '\"id\"'")) left")
        }
        if does("links"), let v = s?.surfaceForTests {
            _ = await be.runScript(#"mkdir -p "$1/src" && printf 'print(1)\n' > "$1/src/main.py" && printf 'x\n' > "$1/a b.txt""#, arguments: [dir])
            center.select(s!.id)
            files.setFollowForTests(true)
            _ = s?.typeInTerminal(DroppedPaths.cd(dir), focus: false)
            await until("files follow") { files.currentDirForTests == dir }
            let native = DroppedPaths.native(dir)
            // Each on a line of its own: where a wrapped one is on the screen the test cannot tell.
            _ = s?.typeInTerminal(windows ? "cls; echo '.\\src\\main.py' 'at src\\main.py(3,1)' 'a b.txt' '\(native)\\src' 'C:\\Windows\\System32\\drivers\\etc\\hosts' 'C:\\Windows\\Fonts'; dir -Name" : "clear; printf '%s\\n' ./src/main.py 'at src/main.py:3:1' 'a b.txt' '\(dir)/src'; ls", focus: false)
            await until("listed") { text(s).components(separatedBy: "a b.txt").count > 2 }
            log("typed: \(flat(text(s)).prefix(900))")
            await pause(0.8)
            for x in windows ? [".\\src\\main.py", "src\\main.py(3,1)", "a b.txt", "C:\\Windows\\System32\\drivers\\etc\\hosts", "C:\\Windows\\Fonts"] : ["./src/main.py", "src/main.py:3:1", "a b.txt"] {
                FileOpener.openedForTests = []
                await mouse(v, x, 3, flags: .command)
                await pause(1.2)
                log("⌘ \(x): \(FileOpener.openedForTests), files at \(files.currentDirForTests ?? "-"), tab “\(center.active?.tabTitle ?? "-")” \(center.active === s ? "" : flat(String(text(center.active).prefix(60))))")
                if center.active !== s, let x = center.active { center.closeTab(x.id, quietly: true); center.select(s!.id) }
            }
            await picture(w, "use-links")
        }
        if does("upload"), let v = s?.surfaceForTests {
            let one = FileManager.default.temporaryDirectory.appendingPathComponent("截图 1.png")
            try? Data(repeating: 7, count: 300_000).write(to: one)
            center.select(s!.id)
            _ = v
            let paths = try? await TerminalUploads.upload(.files([one]), to: t)
            log("into the terminal: \(paths ?? ["-"]) typed as \(DroppedPaths.text(for: paths ?? []))")
            _ = s?.typeInTerminal(windows ? "(Get-Item \(DroppedPaths.text(for: paths ?? []))).Length" : "wc -c \(DroppedPaths.text(for: paths ?? []))", focus: false)
            await until("it is there") { text(s).contains("300000") }
        }
        if does("git") {
            _ = await be.runScript(#"mkdir -p "$1/repo/src" && cd "$1/repo" && git init -q -b main . && git config user.name T && git config user.email t@example.com && printf 'a\n' > a.txt && printf 'x = 1\n' > src/x.py && git add . && git commit -qm 'First: 开始' && printf 'b\n' >> a.txt && printf n > new.txt"#, arguments: [dir])
            files.setFollowForTests(false); files.navigate(to: dir + "/repo")
            await until("Git") { files.git.state == .ready && files.git.status != nil }
            let pane = files.gitPaneForTests
            files.toggleGit(nil)
            await until("its history") { !files.git.commits.isEmpty }
            await pause(0.5)
            log("git: \(files.git.status?.branch ?? "-"), changes \(pane.changeTextsForTests), commits \(files.git.commits.map(\.subject))")
            pane.quietForTests = true
            pane.typeCommitForTests("Second")
            await picture(w, "use-git")
            files.toggleGit(nil)
        }
        if does("ports") {
            let f = ctx.registry.forwards(for: t), port = Int(address.split(separator: ":").last ?? "") ?? 0
            let l = await f.listeners()
            log("listening there: \((try? l.get())?.prefix(8).map { "\($0.address):\($0.port) \($0.process ?? "-")" } ?? ["\(l)"])")
            _ = port
            log("forwarded: \(await f.add(.local(41739, Int(given("selfTestPagePort") ?? "7788") ?? 7788)) ?? "yes"); through it \(await sh("curl -s -m 5 http://127.0.0.1:41739/api/session"))")
            if let r = f.running.first { await f.stop(r) }
        }
        if does("history") {
            // The trial's home there is not the one whose history PowerShell writes.
            if windows, home.contains("carterm-s12") {
                _ = await be.runScript(#"d="$1/AppData/Roaming/Microsoft/Windows/PowerShell/PSReadLine"; mkdir -p "$d" && printf 'Get-ChildItem C:\\Windows\r\ngit status\r\necho 你好\r\n' > "$d/ConsoleHost_history.txt""#, arguments: [home])
            }
            c.centerForTests.showDock(.history)
            await pause(2)
            await picture(w, "use-history")
        }
        if does("agents") { await agents(at: "pc", dir, windows) }
        if does("asks"), !windows, let cut = given("selfTestPageCut") {
            // What a program asks while the connection is broken has one answer, and what was on
            // the screen is there once.
            _ = s?.typeInTerminal(#"clear; echo before; sleep 0.8; stty raw -echo; printf '\033[c'; a=$(dd bs=1 count=5 2>/dev/null); stty sane; echo "got $a" | cat -v; read x; echo "then <$x>" | cat -v"#, focus: false)
            await until("it runs") { text(s).contains("before") }
            await pause(0.2)
            log("cut: \(await sh(cut))")
            await until("asked and answered") { text(s).contains("got ") }
            await pause(1)
            _ = s?.typeInTerminal("", focus: false)
            await until("its end") { text(s).contains("then <") }
            log("screen: \(flat(text(s)))")
        }
        if does("tabs") {
            // One that does something, as a program sees it.
            _ = s?.typeInTerminal(windows ? "ping -n 30 127.0.0.1" : "sleep 30", focus: false)
            await pause(2)
            log("in front: \(await s?.foregroundProgram().map { "\($0.name) prompt \($0.atPrompt)" } ?? "-"); title “\(s?.tabTitle ?? "")”")
        }
        if given("selfTestPhase") == "leave" {
            _ = await be.runScript(#"mkdir -p "$1" && printf 'line one\n' > "$1/notes 中.txt""#, arguments: [dir])
            _ = s?.typeInTerminal(windows ? #"0..3000 | % { "n$_."; Start-Sleep -Milliseconds 20 }"# : #"i=0; while :; do echo "n$i."; i=$((i+1)); sleep 0.02; done"#, focus: false)
            await until("it counts") { text(s).contains("n5.") }
            center.openTab(t)
            let idle = center.active
            await until("a prompt") { text(idle).contains("PS ") || text(idle).contains("$ ") }
            _ = idle?.typeInTerminal(DroppedPaths.cd(dir), focus: false)
            c.editForTests(dir + "/notes 中.txt", sudo: false)
            await until("the editor") { text(center.active).contains("line one") }
            await pause(1)
            log("quitting at \(counted(text(s))); there \(await sh("\(program) at \(address) list | tr ',' '\\n' | grep -c '\"id\"'"))")
            NSApp.terminate(nil)
            return await pause(8)
        }
        await finish(be)
    }

    private static func fileWork(_ dir: String, _ be: RemoteBackend, _ files: RemoteFilesViewController, _ windows: Bool) async {
        func done(_ what: String, _ f: () async throws -> Void) async { do { try await f(); log("\(what): ok") } catch { log("\(what): \(error)") } }
        let fm = FileManager.default, mine = fm.temporaryDirectory.appendingPathComponent("from mac \(getpid())"), back = fm.temporaryDirectory.appendingPathComponent("back \(getpid())")
        try? fm.createDirectory(at: mine.appendingPathComponent("sub/更深"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: back, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: mine); try? fm.removeItem(at: back) }
        let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        try? big.write(to: mine.appendingPathComponent("数据 1.bin"))
        try? Data("deep".utf8).write(to: mine.appendingPathComponent("sub/更深/x'y.txt"))
        await done("a folder") { try await be.mkdir(dir) }
        files.setFollowForTests(false)
        files.navigate(to: dir)
        for _ in 0..<50 where files.currentDirForTests != dir { await pause(0.1) }
        log("path \(files.crumbTitlesForTests)")
        for _ in 0..<20 where files.statusTextForTests.isEmpty { await pause(0.1) }
        log("over it: “\(files.statusTextForTests)”")
        files.upload([mine], to: dir)
        let there = dir + "/" + mine.lastPathComponent
        var sent = false
        for _ in 0..<200 where !sent {
            await pause(0.1)
            let small = try? await be.stat(there + "/sub/更深/x'y.txt"), whole = try? await be.stat(there + "/数据 1.bin")
            sent = small != nil && whole?.size == 3_000_000
        }
        for _ in 0..<30 where files.displayNamesForTests.count < 2 { await pause(0.1) }
        log("sent \(sent); listed \(files.displayNamesForTests), over it: “\(files.statusTextForTests)”")
        let job = be.service.queue.download(there, toDirectory: back)
        await job.wait()
        log("fetched \((try? Data(contentsOf: back.appendingPathComponent(mine.lastPathComponent + "/数据 1.bin"))) == big), \((try? String(contentsOf: back.appendingPathComponent(mine.lastPathComponent + "/sub/更深/x'y.txt"), encoding: .utf8)) ?? "-")")
        await done("renamed") { try await be.rename(there, dir + "/b (2)") }
        log("copied there: \(await be.copyItems([(dir + "/b (2)", dir + "/copy")]) ?? "ok")")
        await done("moved") { try await be.move(dir + "/copy", dir + "/b (2)/copy") }
        await done("a new file") { try await be.createFile(dir + "/new.txt") }
        await done("not twice") { try await be.createFile(dir + "/new.txt") }
        if windows { _ = await be.runScript(#"printf h > "$1/secret.txt"; cmd //c attrib +h "$(cygpath -w "$1/secret.txt")""#, arguments: [dir]) }
        files.refreshForTests()
        await pause(1)
        log("listed \(files.displayNamesForTests)")
        await picture(files.view.window!, "use-files")
        // By commands there: what a folder has, archives of it, a search.
        files.selectForTests(dir + "/b (2)")
        files.computeSizeForTests()
        for _ in 0..<50 where files.computedSizeForTests(dir + "/b (2)") == nil { await pause(0.1) }
        log("size \(files.computedSizeForTests(dir + "/b (2)").map { "\($0 >> 20) MB" } ?? "-")")
        for (name, folder) in [("包 1.tar.gz", "包 1"), ("包 2.zip", "包 2")] {
            _ = await be.runScript(#"mkdir -p "$1/@at" && printf at > "$1/@at/-x""#, arguments: [dir])
            files.refreshForTests()
            await pause(0.6)
            await files.compressForTests([dir + "/b (2)", dir + "/@at"], as: name)
            files.refreshForTests()
            await pause(0.6)
            files.selectForTests(dir + "/" + name)
            files.extractForTests()
            var text: String?
            for _ in 0..<50 where text == nil { await pause(0.1); text = (try? await be.readPrefix(dir + "/\(folder)/b (2)/sub/更深/x'y.txt", length: 9)).map { String(decoding: $0, as: UTF8.self) } }
            log("\(name): \((try? await be.stat(dir + "/" + name))?.size ?? 0) bytes, back \(text ?? "-") \(await be.runScript(#"cmp "$1/数据 1.bin" "$2/b (2)/数据 1.bin" && cat "$2/@at/-x" && echo " same""#, arguments: [dir + "/b (2)", dir + "/\(folder)"]).stdout.prefix(7))")
            if let s = files.view.window?.attachedSheet { await picture(s, "use-archive"); files.view.window?.endSheet(s) }
        }
        await files.search("x'y", in: dir)
        log("found \(files.displayNamesForTests)")
        files.navigate(to: dir)
        await done("deleted") { try await be.delete(dir + "/b (2)") }
        files.goUpForTests()
        await pause(0.7)
        log("up: \(files.currentDirForTests ?? "-") \(files.crumbTitlesForTests)")
        files.navigate(to: "/")
        await pause(0.7)
        log("top: \(files.displayNamesForTests.prefix(8))")
        files.navigate(to: windows ? "/C:" : "/usr")
        await pause(0.7)
        log("\(files.currentDirForTests ?? "-"): \(files.displayNamesForTests.prefix(6))")
        files.navigate(to: dir + "/gone")
        await pause(0.7)
        log("one that is not there: “\(files.statusTextForTests)”")
        files.navigate(to: dir)
        await pause(0.4)
    }

    private static func agents(at host: String, _ dir: String, _ windows: Bool) async {
        AgentPreview.staysBackForTests = true
        var p = AppContext.shared.settings.preferences
        p.agentEnabled = true
        AppContext.shared.updatePreferences(p)
        await AgentService.shared.readyForTests()
        guard let a = Program("claude-code") else { return log("no agent socket of this app") }
        defer { a.end(); unlink(AgentWire.sshConfigPath) }
        func call(_ tool: String, _ args: [String: JSONValue]) async -> String {
            await a.call(tool, args).trimmingCharacters(in: .newlines).replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "⏎")
        }
        let h: JSONValue = .string(host), f = dir + "/agent 中.txt"
        log("hosts: \(await call("list_hosts", [:]))")
        log("run: \(await call("run_command", ["host": h, "command": "echo $BASH_VERSION; pwd; uname -s; ls | head -3"]))")
        log("in a folder: \(await call("run_command", ["host": h, "command": .string("mkdir -p '\(dir)' && cd '\(dir)' && pwd")])) \(await call("run_command", ["host": h, "command": "pwd; echo 你好 | cat", "cwd": .string(dir)]))")
        log("not there: \(await call("run_command", ["host": h, "command": "echo never", "cwd": .string(dir + "/gone")]))")
        log("write: \(await call("write_file", ["host": h, "path": .string(f), "content": "one\ntwo 二\nthree\n"]))")
        log("edit: \(await call("edit_file", ["host": h, "path": .string(f), "old_string": "two 二", "new_string": "TWO"]))")
        log("read: \(await call("read_file", ["host": h, "path": .string(f)]))")
        let long: JSONValue = windows ? "ping -n 61 127.0.0.1" : "sleep 61"
        log("timed out: \(await call("run_command", ["host": h, "command": long, "timeout_seconds": 2]))")
        await pause(1)
        log("still runs: \(await call("run_command", ["host": h, "command": .string(windows ? "ps -W | grep -ci ping" : "pgrep -fl 'sleep [6]1' | cut -c1-200")]))")
        log("job: \(await call("run_command", ["host": h, "command": .string("for i in 1 2 3; do echo step $i; sleep 1; done; echo done"), "job": "try-1", "timeout_seconds": 1]))")
        log("job again: \(await call("run_command", ["host": h, "job": "try-1", "timeout_seconds": 20]))")
        _ = await call("run_command", ["host": h, "command": "rm -rf ~/.cache/carterm/jobs/try-1; rmdir ~/.cache/carterm/jobs ~/.cache/carterm ~/.cache"])
        log("open_terminal: \(await call("open_terminal", ["host": h, "directory": .string(dir)]))")
        await pause(1.5)
        log("show: \(await call("show_in_files", ["host": h, "path": .string(f)]))")
        log("tabs: \(await call("list_tabs", [:]))")
    }
}
#endif
