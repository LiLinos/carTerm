import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine

/// One window (§13 面板布局): the files panel full height on the left; to its right the tab
/// strip + terminal | sessions panel, with the dock below those two.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    private let root = NSViewController()
    /// files | right side.
    private let split = ThinSplitView()
    /// Right of the files panel: `inner` above the dock.
    private let right = NSView()
    /// Terminal column | sessions panel.
    private let inner = ThinSplitView()
    private let files = RemoteFilesViewController()
    private let center = CenterViewController()
    private let sessions = SessionsPanelViewController()
    private var paletteObserver: NSObjectProtocol?
    private var probeTimer: Timer?
    private var loadTimer: Timer?
    /// Last load sample per host, for rates (§5.8); hosts without /proc are skipped.
    private var loadSamples: [SSHTarget: (sample: ServerSample, at: ContinuousClock.Instant)] = [:]
    private var loadUnsupported = Set<SSHTarget>()
    private var loadInFlight = false
    private let rootView = NSView()
    /// The top row while the bottom panel fills the window.
    private let dockRow = PanelHeader(title: "", buttons: [])
    /// Over the top row, whichever panels make it up (§13 窗口顶上一行).
    private lazy var filesSwitch = PanelSwitches([
        ("sidebar.left", L("显示/隐藏文件面板（⌃⌘E）"), #selector(toggleFilesPanel(_:))),
    ], target: self)
    private lazy var switches = PanelSwitches([
        ("rectangle.bottomthird.inset.filled", L("显示/隐藏底部面板（⌃⌘B）"), #selector(toggleBottomDock(_:))),
        ("sidebar.right", L("显示/隐藏机器面板（⌃⌘S）"), #selector(toggleSessionsPanel(_:))),
        ("arrow.up.left.and.arrow.down.right", L("最大化当前面板（⇧⌘↩）"), #selector(toggleZoom(_:))),
    ], target: self)
    private var forwardsObserver: (PortForwards, UUID)?
    /// Closed while programs run in it: off the screen, all of it goes on (§13).
    var inBackground = false {
        didSet {
            guard inBackground != oldValue else { return }
            if inBackground { BackgroundWindows.shared.add(self) } else { BackgroundWindows.shared.remove(self) }
            KeptPrograms.shared.changed()
        }
    }
    var leavesAfterFullScreen = false
    var endsPrograms = false

    /// Pane zoom (§13 面板布局): temporary, never written to the panels' saved visibility.
    enum ZoomPane: String { case terminal, dock, files }
    private(set) var zoomed: ZoomPane?
    /// What the user chose for the side panels in this window, regardless of a zoom: what
    /// un-maximising goes back to (§13 退出时的面板布局). New windows start from the shared
    /// setting; a restored window from what it was saved with.
    private var filesCollapsed = UserDefaults.standard.bool(forKey: "filesPanelCollapsed")
    private var sessionsCollapsed = UserDefaults.standard.bool(forKey: "sessionsPanelCollapsed")

    /// Side panel widths, kept fixed while the window resizes; the terminal takes the rest.
    private var filesWidth: CGFloat
    private var sessionsWidth: CGFloat
    /// The sessions width after squeezing for a narrow window (what `inner` lays out).
    private var appliedSessionsWidth: CGFloat = 0
    /// Widths when the current divider drag began: a drag that ends in a collapse restores
    /// them, so the panel reopens at the size it had, not squeezed to its minimum.
    private var widthsAtDragStart: (CGFloat, CGFloat)?
    private enum Limits {
        static let files: ClosedRange<CGFloat> = 200...640
        static let sessions: ClosedRange<CGFloat> = 160...440
        static let center: CGFloat = 360
    }

    var currentTarget: SSHTarget? { center.active?.target }

    init() {
        let d = UserDefaults.standard
        filesWidth = d.double(forKey: "filesPanelWidth") > 0 ? d.double(forKey: "filesPanelWidth") : 270
        sessionsWidth = d.double(forKey: "sessionsPanelWidth") > 0 ? d.double(forKey: "sessionsPanelWidth") : 240
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1360, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "carTerm"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // One title row (§13 标题栏合一): the panels' headers and the tab strip are the
        // window's top row, with the traffic lights in it.
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.setFrameAutosaveName("CarTermMain")
        DemoMode.keepOutOfTiling(window)
        window.minSize = NSSize(width: 640, height: 360)
        super.init(window: window)

        // A plain NSSplitView laid out by its delegate (below). NSSplitViewController sizes
        // panes through internal wrapper views that ignore constraints on the pane views.
        for sp in [split, inner] {
            sp.isVertical = true
            sp.delegate = self
            sp.onDragBegan = { [weak self] in
                guard let self else { return }
                self.widthsAtDragStart = (self.filesWidth, self.sessionsWidth)
            }
        }
        root.view = rootView
        split.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(split)
        for vc in [files, center, sessions] as [NSViewController] { root.addChild(vc) }
        files.view.translatesAutoresizingMaskIntoConstraints = true
        right.translatesAutoresizingMaskIntoConstraints = true
        split.addSubview(files.view)
        split.addSubview(right)
        for v in [center.view, sessions.view] {
            v.translatesAutoresizingMaskIntoConstraints = true
            inner.addSubview(v)
        }
        // Terminal | sessions above, the dock below them: to the right of the files panel
        // (author 2026-11-25).
        center.installDockSplit(top: inner)
        let dockSplit = center.dockSplit
        dockSplit.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(dockSplit)
        dockRow.isHidden = true
        dockRow.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(dockRow)
        for v in [filesSwitch, switches] {
            v.autoresizingMask = v === filesSwitch ? [.maxXMargin, .minYMargin] : [.minXMargin, .minYMargin]
            rootView.addSubview(v)
        }
        peekPanel.onDrag = { [weak self] d in self?.dragPeek(d) }
        rootView.addSubview(peekPanel)
        NSLayoutConstraint.activate([
            dockSplit.topAnchor.constraint(equalTo: right.topAnchor),
            dockSplit.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            dockSplit.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            dockSplit.bottomAnchor.constraint(equalTo: right.bottomAnchor),
            split.topAnchor.constraint(equalTo: rootView.topAnchor),
            split.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            dockRow.topAnchor.constraint(equalTo: rootView.topAnchor),
            dockRow.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            dockRow.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
        ])
        files.view.isHidden = filesCollapsed
        sessions.view.isHidden = sessionsCollapsed
        window.contentViewController = root
        window.setContentSize(NSSize(width: 1360, height: 820))
        layoutPanes()
        window.delegate = self

        sessions.onConnect = { [weak self] t in self?.center.openTab(t) }
        sessions.onOpenLocal = { [weak self] in self?.openLocal() }
        // The files panel follows one pane per tab (top-left by default, §13 标签页分屏);
        // status line, load and forwards follow the focused pane.
        center.onFollowedChanged = { [weak self] p in self?.followedChanged(to: p) }
        center.onActiveTargetChanged = { [weak self] t in
            // Back from an editor tab: an edited ssh config shows in the list (§5.5).
            self?.sessions.refreshIfConfigChanged()
            self?.bindForwards(t)
            self?.center.setServerLoad(nil)
            DispatchQueue.main.async { self?.loadTick() }
        }
        center.onTitleChanged = { [weak self] t in self?.window?.title = t }
        center.onShowSessions = { [weak self] in self?.showSessions() }
        center.onActivePwdChanged = { [weak self] p in self?.files.terminalDirectoryChanged(p) }
        files.typeInTerminal = { [weak self] text in
            guard let s = self?.center.followed else { return L("没有可以输入命令的终端标签页。") }
            // Keys typed into vim or htop would run as that program's commands (§6.4).
            if s.editingFile != nil { return L("面板跟随的是编辑器标签页（\(s.tabTitle)），里面没有 shell。请先切换到一个终端标签页。") }
            guard s.acceptsShellCommands else {
                return s.isRunning ? L("面板跟随的标签页正在运行全屏程序（如 vim、htop），退出后再试。") : L("面板跟随的标签页已经结束。")
            }
            guard s.typeInTerminal(text) else { return L("面板跟随的标签页已经结束。") }
            self?.closePeek()
            return nil
        }
        center.dock.onSend = { [weak self] text, scope, perLine in self?.send(text, scope: scope, perLine: perLine) ?? 0 }
        center.dock.history.onLoad = { [weak self] in await self?.loadHistory() ?? .success([]) }
        center.dock.history.onUse = { [weak self] cmd, run in
            guard let s = self?.center.active, s.typeInTerminal(cmd, pressReturn: run) else { NSSound.beep(); return }
            self?.closePeek()
        }
        files.onEditFile = { [weak self] path in self?.edit(path) }
        files.onEditFileWithSudo = { [weak self] path in self?.edit(path, sudo: true) }
        // What the Git view shows of a file or a commit: git's own output, in a tab on the
        // panel's host that closes with the pager (§19.3).
        files.onRunInTab = { [weak self] command, title, diff, whenClosed in
            guard let self, let f = self.center.followed else { return }
            let tab = self.center.openTab(f.target, remoteCommand: command, title: title)
            tab.diff = diff
            guard let whenClosed else { return }
            Task { [weak self, weak tab] in
                while let self, let tab, self.center.sessions.contains(where: { $0 === tab }) {
                    try? await Task.sleep(for: .milliseconds(400))
                }
                whenClosed()
            }
        }
        // A new tab on the panel's host, started in `dir` (§6.4).
        files.onOpenTerminal = { [weak self] dir in
            guard let self, let f = self.center.followed else { return }
            self.center.openTab(f.target, startDirectory: dir)
        }
        files.onOpenRecent = { [weak self] r, newTab in self?.openRecent(r, newTab: newTab) }
        files.terminalDirectory = { [weak self] in self?.center.followed?.pwd }
        // Files open in editor tabs on the panel's host (auto refresh, §6.4).
        files.editedFiles = { [weak self] in
            guard let self else { return [] }
            let host = self.files.service?.target
            let local = self.files.service == nil
            return (NSApp.delegate as? AppDelegate)?.allSessions.compactMap { s in
                guard s.isRunning, let f = s.editingFile, local ? s.target == nil : s.target == host else { return nil }
                return f
            } ?? []
        }
        center.onExitZoom = { [weak self] in self?.setZoom(nil) }
        center.onPeekDock = { [weak self] page in self?.peekDock(page) }
        center.setLayoutTarget(self)
        files.zoomTarget = self
        center.onLayoutChanged = { [weak self] in self?.updateLayoutIndicators() }
        center.onOpenPath = { [weak self] in self?.openClicked($0) }
        center.dock.localShell.onOpenPath = { [weak self] in self?.openOnThisMac($0) }
        updateLayoutIndicators()

        applyPalette()
        paletteObserver = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPalette() }
        }
        // Zero-install directory follow: poll the active tab once a second while it matters.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.probeTick()
                self?.backgroundTick()
                // Long commands ending out of sight (§13 长命令结束通知).
                for s in self?.center.sessions ?? [] { s.alertTick(); s.nameTick() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        probeTimer = t
        installSwipeMonitor()
        let lt = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadTick() }
        }
        RunLoop.main.add(lt, forMode: .common)
        loadTimer = lt
        returnObserver = NotificationCenter.default.addObserver(forName: SessionViewController.returnPressed, object: nil, queue: .main) { [weak self] n in
            let id = (n.object as? SessionViewController).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let id, let s = self.center.sessions.first(where: { ObjectIdentifier($0) == id }) else { return }
                self.returnPressed(in: s)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func applyPalette() {
        let p = Palette.current
        window?.appearance = p.appearance
        window?.backgroundColor = p.chrome
        split.needsDisplay = true
        inner.needsDisplay = true
    }

    /// The files panel's state per tab, kept while another tab is followed (§7.5), with the
    /// tab's directory when it was left.
    private var panelStates: [UUID: (state: RemoteFilesViewController.PanelState, pwd: String?)] = [:]
    private var followedID: UUID?

    /// Saves the panel for the tab left, binds it to the new one, and restores what it showed
    /// there; it follows the tab's directory only for a first visit or after a cd meanwhile.
    private func followedChanged(to p: SessionViewController?) {
        if let old = followedID, old != p?.id, let st = files.snapshot() {
            panelStates[old] = (st, center.sessions.first { $0.id == old }?.pwd)
        }
        followedID = p?.id
        let open = Set(center.sessions.map(\.id))
        panelStates = panelStates.filter { open.contains($0.key) }
        files.bind(p?.target.map { AppContext.shared.registry.sftp(for: $0) }, local: p?.isLocal ?? false)
        guard let p else { return }
        if let saved = panelStates[p.id], files.restore(saved.state) {
            if let now = p.pwd, now != saved.pwd { files.terminalDirectoryChanged(now) }
            return
        }
        if let now = p.pwd { files.terminalDirectoryChanged(now) }
    }

    private var probeTicks = 0
    private var returnObserver: NSObjectProtocol?

    // MARK: Swipe between tabs (§13 双指左右滑动切换标签)

    private var scrollMonitor: Any?
    private var swipe = SwipeRecognizer()
    /// The group a swipe started over; nil while the gesture is not over one.
    private var swipeGroup: TabGroup?
    /// The swipe being followed or sliding to its end.
    private var tabSwipe: TabSwipe?

    private func installSwipeMonitor() {
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            let deliver = MainActor.assumeIsolated { () -> Bool in
                guard let self, e.window === self.window else { return true }
                return self.handleScroll(e, at: e.locationInWindow)
            }
            return deliver ? e : nil
        }
    }

    /// Whether to deliver the event (false: swallowed by a swipe).
    func handleScroll(_ e: NSEvent, at point: NSPoint) -> Bool {
        guard AppContext.shared.settings.preferences.swipeBetweenTabs, e.hasPreciseScrollingDeltas else { return true }
        let phase: SwipeRecognizer.Phase
        if e.phase.contains(.began) {
            phase = .began
            swipeGroup = center.group(atWindowPoint: point)
            // Programs that asked for the mouse would get horizontal wheel events, but few use
            // them (vim `nowrap` does; Claude Code, htop don't), so swipes win unless the user
            // hands the gesture to them. The tab strip always swipes.
            if AppContext.shared.settings.preferences.horizontalScrollToMouseApps,
               let g = swipeGroup, !g.bar.bounds.contains(g.bar.convert(point, from: nil)),
               g.active?.isMouseCaptured == true {
                swipeGroup = nil
            }
        } else if e.phase.contains(.changed) {
            phase = .changed
        } else if e.phase.contains(.ended) {
            phase = .ended
        } else if e.phase.contains(.cancelled) {
            phase = .cancelled
        } else if !e.momentumPhase.isEmpty {
            phase = .momentum
        } else {
            phase = .other
        }
        // Not over a tab strip or terminal when it began: an ordinary scroll throughout.
        guard let g = swipeGroup else { return true }
        // The fingers' real direction, whatever "natural scrolling" says: with it on (the
        // flag set) the deltas already follow the fingers; with it off they are reversed.
        let dx = Double(e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX)
        let dy = Double(e.isDirectionInvertedFromDevice ? e.scrollingDeltaY : -e.scrollingDeltaY)
        switch swipe.feed(phase, dx: dx, dy: dy, time: e.timestamp) {
        case .pass: return true
        case .consume: return false
        case .began(let total):
            tabSwipe?.complete()
            tabSwipe = TabSwipe(group: g)
            tabSwipe?.move(total)
            return false
        case .moved(let total):
            tabSwipe?.move(total)
            return false
        case .ended(let total, let velocity):
            finishSwipe(SwipeRecognizer.outcome(total: total, velocity: velocity, width: Double(tabSwipe?.width ?? 0)))
            return false
        case .cancelled:
            finishSwipe(0)
            return false
        }
    }

    private func finishSwipe(_ step: Int) {
        guard let ts = tabSwipe else { return }
        ts.finish(step) { [weak self, weak ts] through in
            guard let self, let ts else { return }
            if through, self.center.swipe(in: ts.group, by: step) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                appLog.info("swipe to the \(step < 0 ? "left" : "right", privacy: .public) tab")
            }
            if self.tabSwipe === ts { self.tabSwipe = nil }
        }
    }

    /// Every second while following (§7); otherwise every 3 s, only for 最近 (§6.4).
    private func probeTick() {
        guard probesWanted, let s = center.followed else { return }
        probeTicks += 1
        if !files.view.isHidden && files.followTerminal { if s.probeDue(tick: probeTicks) { s.probeDirectory() } }
        else if probeTicks % 3 == 0 { s.probeActivity() }
    }

    /// A machine that says so by itself has something else in front (§23.13): at once then.
    func inFrontChanged(in s: SessionViewController) {
        guard probesWanted, s === center.followed else { return }
        if !files.view.isHidden && files.followTerminal { s.probeDirectory() } else { s.probeActivity() }
    }

    /// The app in front with this window shown: probing is worth its cost.
    private var probesWanted: Bool {
        var active = NSApp.isActive
        #if DEBUG
        // Self-tests launched from a shell are never the active app.
        if UserDefaults.standard.bool(forKey: "selfTestIgnoreActive") { active = true }
        #endif
        return active && window?.isVisible == true
    }

    /// Return in the followed tab: a command ran, the directory may have changed. Probed a
    /// moment later rather than at the next tick (§7.1 按需查询).
    private func returnPressed(in s: SessionViewController) {
        guard s === center.followed, !files.view.isHidden, files.followTerminal else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak s] in
            MainActor.assumeIsolated {
                guard let self, let s, s === self.center.followed, self.probesWanted else { return }
                s.probeDirectory()
            }
        }
    }

    // MARK: Server load (§5.8)

    /// Every 3 s while it can be seen: one read-only command over the active host's master.
    private func loadTick() {
        guard AppContext.shared.settings.preferences.showServerLoad else { center.setServerLoad(nil); return }
        guard let s = center.active, let t = s.target, s.isConnected == true, !loadUnsupported.contains(t) else {
            center.setServerLoad(nil); return
        }
        var foreground = NSApp.isActive && window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        #if DEBUG
        // Self-tests launched from a shell are never the active app.
        if UserDefaults.standard.bool(forKey: "selfTestIgnoreActive") { foreground = true }
        #endif
        guard foreground, !loadInFlight else {
            return
        }
        // The tab's directory probe runs anyway: the load query rides along (§5.8).
        if s === center.followed, s.probesRemotely {
            s.onServerSample = { [weak self] t, sample in self?.received(sample.status, sample.output, for: t) }
            s.pendingSampleDir = s.pwd.map(SSHCommandLine.shellQuote) ?? "\"$HOME\""
            return
        }
        loadInFlight = true
        #if DEBUG
        loadQueriesForTests += 1
        #endif
        let args = ServerSample.invocation(on: t, controlPath: AppContext.shared.controlPath, dir: s.pwd, system: AppContext.shared.registry.connection(for: t).system)
        Task { [weak self] in
            let r = await ProcessSSHRunner().run(args)
            guard let self else { return }
            self.loadInFlight = false
            self.received(r.status, r.stdout, for: t)
        }
    }

    #if DEBUG
    var loadQueriesForTests = 0
    #endif

    /// A server load sample, from its own query or from a directory probe that carried it.
    private func received(_ status: Int32, _ stdout: String, for t: SSHTarget) {
        if status == 3 { loadUnsupported.insert(t); center.setServerLoad(nil); return }
        guard status == 0, let sample = ServerSample.parse(stdout) else {
            appLog.debug("load: sample failed status=\(status)")
            return
        }
        let now = ContinuousClock.now
        let prev = loadSamples[t]
        let secs = prev.map { Double((now - $0.at).components.seconds) + Double((now - $0.at).components.attoseconds) / 1e18 } ?? 0
        loadSamples[t] = (sample, now)
        // Only for the tab still showing that host.
        guard center.active?.target == t else { return }
        center.setServerLoad(ServerLoad(sample, previous: prev?.sample, seconds: secs))
    }

    // MARK: Port forwarding (§5.7)

    /// The active host's forwards drive the status line's "⇄ N" and the dock page.
    private func bindForwards(_ t: SSHTarget?) {
        if let (m, id) = forwardsObserver { m.removeObserver(id) }
        forwardsObserver = nil
        guard let t, !t.isContainer else {
            center.setRunningForwards([])
            center.dock.forwards.bind(nil, isLocal: center.active?.isLocal ?? false, isContainer: t?.isContainer ?? false)
            return
        }
        let m = AppContext.shared.registry.forwards(for: t)
        let id = m.observe { [weak self, weak m] in
            guard let m else { return }
            self?.center.setRunningForwards(m.items.filter { $0.state == .running }.map(\.forward.summary))
        }
        forwardsObserver = (m, id)
        center.setRunningForwards(m.items.filter { $0.state == .running }.map(\.forward.summary))
        center.dock.forwards.bind(m, isLocal: false)
    }

    // MARK: Sessions

    func connect(to target: SSHTarget) { center.openTab(target) }
    /// `user@host[:port]` or an ssh command, as in the sessions panel's filter.
    func connect(typed: String) { sessions.quickConnect(typed) }

    /// A tab for `target` that does not take the place of the one the user is looking at (an
    /// agent's connection, §14; asked for on a phone, §21.9). nil: this Mac.
    func connectInBackground(to target: SSHTarget?, byProgram: Bool = false) -> SessionViewController { center.openTab(target, select: false, byProgram: byProgram) }
    /// For a program (§24.3): beside the tab that it runs in. The user stays where they are, unless `focus`.
    func openByProgram(_ target: SSHTarget?, command: String?, folder: String?, name: String?, beside: UUID?, split: SplitDirection?, focus: Bool) -> SessionViewController {
        center.openByProgram(target, command: command, folder: folder, name: name, beside: beside, split: split, focus: focus)
    }

    /// One that was opened on another device (§22.5).
    func takeIn(_ s: SessionViewController, select: Bool) { center.takeIn(s, select: select) }

    /// As ⌘W on it: undone for a while with ⇧⌘T.
    func close(_ s: SessionViewController) { center.requestCloseTab(s.id) }
    func detach(_ s: SessionViewController) { center.detachTab(s.id) }

    // MARK: Command palette (§13 命令面板)

    @objc func showCommandPalette(_ sender: Any?) { CommandPalette.shared.toggle(in: self) }

    /// Whose bookmarks the files panel lists (the active tab's host, or this Mac).
    var filesHostKey: String { files.bookmarkHost ?? center.active?.target?.value ?? SettingsStore.localBookmarksKey }

    /// A bookmark picked in the palette: the files panel goes there.
    func openFolderInFiles(_ path: String) {
        showFiles()
        files.navigate(to: path)
    }

    /// A quick command picked in the palette: typed into the current tab, as the panel does.
    func runQuickCommand(_ q: QuickCommand) {
        if send(q.command, scope: .current, perLine: q.pressReturn) == 0 { NSSound.beep() }
    }

    func openLocal(in directory: String? = nil) { center.openTab(nil, startDirectory: directory) }

    /// This window for the next launch (§13 恢复窗口和标签), with its panels as they are now.
    var savedWindow: SavedWindow? {
        var w = center.savedState(frame: window.map { NSStringFromRect($0.frame) })
        w?.panels = savedPanels
        return w
    }

    /// This window for the run after this one (technical-design.md §20), with its programs.
    func savedRun(times: Bool) -> SavedWindow? {
        var w = center.savedState(frame: window.map { NSStringFromRect($0.frame) }) { $0.savedRun(times: times) }
        w?.panels = savedPanels
        w?.fullScreen = window?.styleMask.contains(.fullScreen)
        w?.dock = dockShell.savedProgram
        w?.background = inBackground ? true : nil
        return w
    }
    var dockShell: LocalShellView { center.dock.shellToKeep }

    /// Which panels this window shows, and what is maximised (§13 退出时的面板布局).
    var savedPanels: SavedPanels {
        SavedPanels(filesHidden: filesCollapsed, sessionsHidden: sessionsCollapsed, dockHidden: center.dockPreferredHidden,
                    zoom: zoomed?.rawValue)
    }

    /// Puts the panels the way a window was saved with.
    func apply(_ p: SavedPanels) {
        if zoomed != nil { setZoom(nil) }
        if filesCollapsed != p.filesHidden || files.view.isHidden != p.filesHidden { setHidden(files.view, p.filesHidden, key: "filesPanelCollapsed") }
        if sessionsCollapsed != p.sessionsHidden || sessions.view.isHidden != p.sessionsHidden {
            setHidden(sessions.view, p.sessionsHidden, key: "sessionsPanelCollapsed")
        }
        if center.dockPreferredHidden != p.dockHidden { center.setDockHidden(p.dockHidden) }
        if let z = p.zoom.flatMap(ZoomPane.init(rawValue:)) { setZoom(z) }
    }

    /// The first window of a launch with nothing to restore: maximised if the app quit that way.
    func applyLaunchZoom() {
        guard zoomed == nil, let z = UserDefaults.standard.string(forKey: "panelZoom").flatMap(ZoomPane.init(rawValue:)) else { return }
        setZoom(z)
    }

    /// Reopens a saved window's frame (when it is still on a screen) and tabs.
    @discardableResult
    func restore(_ saved: SavedWindow) -> Bool {
        if let f = saved.frame.map(NSRectFromString), f.width > 200, f.height > 150,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(f) }) {
            window?.setFrame(f, display: true)
        }
        if let d = saved.dock, let h = KeptPrograms.shared.take(d) { dockShell.adopt(d, h) }
        let ok = center.restore(saved)
        // Saved before panels were kept: the shared settings, as for a new window.
        if ok { if let p = saved.panels { apply(p) } else { applyLaunchZoom() } }
        if ok, saved.fullScreen == true { window?.toggleFullScreen(nil) }
        return ok
    }

    /// 最近 (§6.4 收藏与最近): an open terminal tab on that host (or this Mac) is selected and
    /// the panel goes to the directory; otherwise a new tab starts there.
    func openRecent(_ r: RecentDirectory, newTab: Bool) {
        let local = r.host == SettingsStore.localBookmarksKey
        let target = local ? nil : AppContext.shared.target(for: r.host)
        guard local || target != nil else { NSSound.beep(); return }
        if !newTab, let s = center.sessions.first(where: { $0.editingFile == nil && $0.target == target }) {
            center.select(s.id)
            files.navigate(to: r.path)
            return
        }
        center.openTab(target, startDirectory: r.path)
    }

    @objc func newLocalTab(_ sender: Any?) { openLocal() }
    @objc func renameTab(_ sender: Any?) { showCenter(); center.editName() }
    @objc func duplicateTab(_ sender: Any?) { if let s = center.active { center.duplicate(s) } }

    /// Debug aid (`-editFile <path>` with `-connect`): open a remote file in an editor tab.
    func debugEdit(_ path: String) { edit(path) }

    func newTabForCurrentHost() { center.newTabForCurrentHost() }

    /// ⌘-click on a path (§13 ⌘ 点击路径), on the followed pane's host.
    private func openClicked(_ p: ClickedPath) {
        guard let on = center.followed else { return }
        switch p.opens {
        case .app(let rule): openInApp(p, by: rule, on: on.target)
        case .editor: edit(p.path, line: p.line)
        case .panel:
            showFiles()
            Task { await files.reveal(p.path, isDirectory: p.isDirectory) }
        }
    }

    /// A path clicked in a shell of this Mac that is no tab (the dock's, the quick terminal's),
    /// whatever host the files panel shows.
    func openOnThisMac(_ p: ClickedPath) {
        switch p.opens {
        case .app(let rule): openInApp(p, by: rule, on: nil)
        case .editor: editLocal(p.path, line: p.line)
        case .panel:
            if center.followed.map(\.isLocal) ?? false { openClicked(p) }
            else if p.isDirectory { NSWorkspace.shared.open(URL(fileURLWithPath: p.path, isDirectory: true)) }
            else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) }
        }
    }

    private func openInApp(_ p: ClickedPath, by rule: OpenRule?, on target: SSHTarget?) {
        let opener = FileOpener(service: target.map { AppContext.shared.registry.sftp(for: $0) }, window: window)
        let f = FileOpener.File(path: p.path, size: p.size, line: p.line)
        if let rule { opener.open(f, by: rule) } else { opener.open([f]) }
    }

    /// Opens a file in the user's editor in a new tab. It is on the files panel's host: the
    /// followed pane's.
    private func edit(_ path: String, line: Int? = nil, sudo: Bool = false) {
        guard let active = center.followed else { return }
        if sudo, let t = active.target {
            // Always a tab of its own: sudo asks for the password there (§6.4 用 sudo 编辑).
            center.openTab(t, remoteCommand: RemoteEditor.command(for: path,
                           conveniences: AppContext.shared.settings.preferences.editorConveniences, sudo: true),
                           title: "✎ sudo " + (path as NSString).lastPathComponent, editing: path)
            if files.followTerminal { Task { await files.reveal(path, isDirectory: false) } }
            return
        }
        // Already open for editing on this host: go there rather than open it twice (§6.4).
        if let open = center.sessions.first(where: {
            $0.editingFile == path && !$0.editingReadOnly && $0.target == active.target && $0.isRunning
        }) {
            center.select(open.id)
            if files.followTerminal { Task { await files.reveal(path, isDirectory: false) } }
            return
        }
        let title = "✎ " + (path as NSString).lastPathComponent
        func tab(_ t: SSHTarget?) {
            let command = t == nil ? Self.localEditorCommand(path, line: line)
                : RemoteEditor.command(for: path, conveniences: AppContext.shared.settings.preferences.editorConveniences, line: line)
            center.openTab(t, remoteCommand: command, title: title, editing: path)
            // The panel follows the new tab to the file's directory; show which file it is.
            if files.followTerminal { Task { await files.reveal(path, isDirectory: false) } }
        }
        guard let t = active.target, t.page != nil else { return tab(active.target) }
        // Without an editor there, one of this Mac's does it (§23.13).
        let service = AppContext.shared.registry.sftp(for: t)
        Task {
            if await RemoteBackend(service: service, controlPath: AppContext.shared.controlPath).hasShell() { tab(t) }
            else { FileOpener(service: service, window: window).edit(.init(path: path, line: line), app: FileOpener.textEditor) }
        }
    }

    /// A file on this Mac in the terminal editor, at `line` (在 ~/.ssh/config 中编辑…, §5.5).
    /// Already open: that tab is brought forward instead.
    func editLocal(_ path: String, line: Int?) {
        if let open = center.sessions.first(where: { $0.editingFile == path && !$0.editingReadOnly && $0.target == nil && $0.isRunning }) {
            center.select(open.id)
            return
        }
        center.openTab(nil, remoteCommand: Self.localEditorCommand(path, line: line),
                       title: "✎ " + (path as NSString).lastPathComponent, editing: path)
    }

    /// The editor for a file on this Mac, at `line`.
    static func localEditorCommand(_ path: String, line: Int?) -> String {
        #if DEBUG
        // Self-tests name their own editor: the user's runs through their login shell, with
        // their vimrc, and writes their ~/.viminfo (the tab's login resets HOME).
        if let e = UserDefaults.standard.string(forKey: "selfTestEditor") {
            return e + (line.map { " +\($0)" } ?? "") + " " + SSHCommandLine.shellQuote(path)
        }
        #endif
        return RemoteEditor.localCommand(for: path, line: line)
    }

    /// Sender: type into the chosen sessions without stealing focus from the sender.
    private func send(_ text: String, scope: SenderView.Scope, perLine: Bool) -> Int {
        let targets: [SessionViewController]
        switch scope {
        case .current: targets = center.active.map { [$0] } ?? []
        case .window: targets = center.workspace.sessions
        case .all: targets = (NSApp.delegate as? AppDelegate)?.allSessions ?? center.sessions
        }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        var sent = 0
        for s in targets {
            var ok = true
            if perLine {
                for line in lines where ok { ok = s.typeInTerminal(line, pressReturn: true, focus: false) }
            } else {
                ok = s.typeInTerminal(text, pressReturn: false, focus: false)
            }
            if ok { sent += 1 }
        }
        return sent
    }

    var sessionControllers: [SessionViewController] { center.sessions }
    var activeSession: SessionViewController? { center.active }
    func showWaiting(_ s: [AllTabsMerge.Tab]) { center.showWaiting(s) }
    func countSessions() { sessions.countSoon() }
    /// Those of the workspace in front.
    var sessionsInFront: [SessionViewController] { center.workspace?.sessions ?? [] }
    /// While there are several.
    func workspaceName(of s: SessionViewController) -> String? {
        center.workspaces.count > 1 ? center.workspaces.first { $0.sessions.contains { $0 === s } }?.title : nil
    }

    // MARK: For programs in local terminals (technical-design.md §14)

    /// A tab on `target` (nil: this Mac) optionally running `command`, brought to the front.
    func openTab(_ target: SSHTarget?, command: String?, title: String?, editing: String? = nil, readOnly: Bool = false) {
        center.openTab(target, remoteCommand: command, title: title, editing: editing, readOnly: readOnly, byProgram: true)
        window?.makeKeyAndOrderFront(nil)
        if let editing, files.followTerminal { Task { await files.reveal(editing, isDirectory: false) } }
    }

    func select(_ s: SessionViewController) {
        showCenter()
        center.select(s.id)
        window?.makeKeyAndOrderFront(nil)
    }

    /// The tab with this id, or the tab holding the tmux pane with this id.
    func tab(showing id: UUID) -> SessionViewController? {
        center.sessions.first { $0.id == id || $0.tmuxPanes.values.contains { $0.id == id } }
    }

    /// Brings a tab or a tmux pane to the front (a notification was clicked).
    func reveal(_ id: UUID, bringForward: Bool = true) {
        guard let s = tab(showing: id) else { return }
        center.select(s.id)
        if s.id != id { s.tmuxFocusPane(withID: id) }
        if bringForward { window?.makeKeyAndOrderFront(nil) }
    }

    /// Shows `path` on `target` in the files panel: brings one of the host's tabs forward
    /// (opening one if needed) and opens the directory there.
    func reveal(_ target: SSHTarget?, path: String, isDirectory: Bool) async {
        if let s = center.sessions.first(where: { $0.target == target }) {
            center.select(s.id)
        } else {
            center.openTab(target, byProgram: true)
        }
        // Asked for by a program: whoever is typing goes on typing.
        showFiles(takingKeyboard: false)
        window?.makeKeyAndOrderFront(nil)
        // The panel binds to the host's SFTP service when its tab becomes active.
        for _ in 0..<100 where files.service?.target != target { try? await Task.sleep(for: .milliseconds(50)) }
        await files.reveal(path, isDirectory: isDirectory)
    }

    /// The active host's shell history over SFTP (bash, then zsh).
    private func loadHistory() async -> Result<[String], Error> {
        guard let t = center.active?.target else { return .success([]) }
        let service = AppContext.shared.registry.sftp(for: t)
        do {
            let c = try service.browser()
            // A container's files panel starts in its working directory (often /); the
            // history is in the user's own home.
            var home = service.home
            if t.isContainer {
                let r = await ProcessSSHRunner().run(SSHCommandLine.exec(t, controlPath: AppContext.shared.controlPath,
                                                                         command: #"printf %s "$HOME""#))
                if r.status == 0, r.stdout.hasPrefix("/") { home = r.stdout }
            }
            guard let home else { return .success([]) }
            let windows = TerminalLink.isWindows(home) ? ["AppData/Roaming/Microsoft/Windows/PowerShell/PSReadLine/ConsoleHost_history.txt"] : []
            for name in windows + [".bash_history", ".zsh_history"] {
                if let data = try await c.readFile(RemotePath.join(home, name), maxBytes: 16 << 20) {
                    let s = String(decoding: data, as: UTF8.self)
                    return .success(windows.contains(name) ? ShellHistory.parsePowerShell(s) : ShellHistory.parse(s))
                }
            }
            return .success([])
        } catch {
            return .failure(error)
        }
    }

    #if DEBUG
    func selfTestDragMove() async { await files.selfTestDragMove() }
    func selfTestPanel() async { await files.selfTestPanel() }
    var activeSessionForTests: SessionViewController? { center.active }
    func closeForTests() { closeForGood() }
    var filesForTests: RemoteFilesViewController { files }
    func editForTests(_ path: String, sudo: Bool) { edit(path, sudo: sudo) }
    /// The files panel at this width, as a drag would leave it; nothing is stored.
    func setFilesPanelWidthForTests(_ width: CGFloat) {
        filesWidth = min(max(width, Limits.files.lowerBound), Limits.files.upperBound)
        layoutPanes()
        split.layoutSubtreeIfNeeded()
    }
    func showSessionsForTests() { showSessions() }
    func showFilesForTests(takingKeyboard: Bool) { showFiles(takingKeyboard: takingKeyboard) }
    var centerForTests: CenterViewController { center }
    var sessionsForTests: SessionsPanelViewController { sessions }
    var splitForTests: NSSplitView { split }
    func syncCollapsedForTests() { syncCollapsedPanes() }
    func selfTestFiles(root: String) async { await files.selfTestFiles(root: root) }
    func selfTestTreeKeep(in dir: String) async { await files.selfTestTreeKeep(in: dir) }
    #endif

    func debugSend(_ text: String) -> Int {
        center.showDock(.sender)
        return send(text, scope: .current, perLine: true)
    }

    private func showSessions() {
        if zoomed == .terminal { togglePeek(.sessions); return }
        if zoomed != nil { setZoom(nil) }
        if sessions.view.isHidden { setHidden(sessions.view, false, key: "sessionsPanelCollapsed") }
        sessions.focus()
    }

    func closeAllSessions() { center.closeAll() }

    func editMachine(_ key: String) { MachineSettings.present(key) }
    /// A tab for a program that a server keeps (§23.7, §25.5).
    func open(_ target: SSHTarget, onServer id: UUID, keeper: SSHTarget, namedTitle: String? = nil, remoteReadOnly: Bool = false) {
        let s = center.openTab(target, onServer: id, keeper: keeper)
        if let namedTitle { s.takeName(namedTitle) }
        if remoteReadOnly { s.isRemoteReadOnly = true }
    }
    /// A tab that another service kept is this Mac's from now on (§23.14 换手), under its id.
    @discardableResult
    func take(_ target: SSHTarget, id: UUID, times: Int) -> SessionViewController {
        let s = center.openTab(target, select: false, onServer: id)
        s.takeOver(times: times)
        return s
    }
    /// … or that of a service without a list of tabs of its own, which holds the terminal.
    @discardableResult
    func take(_ target: SSHTarget, id: UUID, times: Int, keeper: SSHTarget) -> SessionViewController {
        let s = center.openTab(target, select: false, onServer: id, keeper: keeper)
        s.handed(to: keeper, times: times, opened: false)
        return s
    }
    func openTab(on key: String, beside s: SessionViewController?) {
        let t = Machines.target(key)
        // Its connection has gone from the lists meanwhile.
        guard t != nil || key == Machines.mac else { NSSound.beep(); return }
        center.openTab(on: t, beside: s)
    }
    /// The panel follows a tab: that of the menu, one there is on the machine, or a new one.
    func showFiles(of key: String, _ tab: SessionViewController?) {
        if let s = tab ?? [center.active].compactMap(\.self).first(where: { Machines.key($0.target) == key }) ?? center.sessions.first(where: { Machines.key($0.target) == key }) {
            center.select(s.id)
        } else { openTab(on: key, beside: nil) }
        showFiles()
    }

    private func setHidden(_ v: NSView, _ hidden: Bool, key: String) {
        v.isHidden = hidden
        if v === files.view { filesCollapsed = hidden } else if v === sessions.view { sessionsCollapsed = hidden }
        UserDefaults.standard.set(hidden, forKey: key)
        layoutPanes()
        updateLayoutIndicators()
    }

    // MARK: Title row (traffic lights, panel buttons)

    /// Whoever is leftmost in the top row makes room for the traffic lights (none in full
    /// screen, where they are hidden) and the files panel's button, whoever is rightmost for
    /// the other buttons.
    func updateTrafficLightInset() {
        guard let w = window else { return }
        var inset: CGFloat = 0
        if !w.styleMask.contains(.fullScreen), let zoom = w.standardWindowButton(.zoomButton) {
            inset = ceil(zoom.convert(zoom.bounds, to: nil).maxX) + 10
        }
        // In line with the headers' own buttons.
        let y = rootView.bounds.height - (PanelHeader.height + switches.frame.height) / 2 - 0.5
        filesSwitch.setFrameOrigin(NSPoint(x: max(6, inset - 1), y: y))
        switches.setFrameOrigin(NSPoint(x: rootView.bounds.width - switches.frame.width - 7, y: y))
        let left = filesSwitch.frame.maxX + 3, right = switches.frame.width + 7
        let filesLeftmost = filesInPlace && files.view.frame.width > 0, sessionsRightmost = zoomed != .files && sessionsInPlace && sessions.view.frame.width > 0
        // A panel's own buttons keep a little more away than the strip's text.
        files.setTitleInsets(left: filesLeftmost ? left : 0, right: zoomed == .files ? right + 5 : 0)
        dockRow.trailingInset = right
        sessions.header.trailingInset = sessionsRightmost ? right + 5 : 0
        switches.showsDivider = sessionsRightmost
        center.setTitleInsets(left: filesLeftmost ? 0 : left, right: sessionsRightmost ? 0 : right)
        alignTrafficLights()
    }

    /// Centres the traffic lights in our top row when the system title bar has another
    /// height (28 pt on macOS 15; 32 pt, our row, on macOS 26+).
    private func alignTrafficLights() {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { return }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = w.standardWindowButton(type), let sv = b.superview else { continue }
            let inWindow = b.convert(b.bounds, to: nil)
            let topGap = w.frame.height - inWindow.maxY
            let wanted = (PanelHeader.height - inWindow.height) / 2
            let delta = topGap - wanted
            guard abs(delta) > 0.5 else { continue }
            var o = b.frame.origin
            o.y += sv.isFlipped ? -delta : delta
            b.setFrameOrigin(o)
        }
    }

    func windowDidResize(_ notification: Notification) { updateTrafficLightInset(); KeptPrograms.shared.changed() }
    func windowDidMove(_ notification: Notification) { KeptPrograms.shared.changed() }
    func windowDidEnterFullScreen(_ notification: Notification) { updateTrafficLightInset() }
    func windowDidExitFullScreen(_ notification: Notification) { updateTrafficLightInset(); fullScreenEnded() }

    // MARK: Pane zoom

    /// ⇧⌘↩ (menu, the button in the corner, or libghostty's toggle_split_zoom): maximise the pane that has
    /// the focus, or restore.
    @objc func toggleZoom(_ sender: Any?) {
        if zoomed == .terminal, let looked = peek {
            // The panel being looked at stays, now beside the terminal, where the keyboard goes.
            setZoom(nil)
            switch looked {
            case .files, .git: if files.view.isHidden { setHidden(files.view, false, key: "filesPanelCollapsed") }
            case .sessions: if sessions.view.isHidden { setHidden(sessions.view, false, key: "sessionsPanelCollapsed") }
            case .dock: if center.dock.view.isHidden { center.setDockHidden(false) }
            }
            center.focusActive()
            return
        }
        if zoomed != nil { setZoom(nil); return }
        let r = window?.firstResponder as? NSView
        if let r, r.isDescendant(of: files.view) { setZoom(.files) }
        else if let r, r.isDescendant(of: center.dock.view) { setZoom(.dock) }
        else { setZoom(.terminal) }
    }

    @objc func zoomFilesPanel(_ sender: Any?) {
        if peek != nil { peekFull.toggle(); return }
        setZoom(zoomed == .files ? nil : .files)
    }
    @objc func zoomDock(_ sender: Any?) {
        if peek != nil { peekFull.toggle(); return }
        setZoom(zoomed == .dock ? nil : .dock)
    }

    // MARK: Panels in focus mode (§13 聚焦模式里的面板)

    /// What lies over the maximised terminal, one at a time. The terminal keeps its size:
    /// nothing in it is rearranged for a look at a file or a host.
    enum Peek { case files, git, sessions, dock }
    private(set) var peek: Peek?
    /// Over the whole terminal instead of its side.
    private var peekFull = false {
        didSet {
            files.setZoomed(peekFull && (peek == .files || peek == .git))
            center.dock.setZoomed(peekFull && peek == .dock)
            layoutPeek()
        }
    }
    private let peekPanel = PeekPanel()
    private var peekMonitor: Any?
    private var peekResponder: NSKeyValueObservation?

    /// The files panel comes up, if it is not there: over the terminal in focus mode.
    private func showFiles(takingKeyboard: Bool = true) {
        if zoomed == .terminal { if peek != .files { openPeek(.files, takingKeyboard: takingKeyboard) } }
        else if files.view.isHidden { toggleFilesPanel(nil) }
    }

    /// The same key again puts it away.
    private func togglePeek(_ p: Peek) {
        if peek == p { closePeek() } else { openPeek(p) }
    }

    /// The dock at `page` (nil: as it was left, or away when it is there).
    private func peekDock(_ page: BottomDockViewController.Page?) {
        if peek == .dock, page == nil || page == center.dock.page { closePeek(); return }
        openPeek(.dock)
        if let page { center.dock.show(page) }
    }

    private func openPeek(_ p: Peek, takingKeyboard: Bool = true) {
        guard zoomed == .terminal else { return }
        let view: NSView = switch p { case .files, .git: files.view; case .sessions: sessions.view; case .dock: center.dock.view }
        if peek == nil || peekPanel.content !== view {
            // The same one on its way out turns round where it is.
            let from = peekPanel.isLeaving && peekPanel.content === view ? peekPanel.offset : nil
            closePeek(handingBack: false, sliding: false)
            peek = p
            peekPanel.show(view, side: p == .sessions ? .right : p == .dock ? .bottom : .left)
            layoutPeek()
            peekPanel.slideIn(from: from)
            if p == .dock { center.dock.isPeeked = true; center.dock.dockVisibilityChanged(true) }
            // Its list is the directory of the tab in front, now and not a second later.
            if p == .files || p == .git, files.followTerminal { center.followed?.probeDirectory() }
        }
        peek = p
        if p == .files || p == .git { files.setShowingGit(p == .git) }
        updateTrafficLightInset()
        updateLayoutIndicators()
        if takingKeyboard {
            switch p {
            case .files, .git: files.focus()
            case .sessions: sessions.focusFilter()
            case .dock: center.dock.takeKeyboard()
            }
        }
        guard peekMonitor == nil else { return }
        // Esc, or a click beside the panel, puts it away; so does whatever gives a terminal
        // the keyboard: a host picked, a file opened in a tab, another tab.
        peekMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
            let deliver = MainActor.assumeIsolated { () -> Bool in
                guard let self, e.window === self.window else { return true }
                return !self.endsPeek(e)
            }
            return deliver ? e : nil
        }
        peekResponder = window?.observe(\.firstResponder, options: []) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let r = self.window?.firstResponder as? NSView, r.isDescendant(of: self.center.view) else { return }
                self.closePeek(handingBack: false)
            }
        }
    }

    /// Whether the event did nothing but put the panel away.
    func endsPeek(_ e: NSEvent) -> Bool {
        if e.type == .leftMouseDown {
            // The panels' buttons do their own part.
            if filesSwitch.contains(e.locationInWindow) || switches.contains(e.locationInWindow) { return false }
            let p = split.convert(e.locationInWindow, from: nil)
            if split.bounds.contains(p), !peekPanel.frame.contains(rootView.convert(e.locationInWindow, from: nil)) { closePeek(handingBack: false) }
            return false        // and the click goes where it was meant
        }
        guard e.keyCode == 53, e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let r = window?.firstResponder else { return false }
        // Nowhere (the control that had it is gone), or in the panel but not in its shell.
        if let v = r as? NSView, !v.isDescendant(of: peekPanel) || TerminalEngine.isTerminal(v) { return false }
        // Esc first clears a filter, or gives up a name being edited, or an input method's text.
        if let t = r as? NSTextView, t.hasMarkedText() || (t.isFieldEditor && !t.string.isEmpty) { return false }
        closePeek()
        return true
    }

    /// `sliding`: out to its side; else it is back in its place at once.
    func closePeek(handingBack: Bool = true, sliding: Bool = true) {
        guard peek != nil else {
            if !sliding { putBackPeek() }
            return
        }
        peek = nil
        if let m = peekMonitor { NSEvent.removeMonitor(m); peekMonitor = nil }
        peekResponder = nil
        updateLayoutIndicators()
        if sliding { peekPanel.slideOut { [weak self] in self?.putBackPeek() } } else { putBackPeek() }
        if handingBack { center.focusActive() }
    }

    private func putBackPeek() {
        guard peek == nil, let v = peekPanel.clear() else { return }
        peekFull = false
        center.dock.isPeeked = false
        // Back to where it stands beside the terminal, out of sight.
        if v === files.view { split.addSubview(v, positioned: .below, relativeTo: right) }
        else if v === sessions.view { inner.addSubview(v, positioned: .above, relativeTo: center.view) }
        else { center.returnDock() }
        layoutPanes()
        updateLayoutIndicators()
    }

    private func layoutPeek() {
        guard let peek else { return }
        let area = split.frame, room = NSSize(width: area.width, height: max(0, area.height - PanelHeader.height))
        func side(_ w: CGFloat) -> CGFloat { peekFull ? room.width : min(w, max(160, room.width - 120)) }
        var f = NSRect(origin: area.origin, size: room)
        switch peek {
        case .files, .git: f.size.width = side(filesWidth)
        case .sessions: f.size.width = side(sessionsWidth); f.origin.x = area.maxX - f.width
        case .dock: if !peekFull { f.size.height = center.peekHeight(within: room.height) }
        }
        if peekPanel.frame != f { peekPanel.frame = f }
        peekPanel.needsLayout = true
        peekPanel.layoutSubtreeIfNeeded()
    }

    private func dragPeek(_ d: CGFloat) {
        guard let peek, !peekFull else { return }
        switch peek {
        case .files, .git:
            filesWidth = min(max(filesWidth + d, Limits.files.lowerBound), Limits.files.upperBound)
            UserDefaults.standard.set(Double(filesWidth), forKey: "filesPanelWidth")
        case .sessions:
            sessionsWidth = min(max(sessionsWidth + d, Limits.sessions.lowerBound), Limits.sessions.upperBound)
            UserDefaults.standard.set(Double(sessionsWidth), forKey: "sessionsPanelWidth")
        case .dock: center.dragPeek(by: d, within: split.frame.height - PanelHeader.height)
        }
        layoutPeek()
    }

    /// Beside the terminal and showing (not hidden, not over it).
    private var filesInPlace: Bool { !files.view.isHidden && files.view.superview === split }
    private var sessionsInPlace: Bool { !sessions.view.isHidden && sessions.view.superview === inner }

    func setZoom(_ z: ZoomPane?) {
        closePeek(handingBack: false, sliding: false)
        zoomed = z
        dockRow.isHidden = z != .dock
        center.statusHeader = z == .files ? files.header : z == .dock ? dockRow : nil
        switch z {
        case nil:
            right.isHidden = false
            files.view.isHidden = filesCollapsed
            sessions.view.isHidden = sessionsCollapsed
            center.view.isHidden = false
            center.setZoom(nil)
        case .terminal?, .dock?:
            right.isHidden = false
            files.view.isHidden = true
            sessions.view.isHidden = true
            center.view.isHidden = false
            center.setZoom(z == .dock ? .dock : .terminal)
        case .files?:
            files.view.isHidden = false
            sessions.view.isHidden = true
            center.view.isHidden = true
            center.setZoom(nil)
            right.isHidden = true
        }
        files.setZoomed(z == .files)
        layoutPanes()
        updateLayoutIndicators()
        if z == .files { files.focus() }
    }

    #if DEBUG
    /// Files, dock, sessions, maximise.
    var switchesForTests: [NSButton] { filesSwitch.buttonsForTests + switches.buttonsForTests }
    var switchesLitForTests: [Bool] { filesSwitch.litForTests + switches.litForTests }
    #endif

    private func updateLayoutIndicators() {
        filesSwitch.set([!files.view.isHidden])
        switches.set([!center.dock.view.isHiddenOrHasHiddenAncestor, !sessions.view.isHidden, false])
        if zoomed != nil { switches.change(2, symbol: "arrow.down.right.and.arrow.up.left", tip: L("还原面板布局（⇧⌘↩）")) }
        else { switches.change(2, symbol: "arrow.up.left.and.arrow.down.right", tip: L("最大化当前面板（⇧⌘↩）")) }
    }

    // MARK: Menu actions (responder chain)

    /// ⌘W: the focused pane (the tab when it is the last one).
    @objc func closeTab(_ sender: Any?) {
        if !center.workspace.sessions.isEmpty { center.requestClosePane() } else if center.workspaces.count > 1 { center.closeWorkspace() } else { window?.performClose(nil) }
    }

    /// ⇧⌘T (§13 重新打开关闭的标签).
    @objc func reopenClosedTab(_ sender: Any?) {
        if !center.reopenClosedTab() { NSSound.beep() }
    }

    // MARK: Workspaces (§13 工作区)

    @objc func newWorkspace(_ sender: Any?) {
        center.askWorkspaceName(L("新建工作区"), detail: L("同一个窗口里的另一套标签页和分屏。"), name: nil,
                                standard: Workspace.defaultName(center.nextWorkspaceNumber), ok: L("新建")) { [weak self] n in
            self?.showCenter()
            self?.center.addWorkspace(n)
        }
    }

    @objc func renameWorkspace(_ sender: Any?) {
        guard let w = center.workspace else { return }
        center.askWorkspaceName(L("重命名工作区"), detail: L("留空就用编号。"), name: w.name, standard: Workspace.defaultName(w.number), ok: L("重命名")) { [weak self] n in
            self?.center.rename(w, n)
        }
    }

    @objc func closeWorkspace(_ sender: Any?) { showCenter(); center.closeWorkspace() }
    @objc func previousWorkspace(_ sender: Any?) { showCenter(); center.stepWorkspace(by: -1) }
    @objc func nextWorkspace(_ sender: Any?) { showCenter(); center.stepWorkspace(by: 1) }

    /// Not behind a panel that fills the window.
    private func showCenter() { if zoomed == .files || zoomed == .dock { setZoom(nil) } }

    // MARK: Splits (§13 标签页分屏)

    @objc func splitRight(_ sender: Any?) { center.split(nil, .right) }
    @objc func splitDown(_ sender: Any?) { center.split(nil, .down) }
    @objc func previousPane(_ sender: Any?) { center.gotoPane(.previous) }
    @objc func nextPane(_ sender: Any?) { center.gotoPane(.next) }
    @objc func equalizePanes(_ sender: Any?) { center.equalizeSplits() }
    /// ⌥⌘↩ (§13 只放大当前区域).
    @objc func toggleEnlarged(_ sender: Any?) { center.toggleEnlarged() }

    @objc func reconnect(_ sender: Any?) { center.active?.reconnect() }

    @objc func editSessionSettings(_ sender: Any?) {
        editMachine(Machines.key(center.active?.target))
    }

    // MARK: tmux integration (§15)

    /// A separate tmux server (`-L`) for self-tests.
    static var tmuxSocket: String? {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "selfTestTmuxSocket")
        #else
        return nil
        #endif
    }

    /// Another tmux than the host's own (self-tests of other versions).
    static var tmuxBinary: String {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "selfTestTmuxPath") ?? "tmux"
        #else
        return "tmux"
        #endif
    }

    /// 会话 ▸ tmux 会话…: attach to (or create) a session on the focused tab's host; its
    /// windows become tabs.
    @objc func tmuxSessions(_ sender: Any?) {
        guard let window else { return }
        let target = center.active?.target
        let host = Machines.name(Machines.key(target))
        Task { [weak self] in
            let found = await TmuxLaunch.sessions(on: target, controlPath: AppContext.shared.controlPath, socket: Self.tmuxSocket, binary: Self.tmuxBinary)
            guard let self else { return }
            let name = NSComboBox(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
            name.addItems(withObjectValues: found.map(\.name))
            name.stringValue = found.first?.name ?? "main"
            name.placeholderString = L("会话名")
            let a = NSAlert()
            a.messageText = L("接入 tmux 会话：\(host)")
            let list = found.map { s in
                s.attached > 0 ? L("\(s.name)（\(s.windows) 个窗口，已有客户端接入）") : L("\(s.name)（\(s.windows) 个窗口）")
            }.joined(separator: "\n")
            a.informativeText = (found.isEmpty ? L("这台主机上还没有 tmux 会话，输入名称新建一个。") : L("已有的会话：\n\(list)"))
                + "\n\n" + L("会话的每个窗口显示为一个标签页；关闭标签页只是断开，会话和里面的程序留在主机上。")
            a.accessoryView = name
            a.addButton(withTitle: L("接入"))
            a.addButton(withTitle: L("取消"))
            a.window.initialFirstResponder = name
            a.beginSheetModal(for: window) { [weak self] r in
                guard r == .alertFirstButtonReturn, let self else { return }
                let n = name.stringValue.trimmingCharacters(in: .whitespaces)
                guard TmuxCommand.isValidSessionName(n) else {
                    let e = NSAlert()
                    e.messageText = L("会话名只能用字母、数字、- 和 _")
                    e.beginSheetModal(for: window)
                    return
                }
                self.attachTmux(session: n, on: target)
            }
        }
    }

    /// Opens the gateway tab for `session`: a tab whose command is tmux in control mode.
    func attachTmux(session: String, on target: SSHTarget?) {
        center.openTab(target, remoteCommand: TmuxSessionController.launchCommand(session: session, target: target))
    }

    @objc func tmuxDetach(_ sender: Any?) { center.active?.tmuxWindow?.controller.detach() }

    @objc func tmuxShowHidden(_ sender: Any?) { center.active?.tmuxWindow?.controller.showHidden() }

    @objc func tmuxKillPane(_ sender: Any?) {
        guard let a = center.active else { return }
        a.tmuxWindow?.controller.requestKillPane(of: a, in: window)
    }

    @objc func tmuxKillWindow(_ sender: Any?) {
        guard let a = center.active else { return }
        a.tmuxWindow?.controller.requestKillWindow(of: a, in: window)
    }

    @objc func selectNextTab(_ sender: Any?) { center.goto(.next) }
    @objc func selectPreviousTab(_ sender: Any?) { center.goto(.previous) }

    /// The timestamp column for all terminals (§4.9), same as the setting.
    @objc func toggleLineGutter(_ sender: Any?) {
        var p = AppContext.shared.settings.preferences
        p.showLineGutter.toggle()
        AppContext.shared.updatePreferences(p)
    }

    /// While the terminal is maximised the panels come up over it; while another pane is, a
    /// panel toggle ends that and shows the panel.
    @objc func toggleFilesPanel(_ sender: Any?) {
        if zoomed == .terminal { togglePeek(.files); return }
        if zoomed != nil { setZoom(nil); if files.view.isHidden { setHidden(files.view, false, key: "filesPanelCollapsed") }; return }
        setHidden(files.view, !files.view.isHidden, key: "filesPanelCollapsed")
    }

    @objc func toggleSessionsPanel(_ sender: Any?) {
        if zoomed == .terminal { togglePeek(.sessions); return }
        if zoomed != nil { setZoom(nil); if sessions.view.isHidden { setHidden(sessions.view, false, key: "sessionsPanelCollapsed") }; return }
        setHidden(sessions.view, !sessions.view.isHidden, key: "sessionsPanelCollapsed")
    }

    @objc func focusSessions(_ sender: Any?) { showSessions() }

    /// 会话 ▸ 新建连接… (§5.10). The dialog is a sheet on this window; the panel need not
    /// be visible.
    @objc func newConnection(_ sender: Any?) { sessions.newConnection() }

    @objc func toggleBottomDock(_ sender: Any?) { center.toggleDock() }
    @objc func previousCommand(_ sender: Any?) { center.active?.runBinding("jump_to_prompt:-1") }
    @objc func nextCommand(_ sender: Any?) { center.active?.runBinding("jump_to_prompt:1") }
    @objc func previousFailure(_ sender: Any?) { center.active?.previousFailure(sender) }

    @objc func serverIntegration(_ sender: Any?) {
        guard let window, let t = center.active?.target, t.page == nil else { NSSound.beep(); return }
        ServerIntegrationWindow.present(for: t, in: window)
    }
    /// 会话 ▸ 以后免密登录… (§5.4), also the button of the hint under a tab.
    @objc func keyLogin(_ sender: Any?) {
        guard let s = center.active else { NSSound.beep(); return }
        keyLogin(for: s)
    }

    func keyLogin(for s: SessionViewController) {
        guard let window, let t = s.target, t.isSSH else { NSSound.beep(); return }
        s.hideKeyHint()
        Task {
            await KeyLoginFlow.run(for: t, in: window) { [weak self] in self?.generateKey() }
        }
    }
    func generateKey() { center.openTab(nil, remoteCommand: "/usr/bin/ssh-keygen -t ed25519", title: "ssh-keygen") }
    /// 会话 ▸ 经终端上传文件… / 经终端下载文件… (§6.6): in the pane with the keyboard.
    @objc func uploadThroughTerminal(_ sender: Any?) {
        guard let s = center.active else { NSSound.beep(); return }
        (s.tmuxActive ?? s).uploadThroughTerminal()
    }
    @objc func downloadThroughTerminal(_ sender: Any?) {
        guard let s = center.active else { NSSound.beep(); return }
        (s.tmuxActive ?? s).downloadThroughTerminal()
    }
    @objc func showTransfers(_ sender: Any?) { center.showDock(.transfers) }
    @objc func showLocalShell(_ sender: Any?) { center.showDock(.localShell) }
    /// The shell of the dock here is the one called `id`.
    func showsInDock(_ id: UUID) -> Bool { center.dock.localShell.id == id }
    @objc func showSender(_ sender: Any?) { center.showDock(.sender) }
    @objc func showHistory(_ sender: Any?) { center.showDock(.history) }
    @objc func showForwards(_ sender: Any?) { center.showDock(.forwards) }
    @objc func toggleHiddenFiles(_ sender: Any?) { files.toggleHiddenFiles(sender) }
    /// 显示 ▸ Git 面板 (§19.3): the files panel comes up if it was hidden.
    @objc func toggleGitPane(_ sender: Any?) {
        if zoomed == .terminal { togglePeek(.git); return }
        if files.view.isHidden { toggleFilesPanel(nil); files.setShowingGit(true) } else { files.toggleGit(sender) }
    }

    // MARK: Picking without the mouse (§13 快速选取)

    /// In the tab strip, for a moment.
    func say(_ text: String?, for seconds: TimeInterval?) { center.say(text, for: seconds) }

    /// The keyboard is in no terminal: the tab in front. (A terminal answers these itself.)
    @objc func quickPick(_ sender: Any?) { center.active?.quickPick(sender) }
    @objc func copyLastOutput(_ sender: Any?) { center.active?.copyLastOutput(sender) }
    @objc func handToAgent(_ sender: Any?) { center.active?.handToAgent(sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(quickPick(_:)), #selector(copyLastOutput(_:)), #selector(handToAgent(_:)): return center.active != nil
        case #selector(reconnect(_:)),
             #selector(previousCommand(_:)), #selector(nextCommand(_:)), #selector(previousFailure(_:)):
            return center.active != nil
        // The service of a machine without ssh does what that would do.
        case #selector(serverIntegration(_:)): return center.active.map { $0.target?.page == nil } ?? false
        case #selector(keyLogin(_:)): return center.active?.target?.isSSH ?? false
        case #selector(uploadThroughTerminal(_:)), #selector(downloadThroughTerminal(_:)):
            return center.active.map { ($0.tmuxActive ?? $0).canTransferThroughTerminal } ?? false
        case #selector(tmuxDetach(_:)), #selector(tmuxKillWindow(_:)), #selector(tmuxKillPane(_:)): return center.active?.tmuxWindow != nil
        case #selector(tmuxShowHidden(_:)):
            let n = center.active?.tmuxWindow?.controller.hiddenCount ?? 0
            item.title = n > 0 ? L("显示收起的 tmux 窗口（\(n)）") : L("显示收起的 tmux 窗口")
            return n > 0
        case #selector(reopenClosedTab(_:)): return CenterViewController.canReopenClosedTab
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return (center.focusedGroup?.sessions.count ?? 0) > 1
        case #selector(splitRight(_:)), #selector(splitDown(_:)): return center.active != nil
        case #selector(previousPane(_:)), #selector(nextPane(_:)): return center.isSplit
        case #selector(previousWorkspace(_:)), #selector(nextWorkspace(_:)), #selector(renameWorkspace(_:)), #selector(closeWorkspace(_:)):
            return center.workspaces.count > 1
        case #selector(toggleEnlarged(_:)):
            item.title = center.hiddenByEnlarging > 0 ? L("显示全部区域") : L("只放大当前区域")
            return center.isSplit || (center.active?.tmuxPanes.count ?? 0) > 1
        case #selector(equalizePanes(_:)): return center.isSplit || (center.active?.tmuxPanes.count ?? 0) > 1
        case #selector(toggleHiddenFiles(_:)):
            item.state = files.showHidden ? .on : .off
            return true
        case #selector(toggleZoom(_:)):
            item.title = zoomed == nil ? L("最大化当前面板") : L("还原面板布局")
            return true
        default: return true
        }
    }

    // MARK: NSWindowDelegate

    /// The keyboard stays where it was when the window was left (the panel's shell, a search
    /// field, another pane); only a window nothing holds it in gives it to the tab in front.
    func windowDidBecomeKey(_ notification: Notification) {
        inBackground = false
        if let a = center.active { (NSApp.delegate as? AppDelegate)?.tabCameToFront(a.id, in: window) }
        if let w = window, let r = w.firstResponder as? NSView, r.window === w, !r.isHiddenOrHasHiddenAncestor { return }
        center.focusActive()
    }

    func windowDidBecomeMain(_ notification: Notification) { frontChanged() }
    func windowDidResignMain(_ notification: Notification) { frontChanged() }

    /// What marks the current tab, page and row is yellow in the window in front only (§13).
    private func frontChanged() {
        func visit(_ v: NSView) {
            switch v {
            case let t as TabBarView: t.frontChanged()
            case let b as FlatTabButton: b.refresh()
            case let r as FlatRowView where r.isSelected: r.needsDisplay = true
            default: v.subviews.forEach(visit)
            }
        }
        window?.contentView.map(visit)
    }

    /// With programs at work in it, a window only leaves the screen (§13 关窗口，程序留在后台).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard keepsPrograms, !endsPrograms else { return true }
        goToBackground()
        return false
    }

    /// On the screen again, however it got there.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        if inBackground, window?.isVisible == true { inBackground = false }
    }

    var runningCount: Int { center.runningCount }

    func windowWillClose(_ notification: Notification) {
        closePeek(handingBack: false, sliding: false)
        if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
        probeTimer?.invalidate()
        loadTimer?.invalidate()
        inBackground = false
        center.closeAll()
        onClose?()
    }
}

