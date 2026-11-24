import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Tab strip + the selected session. Also owns the dock and the status bar, which the window
/// places full width below the side panels (WindTerm-style, §13 面板布局): `dockSplit` has
/// the window's three-column split on top and the dock below. With no tabs the window stays
/// open on the new-session page (author: closing the last session must not leave the app
/// windowless).
@MainActor
final class CenterViewController: NSViewController {
    /// Active tab's host changed (nil = no tab).
    var onActiveTargetChanged: ((SSHTarget?) -> Void)?
    var onTitleChanged: ((String) -> Void)?
    var onShowSessions: (() -> Void)?
    /// Working directory of the pane the files panel follows (on cd, and when it changes).
    var onActivePwdChanged: ((String) -> Void)?
    /// The pane the files panel follows changed (its host may be the same).
    var onFollowedChanged: ((SessionViewController?) -> Void)?

    /// Tabs, each a tree of panes (technical-design.md §13 标签页分屏).
    private(set) var tabs: [PaneTab] = []
    /// Every pane of every tab, tab by tab in reading order.
    var sessions: [SessionViewController] { tabs.flatMap(\.ordered) }
    /// The selected tab.
    private(set) var activeID: UUID?
    private var lastFollowed: SessionViewController?
    /// The tab that was selected before the current one (a tab drag selects its tab first).
    private var previousActiveID: UUID?
    /// While a tab is dragged over the terminal: the tab it would join, and where.
    private var dragOrigin: UUID?
    private var pendingDrop: (pane: UUID, dir: SplitDirection)?
    private let dropZone = PassThroughView()
    private let tabBar = TabBarView()
    private let container = SolidView()
    let status = StatusBarView()
    private let emptyPage = NewSessionPage()
    let dock = BottomDockViewController()
    /// Window-wide split: the side panels and this column on top, the dock below.
    let dockSplit = ThinSplitView()
    /// The window's three-column split, the top pane of `dockSplit`.
    private var top = NSView()
    private var dockHeight: CGFloat = {
        let h = UserDefaults.standard.double(forKey: "bottomDockHeight")
        return h >= 80 ? h : 190
    }()
    private var transferObserver: NSObjectProtocol?
    private var hostObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    /// Dock height when the current divider drag began (restored if the drag collapses it).
    private var heightAtDragStart: CGFloat?

    var activeTab: PaneTab? { tabs.first { $0.id == activeID } }
    /// The focused pane of the selected tab: keyboard, status bar, sender "current".
    var active: SessionViewController? { activeTab?.focused }
    /// The pane of the selected tab that the files panel follows (top-left by default).
    var followed: SessionViewController? { activeTab?.followed }

    /// Pane zoom inside the centre column (owned by the window, §13 面板布局).
    enum Zoom { case terminal, dock }
    private(set) var zoom: Zoom?
    /// The dock was toggled while zoomed: the window ends the zoom first.
    var onExitZoom: (() -> Void)?
    /// Dock shown/hidden or zoom changed: the window refreshes its layout buttons.
    var onLayoutChanged: (() -> Void)?

    /// What the user chose for the dock, regardless of a zoom.
    var dockPreferredHidden: Bool { UserDefaults.standard.bool(forKey: "bottomDockHidden") }

    func setZoom(_ z: Zoom?) {
        zoom = z
        switch z {
        case .terminal?: dock.view.isHidden = true
        case .dock?: dock.view.isHidden = false
        case nil: dock.view.isHidden = dockPreferredHidden
        }
        container.isHidden = z == .dock
        layoutSplit()
        dock.dockVisibilityChanged(!dock.view.isHidden)
        dock.setZoomed(z == .dock)
        let inDock = (view.window?.firstResponder as? NSView)?.isDescendant(of: dock.view) ?? false
        if z == .dock { if !inDock { dock.show(dock.page) } } else if !inDock || dock.view.isHidden { focusActive() }
    }

    #if DEBUG
    var statusForTests: StatusBarView { status }
    var vsplitForTests: NSView { dockSplit }
    var tabBarForTests: TabBarView { tabBar }
    #endif

    /// The window controller handles the status bar's layout buttons (an explicit target
    /// rather than the key window's responder chain).
    func setLayoutTarget(_ t: AnyObject) {
        status.layoutTarget = t
        dock.zoomTarget = t
    }

    func updateLayoutButtons(files: Bool, sessions: Bool, zoomed: Bool) {
        status.setLayout(files: files, dock: !dock.view.isHidden, sessions: sessions, zoomed: zoomed)
    }

