#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import WebRemote

extension DebugDesignTests {
    /// The page for a phone (technical-design.md §21), driven from outside: a browser looks at
    /// it while files in `-selfTestWebDir` (`cmd-<n>`, answered in `ans-<n>`) say what happens
    /// on the Mac.
    static func web(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1240, height: 780)), center = c.centerForTests
        c.setZoom(.terminal)
        guard let dir = UserDefaults.standard.string(forKey: "selfTestWebDir") else { log("no folder"); return }
        let again = UserDefaults.standard.bool(forKey: "selfTestAgain")
        while !again, center.sessions.count < 3 { center.openTab(nil); await pause(0.6) }
        WebAccess.shared.isOn = true
        for _ in 0..<100 where WebAccess.shared.port == nil { await pause(0.05) }
        guard let port = WebAccess.shared.port else { log("no port: \(WebAccess.shared.failure ?? "")"); return }
        func write(_ name: String, _ s: String) { try? s.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8) }
        write("ready", "\(port) \(again ? "" : WebAccess.shared.showCode())")
        var n = 1, settings: PreferencesWindowController?
        // A window as it draws itself, without the screen.
        func drawn(_ x: NSWindow, _ name: String) {
            guard let v = x.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        while true {
            guard let line = try? String(contentsOfFile: dir + "/cmd-\(n)", encoding: .utf8) else { await pause(0.02); continue }
            let f = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init), s = f.count > 1 ? WebAccess.tabs.dropFirst(Int(f[1]) ?? 0).first : nil
            let surface = s?.surfaceForTests
            var answer = "ok"
            switch f[0] {
            case "type" where f.count > 2: surface?.typeText(f[2], pressReturn: true)
            case "keys" where f.count > 2: surface?.typeText(f[2], pressReturn: false)
            case "press" where f.count > 2: if let k = TerminalKey(f[2]) { surface?.press(k) } else { answer = "?" }
            case "text": answer = surface?.text(history: f.count > 2) ?? ""
            case "screen": answer = surface?.visibleTextForTests ?? ""
            case "grid": answer = "\(surface?.gridForTests ?? "") view \(Int(surface?.view.frame.width ?? 0))x\(Int(surface?.view.frame.height ?? 0)) of \(Int(s?.view.bounds.width ?? 0))x\(Int(s?.view.bounds.height ?? 0))"
            case "select": if let s { center.select(s.id) }
            case "new": center.openTab(nil)
            case "close": if let s { center.closeTab(s.id, quietly: true) }
            case "rename": s?.rename(f[2])
            case "larger": surface?.runBindingAction("increase_font_size:2")
            case "size": w.setContentSize(NSSize(width: Double(f[1]) ?? 1240, height: Double(f[2]) ?? 780))
            case "forget": WebAccess.shared.devices.forEach(WebAccess.shared.remove)
            case "off": WebAccess.shared.isOn = false
            case "on":
                WebAccess.shared.isOn = true
                for _ in 0..<100 where WebAccess.shared.port == nil { await pause(0.05) }
                answer = "\(WebAccess.shared.port ?? 0)"
            case "devices": answer = WebAccess.shared.devices.map { "\($0.name) \(WebAccess.shared.isConnected($0))" }.joined(separator: ", ")
            case "tmux":
                c.attachTmux(session: f[1], on: nil)
                for _ in 0..<60 where center.active?.tmuxWindow == nil { await pause(0.1) }
                await pause(0.6)
                answer = center.sessions.enumerated().map { "\($0.offset) \($0.element.plainTitle) \($0.element.tmuxWindow == nil ? "shell" : "window")" }.joined(separator: ", ")
            // server <host> [<session>]: a tab on a server, or a tmux session there.
            case "join":
                // This Mac joins the carTerm on that machine (§23.11), as its user does by the sheet.
                if let t = AppContext.shared.target(for: f[1]) {
                    center.openTab(t)
                    for _ in 0..<100 where center.active?.stateText != L("已连接") { await pause(0.1) }
                    let sheet = Task { await HubMove.begin(t, in: w) }
                    for _ in 0..<80 where HubJoin.currentForTests == nil { await pause(0.1) }
                    HubJoin.currentForTests?.joinForTests()
                    _ = await sheet.value
                    for _ in 0..<150 where Hub.shared.names.first != t.value { await pause(0.1) }
                }
                answer = Hub.shared.names.first ?? "-"
            // linked: the services of the network as this Mac lists them, and the rows of its machines.
            case "linked":
                let l = Linked.shared
                answer = "services \(l.net?.services.map(\.name) ?? []), not used here \(l.others.map(\.name)), single \(l.isSingle), devices \(l.everyDevice.map(\.name)); cells \(c.sessionsForTests.cellsForTests.prefix(8).joined(separator: " | "))"
            // expel <name>: a service that this Mac does not use is removed from here (§23.14).
            case "expel":
                if let m = Linked.shared.others.first(where: { $0.name == f[1] }) { answer = await Linked.shared.takeOut(m, along: true) ?? "done" } else { answer = "no such service" }
            // address <name> <where>: a machine joined by the address of its page (§23.13); then `server`.
            case "address": AppContext.shared.settings.saveHost(SavedHost(name: f[1], hostName: f[2], service: "x"))
            case "server":
                guard let t = AppContext.shared.target(for: f[1]) else { answer = "no such host"; break }
                let before = center.sessions.count
                if f.count > 2 { c.attachTmux(session: f[2], on: t) } else { center.openTab(t) }
                for _ in 0..<100 where f.count > 2 ? center.active?.tmuxWindow == nil : center.sessions.count == before || center.active?.isConnected != true { await pause(0.1) }
                await pause(1)
                answer = "\(WebAccess.tabs.firstIndex { $0 === center.active } ?? -1)"
            // direct <host> on|off (§23.7): with -selfTestAgentSSHFile and -selfTestServerHome.
            case "direct":
                guard let t = AppContext.shared.target(for: f[1]) else { answer = "no such host"; break }
                Hub.shared.set(f[2] == "on" ? f[1] : nil)
                if f[2] == "on" { if await Hub.reach(t) { ServerPrograms.shared.connected(t) } else { center.openTab(t) } }
                for _ in 0..<300 where WebAccess.shared.hasPage(on: t) != (f[2] == "on") { await pause(0.1) }
                answer = "\(WebAccess.shared.ways[f[1]].map { "\($0.address)" } ?? "none")"
            // logs <host>: the service gets to log in there from where it is.
            case "logs":
                guard let hub = Hub.shared.names.first.flatMap(Hub.shared.target) else { answer = "no service there"; break }
                answer = "\(await HubLogins.shared.add(f[1], from: hub))"
                ServerPrograms.shared.tellHub()
                await pause(2)
            // hostsheet <host> <picture>: the pages of its settings.
            case "hostsheet":
                func sheet(_ name: String) async {
                    await pause(1)
                    guard let x = w.attachedSheet else { return }
                    drawn(x, name)
                    w.endSheet(x)
                    await pause(0.5)
                }
                let key = f[1] == "mac" ? Machines.mac : f[1]
                for p in [MachineSettings.Page.connection, .look, .start] where key != Machines.mac || p != .connection {
                    MachineSettings.present(key, in: w, page: p)
                    await sheet("\(f[2])-\(p)")
                }
            case "theme":
                var p = AppContext.shared.settings.preferences
                p.themeID = f[1]
                AppContext.shared.updatePreferences(p)
            case "awake": answer = "\(WebAccess.shared.isAwakeForTests)"
            case "reach": WebAccess.shared.staysAwake = f[1] == "on"
            // The window closed with what runs in it; the Dock icon.
            case "away": w.performClose(nil); await pause(0.4); answer = "on the screen \(w.isVisible), in the background \(BackgroundWindows.shared.all.count)"
            case "dock":
                _ = (NSApp.delegate as? AppDelegate)?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false); await pause(0.4)
                answer = "on the screen \(w.isVisible), in the background \(BackgroundWindows.shared.all.count), windows \((NSApp.delegate as? AppDelegate)?.windowControllers.count ?? 0)"
            // carTerm closed, the page goes on (§23.8).
            case "alone": WebAccess.shared.goesOnAlone = f[1] == "on"; await pause(0.3)
            case "leave": write("ans-\(n)", "ok"); await pause(0.2); NSApp.terminate(nil); await pause(20); log("still here"); return
            case "sessions": answer = WebAccess.tabs.map { "\($0.id.uuidString.prefix(8)) \($0.plainTitle)\($0.isLoose ? " loose" : "")" }.joined(separator: ", ")
            case "pid": answer = "\(getpid())"
            case "active": answer = center.active?.plainTitle ?? ""
            case "tabs": answer = center.sessions.enumerated().map { "\($0.offset) \($0.element.plainTitle)" }.joined(separator: ", ")
            case "live": answer = s?.liveSurface?.visibleTextForTests ?? ""
            case "code": answer = WebAccess.shared.showCode()
            case "picture": await picture(w, f[1])
            case "settings":
                let p = settings ?? PreferencesWindowController()
                settings = p
                p.selectTab(f.count > 2 ? Int(f[2]) ?? 0 : p.tabTitles.firstIndex(of: L("网页访问")) ?? 0)
                if let pw = p.window { pw.orderBack(nil); await pause(0.6); drawn(pw, f[1]) }
            case "cost":
                let t = ContinuousClock.now
                let p = await surface?.picture(lines: Int(f[2]) ?? 0, id: -1) { _ in }
                surface?.endMirror(-1)
                answer = "\(p?.data.count ?? -1) bytes in \(t.duration(to: .now)), \(surface?.text(history: true)?.count ?? 0) characters in all"
            // Tabs of no window (§22.5): hand <tab>: into the window here; loose: the numbers of them.
            case "loose": answer = DeviceTabs.shared.sessions.map { l in "\(WebAccess.tabs.firstIndex { $0 === l } ?? -1) \(l.surfaceForTests?.gridForTests ?? "?") \(l.view.isHidden ? "unseen" : "seen")" }.joined(separator: ", ")
            case "hand": if let s, let w = (NSApp.delegate as? AppDelegate)?.windowControllers.first { DeviceTabs.shared.hand(s, to: w) }
            case "menu":
                let m = BackgroundWindows.shared.menuItem.submenu!
                BackgroundWindows.shared.menuNeedsUpdate(m)
                answer = m.items.map(\.title).joined(separator: " | ")
            case "shut": for x in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] { x.closeForTests() }
            case "windows": answer = "\(NSApp.windows.filter(\.isVisible).count) visible, \((NSApp.delegate as? AppDelegate)?.windowControllers.count ?? 0) of carTerm"
            case "draws": answer = "\(surface?.isRenderingForTests ?? false) in a window: \(surface?.view.window != nil), 1 pt = \(surface?.view.convertToBacking(NSSize(width: 1, height: 1)).width ?? 0) px, \(surface.map { "\($0.view.frame.size) cell \($0.cellWidth)" } ?? "")"
            // Whether terminals nobody sees are drawn, as in use and not as in other tests.
            case "covered": TerminalEngine.coveredWindowsDrawForTests = f[1] == "on"
            case "stats": answer = Usage.now
            case "quit": write("ans-\(n)", "ok"); log("done"); return
            default: answer = "?"
            }
            write("ans-\(n)", answer)
            n += 1
        }
    }
}
@MainActor
private enum Usage {
    /// Seconds of CPU so far, the main thread's alone, and the memory it takes.
    static var now: String {
        var r = rusage(), v = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        getrusage(RUSAGE_SELF, &r)
        _ = withUnsafeMutablePointer(to: &v) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        let main = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        return String(format: "%.3f %.3f %.1f", s(r.ru_utime) + s(r.ru_stime), main, Double(v.phys_footprint) / 1048576)
    }
}
#endif
