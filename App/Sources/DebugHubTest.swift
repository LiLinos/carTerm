#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// `-selfTest hub -selfTestAgentSSHFile <config with there and inner> -selfTestServerHome <a
/// folder there>` (technical-design.md §23.11): the service goes to `there`, a real Linux server
/// (nowhere near its user's own home), logs in to `inner` from it with a key of its own, and
/// comes back.
extension DebugDesignTests {
    static func hub(_ c: MainWindowController) async {
        let center = c.centerForTests, w = place(c, NSSize(width: 1100, height: 640)), servers = ServerPrograms.shared, ctx = AppContext.shared
        guard UserDefaults.standard.string(forKey: "selfTestServerHome") != nil, let there = ctx.target(for: "there"), let inner = ctx.target(for: "inner") else { return log("no server given") }
        func until(_ what: String, _ seconds: Double = 15, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.1) }
            log("\(what): \(f()), after \(String(format: "%.1f", Date().timeIntervalSince(from))) s")
        }
        func text(_ s: SessionViewController?) -> String { s?.surfaceForTests?.text(history: true) ?? "" }
        func kept() async -> String {
            await servers.refresh(there)
            return "\((servers.found[there]?.terminals ?? []).map { "\($0.program)@\($0.host ?? "-")\($0.shown ? "" : " unseen")\($0.ended ? " ended" : "")" })"
        }
        Hub.shared.set(nil)
        center.openTab(nil); await pause(0.6)
        center.openTab(inner)
        let direct = center.active
        await until("inner from this Mac") { direct?.stateText == L("已连接") }
        log("nobody else keeps it: \(direct?.isOnServer == false && direct?.keeper == nil)")

        // It goes there.
        let sheet = Task { await HubMove.begin(there, in: w) }
        await until("sheet") { HubSheet.currentForTests != nil }
        await pause(0.4)
        log("offers \(HubSheet.currentForTests?.rowsForTests ?? [])")
        if let s = w.attachedSheet { drawn(s, "sheet") }
        HubSheet.currentForTests?.goForTests()
        await pause(1.5)
        if let s = w.attachedSheet { drawn(s, "sheet-going") }
        var last: [String] = []
        func isDone() -> Bool {
            if let r = HubSheet.currentForTests?.rowsForTests { last = r }
            return HubSheet.currentForTests == nil || HubSheet.currentForTests?.problemForTests != nil
        }
        await until("done", 40) { isDone() || w.attachedSheet?.attachedSheet != nil }
        // The list of machines that was there says something else of a machine here: asked on
        // the sheet itself, where it can be answered.
        if let on = w.attachedSheet, let q = on.attachedSheet {
            func words(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(words) }
            await pause(0.8)
            log("asked on the sheet: \(q.contentView.map(words)?.filter { !$0.isEmpty } ?? [])")
            // Drawn by a window of its own, in front of the others.
            if let top = NSApp.orderedWindows.first { await picture(top, "hub-asked") }
            on.endSheet(q, returnCode: .alertSecondButtonReturn)
            await until("done after the answer", 40) { isDone() }
        }
        log("then \(last) \(HubSheet.currentForTests?.problemForTests ?? "")")
        if let s = w.attachedSheet { drawn(s, "sheet-after"); w.endSheet(s) }
        _ = await sheet.value
        log("on \(Hub.shared.names.first ?? "-"), build there \(servers.found[there]?.build ?? "-"), logs in to inner \(HubLogins.shared.isReady("inner", on: "there"))")

        // A tab of the other machine: kept there, and what else goes there from here.
        center.openTab(inner)
        let s = center.active
        await until("inner through it", 25) { s?.isOnServer == true && s?.isLive == true }
        log("kept by \(s?.keeper?.value ?? "-"), \(s?.stateText ?? "")")
        await pause(1)
        s?.typeInTerminal("clear; cd /usr/share/doc; echo at-$PWD-$HOME", focus: false)
        await until("typed") { text(s).contains("at-/usr/share/doc-") }
        await until("files and load from here") { s?.connectionState == .ready }
        s?.typeInTerminal("clear; i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.05; done", focus: false)
        await pause(3)
        log("its folder \(await s?.placeNow(first: true) ?? "-"); kept there: \(await kept()); of inner \(Machines.count(on: "inner")), by the service \(HubMove.kept("there"))")
        await picture(w, "through")
        // Its place here goes, then all connections at once.
        for t in [there, inner] { if let x = SSHCommandLine.closeMaster(t, controlPath: ctx.controlPath) { _ = await ProcessSSHRunner().run(x) } }
        await until("lost") { s?.barMessageForTests != nil }
        log("bar “\(s?.barMessageForTests ?? "")”")
        if s?.isRunning != true { s?.reconnect() }
        await until("again", 25) { s?.isLive == true && text(s).contains("n5.") }
        await until("both connected") { ctx.registry.isReady(there) && ctx.registry.isReady(inner) }
        let n = text(s).split(separator: "\n").compactMap { $0.hasPrefix("n") && $0.hasSuffix(".") ? Int($0.dropFirst().dropLast()) : nil }
        log("counted \(n.first ?? -1)…\(n.last ?? -1), gaps \(zip(n, n.dropFirst()).count { $1 != $0 + 1 })")

        let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        holder.isReleasedWhenClosed = false
        holder.contentViewController = HubPopover(Hub.shared.names.first ?? Machines.mac)
        holder.orderBack(nil)
        await pause(0.3)
        await picture(holder, "popover")
        holder.close()

        // It is not there: said, and another way is offered.
        let home = ServerService.homeForTests
        ServerService.homeForTests = "/tmp/carterm-nowhere"
        center.openTab(inner)
        let alone = center.active
        await until("cannot be reached") { alone?.barMessageForTests != nil }
        log("bar “\(alone?.barMessageForTests ?? "")”")
        await picture(w, "unreachable")
        alone?.connectDirectlyForTests()
        await until("directly") { alone?.barMessageForTests == nil && alone?.stateText == L("已连接") }
        log("kept by \(alone?.keeper?.value ?? "this Mac")")
        ServerService.homeForTests = home
        if let alone { center.closeTab(alone.id, quietly: true) }

        // Back here: what is kept there stays until it is closed.
        Hub.shared.set(nil)
        await pause(1)
        log("back here; before: \(Hub.shared.before); the tab goes on: \(s?.isLive == true); in what a restart gets: \(s?.savedTab?.keeper ?? "-")")
        center.openTab(inner)
        await until("a new one from here") { center.active?.stateText == L("已连接") }
        log("kept by \(center.active?.keeper?.value ?? "this Mac")")
        if let s { center.closeTab(s.id, quietly: true) }
        await until("closed: all is taken away there", 30) { Hub.shared.before.isEmpty }
        for s in center.sessions { center.closeTab(s.id, quietly: true) }
    }
}

