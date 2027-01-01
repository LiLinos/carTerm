#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// `-selfTest linked` (technical-design.md §23.14 第 1 步): the list and the tabs with this Mac
/// alone, with the services of two more machines, and with one of those away. Nothing is
/// connected: the tabs of other machines are drawn from what such tabs would say.
extension DebugDesignTests {
    static func linked(_ c: MainWindowController) async {
        let store = AppContext.shared.settings, center = c.centerForTests, w = place(c, NSSize(width: 1240, height: 720)), hub = Hub.shared, panel = c.sessionsForTests
        for h in [SavedHost(name: "desk-pc", hostName: "10.0.4.21", user: "lin"), SavedHost(name: "gpu-01", hostName: "10.8.0.24", user: "lin", port: 2222),
                  SavedHost(name: "build-box", hostName: "build-box.lan", user: "ci"), SavedHost(name: "web-prod", hostName: "203.0.113.20", user: "deploy"),
                  SavedHost(name: "analytics-warehouse-readonly-replica", hostName: "warehouse-replica-03.internal.example.com", user: "analytics", port: 2222, proxyJump: "nas")] { store.saveHost(h) }
        var red = store.hostSettings(for: "web-prod"); red.color = .red; store.setHostSettings(red, for: "web-prod")
        hub.set(nil)
        c.setZoom(nil)
        if panel.view.isHidden { c.toggleSessionsPanel(nil) }
        center.openTab(nil); await pause(0.7)
        center.openTab(nil); await pause(0.7)
        func rows() -> String { panel.shownForTests.map(Machines.name).joined(separator: ", ") }
        func said() -> String { panel.cellsForTests.joined(separator: " | ") }

        // This Mac alone: as ever.
        log("alone \(hub.isAlone): \(rows()); a plus over the services \(panel.addForTests != nil)")
        log("cells: \(said())")
        log("tabs: \(center.tabBarForTests?.items.map { "\($0.machine ?? "-")/\($0.title)/\($0.mark.map { $0.glyph } ?? "-")" } ?? [])")
        await picture(w, "alone")

        // Two more that keep tabs, and who keeps the others'.
        hub.add("nas"); hub.add("desk-pc")
        for (m, k) in [("gpu-01", "nas"), ("build-box", "desk-pc"), ("web-prod", "desk-pc")] { hub.keep(m, by: k) }
        HubWatch.shared.delayForTests = ["nas": 0.0031, "desk-pc": 0.0212]
        await pause(0.4)
        log("with two more, alone \(hub.isAlone): \(rows())")
        log("cells: \(said())")
        log("keeper of gpu-01 as wanted \(hub.chosen(for: "gpu-01") ?? "-"), in use \(hub.target("gpu-01").flatMap(hub.keeper)?.value ?? "none yet: no key there")")
        log("who can keep gpu-01: \(HubMove.keepers(of: "gpu-01", in: w).items.map { ($0.state == .on ? "✓" : "") + ($0.title.isEmpty ? $0.attributedTitle?.string ?? "" : $0.title) })")
        log("what can be added: \(HubMove.menu(in: w) { _ in }.items.map { $0.isSeparatorItem ? "|" : $0.title })")
        // The plus over the services, by a press in the window where it is drawn.
        if let r = panel.addForTests {
            let at = NSPoint(x: r.midX, y: r.midY)
            func press(_ t: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            var opened = "nothing"
            // Posted on the main thread, before the menu waits for the mouse.
            let o = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                nonisolated(unsafe) let m = n.object as? NSMenu
                MainActor.assumeIsolated {
                    opened = "\((m?.items ?? []).map { $0.isSeparatorItem ? "|" : $0.attributedTitle?.string ?? $0.title })"
                    m?.perform(#selector(NSMenu.cancelTrackingWithoutAnimation), with: nil, afterDelay: 0.1, inModes: [.eventTracking, .common])
                }
            }
            // A list passes no press on to its buttons while its window is not the key one.
            w.makeKey()
            let hit = w.contentView?.superview?.hitTest(at)
            if let down = press(.leftMouseDown), let up = press(.leftMouseUp) { NSApp.postEvent(up, atStart: true); w.sendEvent(down) }
            await pause(0.3)
            NotificationCenter.default.removeObserver(o)
            log("\(opened == "nothing" ? "FAILED: " : "")the plus at \(Int(r.minX - panel.view.convert(panel.view.bounds, to: nil).minX)) of \(Int(panel.view.bounds.width)), \(Int(r.width))x\(Int(r.height)), under it \(hit.map { "\(type(of: $0)) \($0.toolTip ?? "")" } ?? "nothing"), opens \(opened)")
        } else { log("FAILED: no plus over the services") }
        log("row menu of gpu-01: \(menuOfRow("gpu-01", panel))")
        log("row menu of nas: \(menuOfRow("nas", panel))")

        // The tabs as they are with such machines: the mark of who keeps each, the machine in words.
        func item(_ machine: String, _ keeper: String, _ title: String, away: Bool = false, waits: Bool = false) -> TabBarView.Item {
            let sign = TabSign(machine: machine, keeper: keeper, name: Machines.name(machine), alone: hub.isAlone), t = sign.title(title)
            return .init(id: UUID(), title: t.rest, subtitle: "", connected: !away, mark: AppContext.shared.hostMark(sign.mark), machine: t.machine, away: away,
                         color: AppContext.shared.hostColor(Machines.target(machine))?.nsColor)
        }
        func tabs(away: Bool) -> [TabBarView.Item] {
            [item(Machines.mac, Machines.mac, "shop-web"), item(Machines.mac, Machines.mac, "claude"), item("nas", "nas", "train.py"), item("gpu-01", "nas", "nvtop"),
             item("gpu-01", "nas", "gpu-01 agent-deck"), item("desk-pc", "desk-pc", "npm run dev", away: away), item("build-box", "desk-pc", "nightly", away: away),
             item("web-prod", "desk-pc", "tail -f /var/log/nginx/access.log", away: away), item("analytics-warehouse-readonly-replica", Machines.mac, "psql")]
        }
        var all = tabs(away: false)
        center.tabBarForTests?.update(items: all, selected: all[0].id)
        await pause(0.3)
        await picture(w, "linked")

        // One of them is away: its tabs, and nothing else.
        HubWatch.shared.setAwayForTests("desk-pc", since: Date(timeIntervalSinceNow: -620))
        await pause(0.3)
        all = tabs(away: true)
        center.tabBarForTests?.update(items: all, selected: all[6].id)
        center.statusForTests.updateAway(["desk-pc"])
        log("cells, one away: \(said())")
        await pause(0.3)
        await picture(w, "away")
        // With room for it, the strip says who is away.
        c.toggleFilesPanel(nil); await pause(0.5)
        all.removeSubrange(1...3)
        center.tabBarForTests?.update(items: all, selected: all[3].id)
        center.statusForTests.updateAway(["desk-pc"])
        await pause(0.4)
        log("strip says “\(center.statusForTests.shownForTests)”")
        await picture(w, "away-wide")
        c.toggleFilesPanel(nil); await pause(0.3)

        for (key, name) in [("nas", "popover"), ("desk-pc", "popover-away"), (Machines.mac, "popover-mac")] {
            let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
            holder.isReleasedWhenClosed = false
            holder.contentViewController = HubPopover(key)
            holder.orderBack(nil)
            await pause(0.2)
            log("\(key): \(HubPopover.said(key))")
            await picture(holder, name)
            holder.close()
        }

        // Back to this Mac alone.
        HubWatch.shared.setAwayForTests("desk-pc", since: nil)
        hub.set(nil)
        await pause(0.3)
        log("alone again \(hub.isAlone): \(rows()); before \(hub.before); keeper of gpu-01 \(hub.chosen(for: "gpu-01") ?? "-")")
        for h in ["desk-pc", "gpu-01", "build-box", "web-prod", "analytics-warehouse-readonly-replica"] { AppContext.shared.remove(h) }
        for s in center.sessions { center.closeTab(s.id, quietly: true) }
    }

    /// `-selfTest linkedLive -selfTestAgentSSHFile <config with there and inner> -selfTestServerHome
    /// <a folder there>`: a real Linux server becomes one more service; the tabs say who keeps
    /// them; it goes away and comes back, and what it kept is attached again with all that was
    /// printed meanwhile.
    static func linkedLive(_ c: MainWindowController) async {
        let center = c.centerForTests, w = place(c, NSSize(width: 1240, height: 640)), ctx = AppContext.shared, hub = Hub.shared, panel = c.sessionsForTests
        guard UserDefaults.standard.string(forKey: "selfTestServerHome") != nil, let there = ctx.target(for: "there"), let inner = ctx.target(for: "inner") else { return log("no server given") }
        func until(_ what: String, _ seconds: Double = 15, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.1) }
            log("\(what): \(f()), after \(String(format: "%.1f", Date().timeIntervalSince(from))) s")
        }
        func text(_ s: SessionViewController?) -> String { s?.surfaceForTests?.text(history: true) ?? "" }
        func counted(_ s: SessionViewController?) -> String {
            let n = text(s).split(separator: "\n").compactMap { $0.hasPrefix("n") && $0.hasSuffix(".") ? Int($0.dropFirst().dropLast()) : nil }
            return "\(n.first ?? -1)…\(n.last ?? -1), gaps \(zip(n, n.dropFirst()).count { $1 != $0 + 1 })"
        }
        func tabs() -> String { (center.tabBarForTests?.items ?? []).map { "\($0.mark.map { $0.glyph } ?? "-")\($0.away ? "○" : "") \($0.machine.map { "[\($0)] " } ?? "")\($0.title)" }.joined(separator: " | ") }
        hub.set(nil)
        c.setZoom(nil)
        if panel.view.isHidden { c.toggleSessionsPanel(nil) }
        // No list of the files there: a login from here begins in its user's own home.
        if !c.filesForTests.view.isHidden { c.toggleFilesPanel(nil) }
        center.openTab(nil); await pause(0.5)
        center.openTab(there)
        let first = center.active
        await until("there from this Mac") { first?.stateText == L("已连接") }