    override func loadView() {
        let v = NSView()
        container.color = { $0.terminalBackground }
        // The window's columns above, dock below (installDockSplit); laid out by the split
        // view delegate.
        dockSplit.isVertical = false
        dockSplit.delegate = self
        dockSplit.onDragBegan = { [weak self] in self?.heightAtDragStart = self?.dockHeight }
        addChild(dock)
        dock.view.translatesAutoresizingMaskIntoConstraints = true
        dock.view.isHidden = UserDefaults.standard.bool(forKey: "bottomDockHidden")
        dock.onCollapse = { [weak self] in self?.toggleDock() }
        for sub in [tabBar, container] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        emptyPage.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(emptyPage)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: v.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            container.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            emptyPage.topAnchor.constraint(equalTo: container.topAnchor),
            emptyPage.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            emptyPage.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            emptyPage.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        view = v
        tabBar.onSelect = { [weak self] id in self?.select(id) }
        tabBar.onClose = { [weak self] id in self?.requestCloseTab(id) }
        tabBar.onNew = { [weak self] in self?.newTabForCurrentHost() }
        tabBar.onMove = { [weak self] id, to in self?.move(id, to: to) }
        tabBar.onDragOutside = { [weak self] id, p in self?.tabDragged(id, over: p) }
        tabBar.onDropOutside = { [weak self] id, p in self?.tabDropped(id, at: p) }
        dropZone.wantsLayer = true
        dropZone.isHidden = true
        dropZone.layer?.cornerRadius = 4
        dropZone.layer?.borderWidth = 1.5
        container.addSubview(dropZone)
        emptyPage.onShowSessions = { [weak self] in self?.onShowSessions?() }
        emptyPage.onOpenLocal = { [weak self] in self?.openTab(nil) }
        transferObserver = NotificationCenter.default.addObserver(
            forName: TransferQueue.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.updateTransferSummary() } }
        hostObserver = NotificationCenter.default.addObserver(
            forName: SettingsStore.hostSettingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: BackgroundCommands.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        status.background.target = self
        status.background.action = #selector(showBackgroundHistory(_:))
        refresh()
        dock.dockVisibilityChanged(!dock.view.isHidden)
    }

    /// Puts the window's column split above the dock.
    func installDockSplit(top: NSView) {
        self.top = top
        top.translatesAutoresizingMaskIntoConstraints = true
        dockSplit.addSubview(top)
        dockSplit.addSubview(dock.view)
        layoutSplit()
    }

    /// Recent background work (all hosts), anchored at the status bar.
    @objc func showBackgroundHistory(_ sender: Any?) {
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = BackgroundCommandsPopover()
        let anchor: NSView = status.background.isHidden ? status : status.background
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    // MARK: Dock

    /// While zoomed, toggling ends the zoom and shows the dock (§13 面板布局).
    func toggleDock() {
        if zoom != nil {
            onExitZoom?()
            if dock.view.isHidden { setDockHidden(false) }
            return
        }
        setDockHidden(!dock.view.isHidden)
    }

    func setDockHidden(_ hidden: Bool) {
        dock.view.isHidden = hidden
        UserDefaults.standard.set(hidden, forKey: "bottomDockHidden")
        layoutSplit()
        dock.dockVisibilityChanged(!hidden)
        if hidden { focusActive() }
        onLayoutChanged?()
    }

    func showDock(_ page: BottomDockViewController.Page) {
        if zoom == .terminal { onExitZoom?() }
        if dock.view.isHidden { setDockHidden(false) }
        dock.show(page)
    }

    // MARK: Tabs

    @discardableResult
    func openTab(_ target: SSHTarget?, remoteCommand: String? = nil, title: String? = nil) -> SessionViewController {
        let s = makePane(target, remoteCommand: remoteCommand, title: title)
        let tab = PaneTab(s)
        let v = tab.root
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: container.topAnchor),
            v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        v.isHidden = true
        if let i = tabs.firstIndex(where: { $0.id == activeID }) {
            tabs.insert(tab, at: i + 1)
        } else {
            tabs.append(tab)
        }
        select(tab.id)
        s.start()
        return s
    }