extension MainWindowController {
    /// The current event is a mouse press, drag or release: a divider gesture by the user.
    static var isDividerGesture: Bool {
        guard let t = NSApp.currentEvent?.type else { return false }
        return t == .leftMouseDown || t == .leftMouseDragged || t == .leftMouseUp
    }
}

// MARK: - Pane layout

extension MainWindowController: NSSplitViewDelegate {
    /// Side panels keep their widths; the terminal gets the rest. If the window is too narrow
    /// for that, the side panels give way down to their minimums before the terminal does.
    /// `split` holds files | right side; `inner` (inside the right side, above the dock)
    /// holds terminal | sessions.
    func layoutPanes() {
        let total = split.bounds.width, h = split.bounds.height, d = split.dividerThickness
        if zoomed == .files {
            files.view.frame = NSRect(x: 0, y: 0, width: total, height: h)
            right.frame = NSRect(x: total, y: 0, width: 0, height: h)
            updateTrafficLightInset()
            return
        }
        let showFiles = filesInPlace, showSessions = sessionsInPlace
        var fw = showFiles ? filesWidth : 0
        var sw = showSessions ? sessionsWidth : 0
        // A hidden panel takes no divider either (a 1-pt line used to stay behind, M4).
        let dividers = (showFiles ? d : 0) + (showSessions ? d : 0)
        var excess = fw + sw + dividers + Limits.center - total
        if excess > 0 && showSessions {
            let give = min(excess, sw - Limits.sessions.lowerBound); sw -= give; excess -= give
        }
        if excess > 0 && showFiles {
            let give = min(excess, fw - Limits.files.lowerBound); fw -= give; excess -= give
        }
        appliedSessionsWidth = sw
        if files.view.superview === split { files.view.frame = NSRect(x: 0, y: 0, width: fw, height: h) }
        let rx = showFiles ? fw + d : 0
        right.frame = NSRect(x: rx, y: 0, width: max(0, total - rx), height: h)
        right.layoutSubtreeIfNeeded()
        layoutInner()
        split.needsDisplay = true
        split.hideDividerLayers()
        updateTrafficLightInset()
        layoutPeek()
    }

