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
            let f = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init), s = f.count > 1 ? center.sessions.dropFirst(Int(f[1]) ?? 0).first : nil
            let surface = s?.surfaceForTests
            var answer = "ok"
            switch f[0] {
            case "type": surface?.typeText(f[2], pressReturn: true)
            case "keys": surface?.typeText(f[2], pressReturn: false)
            case "press": if let k = TerminalKey(f[2]) { surface?.press(k) } else { answer = "?" }
            case "text": answer = surface?.text(history: f.count > 2) ?? ""
            case "screen": answer = surface?.visibleTextForTests ?? ""
            case "grid": answer = "\(surface?.gridForTests ?? "") phone \(s?.phoneGrid.map { "\($0.cols)x\($0.rows)" } ?? "-") view \(Int(surface?.view.frame.width ?? 0))x\(Int(surface?.view.frame.height ?? 0)) of \(Int(s?.view.bounds.width ?? 0))x\(Int(s?.view.bounds.height ?? 0))"
            case "select": if let s { center.select(s.id) }
            case "new": center.openTab(nil)
            case "close": if let s { center.closeTab(s.id, quietly: true) }
            case "rename": s?.rename(f[2])
            case "larger": surface?.runBindingAction("increase_font_size:2")
            case "restore": s?.restoreFromPhoneForTests()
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
            case "quit": write("ans-\(n)", "ok"); log("done"); return
            default: answer = "?"
            }
            write("ans-\(n)", answer)
            n += 1
        }
    }
}
#endif