extension DebugDesignTests {
    /// A sheet as it is drawn, wherever it is.
    static func drawn(_ s: NSWindow, _ name: String) {
        guard let v = s.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds), let dir = UserDefaults.standard.string(forKey: "selfTestPictures") else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        s.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); v.bounds.fill() }
        NSGraphicsContext.restoreGraphicsState()
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/hub-\(name).png"))
    }

    /// `-selfTest hubJoin -selfTestAgentSSHFile <as for hub> -selfTestServerHome <the home of a
    /// user there who has installed carTerm by hand>` (§23.12): this Mac joins, goes, and joins
    /// again; then it is taken away there.
    static func hubJoin(_ c: MainWindowController) async {
        let center = c.centerForTests, w = place(c, NSSize(width: 1100, height: 640)), servers = ServerPrograms.shared, ctx = AppContext.shared
        guard let home = UserDefaults.standard.string(forKey: "selfTestServerHome"), let there = ctx.target(for: "there") else { return log("no server given") }
        func until(_ what: String, _ seconds: Double = 15, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.1) }
            log("\(what): \(f()), after \(String(format: "%.1f", Date().timeIntervalSince(from))) s")
        }
        func on(_ command: String) async -> String { await servers.run(command, on: there).stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
        func macs() async -> String { await on("cat \(home)/.carterm/$(cat /proc/sys/kernel/hostname)/macs.json") }
        func join(_ name: String) async {
            let sheet = Task { await HubMove.begin(there, in: w) }
            await until("sheet") { HubJoin.currentForTests != nil }
            await pause(0.4)
            log("says \(HubJoin.currentForTests?.saidForTests ?? "-")")
            if let s = w.attachedSheet { drawn(s, name) }
            log("only looked at: \(await macs())")
            HubJoin.currentForTests?.joinForTests()
            await until("joined", 40) { HubJoin.currentForTests == nil }
            _ = await sheet.value
            await until("heard", 20) { Hub.shared.names.first == "there" && !Hub.shared.isOurs("there") }
            log("on \(Hub.shared.names.first ?? "-"), ours \(Hub.shared.isOurs("there")), others \(Hub.shared.others["there"] ?? 0); machines \(ctx.hostAliases())")
        }
        Hub.shared.set(nil)
        center.openTab(there); await until("connected") { center.active?.stateText == L("已连接") }
        await join("join")
        await until("logs in by itself to lab", 20) { HubLogins.shared.isReady("lab", on: "there") }
        log("inner \(HubLogins.shared.isReady("inner", on: "there")), macs \(await macs())")
        center.openTab(there)
        let s = center.active
        await until("a tab on it") { s?.isOnServer == true && s?.isLive == true }
        let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        holder.isReleasedWhenClosed = false
        holder.contentViewController = HubPopover(Hub.shared.names.first ?? Machines.mac)
        holder.orderBack(nil); await pause(0.3); await picture(holder, "popover"); holder.close()
        HubMove.take("there", in: w); await pause(0.5)
        if let a = w.attachedSheet { drawn(a, "leave"); log("the sheet: \(HubHandSheet.currentForTests?.stateForTests ?? "-")"); HubHandSheet.currentForTests?.goForTests() }
        await until("this Mac has it") { Hub.shared.names.isEmpty }
        await pause(2)
        log("before \(Hub.shared.before), the tab goes on \(s?.isLive == true); macs \(await macs())")
        if let s { center.closeTab(s.id, quietly: true) }
        await until("nothing of this Mac's is there", 20) { Hub.shared.before.isEmpty }
        await servers.refresh(there)
        log("its own go on: \(servers.found[there]?.terminals.count { !$0.ended } ?? -1), build \(servers.found[there]?.build ?? "-"); page \(await on(ServerService.page.line).prefix(60))")
        await join("again")
        log("taken away there: \(await on("\(home)/.carterm/bin/carterm-service remove; ls -a \(home)/.carterm 2>&1"))")
        servers.connected(there)
        await until("this Mac has it again") { Hub.shared.names.isEmpty && Hub.shared.before.isEmpty }
        for s in center.sessions { center.closeTab(s.id, quietly: true) }
    }
}