    /// Terminal | sessions inside the right side.
    func layoutInner() {
        let total = inner.bounds.width, h = inner.bounds.height, d = inner.dividerThickness
        let showSessions = sessionsInPlace
        let sw = showSessions ? min(appliedSessionsWidth, max(0, total - d - 120)) : 0
        let cw = max(0, total - sw - (showSessions ? d : 0))
        center.view.frame = NSRect(x: 0, y: 0, width: cw, height: h)
        if sessions.view.superview === inner { sessions.view.frame = NSRect(x: total - sw, y: 0, width: sw, height: h) }
        inner.needsDisplay = true
        inner.hideDividerLayers()
    }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt i: Int) -> Bool {
        splitView === split ? (files.view.isHidden || right.isHidden) : (center.view.isHidden || sessions.view.isHidden)
    }

    /// Dragging a side panel's divider past half its minimum width collapses it — the same
    /// state as its toggle (§13 面板布局).
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        zoomed == nil && (subview === files.view || subview === sessions.view)
    }


    /// A collapse by NSSplitView (drag or double-click) becomes the saved "collapsed" state.
    private func syncCollapsedPanes() {
        // Only the user's own drag or double-click on a divider collapses a panel. Layout
        // passes squeeze panels to zero width on the way (restoring from a zoom, the inner
        // split laid out before the right side had its width) and must not be saved as a
        // collapse.
        guard zoomed == nil, Self.isDividerGesture else { return }
        let d = UserDefaults.standard
        var changed = false
        for (v, key) in [(files.view, "filesPanelCollapsed"), (sessions.view, "sessionsPanelCollapsed")] {
            let collapsed = v.isHidden || v.frame.width < 1
            if collapsed && !v.isHidden { v.isHidden = true }
            let was = v === files.view ? filesCollapsed : sessionsCollapsed
            if collapsed != was {
                if v === files.view { filesCollapsed = collapsed } else { sessionsCollapsed = collapsed }
                d.set(collapsed, forKey: key)
                changed = true
                if collapsed, let w = widthsAtDragStart {
                    if v === files.view { filesWidth = w.0; d.set(Double(w.0), forKey: "filesPanelWidth") }
                    else { sessionsWidth = w.1; d.set(Double(w.1), forKey: "sessionsPanelWidth") }
                }
            }
        }
        guard changed else { return }
        updateLayoutIndicators()
        DispatchQueue.main.async { [weak self] in self?.layoutPanes() }
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        if splitView === split { layoutPanes() } else { layoutInner() }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        splitView === split ? Limits.files.lowerBound : Limits.center
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        let total = splitView.bounds.width, d = splitView.dividerThickness
        if splitView === split {
            let sw = sessions.view.isHidden ? 0 : sessions.view.frame.width + d
            return min(Limits.files.upperBound, total - sw - d - Limits.center)
        }
        return total - Limits.sessions.lowerBound - d
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === right || view === center.view
    }

    /// A divider drag: remember the new widths.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        syncCollapsedPanes()
        // Only a real mouse drag counts: NSSplitView also posts this (with a divider index)
        // while laying out, when panes may be temporarily squeezed.
        guard zoomed != .files, notification.userInfo?["NSSplitViewDividerIndex"] != nil,
              let type = NSApp.currentEvent?.type, type == .leftMouseDragged || type == .leftMouseUp
        else { return }
        let sv = notification.object as? NSSplitView
        if sv === split, !files.view.isHidden && files.view.frame.width > 0 {
            filesWidth = min(max(files.view.frame.width, Limits.files.lowerBound), Limits.files.upperBound)
            UserDefaults.standard.set(Double(filesWidth), forKey: "filesPanelWidth")
        }
        if sv === inner, !sessions.view.isHidden && sessions.view.frame.width > 0 {
            sessionsWidth = min(max(sessions.view.frame.width, Limits.sessions.lowerBound), Limits.sessions.upperBound)
            appliedSessionsWidth = sessionsWidth
            UserDefaults.standard.set(Double(sessionsWidth), forKey: "sessionsPanelWidth")
        }
    }
}