    /// A session wired to this column; the caller puts its view into a tab.
    private func makePane(_ target: SSHTarget?, remoteCommand: String? = nil, title: String? = nil) -> SessionViewController {
        let s = SessionViewController(target: target, remoteCommand: remoteCommand, title: title)
        addChild(s)
        _ = s.view
        s.view.isHidden = true
        let id = s.id
        s.onChange = { [weak self] in self?.refresh() }
        s.onCloseTab = { [weak self] in self?.requestClosePane(id) }
        s.onNewTab = { [weak self] in self?.newTabForCurrentHost() }
        s.onNewWindow = { (NSApp.delegate as? AppDelegate)?.newWindow(nil) }
        s.onGotoTab = { [weak self] t in self?.goto(t) }
        s.onPwdChanged = { [weak self] p in
            if self?.followed?.id == id { self?.onActivePwdChanged?(p) }
        }
        s.onSplit = { [weak self] d in self?.split(id, d) }
        s.onGotoSplit = { [weak self] t in self?.gotoPane(t, from: id) }
        s.onResizeSplit = { [weak self] d, n in
            guard let self, let tab = self.tab(containing: id), let p = tab.panes.first(where: { $0.id == id }) else { return }
            // libghostty's amount is in cells; about 8 pt each is close enough.
            tab.resize(p, d, by: CGFloat(n) * 8)
        }
        s.onEqualizeSplits = { [weak self] in self?.tab(containing: id)?.equalize() }
        s.onFocused = { [weak self] in self?.paneFocused(id) }
        s.onFollowTapped = { [weak self] in self?.follow(id) }
        return s
    }

    private func tab(containing pane: UUID) -> PaneTab? { tabs.first { $0.contains(pane) } }

    // MARK: Splits

    /// A new pane next to `pane` on the same host (this Mac for a local pane).
    func split(_ paneID: UUID? = nil, _ dir: SplitDirection) {
        guard let id = paneID ?? active?.id, let tab = tab(containing: id),
              let p = tab.panes.first(where: { $0.id == id }) else { return }
        let new = makePane(p.target)
        tab.split(p, adding: new, dir)
        tab.focusedID = new.id
        tab.root.layoutSubtreeIfNeeded()
        new.setActive(tab.id == activeID, focus: true)
        new.start()
        refresh()
        notifyActiveChanges()
    }

    func gotoPane(_ t: SplitTarget, from paneID: UUID? = nil) {
        guard let tab = activeTab, tab.isSplit, let from = tab.panes.first(where: { $0.id == (paneID ?? tab.focusedID) }) else { return }
        let order = tab.ordered
        let i = order.firstIndex { $0 === from } ?? 0
        let next: SessionViewController? = switch t {
        case .previous: order[(i - 1 + order.count) % order.count]
        case .next: order[(i + 1) % order.count]
        case .direction(let d): tab.neighbour(of: from, d)
        }
        guard let next else { NSSound.beep(); return }
        focusPane(next.id)
    }

    func focusPane(_ id: UUID) {
        guard let tab = tab(containing: id), let p = tab.panes.first(where: { $0.id == id }) else { return }
        if tab.id != activeID { select(tab.id) }
        tab.focusedID = id
        p.focus()
        refresh()
        notifyActiveChanges()
    }

    /// A pane's terminal took the keyboard (click, or focus moved there).
    private func paneFocused(_ id: UUID) {
        guard let tab = tab(containing: id), tab.id == activeID, tab.focusedID != id else { return }
        tab.focusedID = id
        refresh()
        notifyActiveChanges()
    }

    /// The files panel follows `pane` (default: the active tab's focused pane).
    func follow(_ paneID: UUID? = nil) {
        guard let id = paneID ?? active?.id, let tab = tab(containing: id) else { return }
        tab.followedID = tab.ordered.first?.id == id ? nil : id
        refresh()
        notifyActiveChanges()
    }

    func equalizeSplits() { activeTab?.equalize() }

    // MARK: Dragging a tab into a split (§13 标签页分屏)

