import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine

/// One tab: a terminal connected to a host (or a local shell when `target` is nil), with a
/// reconnect bar after the ssh exits (technical-design.md §3.4 断线).
@MainActor
final class SessionViewController: NSViewController {
    let id = UUID()
    /// nil = this Mac's login shell.
    let target: SSHTarget?
    var isLocal: Bool { target == nil }
    /// Host alias, or "本机".
    var displayName: String { target?.value ?? L("本机") }
    /// Replaces the host's configured remote command (editor tabs).
    let remoteCommandOverride: String?
    /// Fixed title (editor tabs); otherwise the terminal's title.
    let fixedTitle: String?

    /// Title, connection or exit state changed.
    var onChange: (() -> Void)?
    var onCloseTab: (() -> Void)?
    var onNewTab: (() -> Void)?
    var onNewWindow: (() -> Void)?
    var onGotoTab: ((TabTarget) -> Void)?
    /// The shell reported a new working directory (OSC 7, non-empty).
    var onPwdChanged: ((String) -> Void)?
    /// Work to count for 最近 (a program started here, or one that keeps going; §6.4).
    var onWork: ((WorkEvent) -> Void)?
    private var work = WorkTracker()
    /// Long-command notifications (§13 长命令结束通知).
    private var watch = CommandWatch()
    /// The shell marks command ends (OSC 133 D): they give the end; samples only name it.
    private var sendsMarks = false
    /// Out of sight since (nil while seen), and the last sample taken since.
    private var awaySince: Date?
    private var lastAwaySample: Date?
    private var awayProbing = false
    /// Split bindings and focus (technical-design.md §13 标签页分屏).
    var onSplit: ((SplitDirection) -> Void)?
    var onGotoSplit: ((SplitTarget) -> Void)?
    var onResizeSplit: ((SplitDirection, Int) -> Void)?
    var onEqualizeSplits: (() -> Void)?
    var onFocused: (() -> Void)?
    /// The folder mark was clicked: make the files panel follow this pane.
    var onFollowTapped: (() -> Void)?
    /// ⌘-click found this path on the tab's host (§13 ⌘ 点击路径): (path, is a directory,
    /// is binary, line to open at).
    var onOpenPath: ((String, Bool, Bool, Int?) -> Void)?

    private(set) var terminalTitle: String?
    private(set) var connectionState: ConnectionState = .idle
    private(set) var ended: SessionEnd?
    private(set) var summary: String?
    private(set) var pwd: String?
    private(set) var lastCommand: (exitCode: Int?, seconds: Double)?
    /// A bell or notification arrived while this tab was in the background (§5.9).
    private(set) var needsAttention = false
    /// OSC 9;4 progress reported by the program, until it removes it.
    private(set) var progress: TerminalProgress?
    /// When the shell last reported its directory itself (OSC 7). Probing goes on regardless
    /// — one stray OSC 7 used to stop it for good (M5) — but stays quiet right after one, so
    /// the probe's physical path does not undo the shell's logical one.
    private var lastOSC7: ContinuousClock.Instant?
    /// The probe's own previous answer: it reports when that changes.
    private var lastProbe: String?
    /// Marks this tab's remote processes for the zero-install directory probe.
    var sessionMarker: String { id.uuidString.lowercased() }
    private var probing = false