        // One more service.
        let sheet = Task { await HubMove.begin(there, in: w) }
        await until("sheet") { HubSheet.currentForTests != nil }
        await pause(0.3)
        log("offers \(HubSheet.currentForTests?.rowsForTests ?? [])")
        if let s = w.attachedSheet { drawn(s, "live-sheet") }
        HubSheet.currentForTests?.goForTests()
        await until("done", 40) { HubSheet.currentForTests == nil || HubSheet.currentForTests?.problemForTests != nil }
        log("problem: \(HubSheet.currentForTests?.problemForTests ?? "none")")
        if let s = w.attachedSheet { w.endSheet(s) }
        _ = await sheet.value
        log("joined \(hub.names), alone \(hub.isAlone); inner kept by \(hub.chosen(for: "inner") ?? "-"), it gets in there \(HubLogins.shared.isReady("inner", on: "there"))")

        // What was open stays; what is opened now is its own, and the other machine's is its too.
        center.openTab(there)
        let own = center.active
        center.openTab(inner)
        let other = center.active
        await until("kept there", 25) { own?.isLive == true && other?.isLive == true && other?.isOnServer == true }
        func keeper(_ s: SessionViewController?) -> String { s.map { Machines.name($0.keptBy) } ?? "-" }
        log("kept by: the old one \(keeper(first)), its own \(keeper(own)), inner \(keeper(other))")
        await pause(0.8)
        for s in [own, other] { s?.typeInTerminal("clear; i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.1; done", focus: false) }
        await until("counting") { text(own).contains("n3.") && text(other).contains("n3.") }
        HubWatch.shared.delayForTests = [:]
        log("tabs: \(tabs())")
        log("cells: \(panel.cellsForTests.joined(separator: " | "))")
        log("popover: \(HubPopover.said("there"))")
        await picture(w, "live")