    /// Tab `id` is dragged over the terminal at `p` (window coordinates), or back into the
    /// strip (nil). The terminal shows the tab that was selected before, with the half of
    /// the pane under the mouse highlighted.
    private func tabDragged(_ id: UUID, over p: NSPoint?) {
        if dragOrigin == nil {
            guard let prev = previousActiveID, prev != id, tabs.contains(where: { $0.id == prev }) else { return }
            dragOrigin = prev
        }
        guard let origin = dragOrigin, let tab = tabs.first(where: { $0.id == origin }) else { return }
        if activeID != origin { select(origin) }
        guard let p else { pendingDrop = nil; dropZone.isHidden = true; return }
        let local = container.convert(p, from: nil)
        guard let pane = tab.panes.first(where: { $0.view.convert($0.view.bounds, to: container).contains(local) }) else {
            pendingDrop = nil; dropZone.isHidden = true; return
        }
        let f = pane.view.convert(pane.view.bounds, to: container)
        let dir = Self.dropDirection(local, in: f)
        pendingDrop = (pane.id, dir)
        var zone = f
        switch dir {
        case .left: zone.size.width /= 2
        case .right: zone.size.width /= 2; zone.origin.x += zone.width
        case .down, .up:
            // container is not flipped: "up" is the upper half (larger y).
            zone.size.height /= 2
            if dir == .up { zone.origin.y += zone.height }
        }
        let accent = Palette.current.accent
        dropZone.layer?.backgroundColor = accent.withAlphaComponent(0.16).cgColor
        dropZone.layer?.borderColor = accent.withAlphaComponent(0.8).cgColor
        dropZone.frame = zone.insetBy(dx: 3, dy: 3)
        container.addSubview(dropZone, positioned: .above, relativeTo: nil)
        dropZone.isHidden = false
    }

    /// Nearest edge of `f` to `p`, as the side the dropped tab goes to.
    static func dropDirection(_ p: NSPoint, in f: NSRect) -> SplitDirection {
        let dl = (p.x - f.minX) / max(f.width, 1), dr = (f.maxX - p.x) / max(f.width, 1)
        let db = (p.y - f.minY) / max(f.height, 1), dt = (f.maxY - p.y) / max(f.height, 1)
        let m = min(dl, dr, db, dt)
        return m == dl ? .left : m == dr ? .right : m == dt ? .up : .down
    }

    private func tabDropped(_ id: UUID, at p: NSPoint) {
        tabDragged(id, over: p)
        let origin = dragOrigin, drop = pendingDrop
        dragOrigin = nil
        pendingDrop = nil
        dropZone.isHidden = true
        guard let origin, let drop else {
            // Not over a pane: nothing moves; the dragged tab stays selected.
            select(id)
            return
        }
        mergeTab(id, into: origin, beside: drop.pane, drop.dir)
    }

    /// Moves every pane of tab `source` next to pane `paneID` of tab `target`.
    func mergeTab(_ source: UUID, into target: UUID, beside paneID: UUID, _ dir: SplitDirection) {
        guard source != target, let si = tabs.firstIndex(where: { $0.id == source }),
              let t = tabs.first(where: { $0.id == target }),
              let pane = t.panes.first(where: { $0.id == paneID }) else { return }
        let src = tabs[si]
        let moved = src.panes
        let focus = src.focusedID
        let node = src.detachContent()
        t.insert(node, panes: moved, beside: pane, dir)
        // A split source moved its root itself; otherwise drop the emptied root.
        if node !== src.root { src.root.removeFromSuperview() }
        tabs.remove(at: si)
        t.focusedID = focus
        select(t.id)
        t.root.layoutSubtreeIfNeeded()
        t.focused?.focus()
    }

    private var lastActive: SessionViewController?

    /// Tells the window what changed: the focused pane (status, load, forwards) and the
    /// followed pane (files panel).
    private func notifyActiveChanges() {
        let a = active, f = followed
        if a !== lastActive {
            let targetChanged = a?.target != lastActive?.target || (a == nil) != (lastActive == nil)
            lastActive = a
            if targetChanged { onActiveTargetChanged?(a?.target) }
        }
        if f !== lastFollowed {
            lastFollowed = f
            onFollowedChanged?(f)
            if let p = f?.pwd { onActivePwdChanged?(p) }
        }
    }

    func newTabForCurrentHost() {
        // Same host as the active tab; a local tab (or no tab) opens a local shell.
        openTab(active?.target)
    }

    /// Selects a tab by its id, or the tab holding pane `id` (focusing that pane).
    func select(_ id: UUID) {
        let tab: PaneTab
        if let t = tabs.first(where: { $0.id == id }) {
            tab = t
        } else if let t = tabs.first(where: { $0.contains(id) }) {
            tab = t
            t.focusedID = id
        } else { return }
        if activeID != tab.id { previousActiveID = activeID }
        activeID = tab.id
        for t in tabs {
            let shown = t === tab
            t.root.isHidden = !shown
            for p in t.panes { p.setActive(shown, focus: shown && p.id == t.focusedID) }
        }
        refresh()
        notifyActiveChanges()
    }

