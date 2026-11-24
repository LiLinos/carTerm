import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine

/// One window (WindTerm-style, §13 面板布局): files panel | tab strip + terminal | sessions
/// panel on top; the dock below them and the status bar at the bottom, both full width.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    private let root = NSViewController()
    private let split = ThinSplitView()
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
    private var forwardsObserver: (PortForwards, UUID)?
    private var closeConfirmed = false

    /// Pane zoom (§13 面板布局): temporary, never written to the panels' saved visibility.
    enum ZoomPane { case terminal, dock, files }
    private(set) var zoomed: ZoomPane?

    /// Side panel widths, kept fixed while the window resizes; the terminal takes the rest.
    private var filesWidth: CGFloat
    private var sessionsWidth: CGFloat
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
        window.minSize = NSSize(width: 640, height: 360)
        super.init(window: window)

        // A plain NSSplitView laid out by its delegate (below). NSSplitViewController sizes
        // panes through internal wrapper views that ignore constraints on the pane views.
        split.isVertical = true
        split.delegate = self
        split.onDragBegan = { [weak self] in
            guard let self else { return }
            self.widthsAtDragStart = (self.filesWidth, self.sessionsWidth)
        }
        let rootView = NSView()
        root.view = rootView
        for vc in [files, center, sessions] as [NSViewController] {
            root.addChild(vc)
            vc.view.translatesAutoresizingMaskIntoConstraints = true
            split.addSubview(vc.view)
        }
        // Columns above, dock below (full width), status bar at the very bottom.
        center.installDockSplit(top: split)
        let dockSplit = center.dockSplit, status = center.status
        for v in [dockSplit, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            dockSplit.topAnchor.constraint(equalTo: rootView.topAnchor),
            dockSplit.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            dockSplit.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            dockSplit.bottomAnchor.constraint(equalTo: status.topAnchor),
            status.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])
        files.view.isHidden = d.bool(forKey: "filesPanelCollapsed")
        sessions.view.isHidden = d.bool(forKey: "sessionsPanelCollapsed")
        window.contentViewController = root
        window.setContentSize(NSSize(width: 1360, height: 820))
        layoutPanes()
        window.delegate = self

        sessions.onConnect = { [weak self] t in self?.center.openTab(t) }
        sessions.onOpenLocal = { [weak self] in self?.openLocal() }
        sessions.onEditSettings = { [weak self] alias in self?.editSettings(alias: alias) }
        // The files panel follows one pane per tab (top-left by default, §13 标签页分屏);
        // status bar, load and forwards follow the focused pane.
        center.onFollowedChanged = { [weak self] p in
            self?.files.bind(p?.target.map { AppContext.shared.registry.sftp(for: $0) }, local: p?.isLocal ?? false)
        }
        center.onActiveTargetChanged = { [weak self] t in
            self?.bindForwards(t)
            self?.center.setServerLoad(nil)
            DispatchQueue.main.async { self?.loadTick() }
        }
        center.onTitleChanged = { [weak self] t in self?.window?.title = t }
        center.onShowSessions = { [weak self] in self?.showSessions() }
        center.onActivePwdChanged = { [weak self] p in self?.files.terminalDirectoryChanged(p) }
        files.typeInTerminal = { [weak self] text in
            if self?.center.followed?.typeInTerminal(text) != true { NSSound.beep() }
        }
        center.dock.onSend = { [weak self] text, scope, perLine in self?.send(text, scope: scope, perLine: perLine) ?? 0 }
        center.dock.history.onLoad = { [weak self] in await self?.loadHistory() ?? .success([]) }
        center.dock.history.onUse = { [weak self] cmd, run in
            guard let s = self?.center.active, s.typeInTerminal(cmd, pressReturn: run) else { NSSound.beep(); return }
        }
        files.onEditFile = { [weak self] path in self?.edit(path) }
        files.terminalDirectory = { [weak self] in self?.center.followed?.pwd }
        center.onExitZoom = { [weak self] in self?.setZoom(nil) }
        center.setLayoutTarget(self)
        files.zoomTarget = self
        center.onLayoutChanged = { [weak self] in self?.updateLayoutIndicators() }
        updateLayoutIndicators()

        applyPalette()
        paletteObserver = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPalette() }
        }
        // Zero-install directory follow: poll the active tab once a second while it matters.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.probeTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        probeTimer = t
        let lt = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadTick() }
        }
        RunLoop.main.add(lt, forMode: .common)
        loadTimer = lt
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func applyPalette() {
        let p = Palette.current
        window?.appearance = p.appearance
        window?.backgroundColor = p.chrome
        split.needsDisplay = true
    }

    private func probeTick() {
        guard NSApp.isActive, window?.isVisible == true, !files.view.isHidden, files.followTerminal,
              let s = center.followed else { return }
        s.probeDirectory()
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
        loadInFlight = true
        let dir = s.pwd.map(SSHCommandLine.shellQuote) ?? "\"$HOME\""
        let args = SSHCommandLine.execArguments(t, controlPath: AppContext.shared.controlPath, command: ServerSample.command(dir: dir))
        Task { [weak self] in
            let r = await ProcessSSHRunner().run(args)
            guard let self else { return }
            self.loadInFlight = false
            if r.status == 3 { self.loadUnsupported.insert(t); self.center.setServerLoad(nil); return }
            guard r.status == 0, let sample = ServerSample.parse(r.stdout) else {
                appLog.debug("load: probe failed status=\(r.status) \(r.stderr.prefix(200), privacy: .public)")
                return
            }
            let now = ContinuousClock.now
            let prev = self.loadSamples[t]
            let secs = prev.map { Double((now - $0.at).components.seconds) + Double((now - $0.at).components.attoseconds) / 1e18 } ?? 0
            self.loadSamples[t] = (sample, now)
            // Only for the tab still showing that host.
            guard self.center.active?.target == t else { return }
            self.center.setServerLoad(ServerLoad(sample, previous: prev?.sample, seconds: secs))
        }
    }

    // MARK: Port forwarding (§5.7)

    /// The active host's forwards drive the status bar's "⇄ N" and the dock page.
    private func bindForwards(_ t: SSHTarget?) {
        if let (m, id) = forwardsObserver { m.removeObserver(id) }
        forwardsObserver = nil
        guard let t else {
            center.setRunningForwards([])
            center.dock.forwards.bind(nil, isLocal: center.active?.isLocal ?? false)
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

    func openLocal() { center.openTab(nil) }

    @objc func newLocalTab(_ sender: Any?) { openLocal() }

    /// Debug aid (`-editFile <path>` with `-connect`): open a remote file in an editor tab.
    func debugEdit(_ path: String) { edit(path) }

    func newTabForCurrentHost() { center.newTabForCurrentHost() }

    /// Opens a remote file in the user's editor in a new tab on the same host.
    /// The file is on the files panel's host: the followed pane's.
    private func edit(_ path: String) {
        guard let active = center.followed else { return }
        let title = "✎ " + (path as NSString).lastPathComponent
        if let t = active.target {
            center.openTab(t, remoteCommand: RemoteEditor.command(for: path,
                           conveniences: AppContext.shared.settings.preferences.editorConveniences), title: title)
        } else {
            center.openTab(nil, remoteCommand: RemoteEditor.localCommand(for: path), title: title)
        }
    }

    /// Sender: type into the chosen sessions without stealing focus from the sender.
    private func send(_ text: String, scope: SenderView.Scope, perLine: Bool) -> Int {
        let targets: [SessionViewController]
        switch scope {
        case .current: targets = center.active.map { [$0] } ?? []
        case .window: targets = center.sessions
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

    // MARK: For programs in local terminals (technical-design.md §14)

    /// A tab on `target` (nil: this Mac) optionally running `command`, brought to the front.
    func openTab(_ target: SSHTarget?, command: String?, title: String?) {
        center.openTab(target, remoteCommand: command, title: title)
        window?.makeKeyAndOrderFront(nil)
    }

    func select(_ s: SessionViewController) {
        center.select(s.id)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Shows `path` on `target` in the files panel: brings one of the host's tabs forward
    /// (opening one if needed) and opens the directory there.
    func reveal(_ target: SSHTarget, path: String, isDirectory: Bool) async {
        if let s = center.sessions.first(where: { $0.target == target }) {
            center.select(s.id)
            center.follow(s.id)
        } else {
            center.openTab(target)
        }
        if files.view.isHidden { toggleFilesPanel(nil) }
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
            guard let home = service.home else { return .success([]) }
            for name in [".bash_history", ".zsh_history"] {
                if let data = try await c.readFile(RemotePath.join(home, name), maxBytes: 16 << 20) {
                    return .success(ShellHistory.parse(String(decoding: data, as: UTF8.self)))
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
    var filesForTests: RemoteFilesViewController { files }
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
        if zoomed != nil { setZoom(nil) }
        if sessions.view.isHidden { setHidden(sessions.view, false, key: "sessionsPanelCollapsed") }
        sessions.focus()
    }

    func closeAllSessions() { center.closeAll() }

    private func editSettings(alias: String) {
        guard let window else { return }
        SessionSettingsSheet.present(alias: alias, in: window) {}
    }

    private func setHidden(_ v: NSView, _ hidden: Bool, key: String) {
        v.isHidden = hidden
        UserDefaults.standard.set(hidden, forKey: key)
        layoutPanes()
        updateLayoutIndicators()
    }

    // MARK: Title row (traffic lights)

    /// Whoever is leftmost in the top row makes room for the traffic lights; none in full
    /// screen, where they are hidden.
    func updateTrafficLightInset() {
        guard let w = window else { return }
        var inset: CGFloat = 0
        if !w.styleMask.contains(.fullScreen), let zoom = w.standardWindowButton(.zoomButton) {
            inset = ceil(zoom.convert(zoom.bounds, to: nil).maxX) + 10
        }
        let filesLeftmost = !files.view.isHidden && files.view.frame.width > 0
        files.setTitleInset(filesLeftmost ? inset : 0)
        center.setTitleInset(filesLeftmost ? 0 : inset)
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

    func windowDidResize(_ notification: Notification) { updateTrafficLightInset() }
    func windowDidEnterFullScreen(_ notification: Notification) { updateTrafficLightInset() }
    func windowDidExitFullScreen(_ notification: Notification) { updateTrafficLightInset() }

    // MARK: Pane zoom

    /// ⇧⌘↩ (menu, status bar, or libghostty's toggle_split_zoom): maximise the pane that has
    /// the focus, or restore.
    @objc func toggleZoom(_ sender: Any?) {
        if zoomed != nil { setZoom(nil); return }
        let r = window?.firstResponder as? NSView
        if let r, r.isDescendant(of: files.view) { setZoom(.files) }
        else if let r, r.isDescendant(of: center.dock.view) { setZoom(.dock) }
        else { setZoom(.terminal) }
    }

    @objc func zoomFilesPanel(_ sender: Any?) { setZoom(zoomed == .files ? nil : .files) }
    @objc func zoomDock(_ sender: Any?) { setZoom(zoomed == .dock ? nil : .dock) }

    func setZoom(_ z: ZoomPane?) {
        let d = UserDefaults.standard
        zoomed = z
        switch z {
        case nil:
            files.view.isHidden = d.bool(forKey: "filesPanelCollapsed")
            sessions.view.isHidden = d.bool(forKey: "sessionsPanelCollapsed")
            center.view.isHidden = false
            center.setZoom(nil)
        case .terminal?, .dock?:
            files.view.isHidden = true
            sessions.view.isHidden = true
            center.view.isHidden = false
            center.setZoom(z == .dock ? .dock : .terminal)
        case .files?:
            files.view.isHidden = false
            sessions.view.isHidden = true
            center.view.isHidden = true
            // The dock spans the window now: a files zoom hides it too.
            center.setZoom(.terminal)
        }
        files.setZoomed(z == .files)
        layoutPanes()
        updateLayoutIndicators()
        if z == .files { files.focus() }
    }

    private func updateLayoutIndicators() {
        center.updateLayoutButtons(files: !files.view.isHidden, sessions: !sessions.view.isHidden, zoomed: zoomed != nil)
    }

    // MARK: Menu actions (responder chain)

    /// ⌘W: the focused pane (the tab when it is the last one).
    @objc func closeTab(_ sender: Any?) {
        if center.sessions.isEmpty { window?.performClose(nil) } else { center.requestClosePane() }
    }

    // MARK: Splits (§13 标签页分屏)

    @objc func splitRight(_ sender: Any?) { center.split(nil, .right) }
    @objc func splitDown(_ sender: Any?) { center.split(nil, .down) }
    @objc func previousPane(_ sender: Any?) { center.gotoPane(.previous) }
    @objc func nextPane(_ sender: Any?) { center.gotoPane(.next) }
    @objc func equalizePanes(_ sender: Any?) { center.equalizeSplits() }
    @objc func followThisPane(_ sender: Any?) { center.follow() }

    @objc func reconnect(_ sender: Any?) { center.active?.reconnect() }

    @objc func editSessionSettings(_ sender: Any?) {
        if let t = center.active?.target { editSettings(alias: t.value) }
    }

    @objc func selectNextTab(_ sender: Any?) { center.goto(.next) }
    @objc func selectPreviousTab(_ sender: Any?) { center.goto(.previous) }

    /// While zoomed, a panel toggle ends the zoom and shows that panel.
    @objc func toggleFilesPanel(_ sender: Any?) {
        if zoomed != nil { setZoom(nil); if files.view.isHidden { setHidden(files.view, false, key: "filesPanelCollapsed") }; return }
        setHidden(files.view, !files.view.isHidden, key: "filesPanelCollapsed")
    }

    @objc func toggleSessionsPanel(_ sender: Any?) {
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

    @objc func serverIntegration(_ sender: Any?) {
        guard let window, let t = center.active?.target else { NSSound.beep(); return }
        ServerIntegrationWindow.present(for: t, in: window)
    }
    @objc func showTransfers(_ sender: Any?) { center.showDock(.transfers) }
    @objc func showLocalShell(_ sender: Any?) { center.showDock(.localShell) }
    @objc func showSender(_ sender: Any?) { center.showDock(.sender) }
    @objc func showHistory(_ sender: Any?) { center.showDock(.history) }
    @objc func showForwards(_ sender: Any?) { center.showDock(.forwards) }
    @objc func toggleHiddenFiles(_ sender: Any?) { files.toggleHiddenFiles(sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reconnect(_:)), #selector(editSessionSettings(_:)), #selector(serverIntegration(_:)),
             #selector(previousCommand(_:)), #selector(nextCommand(_:)):
            return center.active != nil
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return center.tabs.count > 1
        case #selector(splitRight(_:)), #selector(splitDown(_:)): return center.active != nil
        case #selector(previousPane(_:)), #selector(nextPane(_:)), #selector(equalizePanes(_:)), #selector(followThisPane(_:)):
            return center.activeTab?.isSplit == true
        case #selector(closeTab(_:)):
            item.title = center.activeTab?.isSplit == true ? "关闭分屏" : "关闭标签页"
            return true
        case #selector(toggleHiddenFiles(_:)):
            item.state = files.showHidden ? .on : .off
            return true
        case #selector(toggleZoom(_:)):
            item.title = zoomed == nil ? "最大化当前面板" : "还原面板布局"
            return true
        default: return true
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) { center.focusActive() }

    /// Closing a window with running sessions asks first (preference).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let n = center.runningCount
        guard n > 0, !closeConfirmed, AppContext.shared.settings.preferences.confirmCloseRunning else { return true }
        CloseConfirmation.ask("关闭窗口？", detail: "窗口中有 \(n) 个会话仍在运行，关闭后都会断开。", in: sender) { [weak self] ok in
            guard ok, let self else { return }
            self.closeConfirmed = true
            sender.close()
        }
        return false
    }

    var runningCount: Int { center.runningCount }

    func windowWillClose(_ notification: Notification) {
        probeTimer?.invalidate()
        loadTimer?.invalidate()
        center.closeAll()
        onClose?()
    }
}

// MARK: - Pane layout

extension MainWindowController: NSSplitViewDelegate {
    /// Side panels keep their widths; the terminal gets the rest. If the window is too narrow
    /// for that, the side panels give way down to their minimums before the terminal does.
    func layoutPanes() {
        let total = split.bounds.width, h = split.bounds.height, d = split.dividerThickness
        if zoomed == .files {
            files.view.frame = NSRect(x: 0, y: 0, width: total, height: h)
            center.view.frame = NSRect(x: total, y: 0, width: 0, height: h)
            sessions.view.frame = NSRect(x: total, y: 0, width: 0, height: h)
            updateTrafficLightInset()
            return
        }
        let showFiles = !files.view.isHidden, showSessions = !sessions.view.isHidden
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
        let cw = max(0, total - fw - sw - dividers)
        files.view.frame = NSRect(x: 0, y: 0, width: fw, height: h)
        center.view.frame = NSRect(x: showFiles ? fw + d : 0, y: 0, width: cw, height: h)
        sessions.view.frame = NSRect(x: total - sw, y: 0, width: sw, height: h)
        split.needsDisplay = true
        split.hideDividerLayers()
        updateTrafficLightInset()
    }

    /// Divider 0 sits between files and the centre, divider 1 between the centre and sessions.
    func splitView(_ splitView: NSSplitView, shouldHideDividerAt i: Int) -> Bool {
        center.view.isHidden || (i == 0 ? files.view.isHidden : sessions.view.isHidden)
    }

    /// Dragging a side panel's divider past half its minimum width collapses it — the same
    /// state as its toggle (§13 面板布局).
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        zoomed == nil && (subview === files.view || subview === sessions.view)
    }


    /// A collapse by NSSplitView (drag or double-click) becomes the saved "collapsed" state.
    private func syncCollapsedPanes() {
        guard zoomed == nil else { return }
        let d = UserDefaults.standard
        var changed = false
        for (v, key) in [(files.view, "filesPanelCollapsed"), (sessions.view, "sessionsPanelCollapsed")] {
            let collapsed = v.isHidden || v.frame.width < 1
            if collapsed && !v.isHidden { v.isHidden = true }
            if collapsed != d.bool(forKey: key) {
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
        layoutPanes()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        i == 0 ? Limits.files.lowerBound : files.view.frame.maxX + splitView.dividerThickness + Limits.center
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        let total = splitView.bounds.width
        if i == 0 {
            let sw = sessions.view.isHidden ? 0 : sessions.view.frame.width
            return min(Limits.files.upperBound, total - sw - 2 * splitView.dividerThickness - Limits.center)
        }
        return total - Limits.sessions.lowerBound - splitView.dividerThickness
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === center.view
    }

    /// A divider drag: remember the new widths.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        syncCollapsedPanes()
        // Only a real mouse drag counts: NSSplitView also posts this (with a divider index)
        // while laying out, when panes may be temporarily squeezed.
        guard zoomed != .files, notification.userInfo?["NSSplitViewDividerIndex"] != nil,
              let type = NSApp.currentEvent?.type, type == .leftMouseDragged || type == .leftMouseUp
        else { return }
        if !files.view.isHidden && files.view.frame.width > 0 {
            filesWidth = min(max(files.view.frame.width, Limits.files.lowerBound), Limits.files.upperBound)
            UserDefaults.standard.set(Double(filesWidth), forKey: "filesPanelWidth")
        }
        if !sessions.view.isHidden && sessions.view.frame.width > 0 {
            sessionsWidth = min(max(sessions.view.frame.width, Limits.sessions.lowerBound), Limits.sessions.upperBound)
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
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// One device pixel, like the other separators.
    override var dividerThickness: CGFloat { SeparatorLine.hairline(window) }
    override var dividerColor: NSColor { .clear }
    override func drawDivider(in rect: NSRect) {}
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = MainActor.assumeIsolated { Palette.current.separator.cgColor }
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
