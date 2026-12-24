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

    /// Split regions, each with its own tab strip (technical-design.md §13 分屏与标签组).
    private var tree: GroupTree!
    var groups: [TabGroup] { tree?.ordered ?? [] }
    /// Every tab of every group, group by group in reading order.
    var sessions: [SessionViewController] { groups.flatMap(\.sessions) }
    private var focusedGroupID: UUID?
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
    /// Dock height when the current divider drag began (restored if the drag collapses it).
    private var heightAtDragStart: CGFloat?

    var focusedGroup: TabGroup? { groups.first { $0.id == focusedGroupID } ?? groups.first }
    var isSplit: Bool { tree?.isSplit ?? false }
    /// The focused group's selected tab: keyboard, status bar, sender "current".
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
    var onOpenPath: ((String, Bool, Bool, Int?) -> Void)?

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
        dock.view.isHidden = dockPreferredHidden
        dock.onCollapse = { [weak self] in self?.toggleDock() }
        dock.forwards.onEscape = { [weak self] in self?.focusActive() }
        container.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(container)
        // One group to start with; its strip is the title row's tab strip.
        let first = makeGroup()
        tree = GroupTree(first)
        focusedGroupID = first.id
        tree.root.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(tree.root)
        emptyPage.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(emptyPage)
        NSLayoutConstraint.activate([
            tree.root.topAnchor.constraint(equalTo: container.topAnchor),
            tree.root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            tree.root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            tree.root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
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
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: status.isCompact ? .minY : .maxY)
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
        g.bar.onDragOutside = { [weak self] id, p in self?.tabDragged(id, over: p) }
        g.bar.onDropOutside = { [weak self] id, p in self?.tabDropped(id, at: p) }
        return g
    }

    func group(containing id: UUID) -> TabGroup? { groups.first { $0.contains(id) } }

    /// The "+" menu of group `gid`: this Mac, SSH hosts (config, then saved), containers, and
    /// "新建连接…". The host a plain click would use is ticked.
    private func fillNewTabMenu(_ menu: NSMenu, group gid: UUID) {
        guard let g = groups.first(where: { $0.id == gid }) else { return }
        let current = g.active?.target
        let ctx = AppContext.shared
        // Colour tags as a dot after the name: popped-up menus on this macOS draw no item
        // images (checked with symbols and drawn swatches alike).
        func add(_ title: String, subtitle: String? = nil, color: NSColor? = nil, on: Bool, _ open: @escaping () -> Void) {
            let item = BlockMenuItem(title: title, open)
            if let color {
                let font = NSFont.menuFont(ofSize: 0)
                let t = NSMutableAttributedString(string: title + "  ", attributes: [.font: font])
                t.append(NSAttributedString(string: "●", attributes: [.font: font, .foregroundColor: color]))
                item.attributedTitle = t
            }
            item.subtitle = subtitle
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        let header = NSMenuItem(title: L("在这里新建标签页"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        add(L("本机"), subtitle: DemoMode.localName, on: current == nil) { [weak self] in
            self?.openFromMenu(nil, group: gid)
        }
        let all = ctx.hostAliases()
        let hosts = all.filter { !$0.hasPrefix(ContainerRef.namePrefix) }
        if !hosts.isEmpty { menu.addItem(.separator()) }
        for h in hosts {
            add(h, color: ctx.settings.hostSettings(for: h).color?.nsColor,
                on: current?.value == h && current?.isContainer == false) { [weak self] in
                self?.openFromMenu(ctx.target(for: h), group: gid)
            }
        }
        if !ctx.containers.isEmpty { menu.addItem(.separator()) }
        for c in ctx.containers {
            let name = c.ref.sessionName
            add(c.ref.name, subtitle: "\(c.summary) · \(c.running ? L("运行中") : L("已停止"))",
                color: ctx.settings.hostSettings(for: name).color?.nsColor,
                on: current?.value == name) { [weak self] in
                self?.openFromMenu(ctx.target(for: name), group: gid)
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("新建连接…"), action: #selector(MainWindowController.newConnection(_:)), keyEquivalent: "")
            .target = view.window?.windowController   // this window's, also when it is not the active one
    }

    private func openFromMenu(_ target: SSHTarget?, group gid: UUID) {
        guard let g = groups.first(where: { $0.id == gid }) else { return }
        openTab(target, in: g, atEnd: true)
    }

    /// A new tab in `group` (default: the focused one), after its selected tab or, with
    /// `atEnd`, after its last.
    /// A tab of this Mac in the status bar: where it is, and on which branch. The tab above
    /// says the rest.
    private func localLine(_ a: SessionViewController) -> String {
        guard a.isRunning, let dir = a.localDirectory else { return L("本机  ·  \(a.stateText)") }
        // Not where nobody sees it: looking into a protected folder may make macOS ask.
        if !status.isCompact { findBranch(dir) }
        return [SessionViewController.shortPath(dir), branch?.directory == dir ? branch?.name : nil].compactMap { $0 }.joined(separator: "  ·  ")
    }
    private var branch: (directory: String, name: String?, at: ContinuousClock.Instant)?
    private var findingBranch = false
    private func findBranch(_ dir: String) {
        if findingBranch { return }
        if let b = branch, b.directory == dir, ContinuousClock.now - b.at < .milliseconds(500) { return }
        findingBranch = true
        Task { [weak self] in
            let name = await Task.detached { Git.branch(containing: dir) }.value
            guard let self else { return }
            let changed = self.branch?.directory != dir || self.branch?.name != name
            self.findingBranch = false
            self.branch = (dir, name, .now)
            if changed { self.refresh() }
        }
    }

    @discardableResult
    func openTab(_ target: SSHTarget?, remoteCommand: String? = nil, title: String? = nil,
                 editing: String? = nil, readOnly: Bool = false, startDirectory: String? = nil,
                 in group: TabGroup? = nil, atEnd: Bool = false, select selecting: Bool = true) -> SessionViewController {
        // A host that connects through tmux and is attached already: a new window of that
        // session, not a second client showing the same windows (§15).
        if remoteCommand == nil, editing == nil, startDirectory == nil, let c = tmuxSession(for: target),
           let shown = c.allTabs.last {
            c.newWindow(after: nil)
            return shown
        }
        let s = makeSession(target, remoteCommand: remoteCommand, title: title, editing: editing, readOnly: readOnly,
                            startDirectory: startDirectory)
        let g = group ?? focusedGroup ?? groups[0]
        let i = atEnd ? nil : g.sessions.firstIndex { $0.id == g.activeID }.map { $0 + 1 }
        g.insert(s, at: i)
        if selecting { select(s.id) } else { refresh() }
        s.start()
        return s
    }

    // MARK: Restore (§13 恢复窗口和标签)

    /// The tab groups, their splits and the focus, for the next launch.
    func savedState(frame: String?, of tab: (SessionViewController) -> SavedTab? = { $0.savedTab }) -> SavedWindow? {
        let gs = groups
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
        let focused = gs.firstIndex { $0.id == focusedGroupID } ?? 0
        return SavedWindow(frame: frame, groups: saved, layout: tree.layout, focused: focused).compacted()
    }

    /// Opens a saved window's tabs into this (empty) column. Tabs on hosts that no longer
    /// resolve are left out. False when nothing could be opened.
    @discardableResult
    func restore(_ saved: SavedWindow) -> Bool {
        guard sessions.isEmpty else { return false }
        let resolvable = SavedWindow(frame: saved.frame, groups: saved.groups.map { g in
            var tabs: [SavedTab] = [], active = 0
            for (i, t) in g.tabs.enumerated() where t.host.map({ AppContext.shared.target(for: $0) != nil }) ?? true {
                if i == g.active { active = tabs.count }
                tabs.append(t)
            }
            return SavedGroup(tabs: tabs, active: active)
        }, layout: saved.layout, focused: saved.focused)
        guard let w = resolvable.compacted() else { return false }
        let gs = [groups[0]] + (1..<max(1, w.groups.count)).map { _ in makeGroup() }
        tree.rebuild(w.layout, with: gs)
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
        focusedGroupID = gs[min(w.focused, gs.count - 1)].id
        if let a = focusedGroup?.activeID { select(a) } else { refresh() }
        onLayoutChanged?()
        return !sessions.isEmpty
    }

    private func session(for t: SavedTab) -> SessionViewController? {
        // Its program went on (technical-design.md §20).
        if let p = t.program, let h = KeptPrograms.shared.take(p) {
            let x = t.host.flatMap { AppContext.shared.target(for: $0) }
            guard x != nil || t.host == nil else { KeptPrograms.shared.end(h); return nil }
            // Reconnecting does what it did before: the host's own command has no say of its own.
            let usual = t.host.flatMap { AppContext.shared.settings.hostSettings(for: $0).launchCommand }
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
        if let f = t.editing {
            let cmd = target == nil ? RemoteEditor.localCommand(for: f)
                : RemoteEditor.command(for: f, conveniences: AppContext.shared.settings.preferences.editorConveniences)
            return makeSession(target, remoteCommand: cmd, title: "✎ " + (f as NSString).lastPathComponent, editing: f)
        }
        var dir = t.directory
        // A local folder that is gone: the home folder. A remote one says so and stays home.
        if target == nil, let d = dir, !FileManager.default.fileExists(atPath: d) { dir = nil }
        return makeSession(target, startDirectory: dir)
    }

    /// A session wired to this column; the caller puts it into a group.
    private func makeSession(_ target: SSHTarget?, remoteCommand: String? = nil, title: String? = nil,
                             editing: String? = nil, readOnly: Bool = false, startDirectory: String? = nil) -> SessionViewController {
        let s = SessionViewController(target: target, remoteCommand: remoteCommand, title: title, editing: editing,
                                      readOnly: readOnly, startDirectory: startDirectory)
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
            guard let self, let g = self.group(containing: id) else { return }
            // libghostty's amount is in cells; about 8 pt each is close enough.
            self.tree.resize(g, d, by: CGFloat(n) * 8)
        }
        s.onEqualizeSplits = { [weak self] in self?.tree.equalize() }
        s.onFocused = { [weak self] in self?.sessionFocused(id) }
        s.onOpenPath = { [weak self] p, dir, bin, line in self?.onOpenPath?(p, dir, bin, line) }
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
    /// Their gateway tabs: alive, off the tab strip while the session's windows take their place.
    private var buried: [SessionViewController] = []

    func forget(_ c: TmuxSessionController) { tmuxSessions.removeAll { $0 === c } }

    /// The attached session a plain new tab on `target` would attach to again, if any.
    private func tmuxSession(for target: SSHTarget?) -> TmuxSessionController? {
        guard let target, let cmd = AppContext.shared.settings.hostSettings(for: target.value).launchCommand,
              TmuxLaunch.entersControlMode(cmd) else { return nil }
        return tmuxSessions.first { $0.gateway.target == target && $0.gateway.launchCommand == cmd && $0.state == .attached }
    }

    /// Takes a gateway tab off the tab strip; returns where it was.
    func bury(_ s: SessionViewController) -> (group: UUID, index: Int)? {
        guard let g = group(containing: s.id), let i = g.sessions.firstIndex(where: { $0 === s }) else { return nil }
        s.setActive(false)
        g.remove(s)
        buried.append(s)
        return (g.id, i)
    }

    /// Puts a gateway tab back (its session is over, its shell is not).
    ///
    /// `front`: it takes the keyboard (the session's tab it replaces had it); `shown`: it
    /// becomes the tab its group shows; neither: it is back on the strip and nothing else moves.
    func unbury(_ s: SessionViewController, at anchor: (group: UUID, index: Int)?, front: Bool = true, shown: Bool = true) {
        guard buried.contains(where: { $0 === s }) else { return }
        buried.removeAll { $0 === s }
        let g = anchor.flatMap { a in groups.first { $0.id == a.group } } ?? focusedGroup ?? groups[0]
        g.insert(s, at: anchor?.index)
        if front { select(s.id) } else if shown { show(s.id) } else { tabsChanged() }
    }

    /// Closes a gateway tab that is off the tab strip.
    func disposeBuried(_ s: SessionViewController) {
        guard buried.contains(where: { $0 === s }) else { return }
        buried.removeAll { $0 === s }
        s.closeSession()
        s.removeFromParent()
        refresh()
        notifyActiveChanges()
    }

    /// A tab for a window of `c`'s session, in `group` at `index` (default: the focused group's end).
    func addTmuxTab(_ c: TmuxSessionController, window: Int, name: String, group: UUID?, index: Int?) -> SessionViewController {
        let s = SessionViewController(target: c.gateway.target, tmux: (c, window))
        wire(s)
        s.tmuxWindowName = name
        let g = group.flatMap { id in groups.first { $0.id == id } } ?? focusedGroup ?? groups[0]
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
        removeIfEmpty(source)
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

    /// Tabs were added without selecting one.
    func tabsChanged() {
        showActiveTabs(focus: false)
        refresh()
        notifyActiveChanges()
    }

    /// Selects tab `id` in its group and focuses that group.
    func select(_ id: UUID) {
        guard let g = group(containing: id) else { return }
        g.activeID = id
        focusedGroupID = g.id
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
        for g in groups {
            let a = g.active
            for s in g.sessions { s.setActive(s === a, focus: focus && s === a && g.id == focusedGroupID) }
        }
    }

    /// A tab's terminal took the keyboard (click, or focus moved there).
    private func sessionFocused(_ id: UUID) {
        guard let g = group(containing: id), focusedGroupID != g.id || g.activeID != id else { return }
        focusedGroupID = g.id
        g.activeID = id
        refresh()
        notifyActiveChanges()
    }

    // MARK: Splits

    /// A new group next to the one holding `tabID` (default: the focused tab), with a new tab
    /// on the same host (this Mac for a local tab).
    func split(_ tabID: UUID? = nil, _ dir: SplitDirection) {
        guard let id = tabID ?? active?.id, let g = group(containing: id),
              let s = g.sessions.first(where: { $0.id == id }) else { return }
        // In a tmux window's tab the split is tmux's: a new pane inside the tab (§15.10).
        if let t = s.tmuxWindow { t.controller.splitPane(s.tmuxPane, dir); return }
        let new = makeSession(s.target)
        let ng = makeGroup()
        tree.insert(ng, beside: g, dir)
        ng.insert(new)
        ng.activeID = new.id
        focusedGroupID = ng.id
        tree.root.layoutSubtreeIfNeeded()
        showActiveTabs()
        new.start()
        refresh()
        notifyActiveChanges()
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
        removeIfEmpty(source)
        tree.root.layoutSubtreeIfNeeded()
        select(s.id)
    }

    /// An emptied group leaves the tree (the last group stays, showing the new-session page).
    private func removeIfEmpty(_ g: TabGroup) {
        guard g.sessions.isEmpty, tree.isSplit else { return }
        tree.remove(g)
        if focusedGroupID == g.id { focusedGroupID = groups.first?.id }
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

    // MARK: Reopen a closed tab (§13 重新打开关闭的标签)

    @MainActor
    private final class ClosedTab {
        /// nil: nothing to open again once the program is gone (a file only shown).
        let tab: SavedTab?
        weak var group: TabGroup?
        let index: Int
        /// The tab itself, off the strip, its program going on, for the first seconds.
        private(set) var live: SessionViewController?
        private(set) weak var center: CenterViewController?

        init(tab: SavedTab?, group: TabGroup?, index: Int, live: SessionViewController?, center: CenterViewController) {
            self.tab = tab; self.group = group; self.index = index; self.live = live; self.center = center
        }

        /// The tab as it was, if its program still runs.
        func takeBack() -> SessionViewController? {
            guard let s = live, s.isRunning else { end(); return nil }
            live = nil
            return s
        }

        func end() {
            live?.closeSession()
            live = nil
        }
    }
    /// How long a closed tab's program goes on.
    static var secondsToUndo = 10.0
    /// The whole app's, newest last; gone at quit.
    private static var closedTabs: [ClosedTab] = []
    static var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    /// Kept for ⇧⌘T unless the shell ended by itself (closed on a clean exit) or there is
    /// nothing to reopen (a file only shown).
    private func closeRemembering(_ s: SessionViewController) {
        let live = s.isRunning && !s.closingItself && s.tmuxSession == nil
        let idle = s.isAtPrompt, name = s.tabTitle
        if !s.closingItself, s.tmuxSession == nil, live || s.savedTab != nil, let g = group(containing: s.id) {
            let c = ClosedTab(tab: s.savedTab, group: g, index: g.sessions.firstIndex { $0 === s } ?? g.sessions.count, live: live ? s : nil, center: self)
            Self.closedTabs.append(c)
            if Self.closedTabs.count > 20 { Self.closedTabs.removeFirst().end() }
            if live {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.secondsToUndo) {
                    MainActor.assumeIsolated {
                        c.end()
                        if c.tab == nil { Self.closedTabs.removeAll { $0 === c } }
                    }
                }
            }
        }
        // A shell that ended by itself in another group does not take the keyboard there.
        closeTab(s.id, quietly: s.closingItself, ending: !live)
        guard live, !idle else { return }
        let short = name.count > 24 ? name.prefix(24) + "…" : name, n = Int(Self.secondsToUndo)
        say(ShortcutCenter.shared.display("menu.reopenClosedTab:").map { L("已关闭“\(short)”，\(n) 秒内按 \($0) 恢复") }
            ?? L("已关闭“\(short)”，\(n) 秒内可从“会话”菜单恢复"), for: 5)
    }

    /// The last closed tab, back where it was when that group is here, else in the focused
    /// one. Records of hosts no longer in the list are skipped. False when none is left.
    @discardableResult
    func reopenClosedTab() -> Bool {
        while let c = Self.closedTabs.popLast() {
            let live = c.takeBack()
            guard let s = live ?? c.tab.flatMap(session(for:)) else { continue }
            // It may have been another window's.
            if live != nil { wire(s) }
            let g = c.group.flatMap { g in groups.contains { $0 === g } ? g : nil } ?? focusedGroup ?? groups[0]
            g.insert(s, at: min(c.index, g.sessions.count))
            select(s.id)
            if live == nil { s.start() } else { say(nil, for: nil) }
            return true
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
        guard let tid = id ?? active?.id, let g = group(containing: tid),
              let s = g.sessions.first(where: { $0.id == tid }) else { return }
        var keyboardOutside = false
        if let w = view.window, let r = w.firstResponder as? NSView, r.window === w, !r.isHiddenOrHasHiddenAncestor {
            keyboardOutside = !r.isDescendant(of: s.view)
        }
        let elsewhere = quietly && (g.id != focusedGroupID || keyboardOutside)
        if !ending { s.setActive(false) }
        g.remove(s)
        if ending { s.closeSession() }
        s.removeFromParent()
        removeIfEmpty(g)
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
        for s in sessions + buried { s.closeSession() }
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
        emptyPage.isHidden = !sessions.isEmpty
        // The keyboard went to an area behind the enlarged one: all of them again.
        if let e = tree.enlarged, e !== focusedGroup {
            tree.enlarge(nil)
            tree.root.layoutSubtreeIfNeeded()
        }
        status.setEnlarged(hiding: hiddenByEnlarging)
        let split = isSplit
        for g in groups {
            g.bar.update(items: g.sessions.map { s in
                let busy = s.target.map { BackgroundCommands.shared.isRunning(host: $0.value) } == true
                let host = s.summary ?? s.displayName
                return .init(id: s.id, title: s.tabTitle, subtitle: s.tmuxLabel.map { "\($0)  ·  \(host)" } ?? host, connected: s.isConnected,
                             mark: AppContext.shared.hostMark(s.target?.value), color: AppContext.shared.hostColor(s.target)?.nsColor, attention: s.needsAttention,
                             progress: s.progress ?? (busy ? .indeterminate : nil), status: s.programStatus)
            }, selected: g.activeID)
            for s in g.sessions { s.setSplitState(dimmed: split && g.id != focusedGroupID, mark: .hidden) }
        }
        applyTitleInset()
        if let a = active {
            // A tmux window's tab has no connection of its own: its host is described by the
            // tab that runs tmux.
            let summary = a.summary ?? a.tmuxWindow?.controller.gateway.summary
            var left = a.isLocal ? localLine(a)
                : [a.displayName, summary ?? "", a.stateText].filter { !$0.isEmpty }.joined(separator: "  ·  ")
            if let t = a.tmuxLabel { left += "  ·  \(t)" }
            if let last = a.lastCommand {
                let code = last.exitCode.map { $0 == 0 ? L("成功") : L("退出 \($0)") } ?? L("结束")
                left += L("  ·  上一条命令：\(code)，\(Self.duration(last.seconds))")
            }
            status.update(left: left, last: a.lastCommand, connected: a.isConnected, tag: AppContext.shared.hostColor(a.target)?.nsColor)
            status.updateBackground(a.target.flatMap { BackgroundCommands.shared.current(host: $0.value) })
            onTitleChanged?(a.tabTitle)
        } else {
            status.update(left: L("未连接"), last: nil, connected: nil, tag: nil)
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
        status.updateRight(L("传输 \(running.count) 个 · \(f.string(fromByteCount: Int64(speed)))/s"))
    }

    func focusActive() { active?.focus() }

    func setServerLoad(_ l: ServerLoad?) { status.updateLoad(l) }
    func say(_ text: String?, for seconds: TimeInterval?) { status.say(text, for: seconds) }
    #if DEBUG
    var statusTextForTests: String { status.leftTextForTests }
    #endif
    /// Room for the traffic lights, given to the strip in the window's top-left corner.
    private var titleInset: CGFloat = 0
    func setTitleInset(_ x: CGFloat) {
        titleInset = x
        applyTitleInset()
    }

    private func applyTitleInset() {
        for g in groups {
            let f = tree.frame(of: g)
            let corner = f.minX < 1 && f.minY < 1 && !g.view.isHiddenOrHasHiddenAncestor    // the tree is flipped: minY 0 is the top
            let want = corner ? titleInset : 0
            if g.bar.leadingInset != want { g.bar.leadingInset = want }
        }
        placeStatusInStrip()
    }

    /// In focus mode the status line is at the end of the strip in the upper right corner
    /// (§13 聚焦模式不留状态栏); else the window has it at its bottom.
    private func placeStatusInStrip() {
        let end = tree.root.bounds.width
        let bar = !status.isCompact ? nil : groups.first { g in
            let f = tree.frame(of: g)
            return f.minY < 1 && f.maxX > end - 1 && !g.view.isHiddenOrHasHiddenAncestor
        }?.bar ?? groups.first { $0.bar.status != nil }?.bar ?? groups.first?.bar
        for g in groups where g.bar !== bar { g.bar.status = nil }
        bar?.status = status
    }

    func setStatusInStrip(_ on: Bool) {
        // Out of the strip first: there its height is the strip's.
        if !on { for g in groups { g.bar.status = nil } }
        status.isCompact = on
        placeStatusInStrip()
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
    private let top = SeparatorLine(vertical: false)
    private var height: NSLayoutConstraint!, dotLeading: NSLayoutConstraint!
    private var buttons: NSStackView!
    private var layoutButtons: [NSButton] = []
    /// Timestamp column, files, dock, sessions, zoom.
    private var layoutState: [Bool] = [true, true, true, true, false]
    /// Host colour tag: tints the bar so a production host stands out.
    private var hostTag: NSColor?

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(forName: AppContext.gutterSettingDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.layoutState[0] = AppContext.shared.settings.preferences.showLineGutter
                self.paletteChanged()
            }
        }
        color = { [weak self] p in
            guard let tag = self?.hostTag, self?.isCompact == false else { return p.chrome }
            return p.chrome.blended(withFraction: 0.35, of: tag) ?? p.chrome
        }
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        for l in [left, right] {
            l.font = Fonts.status
            l.lineBreakMode = .byTruncatingTail
        }
        left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Pane toggles and zoom (§13 面板布局); nil target: the window controller handles them.
        for (symbol, tip, action) in [
            ("clock", L("显示/隐藏时间戳与行号（⌃⌘L）"), #selector(MainWindowController.toggleLineGutter(_:))),
            ("sidebar.left", L("显示/隐藏文件面板（⌃⌘E）"), #selector(MainWindowController.toggleFilesPanel(_:))),
            ("rectangle.bottomthird.inset.filled", L("显示/隐藏底部面板（⌃⌘B）"), #selector(MainWindowController.toggleBottomDock(_:))),
            ("sidebar.right", L("显示/隐藏会话面板（⌃⌘S）"), #selector(MainWindowController.toggleSessionsPanel(_:))),
            ("arrow.up.left.and.arrow.down.right", L("最大化当前面板（⇧⌘↩）"), #selector(MainWindowController.toggleZoom(_:))),
        ] as [(String, String, Selector)] {
            let b = PanelHeader.iconButton(symbol, tip, target: nil, action: action, size: NSSize(width: 26, height: 22))
            layoutButtons.append(b)
        }
        enlarged.isHidden = true
        buttons = NSStackView(views: [enlarged] + layoutButtons)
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
        for v in [top, dot, left, trailing, buttons!] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        height = heightAnchor.constraint(equalToConstant: 28)
        dotLeading = dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        NSLayoutConstraint.activate([
            height, dotLeading,
            top.topAnchor.constraint(equalTo: topAnchor),
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            left.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16).yielding(),
            trailing.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -14),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: In the tab strip (§13 聚焦模式不留状态栏)

    /// At the end of the tab strip: only what has something to say, and the button back.
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            top.isHidden = isCompact
            dot.isHidden = isCompact
            height.isActive = !isCompact
            dotLeading.constant = isCompact ? -7 : 14
            for b in layoutButtons.dropLast() { b.isHidden = isCompact }
            if !isCompact {
                onContentChange = nil
                for (v, says) in parts { v.isHidden = !says }
                left.isHidden = false
            }
            showLine()
            paletteChanged()
        }
    }
    /// The strip lays it out again.
    var onContentChange: (() -> Void)?
    var hasNotice: Bool { notice != nil }
    /// The most important first, and whether each has something to say.
    private var parts: [(NSView, Bool)] {
        [(left, !left.stringValue.isEmpty), (right, !right.stringValue.isEmpty), (forwards, !forwards.stringValue.isEmpty),
         (background, !background.title.isEmpty), (load, !load.stringValue.isEmpty)]
    }

    /// Shows what there is room for, nothing cut in half; returns the width it takes.
    func fit(_ room: CGFloat) -> CGFloat {
        // The margins and gaps of the constraints: 8 before the line and 16 after it, empty or
        // not, 16 between the others, 14 before the buttons, 12 after them.
        var used = buttons.fittingSize.width + 8 + 16 + 14 + 12, more = false
        for (v, says) in parts {
            let w = ceil(v.intrinsicContentSize.width) + (more ? 16 : 0)
            // A notice is alone, and there whatever the room.
            let shown = says && (notice != nil ? v === left : used + w <= room)
            if v.isHidden == shown { v.isHidden = !shown }
            if shown { used += w; more = more || v !== left }
        }
        return ceil(used)
    }

    /// The last command, where there is anything to say: it failed (not: was interrupted), or
    /// took a while.
    private var last: (exitCode: Int?, seconds: Double)?
    private var brief: NSAttributedString {
        guard let last, last.exitCode != 130 else { return NSAttributedString() }
        let time = CenterViewController.duration(last.seconds), p = Palette.current
        func text(_ s: String, _ c: NSColor) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: Fonts.statusDigits, .foregroundColor: c]) }
        if let code = last.exitCode, code != 0 { return text(L("退出 \(code)") + " · " + time, p.ansi[1]) }
        return last.seconds < 1 ? NSAttributedString() : text((last.exitCode == 0 ? "✓ " : "") + time, p.secondaryText)
    }

    private func showLine() {
        if let notice { left.stringValue = notice } else if isCompact { left.attributedStringValue = brief } else { left.stringValue = line }
        onContentChange?()
    }

    /// The session's line, and what stands in its place for a moment: what a key is about to
    /// do, or did (§13 快速选取).
    private var line = ""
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

    func update(left text: String, last l: (exitCode: Int?, seconds: Double)?, connected c: Bool?, tag t: NSColor?) {
        line = text
        last = l
        connected = c
        hostTag = t
        showLine()
        paletteChanged()
    }

    func updateRight(_ text: String) {
        guard right.stringValue != text || right.isHidden != text.isEmpty else { return }
        right.stringValue = text
        right.isHidden = text.isEmpty
        onContentChange?()
    }

    /// `nil` hides the load segment.
    func updateLoad(_ l: ServerLoad?) {
        defer { onContentChange?() }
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
        defer { onContentChange?() }
        guard let e else { background.isHidden = true; background.title = ""; return }
        // One line: a multi-line command piled its lines on top of each other here (§14.3).
        let what = DisplayText.oneLine(e.text, limit: 48)
        let state = e.running ? L("执行中…") : e.cancelled ? L("已取消") : e.timedOut ? L("超时") : e.failed ? L("退出 \(e.status ?? -1)") : L("完成 \(BackgroundCommands.duration(e.seconds))")
        let text = L("后台 · \(e.kind == .command ? "" : e.kind.title + " ")\(what) · \(state)")
        let p = Palette.current
        let title = NSMutableAttributedString(string: text, attributes: [
            .font: Fonts.uiSmall, .foregroundColor: e.failed && !e.running ? p.bad : (hostTag == nil ? p.secondaryText : p.text)])
        title.keepOnOneLine(.byTruncatingTail)
        background.attributedTitle = title
        background.toolTip = L("\(e.host)\(e.cwd.map { " · " + $0 } ?? "")\n\(e.text)\n点按查看最近的后台操作")
        background.isHidden = false
        #if DEBUG
        appLog.info("status bar background: \(text, privacy: .public)")
        #endif
    }

    /// "⇄ 2" with the forwards in the tooltip; 0 hides it.
    func updateForwards(_ running: [String]) {
        forwards.stringValue = running.isEmpty ? "" : "⇄ \(running.count)"
        forwards.textColor = Palette.current.ansi[4]
        forwards.toolTip = running.isEmpty ? nil : L("正在运行的端口转发：\n") + running.joined(separator: "\n")
        forwards.isHidden = running.isEmpty
        onContentChange?()
    }

    #if DEBUG
    var loadTextForTests: String { load.isHidden ? "" : load.stringValue }
    var leftTextForTests: String { left.stringValue }
    var forwardsTextForTests: String { forwards.isHidden ? "" : forwards.stringValue }
    #endif

    weak var layoutTarget: AnyObject? { didSet { (layoutButtons + [enlarged]).forEach { $0.target = layoutTarget } } }

    /// Lit while one split area is shown alone; a click brings the others back.
    private let enlarged = PanelHeader.iconButton("rectangle.inset.filled", "", target: nil, action: #selector(MainWindowController.toggleEnlarged(_:)),
                                                  size: NSSize(width: 26, height: 22))
    func setEnlarged(hiding n: Int) {
        enlarged.isHidden = n == 0
        enlarged.toolTip = L("只显示着当前区域，另有 \(n) 个没显示。点一下全部显示（⌥⌘↩）")
        onContentChange?()
    }

    /// Lit = shown; the zoom button turns into "restore" while zoomed.
    func setLayout(files: Bool, dock: Bool, sessions: Bool, zoomed: Bool) {
        layoutState = [AppContext.shared.settings.preferences.showLineGutter, files, dock, sessions, zoomed]
        let z = layoutButtons[4]
        z.image = NSImage(systemSymbolName: zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        z.toolTip = zoomed ? L("还原面板布局（⇧⌘↩）") : L("最大化当前面板（⇧⌘↩）")
        paletteChanged()
    }

    #if DEBUG
    var layoutStateForTests: [Bool] { layoutState }
    var layoutButtonsForTests: [NSButton] { layoutButtons }
    #endif

    override func paletteChanged() {
        super.paletteChanged()
        let p = Palette.current
        if isCompact, notice == nil { left.attributedStringValue = brief } else { left.textColor = hostTag == nil && !isCompact ? p.secondaryText : p.text }
        right.textColor = hostTag == nil ? p.secondaryText : p.text
        forwards.textColor = hostTag == nil ? p.secondaryText : p.text
        for (b, on) in zip(layoutButtons, layoutState) { b.contentTintColor = on ? p.accent : p.secondaryText }
        if isCompact { layoutButtons.last?.contentTintColor = p.secondaryText }
        enlarged.contentTintColor = p.accent
        // A local tab has no connection to tell about: the text starts at the edge.
        dot.isHidden = connected == nil || isCompact
        if !isCompact { dotLeading.constant = connected == nil ? 1 : 14 }
        dot.layer?.backgroundColor = (connected == false ? p.warn : p.good).cgColor
    }
}

/// Shown when the window has no tabs.
@MainActor
final class NewSessionPage: SolidView {
    var onShowSessions: (() -> Void)?
    var onOpenLocal: (() -> Void)?
    private let title = NSTextField(labelWithString: L("新建会话"))
    private let hint = NSTextField(labelWithString: L("打开本地终端，或在右侧「会话」列表中双击主机"))
    private let shortcut = NSTextField(labelWithString: L("⌘T 新建标签页 · ⌘W 关闭标签页 · ⌘1…9 切换标签页 · ⌃⌘E / ⌃⌘S 显示或隐藏两侧面板"))

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.terminalBackground }
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        hint.font = Fonts.ui
        shortcut.font = Fonts.uiSmall
        let local = NSButton(title: L("打开本地终端"), target: self, action: #selector(openLocal))
        local.controlSize = .small
        local.keyEquivalent = "\r"
        let button = NSButton(title: L("选择主机"), target: self, action: #selector(show))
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