    /// Tab strip ×: closes the whole tab, asking first if anything in it still runs.
    func requestCloseTab(_ id: UUID? = nil) {
        guard let tab = tabs.first(where: { $0.id == (id ?? activeID) }) else { return }
        let running = tab.panes.filter(\.isRunning)
        guard !running.isEmpty else { closeTab(tab.id); return }
        let what = tab.isSplit ? "这个标签页（\(tab.panes.count) 个分屏）" : "“\(tab.focused?.tabTitle ?? "")”"
        CloseConfirmation.ask("关闭\(what)？", detail: "其中仍有会话在运行，关闭后连接中的程序会被中断。",
                              in: view.window) { [weak self] ok in
            if ok { self?.closeTab(tab.id) }
        }
    }

    /// ⌘W, a pane's own close request, or its ssh ending: closes that pane (the tab with
    /// its last pane). Asks first if it is still running.
    func requestClosePane(_ id: UUID? = nil) {
        guard let pid = id ?? active?.id, let tab = tab(containing: pid),
              let p = tab.panes.first(where: { $0.id == pid }) else { return }
        guard p.isRunning else { closePane(pid); return }
        CloseConfirmation.ask("关闭“\(p.tabTitle)”？", detail: "该会话仍在运行，关闭后连接中的程序会被中断。",
                              in: view.window) { [weak self] ok in
            if ok { self?.closePane(pid) }
        }
    }

    var runningCount: Int { sessions.filter(\.isRunning).count }

    func closePane(_ id: UUID) {
        guard let tab = tab(containing: id), let p = tab.panes.first(where: { $0.id == id }) else { return }
        guard tab.isSplit else { closeTab(tab.id); return }
        // Focus moves to the pane that takes the space, before the tree changes.
        let order = tab.ordered
        let i = order.firstIndex { $0 === p } ?? 0
        tab.remove(p)
        p.closeSession()
        p.removeFromParent()
        if tab.focusedID == id || !tab.contains(tab.focusedID) {
            let rest = tab.ordered
            tab.focusedID = rest[min(max(i - 1, 0), rest.count - 1)].id
        }
        if tab.id == activeID { tab.focused?.focus() }
        refresh()
        notifyActiveChanges()
    }

    func closeTab(_ id: UUID? = nil) {
        guard let i = tabs.firstIndex(where: { $0.id == (id ?? activeID) }) else { return }
        let tab = tabs.remove(at: i)
        for p in tab.panes {
            p.closeSession()
            p.removeFromParent()
        }
        tab.root.removeFromSuperview()
        if activeID == tab.id {
            activeID = nil
            if !tabs.isEmpty {
                select(tabs[min(i, tabs.count - 1)].id)
            } else {
                notifyActiveChanges()
            }
        }
        refresh()
    }

    func closeAll() {
        for s in sessions { s.closeSession() }
    }

    private func move(_ id: UUID, to: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let t = tabs.remove(at: from)
        tabs.insert(t, at: min(to, tabs.count))
        refresh()
    }

    func goto(_ t: TabTarget) {
        guard !tabs.isEmpty else { return }
        let i = tabs.firstIndex { $0.id == activeID } ?? 0
        let n = tabs.count
        switch t {
        case .previous: select(tabs[(i - 1 + n) % n].id)
        case .next: select(tabs[(i + 1) % n].id)
        case .last: select(tabs[n - 1].id)
        case .index(let k): if k >= 1 && k <= n { select(tabs[k - 1].id) }
        }
    }

    // MARK: Display

    func refresh() {
        emptyPage.isHidden = !tabs.isEmpty
        tabBar.update(items: tabs.compactMap { tab -> TabBarView.Item? in
            guard let f = tab.focused else { return nil }
            let panes = tab.panes
            let busy = panes.contains { $0.target.map { BackgroundCommands.shared.isRunning(host: $0.value) } == true }
            return .init(id: tab.id, title: tab.isSplit ? "◫\(panes.count)  \(f.tabTitle)" : f.tabTitle,
                         subtitle: f.summary ?? f.displayName, connected: f.isConnected,
                         color: AppContext.shared.hostColor(f.target)?.nsColor,
                         attention: panes.contains(where: \.needsAttention),
                         progress: panes.lazy.compactMap(\.progress).first ?? (busy ? .indeterminate : nil))
        }, selected: activeID)
        for tab in tabs {
            let followed = tab.followed
            for p in tab.panes {
                p.setSplitState(dimmed: tab.isSplit && p.id != tab.focusedID,
                                mark: !tab.isSplit ? .hidden : p === followed ? .followed : .other)
            }
        }
        if let a = active {
            var left = a.isLocal ? "本机  ·  \(a.stateText)" : "\(a.displayName)  ·  \(a.summary ?? "")  ·  \(a.stateText)"
            if let last = a.lastCommand {
                let code = last.exitCode.map { $0 == 0 ? "成功" : "退出 \($0)" } ?? "结束"
                left += "  ·  上一条命令：\(code)，\(Self.duration(last.seconds))"
            }
            status.update(left: left, connected: a.isConnected, tag: AppContext.shared.hostColor(a.target)?.nsColor)
            status.updateBackground(a.target.flatMap { BackgroundCommands.shared.current(host: $0.value) })
            onTitleChanged?(a.tabTitle)
        } else {
            status.update(left: "未连接", connected: nil, tag: nil)
            status.updateBackground(nil)
            onTitleChanged?("carTerm")
        }
        updateTransferSummary()
    }

