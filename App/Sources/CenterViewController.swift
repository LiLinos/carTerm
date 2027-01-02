import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Tab strip + the selected session. Also owns the dock and the status line, which the window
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

    /// The window's workspaces, and the one in front (technical-design.md §13 工作区).
    private(set) var workspaces: [Workspace] = []
    private(set) var workspace: Workspace!
    /// Closed ones whose programs go on until they can no longer be brought back.
    private var leaving: [Workspace] = []
    /// The split regions in front, each with its own tab strip (§13 分屏与标签组).
    private var tree: GroupTree! { workspace?.tree }
    var groups: [TabGroup] { workspace?.groups ?? [] }
    /// Every tab of every workspace, the one in front first, group by group in reading order.
    var sessions: [SessionViewController] { workspace.map { w in w.sessions + workspaces.filter { $0 !== w }.flatMap(\.sessions) } ?? [] }
    private var focusedGroupID: UUID? {
        get { workspace?.focusedGroupID }
        set { if let newValue { workspace.focusedGroupID = newValue } }
    }
    private let workspaceButton = WorkspaceButton()
    private var lastFollowed: SessionViewController?
    /// While a tab is dragged out of its strip: where it would land.
    private enum DropTarget { case strip(TabGroup, Int), into(TabGroup), split(TabGroup, SplitDirection) }
    private var pendingDrop: DropTarget?
    private let dropZone = PassThroughView()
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
    private var keeperObservers: [NSObjectProtocol] = []
    /// Dock height when the current divider drag began (restored if the drag collapses it).
    private var heightAtDragStart: CGFloat?

    var focusedGroup: TabGroup? { groups.first { $0.id == focusedGroupID } ?? groups.first }
    var isSplit: Bool { tree?.isSplit ?? false }
    /// The focused group's selected tab: keyboard, status line, sender "current".
    var active: SessionViewController? { focusedGroup?.active }
    /// The tab the files panel follows: the focused group's selected tab (author 2026-11-25:
    /// it follows the region in use; the pointer merely passing does not count).
    var followed: SessionViewController? { active }

    /// Pane zoom inside the centre column (owned by the window, §13 面板布局).
    enum Zoom { case terminal, dock }
    private(set) var zoom: Zoom?
    /// The dock was toggled while zoomed: the window ends the zoom first.
    var onExitZoom: (() -> Void)?
    /// The dock (at a page, or toggled) while the terminal is maximised: the window shows it
    /// over the terminal.
    var onPeekDock: ((BottomDockViewController.Page?) -> Void)?
    /// Dock shown/hidden or zoom changed: the window refreshes its layout buttons.
    var onLayoutChanged: (() -> Void)?
    /// A tab's ⌘-click found a path (§13 ⌘ 点击路径): (path, directory, binary, line).
    var onOpenPath: ((ClickedPath) -> Void)?

    /// What the user chose for the dock in this window, regardless of a zoom. New windows
    /// start from the shared setting; a restored window from what it was saved with.
    private(set) var dockPreferredHidden = UserDefaults.standard.bool(forKey: "bottomDockHidden")

    /// The dock stands below the terminal (and is not away, over a maximised one).
    private var dockInPlace: Bool { !dock.view.isHidden && dock.view.superview === dockSplit }

    /// Back below the terminal after it was shown over it.
    func returnDock() {
        dockSplit.addSubview(dock.view)
        layoutSplit()
        dock.dockVisibilityChanged(false)
    }

    /// Height of the dock over a maximised terminal; the same as below it.
    func peekHeight(within room: CGFloat) -> CGFloat { min(dockHeight, max(80, room - 60)) }
    func dragPeek(by d: CGFloat, within room: CGFloat) {
        dockHeight = min(max(80, peekHeight(within: room) + d), max(80, room - 60))
        UserDefaults.standard.set(Double(dockHeight), forKey: "bottomDockHeight")
    }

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
    var tabBarForTests: TabBarView? { groups.first?.bar }
    var groupsForTests: [TabGroup] { groups }
    var focusedGroupForTests: TabGroup? { focusedGroup }
    #endif

    /// The window controller handles the layout buttons (an explicit target rather than the
    /// key window's responder chain).
    func setLayoutTarget(_ t: AnyObject) {
        status.layoutTarget = t
        dock.zoomTarget = t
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
        dock.view.isHidden = dockPreferredHidden
        dock.onCollapse = { [weak self] in self?.toggleDock() }
        dock.localShell.onWindowEvent = { [weak self] e in self?.askedInDock(e) }
        dock.forwards.onEscape = { [weak self] in self?.focusActive() }
        container.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(container)
        // One group to start with; its strip is the title row's tab strip.
        workspace = Workspace(makeGroup(), number: 1)
        put(workspace, at: 0)
        emptyPage.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(emptyPage)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: v.topAnchor),
            container.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            emptyPage.topAnchor.constraint(equalTo: container.topAnchor, constant: PanelHeader.height),
            emptyPage.bottomAnchor.constraint(equalTo: container.bottomAnchor).yielding(),
            emptyPage.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            emptyPage.trailingAnchor.constraint(equalTo: container.trailingAnchor).yielding(),
        ])
        view = v
        dropZone.wantsLayer = true
        dropZone.isHidden = true
        dropZone.layer?.cornerRadius = 4
        dropZone.layer?.borderWidth = 1.5
        container.addSubview(dropZone)
        emptyPage.onShowSessions = { [weak self] in self?.onShowSessions?() }
        emptyPage.onOpenLocal = { [weak self] in self?.openTab(nil) }
        workspaceButton.menuToShow = { [weak self] in self?.workspaceMenu() ?? NSMenu() }
        transferObserver = NotificationCenter.default.addObserver(
            forName: TransferQueue.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.updateTransferSummary() } }
        hostObserver = NotificationCenter.default.addObserver(
            forName: SettingsStore.hostSettingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: BackgroundCommands.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        keeperObservers = [Hub.didChange, HubWatch.didChange].map { n in
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.keepersChanged() } }
        }
        status.background.target = self
        status.background.action = #selector(showBackgroundHistory(_:))
        status.waiting.target = self
        status.waiting.action = #selector(goToWaiting(_:))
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

    /// Recent background work (all hosts), under what the strip says about it.
    @objc func showBackgroundHistory(_ sender: Any?) {
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = BackgroundCommandsPopover()
        let anchor: NSView = status.background.isHidden ? status.superview ?? view : status.background
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    // MARK: Dock

    /// While zoomed, toggling ends the zoom and shows the dock (§13 面板布局).
    func toggleDock() {
        if zoom == .terminal { onPeekDock?(nil); return }
        if zoom != nil {
            onExitZoom?()
            if dock.view.isHidden { setDockHidden(false) }
            return
        }
        setDockHidden(!dock.view.isHidden)
    }

    func setDockHidden(_ hidden: Bool) {
        dock.view.isHidden = hidden
        dockPreferredHidden = hidden
        UserDefaults.standard.set(hidden, forKey: "bottomDockHidden")
        layoutSplit()
        dock.dockVisibilityChanged(!hidden)
        if hidden { focusActive() }
        onLayoutChanged?()
    }

    /// A shortcut pressed in the dock's shell does what it does in the tab in front; what
    /// closes a tab folds the dock, and the shell goes on.
    private func askedInDock(_ e: TerminalEvent) {
        switch e {
        case .newTabRequested: newTabForCurrentHost()
        case .newWindowRequested: (NSApp.delegate as? AppDelegate)?.newWindow(nil)
        case .gotoTab(let t): goto(t); focusActive()
        case .newSplit(let d): split(nil, d)
        case .gotoSplit(let t): if isSplit { gotoPane(t) } else { focusActive() }
        case .resizeSplit(let d, let n): if let g = focusedGroup { tree.resize(g, d, by: CGFloat(n) * 8) }
        case .equalizeSplits: equalizeSplits()
        case .closeRequested, .closeTabRequested: toggleDock()
        case .closeWindowRequested: view.window?.performClose(nil)
        case .commandPaletteRequested: (view.window?.windowController as? MainWindowController)?.showCommandPalette(nil)
        default: break
        }
    }

    func showDock(_ page: BottomDockViewController.Page) {
        if zoom == .terminal { onPeekDock?(page); return }
        if dock.view.isHidden { setDockHidden(false) }
        dock.show(page)
    }

    // MARK: Groups and tabs (§13 分屏与标签组)

    private func makeGroup() -> TabGroup {
        let g = TabGroup()
        let gid = g.id
        g.bar.onSelect = { [weak self] id in self?.select(id) }
        g.bar.onClose = { [weak self] id in self?.requestCloseTab(id) }
        // "+": a new tab at the end of this group's bar, on its current tab's host; right-click
        // chooses the host (§13 标签栏的“+”).
        g.bar.onNew = { [weak self] in
            guard let self, let g = self.groups.first(where: { $0.id == gid }) else { return }
            self.openTab(g.active?.target, in: g, atEnd: true)
        }
        g.bar.onNewMenu = { [weak self] menu in self?.fillNewTabMenu(menu, group: gid) }
        g.bar.onMove = { [weak self] id, to in
            self?.groups.first { $0.id == gid }?.move(id, to: to)
            self?.refresh()
        }
        g.bar.onEdit = { [weak self] id in self?.editName(id) }
        g.bar.onEdited = { [weak self] id, name, byKey in self?.nameEdited(id, name, byKey: byKey) }
        g.bar.onMenu = { [weak self] id in self?.tabMenu(id) }
        g.bar.onMark = { [weak self] id in
            guard let self, let s = self.sessions.first(where: { $0.id == id }), let w = self.view.window?.windowController as? MainWindowController else { return nil }
            return Machines.menu(Machines.key(s.target), in: w, tab: s)
        }
        g.bar.onDragOutside = { [weak self] id, p in self?.tabDragged(id, over: p) }
        g.bar.onDropOutside = { [weak self] id, p in self?.tabDropped(id, at: p) }
        return g
    }

    /// In whichever workspace it is.
    func group(containing id: UUID) -> TabGroup? { workspace(containing: id)?.groups.first { $0.contains(id) } }

    private func workspace(containing id: UUID) -> Workspace? {
        (workspaces + leaving).first { $0.sessions.contains { $0.id == id } }
    }

    // MARK: Workspaces (§13 工作区)

    /// Puts `w` among the workspaces, not yet in front.
    private func put(_ w: Workspace, at place: Int) {
        workspaces.insert(w, at: min(max(place, 0), workspaces.count))
        settle(w)
        let root = w.tree.root
        guard root.superview !== container else { return }
        root.isHidden = w !== workspace
        root.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(root, positioned: .below, relativeTo: emptyPage.superview === container ? emptyPage : nil)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: container.topAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    /// `w` is new here or was given another name: no two have the same number, and the one
    /// called default comes first.
    private func settle(_ w: Workspace) {
        if w.name == Workspace.standardName { w.name = nil; w.number = 1 }
        if let x = workspaces.first(where: { $0 !== w && $0.number == w.number }) { (x.name == nil ? w : x).number = nextWorkspaceNumber }
        if let i = workspaces.firstIndex(where: \.isStandard), i > 0 { workspaces.insert(workspaces.remove(at: i), at: 0) }
    }

    /// For the tabs that programs open (§14); made again when it was closed or renamed.
    private func standardWorkspace() -> Workspace {
        if let w = workspaces.first(where: \.isStandard) { return w }
        let w = Workspace(makeGroup(), number: 1)
        put(w, at: 0)
        return w
    }

    /// Brings `w` to the front, with the keyboard (unless `focus` is off) where it was in it.
    func go(to w: Workspace, focus: Bool = true) {
        guard workspaces.contains(where: { $0 === w }) else { return }
        workspace = w
        for x in workspaces + leaving { x.tree.root.isHidden = x !== w }
        container.layoutSubtreeIfNeeded()
        showActiveTabs(focus: focus)
        // Nothing in it takes the keyboard: not left in a terminal out of sight.
        if focus, active == nil { view.window?.makeFirstResponder(nil) }
        refresh()
        notifyActiveChanges()
    }

    /// The next one, or the one before; around at the ends.
    func stepWorkspace(by n: Int) {
        guard workspaces.count > 1, let i = workspaces.firstIndex(where: { $0 === workspace }) else { NSSound.beep(); return }
        go(to: workspaces[(i + n + workspaces.count) % workspaces.count])
    }

    /// The number a new workspace gets; 1 is the one called default.
    var nextWorkspaceNumber: Int { (2...).first { n in !workspaces.contains { $0.number == n } } ?? 2 }

    /// After the one in front, and in front; with a local terminal as in a new window.
    func addWorkspace(_ name: String?) {
        let w = Workspace(makeGroup(), name: name, number: nextWorkspaceNumber)
        put(w, at: (workspaces.firstIndex { $0 === workspace } ?? 0) + 1)
        go(to: w)
        if AppContext.shared.settings.preferences.openLocalOnLaunch { openTab(nil) }
    }

    func rename(_ w: Workspace, _ name: String?) {
        w.name = name
        settle(w)
        refresh()
    }

    /// At once, and undone for a while, like a tab (§13 关标签不再问).
    func closeWorkspace() {
        guard workspaces.count > 1, let w = workspace, let i = workspaces.firstIndex(where: { $0 === w }) else { NSSound.beep(); return }
        if w.sessions.isEmpty { leaveIfEmpty(w); return }
        let c = ClosedWorkspace(w, saved: saved(w).compacted(), place: i, center: self)
        Self.remember(c)
        leaving.append(w)
        workspaces.remove(at: i)
        go(to: workspaces[min(i, workspaces.count - 1)])
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.secondsToUndo) { MainActor.assumeIsolated { c.end() } }
        let short = w.title.count > 24 ? w.title.prefix(24) + "…" : w.title, n = Int(Self.secondsToUndo)
        say(ShortcutCenter.shared.display("menu.reopenClosedTab:").map { L("已关闭工作区“\(short)”，\(n) 秒内按 \($0) 恢复") }
            ?? L("已关闭工作区“\(short)”，\(n) 秒内可从“会话”菜单恢复"), for: 5)
    }

    /// A closed workspace's tabs end.
    private func finish(_ w: Workspace) {
        // Its tmux sessions are detached from; what runs in them goes on.
        for t in tmuxSessions where w.sessions.contains(where: { $0 === t.gateway || $0.tmuxWindow?.controller === t }) || w.buried.contains(where: { $0 === t.gateway }) {
            t.closeEverything()
        }
        for s in w.sessions + w.buried { s.closeSession(); s.removeFromParent() }
        leaving.removeAll { $0 === w }
        w.tree.root.removeFromSuperview()
    }

    /// A workspace goes with its last tab, unless it is the only one.
    @discardableResult
    private func leaveIfEmpty(_ w: Workspace, focus: Bool = true) -> Bool {
        guard w.sessions.isEmpty, w.buried.isEmpty, workspaces.count > 1, let i = workspaces.firstIndex(where: { $0 === w }) else { return false }
        workspaces.remove(at: i)
        for g in w.groups { g.bar.status = nil; g.bar.workspace = nil }
        w.tree.root.removeFromSuperview()
        if w === workspace { go(to: workspaces[min(i, workspaces.count - 1)], focus: focus) } else { refresh() }
        return true
    }

    /// The "+" menu of group `gid`: all machines, and "添加机器…". The one a plain click would
    /// use is ticked.
    private func fillNewTabMenu(_ menu: NSMenu, group gid: UUID) {
        guard let g = groups.first(where: { $0.id == gid }) else { return }
        menu.addItem(.sectionHeader(title: L("在这里新建标签页")))
        Machines.fill(menu, current: Machines.key(g.active?.target), in: view.window?.windowController as? MainWindowController) { [weak self] t in
            self?.openFromMenu(t, group: gid)
        }
    }

    /// Next to a tab, else in the group in use.
    func openTab(on target: SSHTarget?, beside s: SessionViewController?) {
        openTab(target, in: s.flatMap { group(containing: $0.id) }, after: s?.id)
    }

    private func openFromMenu(_ target: SSHTarget?, group gid: UUID) {
        guard let g = groups.first(where: { $0.id == gid }) else { return }
        openTab(target, in: g, atEnd: true)
    }

    /// A new tab in `group` (default: the focused one; `byProgram`: that of the workspace for
    /// what programs open), after its selected tab or, with `atEnd`, after its last.
    @discardableResult
    func openTab(_ target: SSHTarget?, remoteCommand: String? = nil, title: String? = nil,
                 editing: String? = nil, readOnly: Bool = false, startDirectory: String? = nil,
                 in group: TabGroup? = nil, after: UUID? = nil, atEnd: Bool = false, select selecting: Bool = true, byProgram: Bool = false,
                 onServer: UUID? = nil, keeper: SSHTarget? = nil) -> SessionViewController {
        // A host that connects through tmux and is attached already: a new window of that
        // session, not a second client showing the same windows (§15).
        if remoteCommand == nil, editing == nil, startDirectory == nil, onServer == nil, let c = tmuxSession(for: target),
           let shown = c.allTabs.last {
            c.newWindow(after: nil)
            return shown
        }
        let s = makeSession(target, remoteCommand: remoteCommand, title: title, editing: editing, readOnly: readOnly,
                            startDirectory: startDirectory, onServer: onServer, keeper: keeper)
        let g = group ?? (byProgram ? standardWorkspace() : workspace).focusedGroup ?? groups[0]
        let i = atEnd ? nil : g.sessions.firstIndex { $0.id == after ?? g.activeID }.map { $0 + 1 }
        g.insert(s, at: i)
        if selecting { select(s.id) } else { refresh() }
        s.start()
        return s
    }

    // MARK: Restore (§13 恢复窗口和标签)

    /// The tab groups, their splits and the focus, for the next launch.
    func savedState(frame: String?, of tab: (SessionViewController) -> SavedTab? = { $0.savedTab }) -> SavedWindow? {
        SavedWindow(frame: frame, spaces: workspaces.map { saved($0, of: tab) }, front: workspaces.firstIndex { $0 === workspace } ?? 0)
    }

    private func saved(_ w: Workspace, of tab: (SessionViewController) -> SavedTab? = { $0.savedTab }) -> SavedSpace {
        let gs = w.groups
        let saved = gs.map { g -> SavedGroup in
            var active = 0, tabs: [SavedTab] = []
            // A tmux session is saved once (§15.11), whichever of its tabs is in front: when
            // the selected tab is one of its others, the session's entry is the selected one.
            var entry: [ObjectIdentifier: Int] = [:]
            var selectedSession: ObjectIdentifier?
            for s in g.sessions {
                let session = s.tmuxWindow.map { ObjectIdentifier($0.controller) }
                if s.id == g.activeID { selectedSession = session }
                guard let t = tab(s) else { continue }
                if s.id == g.activeID { active = tabs.count }
                if let session { entry[session] = tabs.count }
                tabs.append(t)
            }
            if let selectedSession, let i = entry[selectedSession] { active = i }
            return SavedGroup(tabs: tabs, active: active)
        }
        return SavedSpace(groups: saved, layout: w.tree.layout, focused: gs.firstIndex { $0.id == w.focusedGroupID } ?? 0, name: w.name, number: w.number)
    }

    /// Opens a saved window's tabs into this (empty) column. Tabs on hosts that no longer
    /// resolve are left out. False when nothing could be opened.
    @discardableResult
    func restore(_ saved: SavedWindow) -> Bool {
        guard sessions.isEmpty, let s = saved.keeping(Self.resolves) else { return false }
        let old = workspaces
        workspaces = []
        let opened = s.spaces.enumerated().map { i, space in
            let w = open(space, number: space.number ?? i + 1)
            put(w, at: i)
            return w
        }
        for w in old { w.tree.root.removeFromSuperview() }
        go(to: opened[s.front])
        onLayoutChanged?()
        return !sessions.isEmpty
    }

    private static func resolves(_ t: SavedTab) -> Bool { t.host.map { AppContext.shared.target(for: $0) != nil } ?? true }

    /// A saved workspace's tabs, opened.
    private func open(_ w: SavedSpace, number: Int) -> Workspace {
        let first = makeGroup(), space = Workspace(first, name: w.name, number: number)
        let gs = [first] + (1..<max(1, w.groups.count)).map { _ in makeGroup() }
        space.tree.rebuild(w.layout, with: gs)
        for (g, sg) in zip(gs, w.groups) {
            for t in sg.tabs {
                guard let s = session(for: t) else { continue }
                g.insert(s)
                s.start()
            }
        }
        for (g, sg) in zip(gs, w.groups) where !g.sessions.isEmpty {
            g.activeID = g.sessions[min(sg.active, g.sessions.count - 1)].id
        }
        space.focusedGroupID = gs[min(w.focused, gs.count - 1)].id
        return space
    }

    private func session(for t: SavedTab) -> SessionViewController? {
        let s = unnamedSession(for: t)
        if t.tmux == nil { s?.takeName(t.name) }
        return s
    }

    private func unnamedSession(for t: SavedTab) -> SessionViewController? {
        // Its program went on (technical-design.md §20).
        if let p = t.program, let h = KeptPrograms.shared.take(p) {
            let x = t.host.flatMap { AppContext.shared.target(for: $0) }
            guard x != nil || t.host == nil else { KeptPrograms.shared.end(h); return nil }
            // Reconnecting does what it did before: the host's own command has no say of its own.
            let usual = AppContext.shared.startCommand(on: x)
            let s = SessionViewController(target: x, remoteCommand: p.command == usual ? nil : p.command, title: p.fixedTitle, editing: t.editing,
                                          readOnly: p.readOnly ?? false, startDirectory: x == nil && t.editing == nil ? t.directory : nil, kept: (t, h))
            wire(s)
            return s
        }
        var target: SSHTarget?
        if let h = t.host {
            guard let x = AppContext.shared.target(for: h) else { return nil }
            target = x
        }
        // A tmux session (§15.11): a tab that attaches again; its windows follow as tabs.
        if let name = t.tmux, TmuxCommand.isValidSessionName(name) {
            return makeSession(target, remoteCommand: TmuxSessionController.launchCommand(session: name, target: target))
        }
        let keeper = t.keeper.flatMap(AppContext.shared.target(for:))
        if let f = t.editing {
            let cmd = target == nil ? RemoteEditor.localCommand(for: f)
                : RemoteEditor.command(for: f, conveniences: AppContext.shared.settings.preferences.editorConveniences)
            return makeSession(target, remoteCommand: cmd, title: "✎ " + (f as NSString).lastPathComponent, editing: f, onServer: t.onServer, keeper: keeper)
        }
        var dir = t.directory
        // A local folder that is gone: the home folder. A remote one says so and stays home.
        if target == nil, let d = dir, !FileManager.default.fileExists(atPath: d) { dir = nil }
        return makeSession(target, startDirectory: dir, onServer: t.onServer, keeper: keeper)
    }

    /// A session wired to this column; the caller puts it into a group.
    private func makeSession(_ target: SSHTarget?, remoteCommand: String? = nil, title: String? = nil,
                             editing: String? = nil, readOnly: Bool = false, startDirectory: String? = nil, onServer: UUID? = nil, keeper: SSHTarget? = nil) -> SessionViewController {
        let s = SessionViewController(target: target, remoteCommand: remoteCommand, title: title, editing: editing,
                                      readOnly: readOnly, startDirectory: startDirectory, onServer: onServer, keeper: keeper)
        s.takeTextSize(of: active)
        wire(s)
        return s
    }

    private func wire(_ s: SessionViewController) {
        addChild(s)
        _ = s.view
        s.view.isHidden = true
        let id = s.id
        s.onChange = { [weak self] in self?.refresh() }
        s.onCloseTab = { [weak self] in self?.requestCloseTab(id) }
        s.onNewTab = { [weak self] in self?.newTabForCurrentHost() }
        s.onNewWindow = { (NSApp.delegate as? AppDelegate)?.newWindow(nil) }
        s.onGotoTab = { [weak self] t in self?.goto(t) }
        s.onPwdChanged = { [weak self] p in
            if self?.followed?.id == id { self?.onActivePwdChanged?(p) }
        }
        s.onWork = { [weak s] w in AppContext.shared.recordWork(on: s?.target, w) }
        s.onSplit = { [weak self] d in self?.split(id, d) }
        s.onGotoSplit = { [weak self] t in self?.gotoPane(t) }
        s.onResizeSplit = { [weak self] d, n in
            guard let self, let g = self.groups.first(where: { $0.contains(id) }) else { return }
            // libghostty's amount is in cells; about 8 pt each is close enough.
            self.tree.resize(g, d, by: CGFloat(n) * 8)
        }
        s.onEqualizeSplits = { [weak self] in self?.tree.equalize() }
        s.onFocused = { [weak self] in self?.sessionFocused(id) }
        s.onOpenPath = { [weak self] in self?.onOpenPath?($0) }
        s.onTmuxSession = { [weak self] c in
            c.center = self
            self?.tmuxSessions.append(c)
        }
    }

    func newTabForCurrentHost() {
        // In a tmux session's tab: a new window of that session (§15).
        if let t = active?.tmuxWindow { t.controller.newWindow(after: active); return }
        // Same host as the focused tab; a local tab (or no tab) opens a local shell.
        openTab(active?.target)
    }

    // MARK: tmux sessions (§15)

    /// Attached tmux sessions whose windows are tabs here.
    private(set) var tmuxSessions: [TmuxSessionController] = []

    func forget(_ c: TmuxSessionController) { tmuxSessions.removeAll { $0 === c } }

    /// The attached session a plain new tab on `target` would attach to again, if any.
    private func tmuxSession(for target: SSHTarget?) -> TmuxSessionController? {
        guard let cmd = AppContext.shared.startCommand(on: target), TmuxLaunch.entersControlMode(cmd) else { return nil }
        return tmuxSessions.first { $0.gateway.target == target && $0.gateway.launchCommand == cmd && $0.state == .attached }
    }

    /// Takes a gateway tab off the tab strip; returns where it was.
    func bury(_ s: SessionViewController) -> (group: UUID, index: Int)? {
        guard let w = workspace(containing: s.id), let g = group(containing: s.id), let i = g.sessions.firstIndex(where: { $0 === s }) else { return nil }
        s.setActive(false)
        g.remove(s)
        w.buried.append(s)
        return (g.id, i)
    }

    /// Puts a gateway tab back (its session is over, its shell is not).
    ///
    /// `front`: it takes the keyboard (the session's tab it replaces had it); `shown`: it
    /// becomes the tab its group shows; neither: it is back on the strip and nothing else moves.
    func unbury(_ s: SessionViewController, at anchor: (group: UUID, index: Int)?, front: Bool = true, shown: Bool = true) {
        guard let w = dig(s) else { return }
        let g = anchor.flatMap { a in w.groups.first { $0.id == a.group } } ?? w.focusedGroup ?? w.groups[0]
        g.insert(s, at: anchor?.index)
        // In a workspace out of sight it does not come to the front by itself.
        if front, w === workspace { select(s.id) } else if front || shown { show(s.id) } else { tabsChanged() }
    }

    /// The workspace it was buried in, and it is there no more.
    private func dig(_ s: SessionViewController) -> Workspace? {
        let w = (workspaces + leaving).first { $0.buried.contains { $0 === s } }
        w?.buried.removeAll { $0 === s }
        return w
    }

    /// Closes a gateway tab that is off the tab strip.
    func disposeBuried(_ s: SessionViewController) {
        guard let w = dig(s) else { return }
        s.closeSession()
        s.removeFromParent()
        if leaveIfEmpty(w) { return }
        refresh()
        notifyActiveChanges()
    }

    /// A tab for a window of `c`'s session, in `group` at `index` (default: the focused group's end).
    func addTmuxTab(_ c: TmuxSessionController, window: Int, name: String, group: UUID?, index: Int?) -> SessionViewController {
        let s = SessionViewController(target: c.gateway.target, tmux: (c, window))
        s.takeTextSize(of: active)
        wire(s)
        s.tmuxWindowName = name
        let g = group.flatMap { id in (workspaces + leaving).flatMap(\.groups).first { $0.id == id } } ?? focusedGroup ?? groups[0]
        g.insert(s, at: index)
        s.start()
        return s
    }

    #if DEBUG
    /// What dropping a tab on the right half of its group's terminal does: a new group beside it.
    func moveToNewGroupForTests(_ id: UUID, widerBy points: CGFloat) {
        guard let source = group(containing: id), let s = source.sessions.first(where: { $0.id == id }) else { return }
        source.remove(s)
        let ng = makeGroup()
        tree.insert(ng, beside: source, .right)
        ng.insert(s)
        ng.activeID = s.id
        tree.root.layoutSubtreeIfNeeded()
        tree.resize(ng, .left, by: points)
        tree.root.layoutSubtreeIfNeeded()
        select(s.id)
    }

    /// What dropping a tab on another group's tab strip does.
    func moveForTests(_ id: UUID, into g: TabGroup) {
        guard let source = group(containing: id), source !== g, let s = source.sessions.first(where: { $0.id == id }) else { return }
        source.remove(s)
        g.insert(s)
        g.activeID = s.id
        removeIfEmpty(source, in: workspace)
        tree.root.layoutSubtreeIfNeeded()
        select(s.id)
    }

    /// Opens one saved tab in the focused group, as a restore would.
    func openSavedForTests(_ t: SavedTab) -> SessionViewController? {
        guard let s = session(for: t), let g = focusedGroup ?? groups.first else { return nil }
        g.insert(s)
        select(s.id)
        s.start()
        return s
    }
    #endif

    /// A tab of no window comes into this one (§22.5).
    func takeIn(_ s: SessionViewController, select selecting: Bool) {
        wire(s)
        (focusedGroup ?? groups[0]).insert(s)
        if selecting { select(s.id) } else { tabsChanged() }
    }

    /// Tabs were added without selecting one.
    func tabsChanged() {
        showActiveTabs(focus: false)
        refresh()
        notifyActiveChanges()
    }

    /// Selects tab `id` in its group and focuses that group, bringing its workspace forward.
    func select(_ id: UUID) {
        guard let w = workspace(containing: id), let g = group(containing: id) else { return }
        g.activeID = id
        w.focusedGroupID = g.id
        if w !== workspace { go(to: w); return }
        showActiveTabs()
        refresh()
        notifyActiveChanges()
    }

    /// Makes tab `id` the one its group shows without moving the keyboard there (a tab that
    /// replaces another in a group the user is not in).
    func show(_ id: UUID) {
        guard let g = group(containing: id) else { return }
        g.activeID = id
        showActiveTabs(focus: false)
        refresh()
        notifyActiveChanges()
    }

    /// Whether `s` is the tab its group shows.
    func isShown(_ s: SessionViewController) -> Bool { group(containing: s.id)?.activeID == s.id }

    /// Each group shows its selected tab; the focused group's takes the keyboard.
    private func showActiveTabs(focus: Bool = true) {
        for w in workspaces + leaving {
            for g in w.groups {
                let a = w === workspace ? g.active : nil
                for s in g.sessions { s.setActive(s === a, focus: focus && s === a && g.id == focusedGroupID) }
            }
        }
    }

    /// A tab's terminal took the keyboard (click, or focus moved there).
    private func sessionFocused(_ id: UUID) {
        guard let g = groups.first(where: { $0.contains(id) }), focusedGroupID != g.id || g.activeID != id else { return }
        focusedGroupID = g.id
        g.activeID = id
        refresh()
        notifyActiveChanges()
    }

    // MARK: Splits

    /// A new group next to the one holding `tabID` (default: the focused tab), with a new tab
    /// on the same host (this Mac for a local tab).
    func split(_ tabID: UUID? = nil, _ dir: SplitDirection) {
        guard let id = tabID ?? active?.id, let g = groups.first(where: { $0.contains(id) }),
              let s = g.sessions.first(where: { $0.id == id }) else { return }
        // In a tmux window's tab the split is tmux's: a new pane inside the tab (§15.10).
        if let t = s.tmuxWindow { t.controller.splitPane(s.tmuxPane, dir); return }
        put(makeSession(s.target), in: workspace, beside: g, dir, focus: true)
    }

    /// A new group next to `g`, with that tab.
    private func put(_ new: SessionViewController, in w: Workspace, beside g: TabGroup, _ dir: SplitDirection, focus: Bool) {
        let ng = makeGroup()
        w.tree.insert(ng, beside: g, dir)
        ng.insert(new)
        ng.activeID = new.id
        if focus { w.focusedGroupID = ng.id }
        w.tree.root.layoutSubtreeIfNeeded()
        showActiveTabs(focus: focus)
        new.start()
        refresh()
        notifyActiveChanges()
    }

    func openByProgram(_ target: SSHTarget?, command: String?, folder: String?, name: String?, beside: UUID?, split dir: SplitDirection?, focus: Bool) -> SessionViewController {
        let s: SessionViewController
        if let dir, let id = beside ?? active?.id, let w = workspace(containing: id), let g = group(containing: id) {
            s = makeSession(target, remoteCommand: command, startDirectory: folder)
            name.map { s.rename($0) }
            put(s, in: w, beside: g, dir, focus: focus)
            if focus, w !== workspace { go(to: w) }
        } else {
            let g = beside.flatMap { group(containing: $0) }
            s = openTab(target, remoteCommand: command, startDirectory: folder, in: g, after: beside, select: focus, byProgram: g == nil)
            if name?.isEmpty == false { s.rename(name) }
        }
        return s
    }

    func gotoPane(_ t: SplitTarget) {
        // ⌃⌘arrows. Inside a tmux window's tab first: the pane in that direction (§15.10).
        if case .direction(let d) = t, let a = active, a.tmuxWindow != nil {
            let way: TmuxDirection = switch d { case .left: .left; case .right: .right; case .up: .up; case .down: .down }
            if a.tmuxGoto(way) { return }
        }
        guard isSplit, let from = focusedGroup else { return }
        let order = groups
        let i = order.firstIndex { $0 === from } ?? 0
        let next: TabGroup? = switch t {
        case .previous: order[(i - 1 + order.count) % order.count]
        case .next: order[(i + 1) % order.count]
        case .direction(let d):
            tree.enlarged == nil ? tree.neighbour(of: from, d) : { tree.enlarge(nil); tree.root.layoutSubtreeIfNeeded(); return tree.neighbour(of: from, d) }()
        }
        guard let next, let a = next.active else { NSSound.beep(); return }
        select(a.id)
    }

    /// ⌥⌘↩ (§13 只放大当前区域): the pane of a tmux window's tab where it has several, else the
    /// split area in use; again, and all are back.
    func toggleEnlarged() {
        if let a = active, let t = a.tmuxWindow, a.tmuxPanes.count > 1, let p = a.tmuxPane { t.controller.zoomPane(p); return }
        guard isSplit else { NSSound.beep(); return }
        tree.enlarge(tree.enlarged == nil ? focusedGroup : nil)
        tree.root.layoutSubtreeIfNeeded()
        refresh()
    }

    /// How many areas or panes are out of sight behind the enlarged one.
    var hiddenByEnlarging: Int {
        if let n = active?.tmuxHiddenPanes, n > 0 { return n }
        return tree?.enlarged == nil ? 0 : groups.count - 1
    }

    func equalizeSplits() {
        if let a = active, let t = a.tmuxWindow, a.tmuxPanes.count > 1 { t.controller.equalize(window: t.window); return }
        tree.equalize()
    }

    // MARK: Dragging tabs between groups

    /// Tab `id` is dragged out of its strip, at `p` (window coordinates), or back (nil):
    /// highlights where it would land.
    private func tabDragged(_ id: UUID, over p: NSPoint?) {
        guard let p, let source = group(containing: id) else { pendingDrop = nil; dropZone.isHidden = true; return }
        pendingDrop = dropTarget(at: p, source: source)
        guard let t = pendingDrop else { dropZone.isHidden = true; return }
        var zone: NSRect
        switch t {
        case .strip(let g, _):
            zone = g.bar.convert(g.bar.bounds, to: container)
        case .into(let g):
            zone = g.view.content.convert(g.view.content.bounds, to: container)
        case .split(let g, let dir):
            zone = g.view.content.convert(g.view.content.bounds, to: container)
            switch dir {
            case .left: zone.size.width /= 2
            case .right: zone.size.width /= 2; zone.origin.x += zone.width
            case .up: zone.size.height /= 2; zone.origin.y += zone.height    // not flipped: up = larger y
            case .down: zone.size.height /= 2
            }
        }
        let accent = Palette.current.accent
        dropZone.layer?.backgroundColor = accent.withAlphaComponent(0.16).cgColor
        dropZone.layer?.borderColor = accent.withAlphaComponent(0.8).cgColor
        dropZone.frame = zone.insetBy(dx: 2, dy: 2)
        container.addSubview(dropZone, positioned: .above, relativeTo: nil)
        dropZone.isHidden = false
    }

    /// What is under `p`: another group's strip (with the slot), a group's terminal centre
    /// (move in) or near its edges (new group on that side). Moves that change nothing are nil.
    private func dropTarget(at p: NSPoint, source: TabGroup) -> DropTarget? {
        for g in groups {
            let bar = g.bar.convert(g.bar.bounds, to: nil)
            if bar.contains(p) {
                guard g !== source else { return nil }
                return .strip(g, min(g.sessions.count, g.bar.slot(at: p)))
            }
            let content = g.view.content.convert(g.view.content.bounds, to: nil)
            guard content.contains(p) else { continue }
            let dl = (p.x - content.minX) / max(content.width, 1), dr = (content.maxX - p.x) / max(content.width, 1)
            let db = (p.y - content.minY) / max(content.height, 1), dt = (content.maxY - p.y) / max(content.height, 1)
            let m = min(dl, dr, db, dt)
            if m < 0.25 {
                // Splitting a group off its only tab changes nothing.
                if g === source && g.sessions.count == 1 { return nil }
                return .split(g, m == dl ? .left : m == dr ? .right : m == dt ? .up : .down)
            }
            return g === source ? nil : .into(g)
        }
        return nil
    }

    private func tabDropped(_ id: UUID, at p: NSPoint) {
        tabDragged(id, over: p)
        let t = pendingDrop
        pendingDrop = nil
        dropZone.isHidden = true
        guard let t, let source = group(containing: id), let s = source.sessions.first(where: { $0.id == id }) else { return }
        let target: TabGroup
        switch t {
        case .strip(let g, let i):
            source.remove(s)
            g.insert(s, at: i)
            target = g
        case .into(let g):
            source.remove(s)
            g.insert(s)
            target = g
        case .split(let g, let dir):
            source.remove(s)
            let ng = makeGroup()
            tree.insert(ng, beside: g, dir)
            ng.insert(s)
            target = ng
        }
        target.activeID = s.id
        removeIfEmpty(source, in: workspace)
        tree.root.layoutSubtreeIfNeeded()
        select(s.id)
    }

    /// An emptied group leaves the tree (the last group stays, showing the new-session page).
    private func removeIfEmpty(_ g: TabGroup, in w: Workspace) {
        guard g.sessions.isEmpty, w.tree.isSplit else { return }
        w.tree.remove(g)
        if w.focusedGroupID == g.id, let first = w.groups.first { w.focusedGroupID = first.id }
    }

    private var lastActive: SessionViewController?

    /// Tells the window what changed: the focused tab (status, load, forwards) and the
    /// followed tab (files panel).
    private func notifyActiveChanges() {
        let a = active, f = followed
        if a !== lastActive {
            let targetChanged = a?.target != lastActive?.target || (a == nil) != (lastActive == nil)
            lastActive = a
            if let a { (NSApp.delegate as? AppDelegate)?.tabCameToFront(a.id, in: view.window) }
            if targetChanged { onActiveTargetChanged?(a?.target) }
            // tmux's current window follows the tab in front (§15.11).
            if let a, let t = a.tmuxWindow { t.controller.tabSelected(a) }
        }
        if f !== lastFollowed {
            lastFollowed = f
            // The window decides whether the panel follows the new tab's directory (§7.5).
            onFollowedChanged?(f)
        }
    }

    /// User-initiated close of one tab: at once, and undone for a while (§13 关标签不再问).
    func requestCloseTab(_ id: UUID? = nil) {
        guard let tid = id ?? active?.id, let s = sessions.first(where: { $0.id == tid }) else { return }
        // A tmux window's tab: the window is put away, or with the last one the session is
        // detached from; either way everything keeps running on the server (§15.1).
        if let t = s.tmuxWindow { t.controller.close(s); return }
        closeRemembering(s)
    }

    // MARK: A tab's name and menu (§13 标签改名)

    /// In its place on the strip.
    func editName(_ id: UUID? = nil) {
        guard let id = id ?? active?.id, let g = group(containing: id), let s = g.sessions.first(where: { $0.id == id }) else { NSSound.beep(); return }
        if g.activeID != id { select(id) }
        g.bar.edit(id, s.plainTitle)
    }

    /// `name` nil: given up. `byKey`: with Return or Esc, and not by going elsewhere.
    private func nameEdited(_ id: UUID, _ name: String?, byKey: Bool) {
        if byKey { focusActive() }
        guard let name, let s = sessions.first(where: { $0.id == id }), name != s.plainTitle else { return }
        s.rename(name)
    }

    private func tabMenu(_ id: UUID) -> NSMenu? {
        guard let g = group(containing: id), let i = g.sessions.firstIndex(where: { $0.id == id }) else { return nil }
        let s = g.sessions[i], menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ enabled: Bool = true, _ act: @escaping () -> Void) {
            let item = BlockMenuItem(title: title, act)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add(L("重命名…")) { [weak self] in self?.editName(id) }
        if s.givenName != nil { add(L("恢复自动名称")) { s.rename(nil) } }
        menu.addItem(.separator())
        add(L("复制标签页"), s.editingFile == nil) { [weak self] in self?.duplicate(s) }
        if !s.isLocal { add(L("重新连接")) { s.reconnect() } }
        menu.addItem(.separator())
        if s.canDetachFromWindow {
            add(L("从这个窗口移出")) { [weak self] in self?.detachTab(id) }
        }
        add(L("关闭标签页")) { [weak self] in self?.requestCloseTab(id) }
        add(L("关闭其他标签页"), g.sessions.count > 1) { [weak self] in self?.closeTabs(g.sessions.filter { $0 !== s }) }
        add(L("关闭右侧标签页"), i + 1 < g.sessions.count) { [weak self] in self?.closeTabs(Array(g.sessions[(i + 1)...])) }
        return menu
    }

    /// Another tab beside it, on the same host in the same directory.
    func duplicate(_ s: SessionViewController) {
        if let t = s.tmuxWindow { t.controller.newWindow(after: s); return }
        openTab(s.target, startDirectory: s.currentDirectory, in: group(containing: s.id), after: s.id)
    }

    private func closeTabs(_ list: [SessionViewController]) {
        for s in list { requestCloseTab(s.id) }
        if list.count > 1 {
            say(ShortcutCenter.shared.display("menu.reopenClosedTab:").map { L("已关闭 \(list.count) 个标签页，按 \($0) 逐个恢复") }
                ?? L("已关闭 \(list.count) 个标签页，可从“会话”菜单逐个恢复"), for: 5)
        }
    }

    // MARK: Reopen a closed tab (§13 重新打开关闭的标签)

    @MainActor
    private protocol Closed: AnyObject {
        var center: CenterViewController? { get }
        /// Nothing left to open again once its programs have ended.
        var isSpent: Bool { get }
        /// Tabs still alive in the undo window (§25.1).
        var liveIDs: [UUID] { get }
        /// Its programs end; it can still be opened again as it was saved.
        func end()
        /// Back where it was, or in `c`; false when there is nothing to open.
        func reopen(in c: CenterViewController) -> Bool
    }

    private final class ClosedTab: Closed {
        /// nil: nothing to open again once the program is gone (a file only shown).
        private(set) var tab: SavedTab?
        weak var group: TabGroup?
        let index: Int
        /// The tab itself, off the strip, its program going on, for the first seconds.
        private(set) var live: SessionViewController?
        private(set) weak var center: CenterViewController?
        /// The workspace that went with it, as its last tab, and where that was.
        var workspace: (Workspace, place: Int)?

        init(tab: SavedTab?, group: TabGroup?, index: Int, live: SessionViewController?, center: CenterViewController) {
            self.tab = tab; self.group = group; self.index = index; self.live = live; self.center = center
            if live == nil { self.tab?.onServer = nil }
        }

        var isSpent: Bool { tab == nil && live == nil }
        var liveIDs: [UUID] { live.map { [$0.id] } ?? [] }

        /// The tab as it was, if its program still runs.
        func takeBack() -> SessionViewController? {
            guard let s = live, s.isRunning else { end(); return nil }
            live = nil
            return s
        }

        func end() {
            live?.closeSession(byUser: true)
            live = nil
            tab?.onServer = nil
        }

        func reopen(in c: CenterViewController) -> Bool {
            let live = takeBack()
            guard let s = live ?? tab.flatMap(c.session(for:)) else { return false }
            // It may have been another window's.
            if live != nil { c.wire(s) }
            if center === c, let (w, place) = workspace { c.put(w, at: place) }
            let g = group.flatMap { g in c.workspaces.contains { $0.groups.contains { $0 === g } } ? g : nil } ?? c.focusedGroup ?? c.groups[0]
            g.insert(s, at: min(index, g.sessions.count))
            c.select(s.id)
            if live == nil { s.start() } else { c.say(nil, for: nil) }
            return true
        }
    }

    /// A workspace, for the first seconds with its tabs still in it (§13 工作区).
    private final class ClosedWorkspace: Closed {
        private var workspace: Workspace?
        let saved: SavedSpace?
        let place: Int
        private(set) weak var center: CenterViewController?

        init(_ w: Workspace, saved: SavedSpace?, place: Int, center: CenterViewController) {
            workspace = w; self.saved = saved; self.place = place; self.center = center
        }

        var isSpent: Bool { saved == nil && workspace == nil }
        var liveIDs: [UUID] { workspace?.sessions.map(\.id) ?? [] }

        func end() {
            guard let w = workspace else { return }
            workspace = nil
            center?.finish(w)
        }

        func reopen(in c: CenterViewController) -> Bool {
            if let w = workspace, let home = center {
                workspace = nil
                home.leaving.removeAll { $0 === w }
                home.put(w, at: place)
                home.go(to: w)
                home.say(nil, for: nil)
                if home !== c { home.view.window?.makeKeyAndOrderFront(nil) }
                return true
            }
            let known = saved.flatMap { SavedWindow(frame: nil, spaces: [$0], front: 0)?.keeping(CenterViewController.resolves) }
            guard let s = known?.spaces.first else { return false }
            let w = c.open(s, number: s.number ?? c.nextWorkspaceNumber)
            c.put(w, at: center === c ? place : c.workspaces.count)
            c.go(to: w)
            return true
        }
    }

    static let closedDidChange = Notification.Name("CarTermClosedTabsDidChange")
    private static func remember(_ c: Closed) {
        closedTabs.append(c)
        if closedTabs.count > 20 { closedTabs.removeFirst().end() }
        NotificationCenter.default.post(name: closedDidChange, object: nil)
    }
    /// How long a closed tab's program goes on.
    static var secondsToUndo = 10.0
    /// The whole app's, newest last; gone at quit.
    private static var closedTabs: [any Closed] = []
    static var canReopenClosedTab: Bool { !closedTabs.isEmpty }
    /// Tabs currently in the undo grace period: hidden from global tab lists until ended or reopened.
    static var closingIDs: Set<UUID> { Set(closedTabs.flatMap(\.liveIDs)) }
    /// Ends every closed tab still in the undo grace period (e.g. before quit or handover, §25.1).
    static func finishClosedTabs() {
        let all = closedTabs
        closedTabs = []
        all.forEach { $0.end() }
        if !all.isEmpty { NotificationCenter.default.post(name: closedDidChange, object: nil) }
    }

    /// Removes a server-kept tab from this window without ending its remote session (§25.1).
    func detachTab(_ id: UUID? = nil) {
        guard let tid = id ?? active?.id, let s = sessions.first(where: { $0.id == tid }), s.canDetachFromWindow else { return }
        let name = s.tabTitle, keeper = s.keptBy
        s.detachFromWindow()
        closeTab(tid, quietly: false, ending: false)
        let short = name.count > 24 ? name.prefix(24) + "…" : name
        say(L("已移出“\(short)”，仍在 \(Machines.name(keeper)) 上运行"), for: 3)
    }

    /// Kept for ⇧⌘T unless the shell ended by itself (closed on a clean exit), was taken over
    /// elsewhere (`isTaken`), or there is nothing to reopen (a file only shown).
    private func closeRemembering(_ s: SessionViewController) {
        let isRemoteKept = s.isOnServer && s.keptBy != Machines.mac && !s.isTaken
        let live = s.isRunning && !s.closingItself && !s.isTaken && s.tmuxSession == nil
        let idle = s.isAtPrompt, name = s.tabTitle
        var closed: ClosedTab?
        let home = workspace(containing: s.id), place = workspaces.firstIndex { $0 === home }
        if !s.closingItself, !s.isTaken, s.tmuxSession == nil, live || s.savedTab != nil, let g = group(containing: s.id) {
            let c = ClosedTab(tab: s.savedTab, group: g, index: g.sessions.firstIndex { $0 === s } ?? g.sessions.count, live: live ? s : nil, center: self)
            closed = c
            Self.remember(c)
            if live {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.secondsToUndo) {
                    MainActor.assumeIsolated {
                        c.end()
                        if c.isSpent { Self.closedTabs.removeAll { $0 === c } }
                        NotificationCenter.default.post(name: Self.closedDidChange, object: nil)
                    }
                }
            }
        }
        // A shell that ended by itself in another group does not take the keyboard there.
        closeTab(s.id, quietly: s.closingItself, ending: !live)
        if let home, let place, !workspaces.contains(where: { $0 === home }) { closed?.workspace = (home, place) }
        guard live, !idle || isRemoteKept else { return }
        let short = name.count > 24 ? name.prefix(24) + "…" : name, n = Int(Self.secondsToUndo)
        if isRemoteKept {
            let whereName = s.target?.value ?? Machines.name(s.keptBy)
            say(ShortcutCenter.shared.display("menu.reopenClosedTab:").map { L("已关闭 \(whereName) 上的“\(short)”，\(n) 秒内按 \($0) 恢复") }
                ?? L("已关闭 \(whereName) 上的“\(short)”，\(n) 秒内可从“会话”菜单恢复"), for: 5)
        } else {
            say(ShortcutCenter.shared.display("menu.reopenClosedTab:").map { L("已关闭“\(short)”，\(n) 秒内按 \($0) 恢复") }
                ?? L("已关闭“\(short)”，\(n) 秒内可从“会话”菜单恢复"), for: 5)
        }
    }

    /// The last closed tab, back where it was when that group is here, else in the focused
    /// one. Records of hosts no longer in the list are skipped. False when none is left.
    @discardableResult
    func reopenClosedTab() -> Bool {
        while let c = Self.closedTabs.popLast() {
            if c.reopen(in: self) {
                NotificationCenter.default.post(name: Self.closedDidChange, object: nil)
                return true
            }
        }
        return false
    }

    /// ⌘W: the focused tab.
    func requestClosePane(_ id: UUID? = nil) { requestCloseTab(id) }

    /// Tabs whose programs closing would interrupt (a tmux session's keep running on the
    /// server; a shell at its prompt has nothing to lose). What a server's shell is doing is
    /// not known for certain: it counts.
    var runningCount: Int { sessions.filter { $0.isRunning && $0.tmuxWindow == nil && !$0.isAtPrompt }.count }

    /// `quietly`: not the user closing it (a tmux window that went away, a shell that
    /// ended): when the keyboard is somewhere else (another group, the panel's shell, a
    /// text field) the tab goes without moving it.
    /// Without `ending`, the session goes on, off the strip, in its `ClosedTab`.
    func closeTab(_ id: UUID? = nil, quietly: Bool = false, ending: Bool = true) {
        guard let tid = id ?? active?.id, let w = workspace(containing: tid), let g = group(containing: tid),
              let s = g.sessions.first(where: { $0.id == tid }) else { return }
        var keyboardOutside = false
        if let w = view.window, let r = w.firstResponder as? NSView, r.window === w, !r.isHiddenOrHasHiddenAncestor {
            keyboardOutside = !r.isDescendant(of: s.view)
        }
        let elsewhere = w !== workspace || quietly && (g.id != focusedGroupID || keyboardOutside)
        if !ending { s.setActive(false) }
        g.remove(s)
        if ending { s.closeSession() }
        s.removeFromParent()
        removeIfEmpty(g, in: w)
        if leaveIfEmpty(w, focus: !elsewhere) { return }
        if elsewhere, groups.contains(where: { $0.id == focusedGroupID }) {
            tabsChanged()
        } else if let next = (groups.contains { $0 === g } ? g : focusedGroup)?.active {
            select(next.id)
        } else {
            showActiveTabs()
            refresh()
            notifyActiveChanges()
        }
    }

    func closeAll() {
        for s in sessions + workspaces.flatMap(\.buried) { s.closeSession() }
        for c in Self.closedTabs where c.center === self { c.end() }
        dock.close()
    }

    /// ⇧⌘[ / ⇧⌘] / ⌘1…9: within the focused group.
    /// The tab group (tab strip and terminal) under a point in the window, if any.
    func group(atWindowPoint p: NSPoint) -> TabGroup? {
        groups.first { g in
            guard !g.view.isHiddenOrHasHiddenAncestor, g.view.window != nil else { return false }
            return g.view.bounds.contains(g.view.convert(p, from: nil))
        }
    }

    /// A swipe (§13 双指左右滑动切换标签): the neighbouring tab in that group; false at either end.
    @discardableResult
    func swipe(in g: TabGroup, by step: Int) -> Bool {
        let list = g.sessions
        guard let i = list.firstIndex(where: { $0.id == g.activeID }) ?? (list.isEmpty ? nil : 0) else { return false }
        let j = i + step
        guard list.indices.contains(j) else { return false }
        select(list[j].id)
        return true
    }

    func goto(_ t: TabTarget) {
        guard let g = focusedGroup, !g.sessions.isEmpty else { return }
        let list = g.sessions
        let i = list.firstIndex { $0.id == g.activeID } ?? 0
        let n = list.count
        switch t {
        case .previous: select(list[(i - 1 + n) % n].id)
        case .next: select(list[(i + 1) % n].id)
        case .last: select(list[n - 1].id)
        case .index(let k): if k >= 1 && k <= n { select(list[k - 1].id) }
        }
    }

    // MARK: Display

    func refresh() {
        KeptPrograms.shared.changed()
        AllTabs.shared.refreshSoon()
        emptyPage.isHidden = !workspace.sessions.isEmpty
        // The keyboard went to an area behind the enlarged one: all of them again.
        if let e = tree.enlarged, e !== focusedGroup {
            tree.enlarge(nil)
            tree.root.layoutSubtreeIfNeeded()
        }
        status.setEnlarged(hiding: hiddenByEnlarging)
        let split = isSplit, alone = Hub.shared.isAlone
        for g in groups {
            g.bar.update(items: g.sessions.map { s in
                let busy = s.target.map { BackgroundCommands.shared.isRunning(host: $0.value) } == true
                // Whose service keeps it, where there are several (§23.14).
                let key = Machines.key(s.target), sign = TabSign(machine: key, keeper: s.keptBy, name: Machines.name(key), alone: alone), title = sign.title(s.tabTitle)
                return .init(id: s.id, title: title.rest, subtitle: about(s), connected: s.isLive,
                             mark: AppContext.shared.hostMark(sign.mark), machine: title.machine, away: s.away != nil,
                             color: AppContext.shared.hostColor(s.target)?.nsColor, attention: s.needsAttention,
                             progress: s.progress ?? (busy ? .indeterminate : nil), status: s.programStatus)
            }, selected: g.activeID)
            for s in g.sessions { s.setSplitState(dimmed: split && g.id != focusedGroupID, mark: .hidden) }
        }
        status.updateAway(Set(sessions.compactMap { $0.away == nil ? nil : $0.carrier?.value }).sorted())
        nameWorkspace()
        applyTitleInset()
        dock.sender.setSeveralWorkspaces(workspaces.count > 1)
        if let a = active {
            status.update(last: a.lastCommand)
            status.updateBackground(a.target.flatMap { BackgroundCommands.shared.current(host: $0.value) })
            onTitleChanged?(a.tabTitle)
        } else {
            status.update(last: nil)
            status.updateBackground(nil)
            onTitleChanged?("carTerm")
        }
        updateTransferSummary()
        (NSApp.delegate as? AppDelegate)?.waitingChanged()
    }

    /// `s`: the tabs across this Mac and all online services that wait for the user out of sight, the longest first.
    func showWaiting(_ s: [AllTabsMerge.Tab]) {
        let notice = s.first.map { tab in
            StatusBarView.WaitingNotice(
                name: tab.title,
                words: tab.words ?? L("在等你"),
                detail: tab.detail,
                color: tab.state == .error ? Palette.current.bad : Palette.current.warn
            )
        }
        status.updateWaiting(notice, others: max(0, s.count - 1))
        waitingTab = s.first
    }
    private var waitingTab: AllTabsMerge.Tab?
    @objc private func goToWaiting(_ sender: Any?) {
        if let t = waitingTab { AllTabs.shared.open(t, in: view.window?.windowController as? MainWindowController) }
    }

    /// A tab's tooltip, under its name: where it is, over which address, whether it is
    /// connected, and whose service keeps it where that is another machine's (§23.14).
    private func about(_ s: SessionViewController) -> String {
        // A tmux window's tab has no connection of its own: its host is described by the tab
        // that runs tmux.
        let parts = s.isLocal ? [s.localDirectory.map(SessionViewController.shortPath) ?? s.stateText]
            : [s.tabTitle == s.displayName ? nil : s.displayName, s.summary ?? s.tmuxWindow?.controller.gateway.summary, s.stateText]
        let keeper = Hub.shared.isAlone || s.keptBy == Machines.key(s.target) ? nil : L("由 \(Machines.name(s.keptBy)) 保管")
        return (parts + [s.tmuxLabel, keeper]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    /// Who keeps the tabs, or whether one of those is there, has changed (§23.14).
    private func keepersChanged() {
        for s in sessions { s.awayChanged() }
        refresh()
    }

    /// Transfer activity of the active host.
    func updateTransferSummary() {
        guard let t = active?.target else { status.updateRight(""); return }
        let q = AppContext.shared.registry.sftp(for: t).queue
        let running = q.activeJobs
        if running.isEmpty { status.updateRight(""); return }
        let speed = running.reduce(0) { $0 + $1.bytesPerSecond }
        let f = ByteCountFormatter()
        status.updateRight(L("传输 \(running.count) 个 · \(f.string(fromByteCount: Int64(speed)))/s"))
    }

    func focusActive() { active?.focus() }

    func setServerLoad(_ l: ServerLoad?) { status.updateLoad(l) }
    func say(_ text: String?, for seconds: TimeInterval?) { status.say(text, for: seconds) }
    #if DEBUG
    var statusTextForTests: String { status.leftTextForTests }
    #endif
    /// Room for the traffic lights and the panels' buttons, given to the strips in the
    /// window's upper corners.
    private var titleInsets: (left: CGFloat, right: CGFloat) = (0, 0)
    func setTitleInsets(left: CGFloat, right: CGFloat) {
        titleInsets = (left, right)
        applyTitleInset()
    }

    /// The name in the corner, and whether a tab in another workspace waits for the user.
    private func nameWorkspace() {
        let others = workspaces.filter { $0 !== workspace }
        let first = others.compactMap { w in w.waiting.map { (w, $0) } }.min { ($0.1.waiting!.rank, $0.1.waiting!.since) < ($1.1.waiting!.rank, $1.1.waiting!.since) }
        workspaceButton.set(title: workspace.title, dot: first?.1.waitingColor,
                            tip: ([workspace.title, L("点一下列出所有工作区")] + (first.map { [L("工作区“\($0.0.title)”里的“\($0.1.tabTitle)”：\($0.1.waitingWords ?? "")")] } ?? [])).joined(separator: "\n"))
    }

    private func applyTitleInset() {
        let end = tree.root.bounds.width
        for g in groups {
            let f = tree.frame(of: g), top = f.minY < 1 && !g.view.isHiddenOrHasHiddenAncestor    // the tree is flipped: minY 0 is the top
            let left = top && f.minX < 1 ? titleInsets.left : 0, right = top && f.maxX > end - 1 ? titleInsets.right : 0
            if g.bar.leadingInset != left { g.bar.leadingInset = left }
            if g.bar.trailingInset != right { g.bar.trailingInset = right }
            let name = top && f.minX < 1 && workspaces.count > 1 ? workspaceButton : nil
            if g.bar.workspace !== name { g.bar.workspace = name }
        }
        for w in workspaces + leaving where w !== workspace { for g in w.groups { g.bar.workspace = nil; g.bar.status = nil } }
        placeStatus()
    }

    /// The header of a panel that fills the window, while one does: the status line is there.
    weak var statusHeader: PanelHeader? {
        didSet {
            guard statusHeader !== oldValue else { return }
            oldValue?.status = nil
            placeStatus()
        }
    }

    /// At the end of the strip in the upper right corner (§13 窗口顶上一行).
    private func placeStatus() {
        let end = tree.root.bounds.width
        let bar = statusHeader != nil ? nil : groups.first { g in
            let f = tree.frame(of: g)
            return f.minY < 1 && f.maxX > end - 1 && !g.view.isHiddenOrHasHiddenAncestor
        }?.bar ?? groups.first { $0.bar.status != nil }?.bar ?? groups.first?.bar
        for g in groups where g.bar !== bar { g.bar.status = nil }
        bar?.status = status
        statusHeader?.status = status
    }

    func setRunningForwards(_ f: [String]) { status.updateForwards(f) }

    static func duration(_ s: Double) -> String {
        if s < 1 { return String(format: "%.0f ms", s * 1000) }
        if s < 60 { return String(format: "%.1f s", s) }
        return String(format: L("%d 分 %02d 秒"), Int(s) / 60, Int(s) % 60)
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
        let dh = dockInPlace ? min(dockHeight, max(0, total - minTop - d)) : 0
        let th = max(0, total - dh - (dockInPlace ? d : 0))
        top.frame = NSRect(x: 0, y: 0, width: w, height: th)
        if dock.view.superview === dockSplit { dock.view.frame = NSRect(x: 0, y: total - dh, width: w, height: dh) }
        dockSplit.needsDisplay = true
        dockSplit.hideDividerLayers()
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { layoutSplit() }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt i: Int) -> Bool {
        !dockInPlace
    }

    /// Dragging the dock's divider past half its minimum height collapses the dock: the same state as ⌃⌘B (§13 面板布局).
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

/// What there is to say, at the right end of the tab strip and nothing when there is nothing
/// (§13 窗口顶上一行): a notice, a tab that waits for the user, background work, transfers,
/// forwards, the server's load.
@MainActor
final class StatusBarView: SolidView {
    /// A notice; without one the last command's result, while the column that has it is off.
    private let left = NSTextField(labelWithString: "")
    private let right = NSTextField(labelWithString: "")
    /// Server load (§5.8) and running forwards (§5.7) of the active host.
    private let load = NSTextField(labelWithString: "")
    private let forwards = NSTextField(labelWithString: "")
    /// Background work on the active host (§14.3); click for the recent list.
    let background = NSButton(title: "", target: nil, action: nil)
    /// A tab that waits for the user out of sight, and for what (§14.8); a click goes there.
    let waiting = NSButton(title: "", target: nil, action: nil)
    /// Machines whose services keep tabs here and that are away (§23.14).
    private let gone = NSTextField(labelWithString: "")
    private var waitingLong = NSAttributedString(), waitingShort = NSAttributedString()
    /// Lit while one split area is shown alone; a click brings the others back.
    private let enlarged = PanelHeader.iconButton("rectangle.inset.filled", "", target: nil, action: #selector(MainWindowController.toggleEnlarged(_:)),
                                                  size: NSSize(width: 26, height: 22))
    private static let gap: CGFloat = 16, before: CGFloat = 8, after: CGFloat = 10

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(forName: AppContext.gutterSettingDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showLine() }
        }
        color = { $0.chrome }
        for l in [left, right, gone] {
            l.font = Fonts.status
            l.lineBreakMode = .byTruncatingTail
        }
        for l in [load, forwards] {
            l.font = Fonts.statusDigits
            l.lineBreakMode = .byClipping
        }
        for b in [background, waiting] {
            b.isBordered = false
            b.font = Fonts.status
        }
        background.lineBreakMode = .byTruncatingMiddle
        waiting.lineBreakMode = .byTruncatingTail
        let row = NSStackView(views: [left, waiting, gone, background, right, forwards, load, enlarged])
        row.spacing = Self.gap
        row.detachesHiddenViews = true
        for v in row.views { v.isHidden = true }
        left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Self.before).yielding(),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.after),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Whoever has it in its row lays it out again.
    var onContentChange: (() -> Void)?
    var hasNotice: Bool { notice != nil }
    private var hiddenAreas = 0

    /// Shows what there is room for, the most important first and nothing cut in half; returns
    /// the width it takes. `tight`: the room for what is going on now, for which the tabs give
    /// way further than for the load.
    func fit(_ room: CGFloat, tight: CGFloat) -> CGFloat {
        // Who waits is worth more than what for.
        let ends = Self.before + Self.after + (hiddenAreas > 0 ? 26 + Self.gap : 0)
        let who = ceil(waitingLong.size().width) + 4 + ends <= tight ? waitingLong : waitingShort
        if waiting.attributedTitle != who { waiting.attributedTitle = who }
        let parts: [(view: NSView, says: Bool, room: CGFloat)] = [
            (enlarged, hiddenAreas > 0, .infinity), (waiting, waitingLong.length > 0, tight), (gone, !gone.stringValue.isEmpty, tight), (left, !left.stringValue.isEmpty, tight), (right, !right.stringValue.isEmpty, tight),
            (background, !background.title.isEmpty, tight), (forwards, !forwards.stringValue.isEmpty, room), (load, !load.stringValue.isEmpty, room),
        ]
        var used: CGFloat = 0
        for p in parts {
            let w = ceil(p.view === enlarged ? 26 : p.view.intrinsicContentSize.width) + (used == 0 ? Self.before + Self.after : Self.gap)
            // A notice is alone, and there whatever the room.
            let shown = p.says && (notice != nil && p.view !== enlarged ? p.view === left : used + w <= p.room)
            if p.view.isHidden == shown { p.view.isHidden = !shown }
            if shown { used += w }
        }
        return used
    }

    private var last: (exitCode: Int?, seconds: Double)?
    /// The last command, where it is not told beside its line (§4.9 输出自己分段) and there is
    /// anything to say: it failed (not: was interrupted), or took a while.
    private var brief: NSAttributedString {
        guard let last, last.exitCode != 130, !AppContext.shared.settings.preferences.showLineGutter else { return NSAttributedString() }
        let time = CenterViewController.duration(last.seconds), p = Palette.current
        func text(_ s: String, _ c: NSColor) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: Fonts.statusDigits, .foregroundColor: c]) }
        if let code = last.exitCode, code != 0 { return text(L("退出 \(code)") + " · " + time, p.ansi[1]) }
        return last.seconds < 1 ? NSAttributedString() : text((last.exitCode == 0 ? "✓ " : "") + time, p.secondaryText)
    }

    private func showLine() {
        if let notice { left.stringValue = notice; left.textColor = Palette.current.text } else { left.attributedStringValue = brief }
        onContentChange?()
    }

    /// What a key is about to do, or did (§13 快速选取), for a moment.
    private var notice: String?
    private var notices = 0
    func say(_ text: String?, for seconds: TimeInterval?) {
        notice = text
        notices += 1
        showLine()
        guard text != nil, let seconds else { return }
        let n = notices
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated { if let self, self.notices == n { self.say(nil, for: nil) } }
        }
    }

    func update(last l: (exitCode: Int?, seconds: Double)?) {
        last = l
        showLine()
    }

    func updateRight(_ text: String) {
        guard right.stringValue != text else { return }
        right.stringValue = text
        onContentChange?()
    }

    /// "desk-pc 不在线"; none hides it.
    func updateAway(_ names: [String]) {
        let text = names.isEmpty ? "" : L("\(names.joined(separator: L("、"))) 不在线")
        guard gone.stringValue != text else { return }
        gone.stringValue = text
        gone.toolTip = names.isEmpty ? nil : L("它保管的标签页变灰，它回来后自动接上")
        onContentChange?()
    }

    private var serverLoad: ServerLoad?
    /// `nil` hides the load.
    func updateLoad(_ l: ServerLoad?) {
        serverLoad = l
        let p = Palette.current, s = NSMutableAttributedString()
        for seg in l?.segments ?? [] {
            s.append(NSAttributedString(string: (s.length > 0 ? "  " : "") + seg.text, attributes: [.font: Fonts.statusDigits, .foregroundColor: seg.isHot ? p.warn : p.secondaryText]))
        }
        load.attributedStringValue = s
        load.toolTip = l?.details
        onContentChange?()
    }

    struct WaitingNotice: Equatable {
        var name: String
        var words: String
        var detail: String?
        var color: NSColor?
    }
    private var waits: (who: WaitingNotice, others: Int)?
    func updateWaiting(_ who: WaitingNotice?, others: Int) {
        if who == waits?.who, who == nil || others == waits?.others { return }
        waits = who.map { ($0, others) }
        showWaiting()
        onContentChange?()
    }

    private func showWaiting() {
        guard let w = waits else {
            (waitingLong, waitingShort) = (NSAttributedString(), NSAttributedString())
            return
        }
        let p = Palette.current, words = w.who.words
        func text(_ said: String?) -> NSAttributedString {
            let t = NSMutableAttributedString(string: "●  ", attributes: [.font: NSFont.systemFont(ofSize: 8), .baselineOffset: 1, .foregroundColor: w.who.color ?? p.warn])
            t.append(NSAttributedString(string: DisplayText.oneLine(w.who.name, limit: 28), attributes: [.font: Fonts.uiSmall, .foregroundColor: p.text]))
            t.append(NSAttributedString(string: " " + (said.map { L("\(words)：\($0)") } ?? words) + (w.others > 0 ? "  +\(w.others)" : ""),
                                        attributes: [.font: Fonts.uiSmall, .foregroundColor: p.secondaryText]))
            t.keepOnOneLine(.byTruncatingTail)
            return t
        }
        waitingShort = text(nil)
        let detail = w.who.detail.flatMap { $0.isEmpty ? nil : $0 }
        waitingLong = detail.map { text(DisplayText.oneLine($0, limit: 48)) } ?? waitingShort
        let line = detail.map { L("\(words)：\($0)") } ?? words
        waiting.toolTip = L("\(w.who.name)\n\(line)\n点一下跳到这个标签页")
        #if DEBUG
        appLog.info("strip waiting: \(self.waitingLong.string, privacy: .public)")
        #endif
    }

    func updateBackground(_ e: BackgroundCommands.Entry?) {
        defer { onContentChange?() }
        guard let e else { background.title = ""; return }
        // One line: a multi-line command piled its lines on top of each other here (§14.3).
        let what = e.kind == .command ? DisplayText.command(e.text, limit: 48) : DisplayText.oneLine(e.text, limit: 48)
        let state = e.running ? L("执行中…") : e.detached ? L("仍在服务器上运行") : e.cancelled ? L("已取消") : e.timedOut ? L("超时") : e.failed ? L("退出 \(e.status ?? -1)") : L("完成 \(BackgroundCommands.duration(e.seconds))")
        let text = L("后台 · \(e.kind == .command ? "" : e.kind.title + " ")\(what) · \(state)")
        let p = Palette.current
        let title = NSMutableAttributedString(string: text, attributes: [.font: Fonts.uiSmall, .foregroundColor: e.failed && !e.running ? p.bad : p.secondaryText])
        title.keepOnOneLine(.byTruncatingTail)
        background.attributedTitle = title
        background.toolTip = L("\(e.host)\(e.cwd.map { " · " + $0 } ?? "")\n\(e.text)\n点按查看最近的后台操作")
        #if DEBUG
        appLog.info("strip background: \(text, privacy: .public)")
        #endif
    }

    /// "⇄ 2" with the forwards in the tooltip; 0 hides it.
    func updateForwards(_ running: [String]) {
        forwards.stringValue = running.isEmpty ? "" : "⇄ \(running.count)"
        forwards.toolTip = running.isEmpty ? nil : L("正在运行的端口转发：\n") + running.joined(separator: "\n")
        onContentChange?()
    }

    #if DEBUG
    var leftTextForTests: String { left.stringValue }
    var loadTextForTests: String { load.stringValue }
    var waitingTextForTests: String { waitingLong.string }
    var backgroundTextForTests: String { background.attributedTitle.string }
    var forwardsTextForTests: String { forwards.stringValue }
    /// What there was room for.
    var shownForTests: String {
        (waiting.isHidden ? "" : waiting.attributedTitle.string + " | ") + [gone, left, right, forwards, load].filter { !$0.isHidden }.map(\.stringValue).joined(separator: " | ") + (background.isHidden ? "" : " | " + background.title) + (enlarged.isHidden ? "" : " | ▣")
    }
    #endif

    weak var layoutTarget: AnyObject? { didSet { enlarged.target = layoutTarget } }

    func setEnlarged(hiding n: Int) {
        guard n != hiddenAreas else { return }
        hiddenAreas = n
        enlarged.toolTip = L("只显示着当前区域，另有 \(n) 个没显示。点一下全部显示（⌥⌘↩）")
        onContentChange?()
    }

    override func paletteChanged() {
        super.paletteChanged()
        let p = Palette.current
        showLine()
        right.textColor = p.secondaryText
        gone.textColor = p.secondaryText
        forwards.textColor = p.secondaryText
        enlarged.contentTintColor = p.accent
        showWaiting()
        updateLoad(serverLoad)
    }
}