        // It goes away: nothing leads there for a while.
        HubWatch.shared.unreachableForTests = ["there"]
        let cut = Date()
        for t in [there, inner] { if let x = SSHCommandLine.closeMaster(t, controlPath: ctx.controlPath) { _ = await ProcessSSHRunner().run(x) } }
        await until("lost") { own?.barMessageForTests != nil && other?.barMessageForTests != nil }
        log("at once: bar “\(other?.barMessageForTests ?? "")”, grey \(other?.away != nil)")
        await until("away", 8) { own?.away != nil && other?.away != nil }
        await pause(0.4)
        log("after \(String(format: "%.1f", Date().timeIntervalSince(cut))) s: its own “\(own?.barMessageForTests ?? "")”")
        log("inner “\(other?.barMessageForTests ?? "")”")
        log("the old one, which this Mac keeps: “\(first?.barMessageForTests ?? "")”, grey \(first?.away != nil)")
        log("tabs: \(tabs())")
        log("strip “\(center.statusForTests.shownForTests)”; cells: \(panel.cellsForTests.prefix(3).joined(separator: " | ")); popover: \(HubPopover.said("there"))")
        await picture(w, "live-away")

        // It is back: as after the network changed.
        HubWatch.shared.unreachableForTests = []
        let back = Date()
        HubWatch.shared.changed(after: 0)
        await until("attached again", 25) { own?.isLive == true && other?.isLive == true && own?.away == nil && other?.away == nil && own?.barMessageForTests == nil && other?.barMessageForTests == nil }
        log("back after \(String(format: "%.1f", Date().timeIntervalSince(back))) s")
        await pause(1.2)
        log("its own counted \(counted(own)); inner \(counted(other))")
        log("tabs: \(tabs()); strip “\(center.statusForTests.shownForTests)”")
        await picture(w, "live-back")