    /// Transfer activity of the active host, shown at the right of the status bar.
    func updateTransferSummary() {
        guard let t = active?.target else { status.updateRight(""); return }
        let q = AppContext.shared.registry.sftp(for: t).queue
        let running = q.activeJobs
        if running.isEmpty { status.updateRight(""); return }
        let speed = running.reduce(0) { $0 + $1.bytesPerSecond }
        let f = ByteCountFormatter()
        status.updateRight("传输 \(running.count) 个 · \(f.string(fromByteCount: Int64(speed)))/s")
    }

    func focusActive() { active?.focus() }

    func setServerLoad(_ l: ServerLoad?) { status.updateLoad(l) }
    func setTitleInset(_ x: CGFloat) { if tabBar.leadingInset != x { tabBar.leadingInset = x } }
    func setRunningForwards(_ f: [String]) { status.updateForwards(f) }

    static func duration(_ s: Double) -> String {
        if s < 1 { return String(format: "%.0f ms", s * 1000) }
        if s < 60 { return String(format: "%.1f s", s) }
        return String(format: "%d 分 %02d 秒", Int(s) / 60, Int(s) % 60)
    }
}

extension CenterViewController: NSSplitViewDelegate {
    /// Smallest top part: the title row plus 120 pt of terminal.
    private var minTop: CGFloat { PanelHeader.height + 120 }

    /// The dock keeps its height; the columns above get the rest. Zoomed into the dock, the
    /// top keeps only its title row (tab strip and traffic lights).
    func layoutSplit() {
        let w = dockSplit.bounds.width, total = dockSplit.bounds.height, d = dockSplit.dividerThickness
        if zoom == .dock {
            let th = min(PanelHeader.height, total)
            top.frame = NSRect(x: 0, y: 0, width: w, height: th)
            dock.view.frame = NSRect(x: 0, y: th, width: w, height: max(0, total - th))
            dockSplit.needsDisplay = true
            dockSplit.hideDividerLayers()
            return
        }
        let dh = dock.view.isHidden ? 0 : min(dockHeight, max(0, total - minTop - d))
        let th = max(0, total - dh - (dock.view.isHidden ? 0 : d))
        top.frame = NSRect(x: 0, y: 0, width: w, height: th)
        dock.view.frame = NSRect(x: 0, y: total - dh, width: w, height: dh)
        dockSplit.needsDisplay = true
        dockSplit.hideDividerLayers()
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { layoutSplit() }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt i: Int) -> Bool {
        dock.view.isHidden
    }

    /// Dragging the dock's divider past half its minimum height collapses the dock: the same state as ⌥⌘B (§13 面板布局).
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        zoom == nil && subview === dock.view
    }


    func syncCollapsedDock() {
        // As for the side panels: only a divider gesture counts, never a layout pass.
        guard zoom == nil, MainWindowController.isDividerGesture else { return }
        let collapsed = dock.view.isHidden || dock.view.frame.height < 1
        guard collapsed != dockPreferredHidden else { return }
        if collapsed, let h = heightAtDragStart {
            dockHeight = h
            UserDefaults.standard.set(Double(h), forKey: "bottomDockHeight")
        }
        DispatchQueue.main.async { [weak self] in self?.setDockHidden(collapsed) }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat { minTop }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        splitView.bounds.height - 80
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        syncCollapsedDock()
        guard zoom != .dock, notification.userInfo?["NSSplitViewDividerIndex"] != nil,
              let type = NSApp.currentEvent?.type, type == .leftMouseDragged || type == .leftMouseUp,
              !dock.view.isHidden else { return }
        dockHeight = dock.view.frame.height
        UserDefaults.standard.set(Double(dockHeight), forKey: "bottomDockHeight")
    }
}

