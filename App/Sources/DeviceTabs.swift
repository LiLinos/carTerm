import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import WebRemote

/// Tabs opened on a phone, a tablet or in another computer's browser (technical-design.md
/// §22.5): in none of this Mac's windows, and as large as that device has room for.
@MainActor
final class DeviceTabs {
    static let shared = DeviceTabs()
    static let didChange = Notification.Name("CarTermDeviceTabsDidChange")
    /// In the order they were opened.
    private(set) var sessions: [SessionViewController] = []
    private var timer: Timer?

    private var app: AppDelegate? { NSApp.delegate as? AppDelegate }

    /// nil `target`: this Mac. A host that is entered through `tmux -CC` has its windows as
    /// tabs in a window here (§15): that one is opened there.
    func open(_ target: SSHTarget?, _ grid: TerminalGrid, in directory: String? = nil) -> SessionViewController? {
        if let c = AppContext.shared.startCommand(on: target), TmuxLaunch.entersControlMode(c) {
            return app?.windowToOpenIn().connectInBackground(to: target)
        }
        let s = SessionViewController(target: target, startDirectory: directory)
        add(s, grid)
        s.start()
        return s
    }

    /// A tab that another service kept is this Mac's from now on (§23.14 换手), under its id.
    @discardableResult
    func take(_ target: SSHTarget, id: UUID, times: Int, _ grid: TerminalGrid) -> SessionViewController {
        let s = SessionViewController(target: target, onServer: id)
        add(s, grid)
        s.takeOver(times: times)
        s.start()
        return s
    }

    /// One command about a repository (§22.12); the tab goes with it, and nothing keeps it.
    func show(_ git: WebGitAsked, on target: SSHTarget?, _ grid: TerminalGrid) -> SessionViewController {
        var command = GitWatcher.tabEnvironment + GitPage.command(git.do, in: git.path, git.args)
        if target == nil {
            // One simple command, for `exec -l`; the user's own pager is where their login shell finds it.
            let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", knows = ["zsh", "bash", "fish", "ksh"].contains((shell as NSString).lastPathComponent)
            command = (knows ? shell + " -l" : "/bin/sh") + " -c " + SSHCommandLine.portableQuote(command)
        }
        let s = SessionViewController(target: target, remoteCommand: command, title: git.title.map { String($0.prefix(80)) }, readOnly: true)
        s.isOnce = true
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
        NotificationCenter.default.post(name: Self.didChange, object: nil)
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
        let s = SessionViewController(target: x, title: p.fixedTitle, readOnly: p.readOnly == true, startDirectory: x == nil ? t.tab.directory : nil, kept: (t.tab, h))
        s.isOnce = p.once == true
        s.takeName(t.tab.name)
        add(s, TerminalGrid(columns: t.columns, rows: t.rows))
        s.start()
    }
}
