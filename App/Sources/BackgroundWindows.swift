import AppKit
import SessionCore

/// Windows closed while programs ran in them (technical-design.md §13 关窗口，程序留在后台): off
/// the screen, everything in them goes on.
@MainActor
final class BackgroundWindows: NSObject, NSMenuDelegate {
    static let shared = BackgroundWindows()

    /// The last one closed first.
    private(set) var all: [MainWindowController] = []

    func add(_ w: MainWindowController) { remove(w); all.insert(w, at: 0) }
    func remove(_ w: MainWindowController) { all.removeAll { $0 === w } }

    func bringBack(_ w: MainWindowController) {
        w.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    // MARK: 窗口 ▸ 后台的窗口, and the menu of the Dock icon

    /// There while there are any.
    lazy var menuItem: NSMenuItem = {
        let i = NSMenuItem(title: L("后台的窗口"), action: nil, keyEquivalent: ""), m = NSMenu()
        m.delegate = self
        i.submenu = m
        return i
    }()

    func menuNeedsUpdate(_ menu: NSMenu) { menu.items = items }

    var dockMenu: NSMenu? {
        guard !all.isEmpty else { return nil }
        let m = NSMenu(), head = NSMenuItem(title: L("后台的窗口"), action: nil, keyEquivalent: "")
        head.isEnabled = false
        m.items = [head] + items
        return m
    }

    private var items: [NSMenuItem] {
        all.map { w in
            let n = w.sessionControllers.count, name = w.activeSession?.tabTitle ?? L("本地 Shell")
            let i = NSMenuItem(title: n > 1 ? L("\(name)，共 \(n) 个标签页") : name, action: #selector(choose(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = w
            return i
        }
    }

    @objc private func choose(_ i: NSMenuItem) { (i.representedObject as? MainWindowController).map(bringBack) }
}

extension MainWindowController {
    /// A program would end with this window. A tmux window's goes on on its server, but what is
    /// seen of it is gone as well.
    var keepsPrograms: Bool { runningCount > 0 || sessionControllers.contains { $0.tmuxWindow != nil } || dockShell.isBusy }

    /// The first time it is said where the window goes; nothing is asked after that.
    func goToBackground() {
        let said = "backgroundWindowsExplained"
        guard Self.explainsBackground, !UserDefaults.standard.bool(forKey: said), let w = window else { return leaveScreen() }
        let a = NSAlert()
        a.messageText = L("窗口关闭后，里面的程序继续运行")
        a.informativeText = L("没有别的窗口时，点程序坞里的 carTerm，窗口原样回来；也可以从“窗口”菜单的“后台的窗口”里选。\n\n要连同程序一起结束，按住 ⌥ 选“关闭窗口”。以后不再提示。")
        a.addButton(withTitle: L("关闭窗口"))
        a.addButton(withTitle: L("结束程序"))
        a.addButton(withTitle: L("取消"))
        a.beginSheetModal(for: w) { [weak self] r in
            guard r != .alertThirdButtonReturn else { return }
            UserDefaults.standard.set(true, forKey: said)
            if r == .alertFirstButtonReturn { self?.leaveScreen() } else { self?.closeForGood() }
        }
    }

    private static var explainsBackground: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTest") != nil { return UserDefaults.standard.bool(forKey: "selfTestExplains") }
        #endif
        return true
    }

    private func leaveScreen() {
        guard let w = window else { return }
        // A full-screen window taken off the screen would leave its empty space behind.
        if w.styleMask.contains(.fullScreen) { leavesAfterFullScreen = true; w.toggleFullScreen(nil); return }
        closePeek(handingBack: false, sliding: false)
        w.orderOut(nil)
        inBackground = true
        appLog.info("window to the background: \(self.sessionControllers.count) tabs, \(self.runningCount) at work")
    }

    func fullScreenEnded() {
        guard leavesAfterFullScreen else { return }
        leavesAfterFullScreen = false
        leaveScreen()
    }

    /// ⌥⇧⌘W: with its programs, after asking.
    @objc func endWindow(_ sender: Any?) {
        guard let w = window, w.attachedSheet == nil else { return }
        guard keepsPrograms else { return closeForGood() }
        let n = max(1, runningCount)
        CloseConfirmation.ask(L("关闭窗口？"), L("结束程序"), detail: CloseConfirmation.detail(L("窗口中有 \(n) 个会话仍在运行，关闭后都会断开。"), of: sessionControllers), in: w) { [weak self] ok in
            if ok { self?.closeForGood() }
        }
    }

    func closeForGood() {
        endsPrograms = true
        window?.close()
    }

    /// Every second: the last program in it has ended, and its tab with it.
    func backgroundTick() {
        if inBackground, sessionControllers.isEmpty, !dockShell.isBusy { closeForGood() }
    }
}