    private var surface: TerminalSurface?
    private var eventsTask: Task<Void, Never>?
    private var connection: HostConnection?
    private var observerID: UUID?
    private var exitStatusFile: String?
    private let bar = ReconnectBar()
    /// Timestamps and line numbers left of the terminal (technical-design.md §4.9).
    private let gutter = LineGutterView()
    private let stamps = LineStamps()
    private var scroll: (total: Int, offset: Int, length: Int)?
    private var wasAlternate = false
    private var terminalLeading: NSLayoutConstraint?
    private var gutterWidth: NSLayoutConstraint?
    private var gutterObserver: NSObjectProtocol?
    private var gutterOn: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "selfTestNoGutter") { return false }
        #endif
        return AppContext.shared.settings.preferences.showLineGutter
    }
    /// Dims the pane while another pane of the tab has the focus.
    private let dim = PassThroughView()
    /// Folder mark shown while the tab is split: filled on the pane the files panel follows.
    private let followMark = NSButton()
    /// This tab's own search (technical-design.md §4.6).
    let search = TerminalSearch()

    /// The file an editor tab was opened for (§6.4). Its directory is the tab's directory for
    /// good: the editor starts there and is not probed.
    let editingFile: String?
    /// Opened for viewing (agent `open_file` read-only): not reused for editing.
    let editingReadOnly: Bool

    /// "在此处打开新终端" (§6.4): where the shell starts; the tab's directory from the start.
    let startDirectory: String?

    // MARK: tmux integration (technical-design.md §15)

    /// Set for a tab that shows a window of an attached tmux session: its terminal has no
    /// process, the session's gateway tab carries its bytes.
    let tmuxWindow: (controller: TmuxSessionController, window: Int)?
    /// The pane of that window shown here.
    var tmuxPane: Int?
    private(set) var tmuxFeed: TerminalFeed?
    let tmuxInput = TmuxInput()
    var tmuxWindowName: String? { didSet { if tmuxWindowName != oldValue { onChange?() } } }
    private var tmuxPaneSize: (cols: Int, rows: Int)?
    private var tmuxReported: (cols: Int, rows: Int)?
    /// The terminal fills the tab, or is held at exactly the pane's size (§15.4).
    private var tmuxFill: [NSLayoutConstraint] = []
    private var tmuxExact: [NSLayoutConstraint] = []
    private let tmuxNote = NSTextField(labelWithString: "")
    /// Watches this tab's own terminal for `tmux -CC`; the session it then becomes the gateway of.
    private var tmuxGateway: TmuxGateway?
    var tmuxSession: TmuxSessionController?
    var onTmuxSession: ((TmuxSessionController) -> Void)?
    /// Why tmux refused to attach, for the bar shown when its command exits.
    var tmuxFailure: String?
    /// What this tab's terminal runs (nil: a login shell).
    private(set) var launchCommand: String?
    /// Hosts and commands of tabs that entered (or are about to enter) tmux control mode: a
    /// second tab with the same command would show the same windows again, so it gets a
    /// plain shell.
    private static var tmuxClaims: [String: UUID] = [:]

    init(target: SSHTarget?, remoteCommand: String? = nil, title: String? = nil, editing: String? = nil,
         readOnly: Bool = false, startDirectory: String? = nil,
         tmux: (controller: TmuxSessionController, window: Int)? = nil) {
        self.tmuxWindow = tmux
        self.target = target
        // Remote "here": a command that cds first; a local one starts the process there.
        self.remoteCommandOverride = remoteCommand
            ?? target.flatMap { t in startDirectory.map { ShellStart.command(in: $0, container: t.isContainer) } }
        self.fixedTitle = title
        self.editingFile = editing
        self.editingReadOnly = readOnly
        self.startDirectory = startDirectory
        super.init(nibName: nil, bundle: nil)
        if let editing { pwd = RemotePath.parent(editing) } else if let startDirectory { pwd = startDirectory }
    }

    /// What to reopen next launch (§13 恢复窗口和标签): the host and directory, or the file of
    /// an editor tab. Files only shown (read-only) are not reopened.
    var savedTab: SavedTab? {
        if let t = tmuxWindow { return t.controller.savedTab(for: self) }
        if editingReadOnly { return nil }
        if let f = editingFile { return SavedTab(host: target?.value, editing: f) }
        return SavedTab(host: target?.value, directory: currentDirectory)
    }

    /// The directory now: a local tab's foreground process (exact, even in the background),
    /// else the last one reported or probed.
    var currentDirectory: String? { isLocal ? surface?.foregroundDirectory ?? pwd : pwd }

    /// Whether typing a shell command here reaches a shell: not in an editor tab, nor while a
    /// full-screen program (alternate screen: vim, htop, Claude Code) runs.
    var acceptsShellCommands: Bool {
        isRunning && editingFile == nil && surface?.isAlternateScreen != true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    var tabTitle: String {
        fixedTitle ?? terminalTitle.flatMap { $0.isEmpty ? nil : $0 } ?? tmuxWindowName.flatMap { $0.isEmpty ? nil : $0 } ?? displayName
    }

    /// "tmux：main" for a tab of an attached session.
    var tmuxLabel: String? { tmuxWindow.map { L("tmux：\($0.controller.sessionName)") } }

    /// A live terminal whose ssh has not exited (closing it would cut the session).
    var isRunning: Bool { surface != nil && ended == nil }

    var isConnected: Bool? {
        if ended != nil { return false }
        switch connectionState {
        case .ready: return true
        case .disconnected, .failed: return false
        case .idle, .authenticating: return nil
        }
    }

    var stateText: String {
        if isLocal { return ended == nil ? L("本地终端") : L("已结束") }
        if let ended { return ended == .clean ? L("已结束") : L("已断开") }
        if tmuxWindow?.controller.state == .lost { return L("已断开") }
        switch connectionState {
        case .idle: return L("空闲")
        case .authenticating: return L("连接中…")
        case .ready: return L("已连接")
        case .disconnected: return L("已断开")
        case .failed(let why): return L("失败：\(why)")
        }
    }

    override func loadView() {
        let v = SolidView()
        v.color = { $0.terminalBackground }
        view = v
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        v.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        search.install(in: v)
        gutter.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(gutter)
        let gw = gutter.widthAnchor.constraint(equalToConstant: gutterOn ? LineGutterView.width : 0)
        gutterWidth = gw
        NSLayoutConstraint.activate([
            gutter.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            gutter.topAnchor.constraint(equalTo: v.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            gw,
        ])
        gutter.isHidden = !gutterOn
        gutterObserver = NotificationCenter.default.addObserver(forName: AppContext.gutterSettingDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyGutterSetting() }
        }
        dim.wantsLayer = true
        dim.isHidden = true
        followMark.isBordered = false
        followMark.wantsLayer = true
        followMark.layer?.cornerRadius = 4
        followMark.imagePosition = .imageOnly
        followMark.target = self
        followMark.action = #selector(followTapped)
        followMark.isHidden = true
        for o in [dim, followMark] as [NSView] {
            o.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(o)
        }
        NSLayoutConstraint.activate([
            dim.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            dim.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            dim.topAnchor.constraint(equalTo: v.topAnchor),
            dim.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            followMark.topAnchor.constraint(equalTo: v.topAnchor, constant: 5),
            followMark.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6),
            followMark.widthAnchor.constraint(equalToConstant: 20),
            followMark.heightAnchor.constraint(equalToConstant: 18),
        ])
        bar.onReconnect = { [weak self] in self?.reconnect() }
        bar.onClose = { [weak self] in self?.onCloseTab?() }
        if tmuxWindow != nil {
            tmuxNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            tmuxNote.textColor = .secondaryLabelColor
            tmuxNote.isHidden = true
            tmuxNote.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(tmuxNote)
            NSLayoutConstraint.activate([
                tmuxNote.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
                tmuxNote.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -6),
            ])
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutTmuxPane()
    }

    // MARK: Lifecycle

    func start() {
        _ = view
        if tmuxWindow != nil { startTmuxPane(); return }
        guard let target else { startTerminal(); return }
        let registry = AppContext.shared.registry!
        registry.tabOpened(target)
        let conn = registry.connection(for: target)
        connection = conn
        observerID = conn.observe { [weak self, target] s in
            appLog.info("connection \(target.value, privacy: .public): \(String(describing: s), privacy: .public)")
            // The session list shows whether a container runs (§5.11).
            if target.isContainer, s == .ready || s == .disconnected { AppContext.shared.refreshContainers() }
            self?.connectionState = s
            self?.onChange?()
        }
        if target.isContainer {
            // Container (§5.11): the image in the status bar; note whether carTerm starts it.
            summary = AppContext.shared.container(named: target.value)?.summary ?? L("容器")
            Task { [weak self, target] in
                await AppContext.shared.noteContainerStart(target)
                self?.startTerminal()
            }
            return
        }
        Task { [weak self, target] in
            let s = await registry.effectiveConfig(for: target)?.summary
            self?.summary = s
            self?.onChange?()
        }
        startTerminal()
    }

    private func startTerminal() {
        guard let target else { startLocalTerminal(); return }
        guard let connection else { return }
        var settings = AppContext.shared.settings.hostSettings(for: target.value)
        if let remoteCommandOverride { settings.remoteCommand = remoteCommandOverride } else { settings.remoteCommand = settings.launchCommand }
        settings.remoteCommand = claimTmux(settings.remoteCommand)
        launchCommand = settings.remoteCommand
        tmuxFailure = nil
        let statusFile = Self.newExitStatusPath()
        exitStatusFile = statusFile
        let launch = TerminalLaunch(target: target, controlPath: AppContext.shared.controlPath,
                                    settings: settings, exitStatusFile: statusFile, sessionMarker: sessionMarker)
        appLog.info("connect \(target.value, privacy: .public): \(launch.command, privacy: .public)")
        guard let s = TerminalEngine.shared.makeSurface(command: launch.command, environment: launch.environment) else {
            showBar(message: L("无法创建终端"))
            return
        }
        attach(s)
        connection.send(.terminalStarted)
        onChange?()
    }

    /// This Mac's login shell (libghostty runs it when no command is given).
    private func startLocalTerminal() {
        // remoteCommandOverride is the editor command for local editor tabs. A local shell
        // opened "here" is just the login shell started in that directory.
        // Demo mode (§9.7): a shell with nothing of the author's configuration.
        launchCommand = claimTmux(remoteCommandOverride)
        tmuxFailure = nil
        guard let s = TerminalEngine.shared.makeSurface(command: launchCommand ?? DemoMode.localShellCommand,
                                                        environment: AgentService.shared.environment(tab: id.uuidString.lowercased()),
                                                        workingDirectory: startDirectory ?? DemoMode.home) else {
            showBar(message: L("无法创建终端"))
            return
        }
        attach(s)
        onChange?()
    }

    private func attach(_ s: TerminalSurface) {
        surface = s
        ended = nil
        bar.isHidden = true

        let tv = s.view
        tv.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tv, positioned: .below, relativeTo: bar)
        let lead = tv.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4 + (gutterOn ? LineGutterView.width : 0))
        terminalLeading = lead
        tmuxFill = [tv.trailingAnchor.constraint(equalTo: view.trailingAnchor), tv.bottomAnchor.constraint(equalTo: view.bottomAnchor)]
        tmuxExact = [tv.widthAnchor.constraint(equalToConstant: 100), tv.heightAnchor.constraint(equalToConstant: 100)]
        NSLayoutConstraint.activate([lead, tv.topAnchor.constraint(equalTo: view.topAnchor, constant: 2)] + tmuxFill)
        if tmuxWindow == nil, editingFile == nil { watchForTmux(s) }
        s.isHidden = view.isHidden
        // Overlays stay above the terminal.
        view.addSubview(dim, positioned: .above, relativeTo: tv)
        view.addSubview(followMark, positioned: .above, relativeTo: dim)
        search.attach(s)
        if !view.isHidden { s.focus() }

        eventsTask = Task { [weak self] in
            for await event in s.events {
                self?.handle(event)
            }
        }
    }

    func reconnect() {
        if let t = tmuxWindow { t.controller.reconnect(); return }
        tearDownSurface()
        startTerminal()
    }

    /// Ends the session for good (tab closing).
    func closeSession() {
        tearDownSurface()
        Self.tmuxClaims = Self.tmuxClaims.filter { $0.value != id }
        if let id = observerID { connection?.removeObserver(id) }
        observerID = nil
        // A tmux window's tab holds no connection of its own: the gateway tab counts.
        if tmuxWindow != nil { connection = nil; return }
        if connection != nil, let target, AppContext.shared.registry.tabClosed(target) == 0 {
            AppContext.shared.containerTabsClosed(target)
        }
        connection = nil
    }

    private func tearDownSurface() {
        eventsTask?.cancel()
        eventsTask = nil
        if let s = surface {
            // An open control stream ends with its terminal.
            s.tapOutput(nil)
            tmuxGateway?.close()
            tmuxGateway = nil
            tmuxFeed = nil
            tmuxInput.set(channel: nil, pane: nil)
            s.view.removeFromSuperview()
            s.close()
        }
        surface = nil
        if let f = exitStatusFile { try? FileManager.default.removeItem(atPath: f) }
        exitStatusFile = nil
    }

    /// Shown/hidden as the selected tab changes; hidden terminals stop rendering.
    /// Shown with its tab (`focus`: this pane gets the keyboard).
    func setActive(_ active: Bool, focus wantsFocus: Bool = true) {
        if active && needsAttention { needsAttention = false; onChange?() }
        view.isHidden = !active
        surface?.isHidden = !active
        if active && wantsFocus { focus() }
        layoutTmuxPane()
    }

    /// The program in this tab asked for the mouse (it takes horizontal swipes, §13).
    var isMouseCaptured: Bool { surface?.isMouseCaptured ?? false }

    /// Shown beside the current tab while a swipe brings it in (§13), without the keyboard.
    func setSwipeVisible(_ on: Bool) {
        view.isHidden = !on
        surface?.isHidden = !on
    }

    enum FollowMark { case hidden, followed, other }

    /// Split decorations: dim when another pane has the focus; the folder mark.
    func setSplitState(dimmed: Bool, mark: FollowMark) {
        dim.layer?.backgroundColor = Palette.current.terminalBackground.withAlphaComponent(0.35).cgColor
        dim.isHidden = !dimmed
        followMark.isHidden = mark == .hidden
        let p = Palette.current
        let followed = mark == .followed
        followMark.image = NSImage(systemSymbolName: followed ? "folder.fill" : "folder", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        followMark.contentTintColor = followed ? p.accent : p.secondaryText
        followMark.layer?.backgroundColor = p.chrome.withAlphaComponent(followed ? 0.85 : 0.6).cgColor
        followMark.toolTip = followed ? L("文件面板跟随这个分屏") : L("让文件面板跟随这个分屏（⌥⌘L）")
    }

    @objc private func followTapped() { onFollowTapped?() }

    func focus() {
        if !bar.isHidden {
            view.window?.makeFirstResponder(bar.reconnectButton)
        } else {
            surface?.focus()
        }
    }

    /// Types text into the live terminal, optionally pressing Return. Returns false if the
    /// session has ended.
    @discardableResult
    func typeInTerminal(_ text: String, pressReturn: Bool = true, focus: Bool = true) -> Bool {
        guard let surface, ended == nil else { return false }
        surface.typeText(text, pressReturn: pressReturn)
        if focus { surface.focus() }
        return true
    }

    func runBinding(_ action: String) { surface?.runBindingAction(action) }

    #if DEBUG
    var scrollTotalForTests: Int { scroll?.total ?? 0 }
    var tmuxPaneSizeForTests: String { tmuxPaneSize.map { "\($0.cols)x\($0.rows)" } ?? "-" }
    var barMessageForTests: String? { bar.isHidden ? nil : bar.message }
    var surfaceForTests: TerminalSurface? { surface }
    var lastProbeForTests: String? { lastProbe }
    var sessionMarkerForTests: String { sessionMarker }
    #endif

    // MARK: Search menu items (responder chain: the terminal or this tab's search field)

    @objc func terminalFind(_ sender: Any?) { search.find() }
    @objc func terminalFindSelection(_ sender: Any?) { search.findSelection() }
    @objc func terminalFindNext(_ sender: Any?) { search.next() }
    @objc func terminalFindPrevious(_ sender: Any?) { search.previous() }

    /// Zero-install follow: ask the server for this tab's directory; report it only when it
    /// changed, so browsing elsewhere in the files panel is not undone every second. The same
    /// answer names the foreground program, for 最近 (§6.4 收藏与最近).
    func probeDirectory() { probe(follow: true) }

    /// Only the foreground program (the panel does not follow): for 最近.
    func probeActivity() { probe(follow: false) }

    private func probe(follow: Bool) {
        // A tmux window's tab is told by tmux (tmuxReport).
        guard editingFile == nil, tmuxWindow == nil else { return }
        if isLocal {
            // Local shell: the foreground process and its cwd straight from the process table.
            let dir = surface?.foregroundDirectory
            let fg = surface?.foregroundProcess
            for w in work.sample(command: fg?.name, args: fg?.args ?? [], pid: fg?.pid, directory: dir) { onWork?(w) }
            consider(watch.sample(command: fg?.name, args: fg?.args ?? [], pid: fg?.pid))
            guard follow, let p = dir, p != pwd else { return }
            pwd = p
            onPwdChanged?(p)
            return
        }
        guard !probing, isConnected == true, let target else { return }
        probing = true
        let marker = sessionMarker, cp = AppContext.shared.controlPath
        Task { [weak self] in
            let r = await DirectoryProbe.probe(target: target, controlPath: cp, marker: marker)
            guard let self else { return }
            self.probing = false
            if let r {
                for w in self.work.sample(command: r.command, args: r.args, pid: r.pid, directory: r.path) { self.onWork?(w) }
                self.consider(self.watch.sample(command: r.command, args: r.args, pid: r.pid))
            }
            guard follow, let p = r?.path, p != self.lastProbe else { return }
            self.lastProbe = p
            if let t = self.lastOSC7, ContinuousClock.now - t < .seconds(3) { return }
            guard p != self.pwd else { return }
            appLog.info("follow (probe) \(target.value, privacy: .public): \(p, privacy: .public)")
            self.pwd = p
            self.onPwdChanged?(p)
        }
    }

    // MARK: Long commands (§13 长命令结束通知)

    /// In front of the user: the active app's key window shows this tab.
    var isSeen: Bool {
        // Main as well as key: a sheet on the window takes the keyboard, not the view.
        guard NSApp.isActive, let w = view.window, w.isKeyWindow || w.isMainWindow, !w.isMiniaturized else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    /// Every second from the window. Out of sight, a local tab's foreground program is sampled
    /// every 2 s (the process table costs nothing); a remote one once, to name what runs, and,
    /// without the shell's marks, again while a program runs, to see it end.
    func alertTick() {
        guard AppContext.shared.settings.preferences.notifyLongCommands, isRunning, editingFile == nil else {
            awaySince = nil; return
        }
        if isSeen { awaySince = nil; return }
        let now = Date()
        if awaySince == nil { awaySince = now; lastAwaySample = nil }
        // tmux pushes the foreground program as it changes: nothing to sample.
        if tmuxWindow != nil { if lastAwaySample == nil { lastAwaySample = now }; return }
        if let last = lastAwaySample {
            let interval: TimeInterval
            if isLocal { interval = 2 }
            else if !sendsMarks, watch.isBusy {
                interval = now.timeIntervalSince(watch.current?.since ?? now) < 300 ? 5 : 15
            } else { return }
            guard now.timeIntervalSince(last) >= interval else { return }
        }
        sampleWhileAway(first: lastAwaySample == nil)
        lastAwaySample = now
    }

    private func sampleWhileAway(first: Bool) {
        if isLocal {
            let fg = surface?.foregroundProcess
            let r = watch.sample(command: fg?.name, args: fg?.args ?? [], pid: fg?.pid)
            if !first { consider(r) }
            return
        }
        guard !awayProbing, isConnected == true, let target else { return }
        awayProbing = true
        let marker = sessionMarker, cp = AppContext.shared.controlPath
        Task { [weak self] in
            let r = await DirectoryProbe.probe(target: target, controlPath: cp, marker: marker)
            guard let self else { return }
            self.awayProbing = false
            guard let r else { return }
            let o = self.watch.sample(command: r.command, args: r.args, pid: r.pid)
            if !first { self.consider(o) }
        }
    }

    /// A run that samples saw end: worth a notification only without the shell's marks, out
    /// of sight, and for a run that was going when the user looked away.
    private func consider(_ outcome: CommandWatch.Outcome?) {
        guard case .finished(let program, let seconds, let exact)? = outcome, !sendsMarks,
              awaySince != nil, lastAwaySample != nil, !isSeen else { return }
        let p = AppContext.shared.settings.preferences
        guard p.notifyLongCommands, seconds >= Double(p.longCommandSeconds) else { return }
        postFinished(program: program, exitCode: nil, seconds: seconds, exact: exact)
    }

    private func postFinished(program: String?, exitCode: Int?, seconds: Double, exact: Bool) {
        markAttention()
        let body = CommandWatch.message(program: program, exitCode: exitCode, seconds: seconds, exact: exact)
        appLog.info("command finished out of sight in \(self.displayName, privacy: .public): \(body, privacy: .public)")
        NotificationPresenter.shared.post(title: tabTitle == displayName ? displayName : "\(displayName) · \(tabTitle)",
                                          body: body, session: id)
    }

    // MARK: ⌘-click (§13 ⌘ 点击路径)

    private func open(_ link: TerminalLink?, raw: String? = nil) {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTest") != nil, case .url(let s)? = link {
            appLog.info("SELFTEST open url (not opened): \(s, privacy: .public)"); return
        }
        #endif
        switch link {
        case .url(let s)?:
            if let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case .path(let candidates, let line, _)?:
            Task { await openPath(candidates, line: line) }
        case nil:
            if let raw, let u = URL(string: raw), u.scheme != nil { NSWorkspace.shared.open(u) }
        }
    }

    /// The first reading of the path that exists on this tab's host, relative to the shell's
    /// directory now.
    private func openPath(_ candidates: [String], line: Int?) async {
        let backend: FileBackend
        if isLocal { backend = LocalBackend() }
        else {
            guard let t = target, isConnected == true else { return }
            backend = RemoteBackend(service: AppContext.shared.registry.sftp(for: t), controlPath: AppContext.shared.controlPath)
        }
        var base = editingFile.map(RemotePath.parent) ?? currentDirectory
        // A remote shell may have moved since the last report: ask (one command over the master).
        if !isLocal, editingFile == nil, candidates.contains(where: { !$0.hasPrefix("/") && !$0.hasPrefix("~") }),
           let t = target, let r = await DirectoryProbe.probe(target: t, controlPath: AppContext.shared.controlPath, marker: sessionMarker) {
            base = r.path
        }
        for c in candidates {
            guard let p = TerminalLink.resolve(c, base: base, home: backend.home), let a = try? await backend.stat(p) else { continue }
            var binary = false
            if !a.isDirectory, line == nil, let head = try? await backend.readPrefix(p, length: FileSniff.prefixLength) {
                binary = FileSniff.isBinary(head)
            }
            appLog.info("cmd-click \(self.displayName, privacy: .public): \(p, privacy: .public)\(line.map { ":\($0)" } ?? "", privacy: .public)")
            onOpenPath?(p, a.isDirectory, binary, line)
            return
        }
        appLog.info("cmd-click \(self.displayName, privacy: .public): nothing at \(candidates.joined(separator: " | "), privacy: .public) (from \(base ?? "?", privacy: .public))")
    }

    // MARK: Terminal events

    private func handle(_ event: TerminalEvent) {
        switch event {
        case .titleChanged(let t):
            terminalTitle = t
            onChange?()
        case .pwdChanged(let p):
            // tmux sends an empty path for a new pane before its shell reports (S3).
            guard !p.isEmpty else { return }
            lastOSC7 = .now
            guard p != pwd else { return }
            pwd = p
            onPwdChanged?(p)
        case .commandFinished(let code, let seconds):
            lastCommand = (code, seconds)
            onChange?()
            sendsMarks = true
            let program = watch.commandFinished(seconds: seconds)
            let p = AppContext.shared.settings.preferences
            if p.notifyLongCommands, seconds >= Double(p.longCommandSeconds), !isSeen {
                postFinished(program: program, exitCode: code, seconds: seconds, exact: true)
            }
        case .childExited:
            // The reader thread is done: an open control stream ends here (§15.2).
            tmuxGateway?.close()
            // libghostty's exit code is always 0 on macOS (login(1)); use the wrapper's file.
            // A local shell has no wrapper: its end is always "clean".
            let status = isLocal ? 0 : exitStatusFile.flatMap(TerminalLaunch.consumeExitStatus(at:))
            let end = SessionEnd(status: status)
            appLog.info("session ended \(self.displayName, privacy: .public) status=\(status.map(String.init) ?? "unknown", privacy: .public)")
            ended = end
            connection?.send(.terminalExited(code: status ?? 255))
            // Off the tab strip as a tmux session's gateway: the session decides what happens
            // to its tabs and to this one.
            let buried = tmuxSession?.isBuried == true
            if end == .clean && AppContext.shared.settings.preferences.closeTabOnCleanExit && !buried {
                onCloseTab?()
                return
            }
            switch end {
            case .clean: showBar(message: L("会话已结束"))
            case .connectionLost: showBar(message: L("连接已断开"))
            case .remoteFailure(let s): showBar(message: tmuxFailure.map { L("tmux：\($0)") } ?? L("远端命令已退出（状态 \(s)）"))
            case .unknown: showBar(message: L("会话已结束（状态未知）"))
            }
            if buried { tmuxSession?.gatewayExited(end) }
            onChange?()
        case .bell:
            NSSound.beep()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            markAttention()
        case .progress(let p):
            progress = p == .remove ? nil : p
            onChange?()
        case .desktopNotification(let title, let body):
            markAttention()
            if !NSApp.isActive || view.isHidden || !(view.window?.isKeyWindow ?? false) {
                NotificationPresenter.shared.post(title: title.isEmpty ? displayName : title, body: body, session: id)
            }
        case .commandPaletteRequested:
            NSApp.sendAction(#selector(MainWindowController.showCommandPalette(_:)), to: nil, from: self)
        case .openLink(let s):
            open(TerminalLink.parse(s), raw: s)
        case .commandClicked(let row, let column):
            open(TerminalLink.at(column: column, in: row))
        case .closeRequested, .closeTabRequested:
            onCloseTab?()
        case .closeWindowRequested:
            view.window?.performClose(nil)
        case .newTabRequested:
            onNewTab?()
        case .newWindowRequested:
            onNewWindow?()
        case .gotoTab(let t):
            onGotoTab?(t)
        case .secureInput:
            break
        case .searchStarted, .searchEnded, .searchTotal, .searchSelected:
            search.handle(event)
        case .zoomRequested:
            (view.window?.windowController as? MainWindowController)?.toggleZoom(nil)
        case .newSplit(let d):
            onSplit?(d)
        case .gotoSplit(let t):
            onGotoSplit?(t)
        case .resizeSplit(let d, let amount):
            onResizeSplit?(d, amount)
        case .equalizeSplits:
            onEqualizeSplits?()
        case .focusChanged(let f):
            if f { onFocused?() }
        case .output:
            refreshGutter()
        case .scrollbar(let total, let offset, let length):
            scroll = (total, offset, length)
            refreshGutter()
        }
    }

    // MARK: tmux integration (§15)

    /// A command that enters tmux control mode is this tab's alone on its host: a second tab
    /// running it would show the same windows again, so it gets a plain shell instead.
    private func claimTmux(_ command: String?) -> String? {
        Self.tmuxClaims = Self.tmuxClaims.filter { $0.value != id }
        guard let command, TmuxLaunch.entersControlMode(command) else { return command }
        let key = (target?.value ?? "") + "\u{1F}" + command
        if let other = Self.tmuxClaims[key], other != id { return nil }
        Self.tmuxClaims[key] = id
        return command
    }

    /// Hands the control stream to a channel when this tab's terminal runs `tmux -CC` (§15.2).
    private func watchForTmux(_ s: TerminalSurface) {
        let gw = TmuxGateway(write: s.processWriter)
        let me = WeakTab(self)
        gw.onStart = { channel in
            let link = TmuxLink(channel: channel)
            DispatchQueue.main.async { MainActor.assumeIsolated { me.tab?.tmuxStarted(link) } }
        }
        gw.onEnd = { channel in
            DispatchQueue.main.async { MainActor.assumeIsolated { me.tab?.tmuxSession?.ended(channel) } }
        }
        tmuxGateway = gw
        s.tapOutput { gw.tap($0) }
    }

    private func tmuxStarted(_ link: TmuxLink) {
        appLog.info("tmux control mode in \(self.displayName, privacy: .public)")
        if let c = tmuxSession { c.reattach(link); return }
        let c = TmuxSessionController(gateway: self, link: link)
        tmuxSession = c
        onTmuxSession?(c)
    }

    /// A tmux window's tab: a terminal without a process, on the gateway's connection.
    private func startTmuxPane() {
        if let target {
            let registry = AppContext.shared.registry!
            let conn = registry.connection(for: target)
            connection = conn
            observerID = conn.observe { [weak self] s in
                self?.connectionState = s
                self?.onChange?()
            }
            Task { [weak self, target] in
                let s = await registry.effectiveConfig(for: target)?.summary
                self?.summary = s
                self?.onChange?()
            }
        }
        let input = tmuxInput
        let me = WeakTab(self)
        let resized: @Sendable (Int, Int) -> Void = { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { me.tab?.tmuxGridChanged() } }
        }
        guard let (s, feed) = TerminalEngine.shared.makeDetachedSurface(input: { input.send($0) }, resized: resized) else {
            showBar(message: L("无法创建终端"))
            return
        }
        tmuxFeed = feed
        attach(s)
        onChange?()
    }

    /// tmux says how big the pane shown here is, and how many panes its window has.
    func tmuxSetPaneSize(cols: Int, rows: Int, panes: Int) {
        tmuxPaneSize = (cols, rows)
        tmuxNote.stringValue = panes > 1 ? L("这个 tmux 窗口有 \(panes) 个窗格，目前只显示当前窗格") : ""
        tmuxNote.isHidden = panes <= 1
        layoutTmuxPane()
        tmuxGridChanged()
    }

    /// The terminal's grid is the pane's: what tmux holds for the pane can be shown as it is.
    var tmuxGridMatches: Bool {
        guard let p = tmuxPaneSize, let g = surface?.gridSize else { return false }
        return g.cols == p.cols && g.rows == p.rows
    }

    private func tmuxGridChanged() {
        if tmuxGridMatches { tmuxWindow?.controller.tabGridSettled(self) }
    }

    /// Tells the session what grid this tab could hold, and holds the terminal at the pane's
    /// exact size when tmux gave it another: the two grids must agree or lines wrap
    /// differently on each side (§15.4).
    private func layoutTmuxPane() {
        guard let t = tmuxWindow, let s = surface else { return }
        let available = NSSize(width: view.bounds.width - (terminalLeading?.constant ?? 4), height: view.bounds.height - 2)
        let natural = available.width > 40 && available.height > 40 ? s.grid(for: available) : nil
        let shown = !view.isHidden && view.window != nil ? natural : nil
        if shown?.cols != tmuxReported?.cols || shown?.rows != tmuxReported?.rows {
            tmuxReported = shown
            t.controller.tabGrid(self, shown)
        }
        var exact: NSSize?
        if let p = tmuxPaneSize, let n = natural, p.cols != n.cols || p.rows != n.rows { exact = s.viewSize(cols: p.cols, rows: p.rows) }
        if let exact {
            if tmuxExact[0].constant != exact.width { tmuxExact[0].constant = exact.width }
            if tmuxExact[1].constant != exact.height { tmuxExact[1].constant = exact.height }
            if !tmuxExact[0].isActive {
                NSLayoutConstraint.deactivate(tmuxFill)
                NSLayoutConstraint.activate(tmuxExact)
            }
        } else if !tmuxFill[0].isActive {
            NSLayoutConstraint.deactivate(tmuxExact)
            NSLayoutConstraint.activate(tmuxFill)
        }
    }

    /// tmux reports the pane's directory and foreground program as they change (§15.7).
    func tmuxReport(path: String, command: String?) {
        for w in work.sample(command: command, args: [], pid: nil, directory: path.isEmpty ? nil : path) { onWork?(w) }
        consider(watch.sample(command: command, args: [], pid: nil))
        guard path.hasPrefix("/"), path != pwd else { return }
        // The shell's own report (OSC 7) is the logical path; tmux's is the physical one.
        if let t = lastOSC7, ContinuousClock.now - t < .seconds(3) { return }
        pwd = path
        onPwdChanged?(path)
    }

    /// The session's connection is gone; the tab keeps its last picture.
    func tmuxLost(message: String, canReconnect: Bool) {
        bar.reconnectButton.isEnabled = canReconnect
        showBar(message: message)
        onChange?()
    }

    func tmuxResumed() {
        bar.reconnectButton.isEnabled = true
        bar.isHidden = true
        if !view.isHidden { surface?.focus() }
        onChange?()
    }

    func tmuxChanged() { onChange?() }

    // MARK: Timestamp column (§4.9)

    private func applyGutterSetting() {
        let on = gutterOn
        gutter.isHidden = !on
        gutterWidth?.constant = on ? LineGutterView.width : 0
        terminalLeading?.constant = 4 + (on ? LineGutterView.width : 0)
        if on { refreshGutter() }
    }

    /// Reads the visible rows and updates the times (after output, on scroll).
    private func refreshGutter() {
        guard gutterOn, let s = surface, !view.isHidden else { return }
        let m = s.rowMetrics
        guard m.rows > 0 else { return }
        let rows = (0..<m.rows).map { s.visibleRow($0) }
        let now = Date()
        let alt = s.isAlternateScreen
        if alt != wasAlternate {
            if !alt { stamps.resetAlternate() }
            wasAlternate = alt
        }
        let marks: [LineStamps.Mark]
        if alt {
            stamps.updateAlternate(rows: rows, now: now)
            marks = stamps.alternateMarks
        } else {
            let total = max(scroll?.total ?? m.rows, m.rows)
            let offset = scroll.map { min($0.offset, max(0, total - m.rows)) } ?? 0
            stamps.updatePrimary(rows: rows, offset: offset, total: total, now: now)
            marks = stamps.primaryMarks(offset: offset, count: m.rows)
        }
        // The terminal view sits 2 pt below the top; libghostty pads 2 pt more.
        gutter.set(marks: marks, cellHeight: m.cellHeight, top: 2 + m.top)
    }

    /// Background tabs get a badge until they are shown.
    private func markAttention() {
        guard view.isHidden, !needsAttention else { return }
        needsAttention = true
        onChange?()
    }

    private static func newExitStatusPath() -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carTerm-exit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent(UUID().uuidString).path
    }

    private func showBar(message: String) {
        bar.message = message
        bar.isHidden = false
        if !view.isHidden { view.window?.makeFirstResponder(bar.reconnectButton) }
    }
}

