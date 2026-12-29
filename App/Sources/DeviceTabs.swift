import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Tabs opened on a phone, a tablet or in another computer's browser (technical-design.md
/// §22.5): in none of this Mac's windows, and as large as that device has room for.
@MainActor
final class DeviceTabs: NSObject, NSMenuDelegate {
    static let shared = DeviceTabs()
    /// In the order they were opened.
    private(set) var sessions: [SessionViewController] = []
    private var timer: Timer?

    private var app: AppDelegate? { NSApp.delegate as? AppDelegate }

    /// nil `target`: this Mac. A host that is entered through `tmux -CC` has its windows as
    /// tabs in a window here (§15): that one is opened there.
    func open(_ target: SSHTarget?, _ grid: TerminalGrid, in directory: String? = nil) -> SessionViewController? {
        if let c = target.flatMap({ AppContext.shared.settings.hostSettings(for: $0.value).launchCommand }), TmuxLaunch.entersControlMode(c) {
            return app?.windowToOpenIn().connectInBackground(to: target)
        }
        let s = SessionViewController(target: target, startDirectory: directory)
        add(s, grid)
        s.start()
        return s
    }

    private func add(_ s: SessionViewController, _ grid: TerminalGrid) {
        s.deviceGrid = grid
        // Nobody sees it here: only what is measured by it needs some size.
        s.view.translatesAutoresizingMaskIntoConstraints = true
        s.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        s.view.isHidden = true
        s.onChange = { [weak self] in self?.changed() }
        s.onCloseTab = { [weak self, weak s] in if let s { self?.close(s) } }
        s.onWork = { [weak s] w in AppContext.shared.recordWork(on: s?.target, w) }
        s.onTmuxSession = { [weak self, weak s] c in
            guard let self, let s, let w = self.app?.windowToOpenIn() else { return }
            self.hand(s, to: w, select: false)
            s.onTmuxSession?(c)
        }
        sessions.append(s)
        if timer == nil {
            // As a window does for its tabs.
            let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { for s in DeviceTabs.shared.sessions { s.alertTick(); s.nameTick() } } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        changed()
    }

    private func remove(_ s: SessionViewController) {
        sessions.removeAll { $0 === s }
        if sessions.isEmpty { timer?.invalidate(); timer = nil }
        changed()
    }

    private func changed() {
        app?.waitingChanged()
        KeptPrograms.shared.changed()
    }

    func close(_ s: SessionViewController) {
        guard sessions.contains(where: { $0 === s }) else { return }
        s.closeSession()
        remove(s)
    }
    /// carTerm quits: these do not come back, so what servers keep for them ends too.
    func closeAll() {
        for s in sessions { s.closeSession(byUser: true); remove(s) }
    }

    /// It becomes a tab of a window here, as large as there is room.
    func hand(_ s: SessionViewController, to w: MainWindowController, select: Bool = true) {
        guard sessions.contains(where: { $0 === s }) else { return }
        remove(s)
        s.deviceGrid = nil
        w.takeIn(s, select: select)
    }

    /// Devices look at these now: seen there, as a tab in front is here.
    func seen(_ ids: Set<UUID>) {
        for s in sessions where s.view.isHidden == ids.contains(s.id) { s.setActive(ids.contains(s.id), focus: false) }
    }

    var runningCount: Int { sessions.filter { $0.isRunning && !$0.isAtPrompt }.count }

    // MARK: Over to the next run (§20)

    func saved(times: Bool) -> [RunState.DeviceTab] {
        sessions.compactMap { s in
            guard let g = s.deviceGrid, let t = s.savedRun(times: times), t.program != nil else { return nil }
            return .init(tab: t, columns: g.columns, rows: g.rows)
        }
    }

    func adopt(_ t: RunState.DeviceTab) {
        guard let p = t.tab.program, let h = KeptPrograms.shared.take(p) else { return }
        let x = t.tab.host.flatMap { AppContext.shared.target(for: $0) }
        guard x != nil || t.tab.host == nil else { return KeptPrograms.shared.end(h) }
        let s = SessionViewController(target: x, title: p.fixedTitle, startDirectory: x == nil ? t.tab.directory : nil, kept: (t.tab, h))
        s.takeName(t.tab.name)
        add(s, TerminalGrid(columns: t.columns, rows: t.rows))
        s.start()
    }

    // MARK: 窗口 ▸ 设备上开的标签页

    /// The item in the 窗口 menu, there while there are any.
    lazy var menuItem: NSMenuItem = {
        let i = NSMenuItem(title: L("设备上开的标签页"), action: nil, keyEquivalent: ""), m = NSMenu()
        m.delegate = self
        i.submenu = m
        return i
    }()

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === menuItem.submenu else {
            menuItem.isHidden = sessions.isEmpty
            BackgroundWindows.shared.menuItem.isHidden = BackgroundWindows.shared.all.isEmpty
            return
        }
        menu.items = sessions.map { s in
            let i = NSMenuItem(title: s.plainTitle == s.displayName ? s.plainTitle : "\(s.plainTitle) — \(s.displayName)", action: #selector(take(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = s.id
            return i
        }
    }

    @objc private func take(_ i: NSMenuItem) {
        guard let s = sessions.first(where: { $0.id == i.representedObject as? UUID }) else { return }
        app?.windowInFront { hand(s, to: $0) }
    }
}
