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
        func drawn(_ s: NSWindow, _ name: String) {
            guard let v = s.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds), let dir = UserDefaults.standard.string(forKey: "selfTestPictures") else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            s.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); v.bounds.fill() }
            NSGraphicsContext.restoreGraphicsState()
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/hub-\(name).png"))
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
        await until("done", 40) { if let r = HubSheet.currentForTests?.rowsForTests { last = r }; return HubSheet.currentForTests == nil || HubSheet.currentForTests?.problemForTests != nil }
        log("then \(last) \(HubSheet.currentForTests?.problemForTests ?? "")")
        if let s = w.attachedSheet { drawn(s, "sheet-after"); w.endSheet(s) }
        _ = await sheet.value
        log("on \(Hub.shared.host ?? "-"), build there \(servers.found[there]?.build ?? "-"), logs in to inner \(HubLogins.shared.isReady("inner"))")

        // A tab of the other machine: kept there, and what else goes there from here.
        center.openTab(inner)
        let s = center.active
        await until("inner through it", 25) { s?.isOnServer == true && s?.isLive == true }
        log("kept by \(s?.keeper?.value ?? "-"), \(s?.stateText ?? "")")
        await pause(1)
        s?.typeInTerminal("clear; cd /usr/share/doc; echo at-$PWD-$HOME", focus: false)
        await until("typed") { text(s).contains("at-/usr/share/doc-") && text(s).contains("/x/home") }
        await until("files and load from here") { s?.connectionState == .ready }
        s?.typeInTerminal("clear; i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.05; done", focus: false)
        await pause(3)
        log("its folder \(await s?.placeNow(first: true) ?? "-"); kept there: \(await kept()); of inner \(Machines.count(on: "inner")), by the service \(HubMove.kept)")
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
        holder.contentViewController = HubPopover()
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
#endif
