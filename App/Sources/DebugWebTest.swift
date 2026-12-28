#if DEBUG
import AppKit
import SessionCore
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
        while center.sessions.count < 3 { center.openTab(nil); await pause(0.6) }
        WebAccess.shared.isOn = true
        for _ in 0..<100 where WebAccess.shared.port == nil { await pause(0.05) }
        guard let port = WebAccess.shared.port else { log("no port: \(WebAccess.shared.failure ?? "")"); return }
        func write(_ name: String, _ s: String) { try? s.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8) }
        write("ready", "\(port) \(WebAccess.shared.devices.showCode().digits)")
        var n = 1, settings: PreferencesWindowController?
        while true {
            guard let line = try? String(contentsOfFile: dir + "/cmd-\(n)", encoding: .utf8) else { await pause(0.02); continue }
            let f = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init), s = f.count > 1 ? WebAccess.tabs.dropFirst(Int(f[1]) ?? 0).first : nil
            let surface = s?.surfaceForTests
            var answer = "ok"
            switch f[0] {
            case "type": surface?.typeText(f[2], pressReturn: true)
            case "keys": surface?.typeText(f[2], pressReturn: false)
            case "press": if let k = TerminalKey(f[2]) { surface?.press(k) } else { answer = "?" }
            case "text": answer = surface?.text(history: f.count > 2) ?? ""
            case "screen": answer = surface?.visibleTextForTests ?? ""
            case "grid": answer = "\(surface?.gridForTests ?? "") view \(Int(surface?.view.frame.width ?? 0))x\(Int(surface?.view.frame.height ?? 0)) of \(Int(s?.view.bounds.width ?? 0))x\(Int(s?.view.bounds.height ?? 0))"
            case "select": if let s { center.select(s.id) }
            case "new": center.openTab(nil)
            case "close": if let s { center.closeTab(s.id, quietly: true) }
            case "rename": s?.rename(f[2])
            case "larger": surface?.runBindingAction("increase_font_size:2")
            case "size": w.setContentSize(NSSize(width: Double(f[1]) ?? 1240, height: Double(f[2]) ?? 780))
            case "forget": WebAccess.shared.devices.all.forEach(WebAccess.shared.remove)
            case "off": WebAccess.shared.isOn = false
            case "on":
                WebAccess.shared.isOn = true
                for _ in 0..<100 where WebAccess.shared.port == nil { await pause(0.05) }
                answer = "\(WebAccess.shared.port ?? 0)"
            case "devices": answer = WebAccess.shared.devices.all.map { "\($0.name) \(WebAccess.shared.isConnected($0))" }.joined(separator: ", ")
            case "tmux":
                c.attachTmux(session: f[1], on: nil)
                for _ in 0..<60 where center.active?.tmuxWindow == nil { await pause(0.1) }
                await pause(0.6)
                answer = center.sessions.enumerated().map { "\($0.offset) \($0.element.plainTitle) \($0.element.tmuxWindow == nil ? "shell" : "window")" }.joined(separator: ", ")
            case "theme":
                var p = AppContext.shared.settings.preferences
                p.themeID = f[1]
                AppContext.shared.updatePreferences(p)
            case "awake": answer = "\(WebAccess.shared.isAwakeForTests)"
            // reach on|off, power plug|battery|real
            case "reach": WebAccess.shared.staysAwake = f[1] == "on"
            case "power": WebAccess.shared.isPluggedInForTests = f[1] == "real" ? nil : f[1] == "plug"
            case "pid": answer = "\(getpid())"
            case "active": answer = center.active?.plainTitle ?? ""
            case "tabs": answer = center.sessions.enumerated().map { "\($0.offset) \($0.element.plainTitle)" }.joined(separator: ", ")
            case "live": answer = s?.liveSurface?.visibleTextForTests ?? ""
            case "code": answer = WebAccess.shared.devices.showCode().digits
            case "picture": await picture(w, f[1])
            case "settings":
                let p = settings ?? PreferencesWindowController()
                settings = p
                p.selectTab(p.tabTitles.firstIndex(of: L("网页访问")) ?? 0)
                if let pw = p.window { pw.orderBack(nil); await pause(0.6); await picture(pw, f[1]) }
            case "cost":
                let t = ContinuousClock.now
                let p = await surface?.picture(lines: Int(f[2]) ?? 0, id: -1) { _ in }
                surface?.endMirror(-1)
                answer = "\(p?.data.count ?? -1) bytes in \(t.duration(to: .now)), \(surface?.text(history: true)?.count ?? 0) characters in all"
            // Experiment S7 (docs/spikes/S7-report.md). loose none|window: a tab in no window, or in
            // one that is never shown; fit <tab> <columns>x<rows>; hand <tab>: into the Mac's
            // window; free <tab>: out of it, its program going on.
            case "loose": LooseTab.open(inWindow: f[1] == "window"); answer = "\(WebAccess.tabs.count - 1)"
            case "fit":
                let g = f[2].split(separator: "x").compactMap { Int($0) }, t = ContinuousClock.now
                if let s, g.count == 2, LooseTab.fit(s, g[0], g[1]) {
                    for _ in 0..<200 where surface?.gridForTests != f[2] { await pause(0.005) }
                    answer = "\(surface?.gridForTests ?? "") after \(t.duration(to: .now))"
                } else { answer = "?" }
            case "hand": if let s { WebAccess.looseForTests.removeAll { $0 === s }; center.takeInForTests(s) }
            case "free": if let s { center.letGoForTests(s); WebAccess.looseForTests.append(s) }
            case "shut": for x in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] { x.closeForTests() }
            case "windows": answer = "\(NSApp.windows.filter(\.isVisible).count) visible, \((NSApp.delegate as? AppDelegate)?.windowControllers.count ?? 0) of carTerm"
            case "draws": answer = "\(surface?.isRenderingForTests ?? false) in a window: \(surface?.view.window != nil), 1 pt = \(surface?.view.convertToBacking(NSSize(width: 1, height: 1)).width ?? 0) px, \(surface.map { "\($0.view.frame.size) cell \($0.cellWidth)" } ?? "")"
            // Whether terminals nobody sees are drawn, as in use and not as in other tests.
            case "covered": TerminalEngine.coveredWindowsDrawForTests = f[1] == "on"
            case "stats": answer = LooseTab.stats
            case "quit": write("ans-\(n)", "ok"); log("done"); return
            default: answer = "?"
            }
            write("ans-\(n)", answer)
            n += 1
        }
    }
}
/// A tab that belongs to no window of the Mac (experiment S7).
@MainActor
enum LooseTab {
    private static var hidden: [NSWindow] = []