/// Split view with 1-pt dividers in the palette's separator colour.
///
/// The line is the split view's own background showing through the 1-pt gap between two
/// panes. NSSplitView draws dividers into separate sublayers that it only repositions in its
/// own layout pass; our panes are laid out by the delegate, so after hiding a pane those
/// layers stayed where the divider used to be — a line over the terminal (M4). They are
/// kept transparent; a hidden pane leaves no gap and so no line.
final class ThinSplitView: NSSplitView {
    /// A divider drag is starting (before NSSplitView's tracking loop).
    var onDragBegan: (() -> Void)?
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        observer = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paint() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Set here and not only in `updateLayer`: a split view does not call that again for
    /// `needsDisplay`, so its lines kept the colour of the theme it was made under.
    private func paint() { layer?.backgroundColor = Palette.current.separator.cgColor }

    /// One device pixel, like the other separators.
    override var dividerThickness: CGFloat { SeparatorLine.hairline(window) }
    override var dividerColor: NSColor { .clear }
    override func drawDivider(in rect: NSRect) {}
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        MainActor.assumeIsolated { paint() }
        hideDividerLayers()
    }

    override func layout() {
        super.layout()
        hideDividerLayers()
    }

    /// NSSplitView's own divider sublayers (not view backing layers) carry a grip mark even
    /// when the divider colour is clear; they are never shown.
    func hideDividerLayers() {
        for l in layer?.sublayers ?? [] where !l.isHidden {
            // Backing layers of the panes belong to subviews; the divider layers belong to
            // the split view itself (or to nothing).
            let owner = l.delegate as? NSView
            if owner == nil || owner === self { l.isHidden = true }
        }
    }

    override func mouseDown(with event: NSEvent) {
        onDragBegan?()
        super.mouseDown(with: event)
    }
}
