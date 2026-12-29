#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// `-selfTest background` (technical-design.md §13 关窗口，程序留在后台): a window closed while
/// a program runs in it, brought back in each way there is, and ended for good.
/// `-selfTestExplains YES`: what is said the first time as well. `-selfTestKeeper YES
/// -selfTestPhase leave`, then `back`: such a window over a restart of carTerm (§20).
extension DebugDesignTests {
    static func background(_ c: MainWindowController) async {
        let app = NSApp.delegate as! AppDelegate, w = place(c, NSSize(width: 1100, height: 640)), center = c.centerForTests, back = BackgroundWindows.shared
        func state() -> String { "windows \(app.windowControllers.count), in the background \(back.all.count), on the screen \(w.isVisible)" }
        func rows(_ s: SessionViewController?) -> Int { s?.surfaceForTests?.position?.total ?? -1 }
        switch UserDefaults.standard.string(forKey: "selfTestPhase") {
        case "leave":
            c.newLocalTab(nil); await pause(0.8)
            center.active?.typeInTerminal("i=0; while :; do echo \"line $i\"; i=$((i+1)); sleep 0.02; done", focus: false)
            let other = app.makeWindow()
            _ = place(other, NSSize(width: 600, height: 300))
            other.newLocalTab(nil); await pause(0.8)
            w.performClose(nil); await pause(1.5)
            log("leave: \(state())")
            kill(getpid(), SIGTERM)
            return await pause(8)
        case "back":
            await pause(1)
            let hidden = back.all.first, s = hidden?.sessionControllers.first, before = rows(s)
            await pause(1)
            log("back: windows \(app.windowControllers.count), on the screen \(app.windowControllers.filter { $0.window?.isVisible == true }.count), in the background \(back.all.count); its program goes on: \(s?.surfaceForTests?.isAdoptedForTests == true), \(rows(s) - before) lines in 1 s")
            for w in app.windowControllers { w.closeForGood() }
            return
        default: break
        }

        // 1. Shells at their prompts only: closed for good, as ever.
        let idle = app.makeWindow()
        _ = place(idle, NSSize(width: 600, height: 300))
        idle.newLocalTab(nil); await pause(1)
        idle.window?.performClose(nil); await pause(0.3)
        log("1 at the prompt: keeps \(idle.keepsPrograms); \(state()), its own on the screen \(idle.window?.isVisible == true)")

        TerminalEngine.coveredWindowsDrawForTests = false
        // 2. A program that prints, a split, a second workspace.
        c.newLocalTab(nil); await pause(0.8)
        let counting = center.active
        counting?.typeInTerminal("i=0; while :; do echo \"line $i\"; i=$((i+1)); sleep 0.02; done", focus: false)
        center.split(nil, .right); await pause(0.8)
        center.active?.typeInTerminal("echo in the other half", focus: false)
        await pause(0.4)
        w.orderFrontRegardless(); await pause(0.5)
        let drew = counting?.surfaceForTests?.isDrawing == true
        let shape = "\(center.groups.map(\.sessions.count))", grid = counting?.surfaceForTests?.gridForTests ?? "", frame = w.frame
        if UserDefaults.standard.bool(forKey: "selfTestExplains") {
            UserDefaults.standard.removeObject(forKey: "backgroundWindowsExplained")
            w.performClose(nil); await pause(0.8)
            await picture(w, "explained")
            log("2 said the first time: \(w.attachedSheet != nil); \(state())")
            if let s = w.attachedSheet { w.endSheet(s, returnCode: .alertFirstButtonReturn) }
            await pause(0.4)
            UserDefaults.standard.removeObject(forKey: "backgroundWindowsExplained")
        } else { w.performClose(nil); await pause(0.3) }
        let a = rows(counting), cpu = clock(); await pause(2)
        let used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        log("2 closed: \(state()); it goes on: \(rows(counting) - a) lines in 2 s; drew \(drew), draws \(counting?.surfaceForTests?.isDrawing == true); \(String(format: "%.1f", used / 2 * 100)) % CPU")
        log("2 menus: \(back.dockMenu?.items.map(\.title) ?? []); saved for an update: \(c.savedRun(times: false)?.background as Any), for the next launch: \(c.savedWindow?.background as Any)")

        // 3. The Dock icon, then a tab in it.
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false); await pause(0.6)
        log("3 back: \(state()); as it was: \(shape == "\(center.groups.map(\.sessions.count))") \(grid == counting?.surfaceForTests?.gridForTests) \(frame == w.frame); draws \(counting?.surfaceForTests?.isDrawing == true)")
        w.performClose(nil); await pause(0.3)
        if let s = counting { app.show(s) }; await pause(0.5)
        log("3 by its tab: \(state())")
        await picture(w, "back")

        // 4. Its programs end by themselves.
        w.performClose(nil); await pause(0.3)
        for s in c.sessionControllers { s.liveSurface?.typeText("\u{3}", pressReturn: false) }
        await pause(1)
        for s in c.sessionControllers { s.typeInTerminal("exit", focus: false); await pause(0.3) }
        await pause(2.5)
        log("4 all ended: \(state()), tabs \(c.sessionControllers.count)")

        // 5. For good.
        let last = app.makeWindow()
        _ = place(last, NSSize(width: 600, height: 300))
        last.newLocalTab(nil); await pause(0.8)
        last.centerForTests.active?.typeInTerminal("sleep 99", focus: false); await pause(0.5)
        var p = AppContext.shared.settings.preferences
        p.confirmCloseRunning = false
        AppContext.shared.updatePreferences(p)
        last.endWindow(nil); await pause(0.4)
        log("5 for good: windows \(app.windowControllers.count), in the background \(back.all.count)")
    }
}
#endif