extension DebugDesignTests {
    /// `-selfTest download -selfTestServerFiles <folder with only the list> [-selfTestFile <the
    /// file by hand>]` (§23.7): the sheet, against a server on this Mac that is slow, breaks off,
    /// has nothing. What was kept before is put back.
    static func download(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 900, height: 520)), fm = FileManager.default, kept = ServerDownload.folder, aside = kept.appendingPathExtension("before-test")
        guard let f = ServerPrograms.files?.files["x86_64"], let from = f.url?.deletingLastPathComponent() else { return log("no list") }
        try? fm.removeItem(at: aside); try? fm.moveItem(at: kept, to: aside)
        defer { try? fm.removeItem(at: kept); try? fm.moveItem(at: aside, to: kept) }
        for way in ["fast", "slow", "cut", "none", "wrong", "dead"] {
            try? fm.removeItem(at: kept)
            var f = f
            f.url = from.appendingPathComponent(way + "/" + f.name)
            let began = Date(), its = f
            let got = Task { await ServerDownload.get(its, for: "debian_NAS", in: w) }
            func after() -> String { String(format: "%.1f s", Date().timeIntervalSince(began)) }
            func wait(_ s: Double, _ f: () -> Bool) async { let from = Date(); while !f(), Date().timeIntervalSince(from) < s { await pause(0.1) } }
            await pause(0.7)
            if let s = w.attachedSheet { await pause(0.8); await picture(s, "download-" + way); log("\(way): “\(ServerDownload.currentForTests?.saidForTests ?? "")”") } else { log("\(way): no sheet") }
            await wait(40) { ServerDownload.currentForTests == nil || ServerDownload.currentForTests?.hasStoppedForTests == true }
            if let d = ServerDownload.currentForTests {
                log("\(way): stopped after \(after()): \(d.saidForTests)")
                if let s = w.attachedSheet { await picture(s, "download-\(way)-stopped") }
                if way == "none", let own = UserDefaults.standard.string(forKey: "selfTestFile") {
                    d.pressForTests("/bin/ls"); log("another file: \(d.saidForTests)")
                    d.pressForTests(own)
                } else if way == "wrong" { d.pressForTests("again"); await pause(0.3); log("again: “\(d.saidForTests)” stopped \(d.hasStoppedForTests)"); d.pressForTests("cancel") } else { d.pressForTests("cancel") }
            }
            let u = await got.value
            log("\(way): \(u.map { ($0.lastPathComponent, ServerFiles.sum($0) == f.sum) }.map { "\($0)" } ?? "nothing") after \(after()); sheet gone \(w.attachedSheet == nil)")
        }
    }
}

