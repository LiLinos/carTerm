#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// `-selfTest machines` (technical-design.md §23.11): the list of machines, the menu of a
/// tab's mark, and the settings of a server, a connection, a container and this Mac.
extension DebugDesignTests {
    static func machines(_ c: MainWindowController) async {
        let store = AppContext.shared.settings, center = c.centerForTests, w = place(c, NSSize(width: 1100, height: 620))
        store.saveHost(SavedHost(name: "debian_NAS", hostName: "10.0.4.13", user: "demo"))
        store.saveHost(SavedHost(name: "analytics-warehouse-readonly-replica", hostName: "warehouse-replica-03.internal.example.com", user: "analytics", port: 2222, proxyJump: "debian_NAS"))
        for (h, color) in [("debian_NAS", HostColor.orange), ("nas", .green)] { var s = store.hostSettings(for: h); s.color = color; store.setHostSettings(s, for: h) }
        Hub.shared.set("debian_NAS")
        c.setZoom(nil)
        if c.sessionsForTests.view.isHidden { c.toggleSessionsPanel(nil) }
        center.openTab(nil); await pause(0.8)
        center.active?.typeInTerminal("sleep 300", focus: false)
        center.openTab(nil); await pause(0.8)
        // Out of sight: a window closed with a program in it.
        let away = (NSApp.delegate as! AppDelegate).makeWindow()
        _ = place(away, NSSize(width: 600, height: 300))
        away.newLocalTab(nil); await pause(0.8)
        away.centerForTests.active?.typeInTerminal("sleep 999", focus: false); await pause(0.4)
        UserDefaults.standard.set(true, forKey: "backgroundWindowsExplained")
        away.window?.performClose(nil); await pause(0.4)
        await picture(w, "list")
        c.setZoom(.terminal); await pause(0.3)
        c.toggleSessionsPanel(nil); await pause(0.4)
        await picture(w, "list-focus")
        c.toggleSessionsPanel(nil); await pause(0.3)
        log("list: \(c.sessionsForTests.shownForTests.map { "\(Machines.name($0)) \(Machines.count(on: $0))" })")
        log("menu of the list: \(NSApp.windows.count) windows; \(menu(Machines.menu("debian_NAS", in: c)))")

        // Seen for a moment: a menu runs its own loop, so a timer pictures it there.
        nonisolated(unsafe) let m = Machines.menu(Machines.mac, in: c, tab: center.active)
        log("menu of the mark: \(menu(m))")
        let t = Timer(timeInterval: 0.35, repeats: false) { _ in
            MainActor.assumeIsolated {
                for i in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                where i[kCGWindowOwnerPID as String] as? Int32 == getpid() && i[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) {
                    if let n = i[kCGWindowNumber as String] as? Int { snap(n, "menu") }
                }
                m.cancelTrackingWithoutAnimation()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        m.popUp(positioning: nil, at: NSPoint(x: 40, y: 500), in: w.contentView)
        t.invalidate()

        // Clicks as the mouse sends them: on the mark of a tab behind, then on that of the one in front.
        if let bar = center.tabBarForTests {
            for i in [0, 0] {
                guard let p = bar.markCentreForTests(i) else { log("no mark"); continue }
                let was = center.active?.id
                var opened = false
                let t = Timer(timeInterval: 0.1, repeats: true) { _ in
                    MainActor.assumeIsolated {
                        guard let shown = TabBarView.menuForTests else { return }
                        opened = true
                        shown.cancelTrackingWithoutAnimation()
                    }
                }
                RunLoop.main.add(t, forMode: .common)
                for k in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSEvent.mouseEvent(with: k, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: 1, pressure: 1).map { w.sendEvent($0) }
                }
                t.invalidate()
                await pause(0.3)
                log("click on the mark of tab \(i): another tab in front \(was != center.active?.id), menu \(opened)")
            }
        }

        let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        holder.isReleasedWhenClosed = false
        holder.contentViewController = HubPopover(Hub.shared.names.first ?? Machines.mac)
        holder.orderBack(nil)
        await picture(holder, "hub")
        holder.close()

        for (key, name) in [("debian_NAS", "saved"), ("analytics-warehouse-readonly-replica", "long"), (Machines.mac, "mac"), ("gpu-box", "config")] {
            for p in name == "saved" ? [MachineSettings.Page.connection, .look, .start] : name == "mac" ? [.look, .start] : [.connection] {
                MachineSettings.present(key, page: p)
                await pause(0.5)
                guard let s = MachineSettings.windowForTests else { log("no settings for \(name)"); continue }
                if let v = s.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds), let dir = UserDefaults.standard.string(forKey: "selfTestPictures") {
                    // The sheet's own ground is the window server's.
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    s.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); v.bounds.fill() }
                    NSGraphicsContext.restoreGraphicsState()
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/settings-\(name)-\(p).png"))
                }
                MachineSettings.endForTests()
                await pause(0.4)
            }
        }

        // One that is not in the list (`user@host` typed into the palette): its tab opens its settings.
        if let p = (NSApp.delegate as? AppDelegate)?.preferencesForTests?.machines {
            let listed = p.keysForTests
            MachineSettings.present("root@10.9.8.7"); await pause(0.4)
            log("not in the list: settings of \(p.formForTests?.key ?? "-"), listed besides \(p.keysForTests.filter { !listed.contains($0) })")
            MachineSettings.present("gpu-box")
            NotificationCenter.default.post(name: AppContext.profilesDidChange, object: nil); await pause(0.3)
            log("  then \(p.formForTests?.key ?? "-"), besides \(p.keysForTests.filter { !listed.contains($0) })")
            // Changed while the list is filled anew, then saved: no question, and no other machine.
            MachineSettings.present("debian_NAS"); await pause(0.3)
            p.formForTests?.setFieldsForTests(host: "someone@192.168.1.20")
            NotificationCenter.default.post(name: Hub.didChange, object: nil); await pause(0.3)
            log("  being changed: \(p.formForTests?.key ?? "-") \(p.formForTests?.stateForTests ?? "-"), row \(p.rowForTests), asks \(p.view.window?.attachedSheet != nil)")
            p.formForTests?.pressOKForTests(); await pause(0.4)
            log("  saved: \(p.formForTests?.key ?? "-") \(p.formForTests?.stateForTests ?? "-"), row \(p.rowForTests), asks \(p.view.window?.attachedSheet != nil)")
            MachineSettings.endForTests()
        }

        // What the settings of this Mac do: its colours, and what a new tab runs.
        var mac = store.hostSettings(for: Machines.mac)
        (mac.themeID, mac.remoteCommand) = ("carterm-light", "/bin/sh -c 'echo started so 2026-12-30 /usr/lib; exec env PS1=\"%~ %% \" /bin/zsh -f'")
        store.setHostSettings(mac, for: Machines.mac)
        NotificationCenter.default.post(name: AppContext.profilesDidChange, object: nil)
        center.openTab(nil); await pause(1.2)
        log("this Mac's own command: \(center.active?.surfaceForTests?.text(history: true)?.contains("started so") == true)")
        await picture(w, "mac-look")
        store.setHostSettings(HostSettings(), for: Machines.mac)
        Hub.shared.set(nil)
        for x in (NSApp.delegate as? AppDelegate)?.windowControllers ?? [] { x.closeForGood() }
    }

    private static func menu(_ m: NSMenu) -> String {
        m.items.map { $0.isSeparatorItem ? "|" : $0.view != nil ? "(head)" : ($0.title.isEmpty ? $0.attributedTitle?.string ?? "" : $0.title) + ($0.badge?.stringValue.map { " [\($0)]" } ?? "") + ($0.keyEquivalent.isEmpty ? "" : " key") }.joined(separator: " ")
    }
}
#endif
