#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

extension DebugDesignTests {
    /// `-selfTest linkedMachines -selfTestKeeper YES -selfTestAgentSSHFile <config with there and
    /// inner> -selfTestServerHome <a folder there>` (technical-design.md §23.14 第 3 步): a real
    /// Linux server that has machines of its own becomes a service in one network with this
    /// Mac's, and from then on the machines of both are one list: what each had, two of one
    /// name, what is changed, called otherwise and deleted on either side, what is asked first,
    /// and who keeps the tabs of a machine.
    static func linkedMachines(_ c: MainWindowController) async {
        let center = c.centerForTests, w = place(c, NSSize(width: 1100, height: 640)), ctx = AppContext.shared, hub = Hub.shared, servers = ServerPrograms.shared, store = ctx.settings
        guard let home = UserDefaults.standard.string(forKey: "selfTestServerHome"), home.hasPrefix("/tmp/carterm-trial-"), !home.contains(" "), let there = ctx.target(for: "there") else { return log("no server given") }
        func until(_ what: String, _ seconds: Double = 15, _ f: () async -> Bool) async {
            let from = Date()
            var ok = await f()
            while !ok, Date().timeIntervalSince(from) < seconds { await pause(0.2); ok = await f() }
            log("\(what): \(ok), after \(String(format: "%.1f", Date().timeIntervalSince(from))) s")
        }
        let file = "\(home)/.config/carterm/hosts.json"
        func object(_ s: String) -> JSON.Object { if case .object(let o)? = try? JSONText(s).value { o } else { .init() } }
        /// The list there, as its file has it.
        func its() async -> JSON.Object { object(await servers.run("cat \(file)", on: there).stdout) }
        func put(_ o: JSON.Object) async { _ = await servers.run("printf '%s' '\(JSON.object(o).flat)' > \(file)", on: there) }
        func mine() -> JSON.Object { SettingsValues(store).hostsObject(home: DemoMode.home ?? NSHomeDirectory()) }
        /// Ids are long, and other ones each run.
        func who(_ id: String) -> String { id == Linked.shared.id(of: "there") ? "<there>" : id == Linked.shared.id(of: Machines.mac) ? "<mac>" : "<\(id.prefix(4))…>" }
        func show(_ all: JSON.Object) -> String {
            all.keys.sorted().map { n -> String in
                let o = all.object(n) ?? .init()
                let parts = ["hostName", "user", "port", "proxyJump", "color", "remoteCommand", "from", "keeper", "serviceId"].compactMap { k -> String? in
                    switch o[k] {
                    case .string(let s)?: "\(k)=\(["keeper", "serviceId"].contains(k) ? who(s) : s)"
                    case .number(let d)?: "\(k)=\(Int(d))"
                    default: nil
                    }
                }
                return "\(n)[\(parts.joined(separator: " "))]"
            }.joined(separator: " ")
        }
        hub.set(nil)
        c.setZoom(nil)
        if !c.filesForTests.view.isHidden { c.toggleFilesPanel(nil) }
        for h in [SavedHost(name: "box", hostName: "10.0.4.21", user: "lin", port: 2222), SavedHost(name: "web-prod", hostName: "203.0.113.20", user: "deploy")] { store.saveHost(h) }
        var red = store.hostSettings(for: "web-prod")
        (red.color, red.remoteCommand) = (.red, "htop")
        store.setHostSettings(red, for: "web-prod")
        center.openTab(nil); await pause(0.5)
        center.openTab(there)
        let first = center.active
        await until("there from this Mac") { first?.stateText == L("已连接") }
        // It has machines of its own, one of them by a name that this Mac has for another.
        let made = await servers.run("mkdir -p \(home)/.config/carterm && printf '%s' '{\"box\":{\"hostName\":\"192.168.7.7\",\"user\":\"root\"},\"cam\":{\"hostName\":\"192.168.7.8\"}}' > \(file)", on: there)
        log("its own list written: status \(made.status); this Mac has \(show(mine()))")

        // One more service: one network, one list.
        let sheet = Task { await HubMove.begin(there, in: w) }
        await until("sheet") { HubSheet.currentForTests != nil }
        await pause(0.3)
        HubSheet.currentForTests?.goForTests()
        await until("joined", 50) { HubSheet.currentForTests == nil || HubSheet.currentForTests?.problemForTests != nil }
        if let p = HubSheet.currentForTests?.problemForTests { log("problem: \(p)") }
        if let s = w.attachedSheet { w.endSheet(s) }
        _ = await sheet.value
        await until("one network", 25) { Linked.shared.isMember("there") }
        await LinkedMachines.shared.looked()
        await until("its machines are here", 20) { ctx.savedHost(named: "cam") != nil }
        log("trouble \(Linked.shared.trouble["there"] ?? "none"); inner kept by \(hub.chosen(for: "inner") ?? "-"), it gets in there \(HubLogins.shared.isReady("inner", on: "there"))")
        log("here:  \(show(mine()))")
        log("there: \(show(await its()))")
        log("shared \(LinkedMachines.shared.shared); there calls box \(HubLogins.shared.name(of: "box", on: there)), inner \(HubLogins.shared.name(of: "inner", on: there)); its box@ is \(HubLogins.shared.name(here: "box", on: there)) here")
        await picture(w, "machines-one")

        // Changed there, as a page or an editor does: one more machine, another port, and what
        // is asked first: a machine that is red no more, and what runs when it is connected.
        var list = await its()
        list["db"] = .object(object(#"{"hostName":"10.0.4.30","user":"pg"}"#))
        if var b = list.object("box") { b["port"] = .number(2200); list["box"] = .object(b) }
        if var p = list.object("web-prod") { (p["color"], p["remoteCommand"]) = (nil, .string("tmux new -A -s prod")); list["web-prod"] = .object(p) }
        await put(list)
        let again = Task { await Linked.shared.link(there) }
        await until("asked", 20) { w.attachedSheet != nil }
        func words(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(words) }
        if let q = w.attachedSheet {
            await pause(0.6)
            log("asked: \(q.contentView.map(words)?.filter { !$0.isEmpty } ?? [])")
            await picture(w, "machines-asked")
            // 都改回去.
            w.endSheet(q, returnCode: .alertSecondButtonReturn)
        }
        await again.value
        await LinkedMachines.shared.looked()
        await until("there has it back", 20) { (await its()).object("web-prod")?["color"] == .string("red") }
        log("here:  \(show(mine()))")
        log("there: \(show(await its()))")

        // Changed here: one is called otherwise, one is deleted.
        if var h = ctx.savedHost(named: "box") {
            h.name = "box2"
            store.saveHost(h, replacing: "box")
            hub.renamed("box", "box2")
        }
        ctx.remove("db")
        await LinkedMachines.shared.looked()
        // The name is free again: the other machine that had it there goes by it.
        await until("there follows", 20) { let o = await its(); return o["box2"] != nil && o["db"] == nil && !o.keys.contains { $0.hasPrefix("box@") } }
        log("here:  \(show(mine()))")
        log("there: \(show(await its()))")

        // Deleted there.
        list = await its()
        list["box2"] = nil
        await put(list)
        await Linked.shared.link(there)
        await until("gone here", 20) { ctx.savedHost(named: "box2") == nil }

        // Who keeps the tabs of a machine.
        log("inner kept by \(hub.chosen(for: "inner") ?? "whoever opens it"); there says \((await its()).object("inner")?["keeper"].map { if case .string(let s) = $0 { who(s) } else { "?" } } ?? "nobody")")
        hub.keep("inner", by: nil)
        await LinkedMachines.shared.looked()
        await until("nobody there either", 20) { (await its()).object("inner")?["keeper"] == nil }
        log("here:  \(show(mine()))")
        log("there: \(show(await its()))")
        for s in center.sessions where s.target != nil { center.closeTab(s.id, quietly: true) }
    }
}
#endif