/// A tab, for closures that run off the main thread and come back to it.
final class WeakTab: @unchecked Sendable {
    /// Main thread only.
    nonisolated(unsafe) weak var tab: SessionViewController?
    @MainActor init(_ tab: SessionViewController) { self.tab = tab }
}

/// Bottom bar after the ssh exits. Takes first responder so keys never reach the dead
/// surface (which would otherwise ask to close on any key).
@MainActor
final class ReconnectBar: SolidView {
    var onReconnect: (() -> Void)?
    var onClose: (() -> Void)?
    let reconnectButton = NSButton(title: L("重新连接 ⏎"), target: nil, action: nil)
    private let label = NSTextField(labelWithString: "")

    var message: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.chrome }
        let icon = NSImageView(image: NSImage(systemSymbolName: "bolt.horizontal.circle", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemOrange
        label.font = Fonts.ui
        reconnectButton.target = self
        reconnectButton.action = #selector(reconnect)
        reconnectButton.keyEquivalent = "\r"
        reconnectButton.controlSize = .small
        reconnectButton.bezelStyle = .rounded
        let close = NSButton(title: L("关闭标签页"), target: self, action: #selector(closeTab))
        close.controlSize = .small
        close.bezelStyle = .rounded
        let spacer = NSView()
        let stack = NSStackView(views: [icon, label, spacer, close, reconnectButton])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = SeparatorLine(vertical: false)
        addSubview(top)
        addSubview(stack)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor),
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: top.bottomAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        label.textColor = Palette.current.text
    }

    @objc private func reconnect() { onReconnect?() }
    @objc private func closeTab() { onClose?() }
}

/// A view that never takes mouse events (overlays above the terminal).
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