        // Whoever opens them again, and back.
        hub.keep("inner", by: nil)
        center.openTab(inner)
        let plain = center.active
        await until("inner from this Mac", 20) { plain?.stateText == L("已连接") }
        log("kept by \(keeper(plain)); tabs: \(tabs())")
        HubMove.keep("inner", by: "there", in: w)
        log("chosen again without a question: \(hub.chosen(for: "inner") ?? "-"), sheet \(w.attachedSheet != nil)")
        // One that it cannot get in to yet: asked first, then its key is put there.
        HubLogins.shared.drop("inner", on: "there")
        log("its login given up: gets in \(HubLogins.shared.isReady("inner", on: "there")), kept by \(hub.chosen(for: "inner") ?? "whoever opens it")")
        HubMove.keep("inner", by: "there", in: w)
        await until("asked") { w.attachedSheet != nil }
        if let s = w.attachedSheet { drawn(s, "live-ask"); w.endSheet(s, returnCode: .alertFirstButtonReturn) }
        await until("it gets in there again", 20) { HubLogins.shared.isReady("inner", on: "there") }
        log("kept by \(hub.chosen(for: "inner") ?? "-"), sheet \(w.attachedSheet != nil)")

        // This Mac does without it: what it has stays until it is closed, then all is taken away there.
        for s in [own, other, plain, first].compactMap(\.self) { center.closeTab(s.id, quietly: true) }
        await pause(0.5)
        hub.set(nil)
        await until("all is taken away there", 30) { hub.before.isEmpty }
        log("alone \(hub.isAlone), keeper of inner \(hub.chosen(for: "inner") ?? "-")")
        for s in center.sessions { center.closeTab(s.id, quietly: true) }
    }

    private static func menuOfRow(_ name: String, _ panel: SessionsPanelViewController) -> String {
        guard let i = panel.shownForTests.firstIndex(of: name) else { return "not in the list" }
        panel.tableForTests.selectRowIndexes([i], byExtendingSelection: false)
        return panel.rowMenuForTests().filter { !$0.hidden }.map(\.title).joined(separator: ", ")
    }
}
#endif