extension DebugDesignTests {
    /// `-selfTest newer -selfTestServerFiles <list of an older service> -selfTestNewerFiles <list
    /// of ours> -selfTestAgentSSHFile … -selfTestServerHome …` (§23.7): the service is put on
    /// `there`, then carTerm is newer than it. It goes on while ours cannot be had and while it is
    /// downloaded, and is replaced with programs running.
    static func newer(_ c: MainWindowController) async {
        let center = c.centerForTests, w = place(c, NSSize(width: 1000, height: 560)), servers = ServerPrograms.shared, ctx = AppContext.shared, fm = FileManager.default
        guard UserDefaults.standard.string(forKey: "selfTestServerHome") != nil, let there = ctx.target(for: "there"), let older = ServerPrograms.files,
              let ours = UserDefaults.standard.string(forKey: "selfTestNewerFiles").flatMap({ try? String(contentsOfFile: $0 + "/list", encoding: .utf8) }).flatMap(ServerFiles.init) else { return log("not all given") }
        let kept = ServerDownload.folder, aside = kept.appendingPathExtension("before-test")
        try? fm.removeItem(at: aside); try? fm.moveItem(at: kept, to: aside)
        defer { try? fm.removeItem(at: kept); try? fm.moveItem(at: aside, to: kept) }
        func until(_ what: String, _ seconds: Double = 15, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.1) }
            log("\(what): \(f()), after \(String(format: "%.1f", Date().timeIntervalSince(from))) s")
        }
        func by(_ way: String) -> ServerFiles { var o = ours; for k in o.files.keys { let f = o.files[k]!; o.files[k]!.url = f.url!.deletingLastPathComponent().appendingPathComponent(way + "/" + f.name) }; return o }
        func popover(_ name: String) async {
            let h = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
            h.isReleasedWhenClosed = false
            h.contentViewController = HubPopover(Hub.shared.names.first ?? Machines.mac)
            h.orderBack(nil); await pause(0.3); await picture(h, "newer-" + name); h.close()
        }
        Hub.shared.set(nil)
        center.openTab(there); await until("connected") { center.active?.stateText == L("已连接") }
        let first = center.active
        let sheet = Task { await HubMove.begin(there, in: w) }
        await until("sheet") { HubSheet.currentForTests != nil }
        HubSheet.currentForTests?.goForTests()
        // That one cannot take keys of other machines from us: the sheet says so.
        await until("the older one is there", 30) { servers.found[there]?.build == older.build && (HubSheet.currentForTests == nil || HubSheet.currentForTests?.problemForTests != nil) }
        if let s = w.attachedSheet { w.endSheet(s) }
        _ = await sheet.value
        center.openTab(there)
        let s = center.active
        await until("a tab on it") { s?.isOnServer == true && s?.isLive == true }
        await pause(1)
        s?.typeInTerminal("clear; i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.05; done", focus: false)
        await pause(1)

        ServerPrograms.filesForTests = by("none")
        servers.connected(there)
        await until("cannot be had") { servers.missed != nil }
        log("there \(servers.found[there]?.build ?? "-"), “\(servers.missed ?? "")”; the tab goes on \(s?.isLive == true)")
        await popover("missed")
        ServerPrograms.filesForTests = by("slow")
        servers.connected(there)
        await until("comes") { servers.isComing }
        await popover("coming")
        await until("is there", 30) { servers.found[there]?.build == ours.build }
        await pause(1.5)
        let n = (s?.surfaceForTests?.text(history: true) ?? "").split(separator: "\n").compactMap { $0.hasPrefix("n") && $0.hasSuffix(".") ? Int($0.dropFirst().dropLast()) : nil }
        log("counted \(n.first ?? -1)…\(n.last ?? -1), gaps \(zip(n, n.dropFirst()).count { $1 != $0 + 1 }); missed \(servers.missed ?? "nothing"); live \(s?.isLive == true); kept \((try? fm.contentsOfDirectory(atPath: kept.path)) ?? [])")
        await popover("done")
        Hub.shared.set(nil)
        for x in [s, first].compactMap(\.self) { center.closeTab(x.id, quietly: true) }
        center.openTab(there)
        await until("all is taken away there", 30) { Hub.shared.before.isEmpty }
        for x in center.sessions { center.closeTab(x.id, quietly: true) }
    }
}
#endif