/// Shown when the window has no tabs.
@MainActor
final class NewSessionPage: SolidView {
    var onShowSessions: (() -> Void)?
    var onOpenLocal: (() -> Void)?
    private let title = NSTextField(labelWithString: L("新建会话"))
    private let hint = NSTextField(labelWithString: L("打开本机终端，或选择一台机器连接"))
    /// What can be done from here, with the keys in effect.
    private let shortcut = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.terminalBackground }
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        hint.font = Fonts.ui
        shortcut.font = Fonts.uiSmall
        let local = NSButton(title: L("打开本机终端"), target: self, action: #selector(openLocal))
        local.controlSize = .small
        local.keyEquivalent = "\r"
        let button = NSButton(title: L("选择机器…"), target: self, action: #selector(show))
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

    override func viewWillDraw() {
        super.viewWillDraw()
        let keys = [("newTab:", L("新建标签页")), ("focusSessions:", L("选择机器")), ("reopenClosedTab:", L("重新打开关闭的标签页")), ("showCommandPalette:", L("命令面板"))]
        shortcut.stringValue = keys.compactMap { a, name in ShortcutCenter.shared.display("menu." + a).map { "\($0) \(name)" } }.joined(separator: " · ")
    }

    @objc private func show() { onShowSessions?() }
    @objc private func openLocal() { onOpenLocal?() }
}

/// A menu item that runs a closure.
final class BlockMenuItem: NSMenuItem {
    private let block: () -> Void

    init(title: String, _ block: @escaping () -> Void) {
        self.block = block
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func run() { block() }
}