/// Bottom status line: connection dot + host, transfer summary on the right.
@MainActor
final class StatusBarView: SolidView {
    private let dot = NSView()
    private let left = NSTextField(labelWithString: "")
    private let right = NSTextField(labelWithString: "")
    /// Server load (§5.8) and running forwards (§5.7) of the active host.
    private let load = NSTextField(labelWithString: "")
    private let forwards = NSTextField(labelWithString: "")
    /// Background work on the active host (§14.3); click for the recent list.
    let background = NSButton(title: "", target: nil, action: nil)
    private var connected: Bool?
    private var layoutButtons: [NSButton] = []
    private var layoutState: [Bool] = [true, true, true, false]
    /// Host colour tag: tints the bar so a production host stands out.
    private var hostTag: NSColor?

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { [weak self] p in
            guard let tag = self?.hostTag else { return p.chrome }
            return p.chrome.blended(withFraction: 0.35, of: tag) ?? p.chrome
        }
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        for l in [left, right] {
            l.font = Fonts.status
            l.lineBreakMode = .byTruncatingTail
        }
        left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = SeparatorLine(vertical: false)
        // Pane toggles and zoom (§13 面板布局); nil target: the window controller handles them.
        for (symbol, tip, action) in [
            ("sidebar.left", "显示/隐藏文件面板（⌥⌘F）", #selector(MainWindowController.toggleFilesPanel(_:))),
            ("rectangle.bottomthird.inset.filled", "显示/隐藏底部面板（⌥⌘B）", #selector(MainWindowController.toggleBottomDock(_:))),
            ("sidebar.right", "显示/隐藏会话面板（⌥⌘S）", #selector(MainWindowController.toggleSessionsPanel(_:))),
            ("arrow.up.left.and.arrow.down.right", "最大化当前面板（⇧⌘↩）", #selector(MainWindowController.toggleZoom(_:))),
        ] as [(String, String, Selector)] {
            let b = PanelHeader.iconButton(symbol, tip, target: nil, action: action)
            b.heightAnchor.constraint(equalToConstant: 22).isActive = true
            b.widthAnchor.constraint(equalToConstant: 26).isActive = true
            layoutButtons.append(b)
        }
        let buttons = NSStackView(views: layoutButtons)
        buttons.spacing = 2
        for l in [load, forwards] {
            l.font = Fonts.statusDigits
            l.lineBreakMode = .byClipping
            l.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        }
        right.setContentCompressionResistancePriority(.defaultLow - 2, for: .horizontal)
        background.isBordered = false
        background.font = Fonts.status
        background.isHidden = true
        background.lineBreakMode = .byTruncatingMiddle
        background.setContentCompressionResistancePriority(.defaultLow - 3, for: .horizontal)
        let trailing = NSStackView(views: [background, load, forwards, right])
        trailing.spacing = 16
        trailing.detachesHiddenViews = true
        trailing.setHuggingPriority(.required, for: .horizontal)
        for v in [top, dot, left, trailing, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            top.topAnchor.constraint(equalTo: topAnchor),
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            left.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),
            trailing.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -14),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func update(left text: String, connected c: Bool?, tag t: NSColor?) {
        left.stringValue = text
        connected = c
        hostTag = t
        paletteChanged()
    }

    func updateRight(_ text: String) {
        right.stringValue = text
        right.isHidden = text.isEmpty
    }

    /// `nil` hides the load segment.
    func updateLoad(_ l: ServerLoad?) {
        guard let l else { load.isHidden = true; load.stringValue = ""; return }
        let text = l.summary.text
        let p = Palette.current
        // Labels dimmed, values in the theme's ANSI colours: green / yellow / red by level,
        // network rates cyan (§5.8).
        let label: NSColor = hostTag == nil ? p.secondaryText : p.text
        let s = NSMutableAttributedString()
        for (i, seg) in l.segments.enumerated() {
            if i > 0 { s.append(NSAttributedString(string: "  ", attributes: [.font: Fonts.statusDigits])) }
            s.append(NSAttributedString(string: seg.label, attributes: [.font: Fonts.statusDigits, .foregroundColor: label]))
            let value: NSColor = switch seg.level {
            case .normal?: p.ansi[2]
            case .busy?: p.ansi[3]
            case .hot?: p.ansi[1]
            case nil: p.ansi[6]
            }
            s.append(NSAttributedString(string: seg.value, attributes: [.font: Fonts.statusDigits, .foregroundColor: value]))
        }
        load.attributedStringValue = s
        load.toolTip = l.details
        load.isHidden = text.isEmpty
    }

    func updateBackground(_ e: BackgroundCommands.Entry?) {
        guard let e else { background.isHidden = true; return }
        let what = e.text.count > 48 ? String(e.text.prefix(47)) + "…" : e.text
        let state = e.running ? "执行中…" : e.timedOut ? "超时" : e.failed ? "退出 \(e.status ?? -1)" : "完成 \(BackgroundCommands.duration(e.seconds))"
        let text = "后台 · \(e.kind == .command ? "" : e.kind.rawValue + " ")\(what) · \(state)"
        let p = Palette.current
        background.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: Fonts.uiSmall, .foregroundColor: e.failed && !e.running ? NSColor.systemRed : (hostTag == nil ? p.secondaryText : p.text)])
        background.toolTip = "\(e.host)\(e.cwd.map { " · " + $0 } ?? "")\n\(e.text)\n点按查看最近的后台操作"
        background.isHidden = false
        #if DEBUG
        appLog.info("status bar background: \(text, privacy: .public)")
        #endif
    }

    /// "⇄ 2" with the forwards in the tooltip; 0 hides it.
    func updateForwards(_ running: [String]) {
        forwards.stringValue = running.isEmpty ? "" : "⇄ \(running.count)"
        forwards.textColor = Palette.current.ansi[4]
        forwards.toolTip = running.isEmpty ? nil : "正在运行的端口转发：\n" + running.joined(separator: "\n")
        forwards.isHidden = running.isEmpty
    }

    #if DEBUG
    var loadTextForTests: String { load.isHidden ? "" : load.stringValue }
    var forwardsTextForTests: String { forwards.isHidden ? "" : forwards.stringValue }
    #endif

    weak var layoutTarget: AnyObject? { didSet { layoutButtons.forEach { $0.target = layoutTarget } } }

    /// Lit = shown; the zoom button turns into "restore" while zoomed.
    func setLayout(files: Bool, dock: Bool, sessions: Bool, zoomed: Bool) {
        layoutState = [files, dock, sessions, zoomed]
        let z = layoutButtons[3]
        z.image = NSImage(systemSymbolName: zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        z.toolTip = zoomed ? "还原面板布局（⇧⌘↩）" : "最大化当前面板（⇧⌘↩）"
        paletteChanged()
    }

    #if DEBUG
    var layoutStateForTests: [Bool] { layoutState }
    var layoutButtonsForTests: [NSButton] { layoutButtons }
    #endif

    override func paletteChanged() {
        super.paletteChanged()
        let p = Palette.current
        left.textColor = hostTag == nil ? p.secondaryText : p.text
        right.textColor = hostTag == nil ? p.secondaryText : p.text
        forwards.textColor = hostTag == nil ? p.secondaryText : p.text
        for (b, on) in zip(layoutButtons, layoutState) { b.contentTintColor = on ? p.accent : p.secondaryText }
        dot.layer?.backgroundColor = switch connected {
        case true?: NSColor.systemGreen.cgColor
        case false?: NSColor.systemOrange.cgColor
        case nil: p.secondaryText.withAlphaComponent(0.5).cgColor
        }
    }
}

/// Shown when the window has no tabs.
@MainActor
final class NewSessionPage: SolidView {
    var onShowSessions: (() -> Void)?
    var onOpenLocal: (() -> Void)?
    private let title = NSTextField(labelWithString: "新建会话")
    private let hint = NSTextField(labelWithString: "打开本地终端，或在右侧「会话」列表中双击主机")
    private let shortcut = NSTextField(labelWithString: "⌘T 新建标签页 · ⌘W 关闭标签页 · ⌘1…9 切换标签页 · ⌥⌘F / ⌥⌘S 显示或隐藏两侧面板")

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.terminalBackground }
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        hint.font = Fonts.ui
        shortcut.font = Fonts.uiSmall
        let local = NSButton(title: "打开本地终端", target: self, action: #selector(openLocal))
        local.controlSize = .small
        local.keyEquivalent = "\r"
        let button = NSButton(title: "选择主机", target: self, action: #selector(show))
        button.controlSize = .small
        let buttons = NSStackView(views: [local, button])
        let stack = NSStackView(views: [title, hint, buttons, shortcut])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(18, after: buttons)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        title.textColor = Palette.current.text
        hint.textColor = Palette.current.secondaryText
        shortcut.textColor = Palette.current.secondaryText
    }

    @objc private func show() { onShowSessions?() }
    @objc private func openLocal() { onOpenLocal?() }
}
