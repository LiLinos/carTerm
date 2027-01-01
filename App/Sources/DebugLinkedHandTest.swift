#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import WebRemote

extension DebugDesignTests {
    /// `-selfTest linkedHand` (technical-design.md §23.14 第 2 步): the group of devices, the
    /// buttons of a service's popover, the sheet for taking a service out and the one for
    /// handing its tabs on, and the switch of a machine. Nothing is connected: who is in the
    /// network and what the others keep is given as this Mac's own service would say it.
    static func linkedHand(_ c: MainWindowController) async {
        let store = AppContext.shared.settings, center = c.centerForTests, w = place(c, NSSize(width: 1240, height: 720)), hub = Hub.shared, panel = c.sessionsForTests
        let hosts = [SavedHost(name: "desk-pc", hostName: "10.0.4.21", user: "lin"), SavedHost(name: "studio", hostName: "10.0.4.30", user: "lin"), SavedHost(name: "gpu-01", hostName: "10.8.0.24", user: "lin", port: 2222),
                     SavedHost(name: "build-box", hostName: "build-box.lan", user: "ci"), SavedHost(name: "web-prod", hostName: "203.0.113.20", user: "deploy")]
        hosts.forEach { store.saveHost($0) }
        var red = store.hostSettings(for: "web-prod"); red.color = .red; store.setHostSettings(red, for: "web-prod")
        hub.set(nil)
        c.setZoom(nil)
        if panel.view.isHidden { c.toggleSessionsPanel(nil) }
        center.openTab(nil); await pause(0.7)
        hub.add("nas"); hub.add("desk-pc")
        for (m, k) in [("gpu-01", "nas"), ("build-box", "desk-pc"), ("web-prod", "desk-pc")] { hub.keep(m, by: k) }
        HubWatch.shared.delayForTests = ["nas": 0.0031, "desk-pc": 0.0212]
        let mac = WebAccess.shared.macID, nas = "22222222-2222-4222-8222-222222222222", pc = "33333333-3333-4333-8333-333333333333"
        // Two more of the network that this Mac does not use: one on a machine here, and one
        // that has no machine here and has been away for a month (图 3).
        let studio = "44444444-4444-4444-8444-444444444444", old = "55555555-5555-4555-8555-555555555555"
        let servicesBefore = LinkedMachines.shared.setServicesForTests(["studio": studio])
        func member(_ key: String, _ id: String, _ name: String, service: Bool, by: String, url: String? = nil, mark: String? = nil) -> [String: Any] {
            var m: [String: Any] = ["key": key, "id": id, "name": name, "service": service, "by": by]
            (m["url"], m["mark"]) = (url, mark)
            return m
        }
        func tab(_ n: Int, _ title: String, _ host: String?, _ hangs: String) -> [String: Any] {
            var t: [String: Any] = ["id": "aaaaaaaa-0000-4000-8000-00000000000\(n)", "title": title, "hangs": hangs]
            t["host"] = host
            return t
        }
        func said(_ ofPC: [[String: Any]]) -> Data {
            let all: [String: Any] = [
                "t": "members", "key": "k-mac", "id": mac, "standing": "member", "handed": [Any](),
                "services": [member("k-mac", mac, "MacBook Pro", service: true, by: ""), member("k-nas", nas, "nas", service: true, by: mac, url: "https://nas.example.ts.net"),
                             member("k-pc", pc, "desk-pc", service: true, by: mac, url: "https://desk-pc.example.ts.net"),
                             member("k-studio", studio, "studio", service: true, by: nas, url: "https://studio.example.ts.net", mark: "square #c5c4c1 #403e3a"),
                             member("k-old", old, "old-mini", service: true, by: nas, url: "https://old-mini.example.ts.net", mark: "diamond #c5c4c1 #403e3a")],
                "devices": [member("k-1", "bbbbbbbb-0000-4000-8000-000000000001", "iPhone", service: false, by: mac),
                            member("k-2", "bbbbbbbb-0000-4000-8000-000000000002", "iPad mini", service: false, by: nas),
                            member("k-3", "bbbbbbbb-0000-4000-8000-000000000003", "desk-pc 上的 Chrome", service: false, by: pc),  // l10n: ignore
                            member("k-4", "bbbbbbbb-0000-4000-8000-000000000004", "old-mini 上的 Safari", service: false, by: old)],  // l10n: ignore
                "known": [pc: ["here": true, "tabs": ofPC], nas: ["here": true, "tabs": [tab(4, "train.py", nil, "here"), tab(5, "nvtop", "gpu-01", "ssh")]],
                          studio: ["here": true, "ago": 2, "tabs": [tab(6, "blender --background render.blend", nil, "here")]], old: ["here": false, "ago": 2_592_000, "tabs": [Any]()]],
            ]
            return (try? JSONSerialization.data(withJSONObject: all)) ?? Data()
        }
        let ids = ["nas": nas, "desk-pc": pc]
        Linked.shared.setForTests(said([tab(1, #"npm run dev · C:\Users\lin\code\shop-web"#, nil, "here"), tab(2, "nightly · pnpm --filter @shop/api build", "build-box", "tmux"),
                                        tab(3, "tail -f /var/log/nginx/access.log", "web-prod", "ssh")]), ids: ids)
        await pause(0.4)
        log("one network: nas \(Linked.shared.isMember("nas")), desk-pc \(Linked.shared.isMember("desk-pc")); devices \(Linked.shared.everyDevice.map { "\($0.name) by \($0.from ?? "this Mac")" })")
        log("cells: \(panel.cellsForTests.joined(separator: " | "))")
        log("a click on the devices: \(panel.devicesMenuForTests())")
        await picture(w, "hand-list")

        // What a service's popover offers.
        func buttons(_ v: NSView) -> [String] { ((v as? NSButton).map { $0.isHidden ? [] : [$0.title] } ?? []) + v.subviews.flatMap(buttons) }
        let oldKey = Linked.shared.others.first { $0.name == "old-mini" }.map(Linked.key(other:)) ?? "?"
        for (key, name) in [("nas", "hand-popover"), (Machines.mac, "hand-popover-mac"), ("studio", "hand-popover-unused"), (oldKey, "hand-popover-other")] {
            let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
            holder.isReleasedWhenClosed = false
            let p = HubPopover(key)
            holder.contentViewController = p
            holder.orderBack(nil)
            await pause(0.2)
            log("popover of \(Linked.shared.other(key: key)?.name ?? Machines.name(key)): \(HubPopover.said(key)) \(buttons(p.view).filter { !$0.isEmpty }), \(Int(p.view.fittingSize.width)) wide")
            await picture(holder, name)
            holder.close()
        }
        // All of them in the settings, and what the menu of a row offers.
        if let prefs = (NSApp.delegate as? AppDelegate)?.showSettings(.services), let pw = prefs.window {
            pw.orderBack(nil)
            await pause(0.5)
            log("in the settings: \(prefs.services.rowsForTests.joined(separator: "; "))")
            for k in ["desk-pc", oldKey] {
                prefs.services.select(k)
                await pause(0.3)
                await picture(pw, k == oldKey ? "hand-settings-other" : "hand-settings")
            }
            pw.close()
        }
        for k in [Machines.mac, "nas", "studio", "gpu-01"] {
            let m = Machines.menu(k, in: c)
            log("menu of \(Machines.name(k)): \(m.items.map { $0.isSeparatorItem ? "|" : $0.title }.joined(separator: " "))")
        }
        // Its page cannot be given out there while web access is on: the popover says why, and
        // what helps.
        func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { $0.isHidden || $0.stringValue.isEmpty ? [] : [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        let refused = #"{"state":"failed","why":"Access denied: serve config denied\n\nUse 'sudo tailscale serve --bg 41731'.\nTo not require root, use 'sudo tailscale set --operator=$USER' once."}"#
        if let t = Machines.target("nas"), let way = WebWay(Data(refused.utf8)) {
            DemoMode.defaults?.set(true, forKey: "webAccess")
            WebAccess.shared.heard(way, from: t)
            // As wide as the popover makes itself for its longest line.
            let p = HubPopover("nas")
            let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
            holder.isReleasedWhenClosed = false
            holder.contentViewController = p
            holder.setContentSize(p.view.fittingSize)
            holder.orderBack(nil)
            await pause(0.2)
            log("popover of nas, its page refused: \(texts(p.view).filter { $0.contains("Tailscale") }) \(buttons(p.view).filter { !$0.isEmpty }.prefix(1)), \(Int(p.view.fittingSize.width)) wide")
            await picture(holder, "hand-popover-page")
            WebAccess.shared.heard(nil, from: t)
            DemoMode.defaults?.set(false, forKey: "webAccess")
            await pause(0.2)
            log("and without that: \(buttons(p.view).filter { !$0.isEmpty })")
            holder.close()
        }

        // One that this Mac does not use leaves the list: no table, and the devices that it let in go along.
        if let m = Linked.shared.other(key: oldKey) {
            HubMove.remove(m, called: m.name, in: w)
            await pause(1.0)
            func said(_ v: NSView) -> [String] { ((v as? NSButton).map { [$0.title + ($0.state == .on ? " ☑" : "")] } ?? (v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(said) }
            if let s = w.attachedSheet {
                log("removing one that is not used: \(said(s.contentView!).filter { !$0.isEmpty })")
                drawn(s, "remove-other")
                w.endSheet(s)
            }
            await pause(0.4)
        }
        // Taking one out, and where its tabs go (图 3).
        HubMove.take("desk-pc", in: w)
        await pause(0.7)
        log("take: \(HubHandSheet.currentForTests?.stateForTests ?? "no sheet")")
        if let s = w.attachedSheet { await picture(s, "hand-take"); w.endSheet(s) }
        await pause(0.5)
        // Handing its tabs on before it is shut down.
        HubMove.hand("desk-pc", in: w)
        await pause(0.7)
        HubHandSheet.currentForTests?.chooseForTests(again: Machines.mac)
        await pause(0.2)
        log("hand on: \(HubHandSheet.currentForTests?.stateForTests ?? "no sheet")")
        if let s = w.attachedSheet { await picture(s, "hand-on"); w.endSheet(s) }
        await pause(0.5)
        // One that keeps nothing.
        Linked.shared.setForTests(said([]), ids: ids)
        HubMove.take("desk-pc", in: w)
        await pause(0.6)
        log("take, nothing kept: \(HubHandSheet.currentForTests?.stateForTests ?? "no sheet")")
        if let s = w.attachedSheet { await picture(s, "hand-take-empty"); w.endSheet(s) }
        await pause(0.4)

        // The switch of a machine without a service; one with a service has none.
        for (key, name) in [("gpu-01", "hand-switch"), ("nas", "")] {
            c.editMachine(key)
            await pause(0.6)
            MachineSettings.currentForTests?.showForTests(.start)
            await pause(0.3)
            log("\(key): programs keep running \(MachineSettings.currentForTests?.holdsForTests ?? "no sheet")")
            if let s = MachineSettings.windowForTests {
                if !name.isEmpty { await picture(s, name) }
                MachineSettings.endForTests()
            }
            await pause(0.4)
        }

        // Who keeps its tabs, as a page asks for it (§23.15): a service, one that is none, nobody.
        for id in [Linked.shared.id(of: "nas").map { JSON.string($0) } ?? .null, .string(UUID().uuidString), .null] as [JSON] {
            let a = await WebSettings.answer(.keep(n: 1, name: "gpu-01", was: "gpu-01", set: JSON.Object([("keeper", id)])), device: UUID())
            log("a page sets the keeper: \(a.map { "\($0)" } ?? "-") → \(hub.chosen(for: "gpu-01").map(Machines.name) ?? "whoever opens them")")
        }

        // This Mac uses none of them, and its own service is in the network all the same (a page
        // has brought it in): the services are listed, the machines keep their marks.
        hub.set(nil)
        _ = LinkedMachines.shared.setServicesForTests(["studio": studio, "nas": nas, "desk-pc": pc])
        Linked.shared.setForTests(said([]), ids: [:])
        await pause(0.5)
        log("using none: alone \(hub.isAlone), cells: \(panel.cellsForTests.prefix(7).joined(separator: " | "))")
        await picture(w, "hand-list-none")
        Linked.shared.setForTests(nil)
        _ = LinkedMachines.shared.setServicesForTests(servicesBefore)
        HubWatch.shared.delayForTests = [:]
        hub.set(nil)
        await pause(0.3)
        log("alone again \(hub.isAlone): \(panel.shownForTests.map(Machines.name).joined(separator: ", "))")
        hosts.forEach { AppContext.shared.remove($0.name) }
        for s in center.sessions { center.closeTab(s.id, quietly: true) }
    }
    /// `-selfTest linkedHandLive -selfTestKeeper YES -selfTestPhase ssh|tmux|kept|take|wiped|adopt
    /// -selfTestAgentSSHFile <config with there and inner> -selfTestServerHome <a folder there>`:
    /// a real Linux server becomes a service in one network with this Mac's own; a tab on
    /// another machine goes to it and back: one on a plain login, one in tmux (also while the
    /// service is away), one that the machine's own program holds; the service is taken out
    /// with the sheet; it is deleted on its machine behind carTerm's back; and this Mac takes
    /// a tab over as a page asks for it. One phase a run, each short.
    static func linkedHandLive(_ c: MainWindowController) async {
        let center = c.centerForTests, w = place(c, NSSize(width: 1240, height: 640)), ctx = AppContext.shared, hub = Hub.shared, servers = ServerPrograms.shared
        let phase = UserDefaults.standard.string(forKey: "selfTestPhase") ?? "ssh"
        guard UserDefaults.standard.string(forKey: "selfTestServerHome") != nil, let there = ctx.target(for: "there"), let inner = ctx.target(for: "inner") else { return log("no server given") }
        func until(_ what: String, _ seconds: Double = 15, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.1) }
            log("\(what): \(f()), after \(String(format: "%.1f", Date().timeIntervalSince(from))) s")
        }
        func text(_ s: SessionViewController?) -> String { s?.surfaceForTests?.text(history: true) ?? "" }
        func counted(_ s: SessionViewController?) -> String {
            let n = text(s).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.compactMap { $0.hasPrefix("n") && $0.hasSuffix(".") ? Int($0.dropFirst().dropLast()) : nil }
            return "\(n.first ?? -1)…\(n.last ?? -1), gaps \(zip(n, n.dropFirst()).count { $1 != $0 + 1 })"
        }
        /// The number that the counter in it has shown last.
        func last(_ s: SessionViewController?) -> Int {
            text(s).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.compactMap { $0.hasPrefix("n") && $0.hasSuffix(".") ? Int($0.dropFirst().dropLast()) : nil }.max() ?? -1
        }
        func keeper(_ s: SessionViewController?) -> String { s.map { Machines.name($0.keptBy) } ?? "-" }
        func tabs() -> String { (center.tabBarForTests?.items ?? []).map { "\($0.mark.map { $0.glyph } ?? "-")\($0.away ? "○" : "") \($0.machine.map { "[\($0)] " } ?? "")\($0.title)" }.joined(separator: " | ") }
        func menu(_ s: SessionViewController?) -> [String] {
            guard let s else { return [] }
            return Machines.menu(Machines.key(s.target), in: c, tab: s).items.map { $0.isSeparatorItem ? "|" : ($0.state == .on ? "✓" : "") + ($0.title.isEmpty ? $0.attributedTitle?.string ?? "" : $0.title) }
        }
        func runs(_ id: UUID?, on t: SSHTarget) async -> Bool {
            await servers.refresh(t)
            return servers.found[t]?.terminals.contains { $0.id.lowercased() == id?.uuidString.lowercased() && !$0.ended } ?? false
        }
        hub.set(nil)
        c.setZoom(nil)
        // No list of the files there: a login from here begins in its user's own home.
        if !c.filesForTests.view.isHidden { c.toggleFilesPanel(nil) }
        var mine = ctx.settings.hostSettings(for: "inner")
        (mine.remoteCommand, mine.tmuxSession, mine.keepsPrograms) = (phase == "tmux" ? "tmux -L cttest -f /dev/null new -A -s hand" : nil, nil, false)
        ctx.settings.setHostSettings(mine, for: "inner")
        center.openTab(nil); await pause(0.5)
        center.openTab(there)
        let first = center.active
        await until("there from this Mac") { first?.stateText == L("已连接") }
        let sheet = Task { await HubMove.begin(there, in: w) }
        await until("sheet") { HubSheet.currentForTests != nil }
        await pause(0.3)
        HubSheet.currentForTests?.goForTests()
        await until("joined", 40) { HubSheet.currentForTests == nil || HubSheet.currentForTests?.problemForTests != nil }
        if let p = HubSheet.currentForTests?.problemForTests { log("problem: \(p)") }
        if let s = w.attachedSheet { w.endSheet(s) }
        _ = await sheet.value
        await until("one network", 25) { Linked.shared.isMember("there") }
        // The one of this run: a trial that was wiped behind carTerm's back leaves others of that name.
        let its = Linked.shared.id(of: "there") ?? "-"
        log("services \(Linked.shared.net?.services.map(\.name) ?? []), standing \(Linked.shared.net?.standing ?? "-"), trouble \(Linked.shared.trouble["there"] ?? "none"); it gets in to inner \(HubLogins.shared.isReady("inner", on: "there"))")
        // Whoever opens them keeps the tabs of inner: this Mac.
        hub.keep("inner", by: nil)

        switch phase {
        case "other":
            // This Mac does without it while something still runs there: it stays in the
            // network, is listed on its machine all the same, and leaves from here (§23.14 图 3).
            let panel = c.sessionsForTests
            if panel.view.isHidden { c.toggleSessionsPanel(nil) }
            center.openTab(there)
            let own = center.active
            await until("its own, kept there", 25) { own?.isLive == true && own?.isOnServer == true && own?.keptBy == "there" }
            await until("the network says where it runs", 25) { LinkedMachines.shared.service(on: "there")?.lowercased() == its.lowercased() }
            log("used: cells \(panel.cellsForTests.prefix(3).joined(separator: " | "))")
            hub.remove("there")
            await until("not used, and of the network", 20) { Linked.shared.unused(on: "there") != nil && !hub.names.contains("there") }
            await pause(1.5)
            func buttons(_ v: NSView) -> [String] { ((v as? NSButton).map { $0.isHidden || $0.title.isEmpty ? [] : [$0.title] } ?? []) + v.subviews.flatMap(buttons) }
            let p = HubPopover("there")
            _ = p.view
            log("not used: cells \(panel.cellsForTests.prefix(3).joined(separator: " | ")); popover \(HubPopover.said("there")) \(buttons(p.view)); its own goes on \(own?.isLive == true); before \(hub.before)")
            await picture(w, "hand-other-live")
            if let m = Linked.shared.unused(on: "there") {
                log("removed: \(await Linked.shared.takeOut(m, along: true) ?? "done")")
                await until("no member any more", 10) { Linked.shared.net?.service(its) == nil }
                await pause(0.5)
                log("then: cells \(panel.cellsForTests.prefix(3).joined(separator: " | ")); single \(Linked.shared.isSingle); services \(Linked.shared.net?.services.map(\.name) ?? [])")
            }
            // Those that earlier trials left in the list never come back: each has a row without a
            // machine, and leaves from there.
            let left = Linked.shared.others.filter { Linked.shared.other(key: Linked.key(other: $0)) != nil }
            log("left by earlier trials: \(left.map { "\($0.name) there \(Linked.shared.isThere($0).map { "\($0)" } ?? "unknown") popover \(HubPopover.said(Linked.key(other: $0)))" })")
            for m in left { if let why = await Linked.shared.takeOut(m, along: true) { log("not removed: \(why)") } }
            await until("only this Mac is left", 10) { Linked.shared.isSingle }
            await pause(0.4)
            log("cells \(panel.cellsForTests.prefix(3).joined(separator: " | ")); services \(Linked.shared.net?.services.map(\.name) ?? []), devices \(Linked.shared.everyDevice.map(\.name))")
        case "wiped":
            // All of it is deleted on the machine behind carTerm's back: when this Mac is
            // connected to it the next time, it does without it, and its key leaves the list.
            guard let home = UserDefaults.standard.string(forKey: "selfTestServerHome"), home.hasPrefix("/tmp/carterm-trial-"), !home.contains(" ") else { return log("not a trial's home") }
            let r = await servers.run("rm -rf \(home)/.carterm", on: there)
            log("deleted there: status \(r.status); a member still \(Linked.shared.net?.service(its) != nil)")
            center.openTab(there)
            await until("this Mac does without it", 25) { !hub.names.contains("there") }
            await until("no member any more", 8) { Linked.shared.net?.service(its) == nil }
            log("services \(Linked.shared.net?.services.map(\.name) ?? []); tabs: \(tabs()); kept by \(keeper(center.active))")
        case "ssh", "tmux":
            center.openTab(inner)
            let s = center.active
            await until("inner from this Mac", 20) { s?.stateText == L("已连接") && s?.isLive == true }
            await pause(0.8)
            // The trial's second machine does not let its shells be looked at: the shell says
            // where it is itself, as many do.
            s?.typeInTerminal(phase == "tmux" ? "clear; i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.2; done" : "cd /tmp && printf '\\033]7;file://localhost%s\\033\\\\' \"$PWD\" && echo here-$((40+2))", focus: false)
            await until("typed") { text(s).contains(phase == "tmux" ? "n3." : "here-42") }
            if phase == "ssh" { log("its folder, asked now: \(await s?.directoryNow() ?? "nil"); known \(s?.currentDirectory ?? "nil"); tty \(s?.remoteTTYForTests ?? "nil"); says by itself \(s?.reportsDirectory == true)") }
            log("hangs \(s?.hangs?.rawValue ?? "-"), kept by \(keeper(s)), takers \(s.map(Linked.shared.takers)?.map(Machines.name) ?? []), the bar would offer \(s.flatMap(Linked.shared.taker).map(Machines.name) ?? "-")")
            log("menu: \(menu(s))")
            guard let s else { break }
            log("to there: \(await Linked.shared.hand(s, to: "there") ?? "done")")
            await until("shown from there", 20) { s.keptBy == "there" && s.isLive == true && s.barMessageForTests == nil }
            await pause(1.2)
            if phase == "ssh" {
                s.typeInTerminal("pwd; echo there-$((40+3))", focus: false)
                await until("typed there") { text(s).contains("there-43") }
                log("the new login is in \(text(s).split(separator: "\n").last { $0.hasPrefix("/") } ?? "?"), changed hands \(s.handovers)")
            } else {
                let n = counted(s)
                await pause(1.0)
                log("the program went on: \(n) then \(counted(s)), changed hands \(s.handovers)")
            }
            log("tabs: \(tabs()); menu: \(menu(s).suffix(3)); there has it \(await runs(s.id, on: there))")
            await picture(w, "hand-\(phase)-there")
            if phase == "tmux" {
                // Its keeper goes away: this Mac takes it over from the bar.
                HubWatch.shared.unreachableForTests = ["there"]
                for t in [there, inner] { if let x = SSHCommandLine.closeMaster(t, controlPath: ctx.controlPath) { _ = await ProcessSSHRunner().run(x) } }
                await until("away", 12) { s.away != nil }
                await pause(0.4)
                log("bar “\(s.barMessageForTests ?? "")”, offers \(s.directTitleForTests ?? "nothing")")
                await picture(w, "hand-tmux-away")
                HubWatch.shared.unreachableForTests = []
                s.connectDirectlyForTests()
                await until("this Mac has taken it over", 25) { s.keptBy == Machines.mac && s.isLive == true && s.barMessageForTests == nil }
                await pause(1.2)
                let n = counted(s)
                await pause(0.8)
                log("goes on with this Mac: \(n) then \(counted(s)), changed hands \(s.handovers); tabs: \(tabs())")
                HubWatch.shared.changed(after: 0)
                await until("there is back and has let go", 25) { HubWatch.shared.away("there") == nil }
                await pause(2.0)
                log("there still has it \(await runs(s.id, on: there))")
                s.typeInTerminal("\u{3}", focus: false); await pause(0.3)
                s.typeInTerminal("tmux -L cttest kill-server", focus: false); await pause(0.8)
            } else {
                log("back: \(await Linked.shared.hand(s, to: Machines.mac) ?? "done")")
                await until("this Mac's again", 20) { s.keptBy == Machines.mac && s.isLive == true && s.barMessageForTests == nil }
                await pause(1.0)
                s.typeInTerminal("pwd; echo back-$((40+4))", focus: false)
                await until("typed back") { text(s).contains("back-44") }
                log("the new login is in \(text(s).split(separator: "\n").last { $0.hasPrefix("/") } ?? "?"), changed hands \(s.handovers); tabs: \(tabs())")
                await pause(1.5)
                log("there still has it \(await runs(s.id, on: there))")
            }
        case "adopt":
            // As a page asks for it (`WebAccess` passes it on): this Mac takes a tab over
            // from the service on `there`.
            let from = Linked.shared.id(of: "there") ?? ""
            await HubLogins.shared.add("inner", from: there)
            hub.keep("inner", by: "there")
            center.openTab(inner)
            guard let s = center.active else { return }
            await until("inner through there", 20) { s.stateText == L("已连接") && s.keptBy == "there" && s.isLive == true }
            await pause(0.8)
            s.typeInTerminal("cd /tmp && printf '\\033]7;file://localhost%s\\033\\\\' \"$PWD\" && echo here-$((40+2))", focus: false)
            await until("typed") { text(s).contains("here-42") }
            // One that carTerm shows goes on in its window.
            let shown = Linked.shared.adopt(s.id, from: from, .init(title: s.plainTitle, host: HubLogins.shared.name(of: "inner", on: there), hangs: "ssh", times: s.handovers), grid: nil)
            await until("the one that is shown is this Mac's", 20) { s.keptBy == Machines.mac && s.isLive == true && s.barMessageForTests == nil }
            await pause(1.0)
            s.typeInTerminal("pwd; echo back-$((40+4))", focus: false)
            await until("typed back") { text(s).contains("back-44") }
            log("asked for one that is shown: \(shown ?? "done"); the new login is in \(text(s).split(separator: "\n").last { $0.hasPrefix("/") } ?? "?"), changed hands \(s.handovers); there still has it \(await runs(s.id, on: there))")
            // One that carTerm does not show is opened in the window in front, under its id.
            let id = UUID(), n = center.sessions.count
            let other = Linked.shared.adopt(id, from: from, .init(title: "nightly", host: HubLogins.shared.name(of: "inner", on: there), hangs: "ssh", times: 3), grid: nil)
            await until("one that is not shown is opened here", 20) { center.sessions.count == n + 1 && center.sessions.contains { $0.id == id && $0.stateText == L("已连接") } }
            let new = center.sessions.first { $0.id == id }
            log("asked for one that is not shown: \(other ?? "done"); kept by \(keeper(new)), changed hands \(new?.handovers ?? -1); tabs: \(tabs())")
            // What cannot be this Mac's is refused in the page's own words.
            let unknown = Linked.shared.adopt(UUID(), from: from, .init(title: "x", host: "nowhere-known-here", hangs: "ssh", times: 0), grid: nil)
            let own = Linked.shared.adopt(UUID(), from: from, .init(title: "x", host: nil, hangs: "here", times: 0), grid: nil)
            log("a machine unknown here: \(unknown ?? "done"); the service's own terminal: \(own ?? "done"); tabs \(center.sessions.count)")
        case "kept":
            // Its own program holds its terminals: put there by the switch.
            mine.keepsPrograms = true
            ctx.settings.setHostSettings(mine, for: "inner")
            center.openTab(inner)
            let plain = center.active
            await until("inner from this Mac", 20) { plain?.stateText == L("已连接") && plain?.isLive == true }
            servers.wishChanged("inner", in: w)
            await until("the program is there", 40) { servers.found[inner]?.build.isEmpty == false }
            log("on inner: build \(servers.found[inner]?.build ?? "-"); the tab from before hangs on \(plain?.hangs?.rawValue ?? "-")")
            center.openTab(inner)
            guard let s = center.active else { break }
            await until("held by its program", 20) { s.isLive == true && s.isOnServer }
            await pause(0.8)
            s.typeInTerminal("clear; i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.2; done", focus: false)
            await until("counting") { text(s).contains("n3.") }
            log("hangs \(s.hangs?.rawValue ?? "-"), kept by \(keeper(s)); menu: \(menu(s).suffix(3))")
            var seen = [last(s)]
            log("to there: \(await Linked.shared.hand(s, to: "there") ?? "done")")
            await until("shown from there", 20) { s.keptBy == "there" && s.isLive == true && s.barMessageForTests == nil }
            await pause(1.5); seen.append(last(s))
            await pause(1.0); seen.append(last(s))
            log("with there the counter went on: \(seen), changed hands \(s.handovers); tabs: \(tabs())")
            await picture(w, "hand-kept-there")
            func listed(_ t: SSHTarget) async -> [String] {
                await servers.refresh(t)
                return (servers.found[t]?.terminals ?? []).map { "\($0.id.suffix(4)) \($0.host ?? "-")\($0.ended ? " ended" : "")" }
            }
            log("before it comes back: this tab \(s.id.uuidString.suffix(4)); on there \(await listed(there)); on inner \(await listed(inner))")
            log("back: \(await Linked.shared.hand(s, to: Machines.mac) ?? "done")")
            await pause(0.4)
            log("0.4 s later: on there \(await listed(there)); on inner \(await listed(inner)); rows \(text(s).split(separator: "\n").suffix(2).map { String($0.prefix(50)) })")
            await until("this Mac's again", 20) { s.keptBy == Machines.mac && s.isLive == true && s.barMessageForTests == nil }
            await pause(1.5)
            seen = [seen.last ?? -1, last(s)]
            await pause(1.0); seen.append(last(s))
            log("with this Mac it went on: \(seen), changed hands \(s.handovers); there still has it \(await runs(s.id, on: there)), inner has it \(await runs(s.id, on: inner))")
            log("its last rows: \(text(s).split(separator: "\n").suffix(2).map { String($0.prefix(60)) }); on there: \((servers.found[there]?.terminals ?? []).map { "\($0.id.suffix(4)) \($0.host ?? "-") ended \($0.ended)" }), this tab \(s.id.uuidString.suffix(4))")
            // Closed: it ends on its machine. Switched off: what was put there goes.
            for t in [s, plain].compactMap(\.self) { center.closeTab(t.id, quietly: true) }
            await pause(1.5)
            log("closed: inner has it \(await runs(s.id, on: inner))")
            mine.keepsPrograms = false
            ctx.settings.setHostSettings(mine, for: "inner")
            servers.wishChanged("inner", in: w)
            await until("taken away on inner", 20) { !hub.before.contains("inner") }
            // The service that has the list of machines hears of the switch.
            await pause(2.5)
            await servers.refresh(inner)
            log("on inner: build “\(servers.found[inner]?.build ?? "-")”, before \(hub.before)")
        default:
            // Taken out with the sheet: its own stays, the other machine's goes to this Mac.
            hub.keep("inner", by: "there")
            center.openTab(there)
            let own = center.active
            center.openTab(inner)
            guard let s = center.active else { break }
            await until("kept there", 25) { own?.isLive == true && s.isLive == true && s.isOnServer && s.keptBy == "there" }
            await pause(0.6)
            s.typeInTerminal("cd /tmp && echo here-$((40+2))", focus: false)
            await until("typed") { text(s).contains("here-42") }
            let its = ctx.settings.hostSettings(for: "inner")
            log("tabs: \(tabs()); popover: \(HubPopover.said("there").keeps); hangs \(s.hangs?.rawValue ?? "-") (command \(its.launchCommand ?? "none"), its own program \(its.keepsPrograms), on server \(s.isOnServer))")
            HubMove.take("there", in: w)
            await until("the sheet") { HubHandSheet.currentForTests != nil }
            await pause(0.4)
            HubHandSheet.currentForTests?.chooseForTests(again: Machines.mac)
            log("sheet: \(HubHandSheet.currentForTests?.stateForTests ?? "-")")
            if let a = w.attachedSheet { await picture(a, "hand-take-live") }
            HubHandSheet.currentForTests?.goForTests()
            await until("taken out", 30) { HubHandSheet.currentForTests == nil && !hub.names.contains("there") }
            await until("inner is this Mac's", 20) { s.keptBy == Machines.mac && s.isLive == true && s.barMessageForTests == nil }
            await pause(1.0)
            s.typeInTerminal("pwd; echo back-$((40+4))", focus: false)
            await until("typed back") { text(s).contains("back-44") }
            log("the new login is in \(text(s).split(separator: "\n").last { $0.hasPrefix("/") } ?? "?"); its own goes on \(own?.isLive == true); tabs: \(tabs())")
            log("one network \(Linked.shared.isMember("there")), out \(Linked.shared.isOut("there")), services \(Linked.shared.net?.services.map(\.name) ?? []), before \(hub.before)")
            Linked.shared.forgetOutForTests("there")
        }

        // This Mac does without it: what it has stays until it is closed, then all is taken away there.
        for s in center.sessions { center.closeTab(s.id, quietly: true) }
        // The list of machines that stays there is to say nothing that the next test is asked about.
        mine.remoteCommand = nil
        ctx.settings.setHostSettings(mine, for: "inner")
        await pause(phase == "tmux" ? 2.5 : 0.8)
        hub.set(nil)
        await until("all is taken away there", 30) { hub.before.isEmpty }
        // Its service is gone with its key: no member any more.
        await until("it has left the network", 8) { Linked.shared.net?.service(its) == nil }
        log("alone \(hub.isAlone), services left \(Linked.shared.net?.services.map(\.name) ?? [])")
    }
}
#endif