    static func open(inWindow: Bool) {
        let s = SessionViewController(target: nil), size = NSRect(x: 0, y: 0, width: 800, height: 500)
        s.view.translatesAutoresizingMaskIntoConstraints = true
        s.view.frame = size
        if inWindow {
            let w = NSWindow(contentRect: size, styleMask: .borderless, backing: .buffered, defer: true)
            w.isReleasedWhenClosed = false
            w.contentView?.addSubview(s.view)
            hidden.append(w)
        }
        WebAccess.looseForTests.append(s)
        s.start()
    }

    /// The tab's view as large as its terminal needs for so many cells.
    static func fit(_ s: SessionViewController, _ columns: Int, _ rows: Int) -> Bool {
        guard let t = s.surfaceForTests, let z = t.viewSize(cols: columns, rows: rows) else { return false }
        s.view.layoutSubtreeIfNeeded()
        let v = s.view.frame.size, now = t.view.frame.size
        s.view.translatesAutoresizingMaskIntoConstraints = true
        s.view.setFrameSize(NSSize(width: v.width - now.width + z.width, height: v.height - now.height + z.height))
        s.view.layoutSubtreeIfNeeded()
        return true
    }

    /// Seconds of CPU so far, the main thread's alone, and the memory it takes.
    static var stats: String {
        var r = rusage(), v = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        getrusage(RUSAGE_SELF, &r)
        _ = withUnsafeMutablePointer(to: &v) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        let main = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        return String(format: "%.3f %.3f %.1f", s(r.ru_utime) + s(r.ru_stime), main, Double(v.phys_footprint) / 1048576)
    }
}
#endif
