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
        await until("not there") { !sheet().contains("- |") && sheet().contains("Tailscale 都") }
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
        log("given up: \(ctx.settings.savedHosts.map(\.name)), on \(Hub.shared.host ?? "-"); it knows this Mac \(await sh("\(program) at \(address) who"))")

        // Wanted.
        PageJoin.show(in: w)
        code = await digits()
        PageJoin.currentForTests?.typeForTests(address, code)
        PageJoin.currentForTests?.goForTests()
        await until("what it brings") { HubJoin.currentForTests != nil }
        HubJoin.currentForTests?.joinForTests()
        await until("joined", 30) { HubJoin.currentForTests == nil }
        guard let name = Hub.shared.host, let t = ctx.target(for: name) else { return log("not joined") }
        await until("heard") { HubLogins.shared.last > .distantPast }
        log("on \(name), \(t.page?.address ?? "-"), ours \(Hub.shared.isOurs), others \(Hub.shared.others); found \(servers.found[t].map { "\($0.system) \($0.version) \($0.terminals.count)" } ?? "-"); list \(ctx.hostAliases())")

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
        log("of it \(Machines.count(on: name)), by the service \(HubMove.kept)")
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
        holder.contentViewController = HubPopover()
        holder.orderBack(nil); await pause(0.5); await picture(holder, "page-popover"); holder.close()
        MachineSettings.present(name, in: w)
        await pause(0.4)
        if let s = w.attachedSheet { await picture(s, "page-settings"); w.endSheet(s) }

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
        log("renamed: on \(Hub.shared.host ?? "-"), \(Hub.shared.target?.page?.address ?? "-"); machines \(ctx.settings.savedHosts.map(\.name))")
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
#endif
