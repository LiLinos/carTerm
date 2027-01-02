import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine
import WebRemote

/// One tab: a terminal connected to a host (or a local shell when `target` is nil), with a
/// reconnect bar after the ssh exits (technical-design.md §3.4 断线).
@MainActor
final class SessionViewController: NSViewController {
    let id: UUID
    /// nil = this Mac's login shell.
    let target: SSHTarget?
    var isLocal: Bool { target == nil }
    var displayName: String { target?.value ?? L("这台 Mac") }
    /// Replaces the host's configured remote command (editor tabs).
    let remoteCommandOverride: String?
    /// Fixed title (editor tabs); otherwise the terminal's title.
    let fixedTitle: String?

    /// Title, connection or exit state changed.
    var onChange: (() -> Void)?
    var onCloseTab: (() -> Void)?
    /// Closing because the shell ended cleanly, not because the user closed it (not kept
    /// for reopening, §13 重新打开关闭的标签).
    private(set) var closingItself = false
    /// The host was connected while this tab ran: its drops can reconnect by themselves (§5.3).
    private(set) var everConnected = false
    /// Uploads, then types the server paths as a drop would (§6.4 本机文件、截图进服务器的终端).
    private func uploadIntoTerminal(_ u: TerminalUpload, _ s: TerminalSurface?) -> Bool {
        guard let t = target else { return false }
        Task { [weak self, weak s] in
            do {
                let paths = try await TerminalUploads.upload(u, to: t)
                // The upload may have waited behind other transfers: the paths go only into
                // the terminal they were meant for, while its session still runs.
                guard let self, let s, self.surface === s, self.ended == nil else {
                    appLog.info("upload into terminal \(t.value, privacy: .public): the session ended meanwhile; paths not typed")
                    return
                }
                // The Linux in a tab of Windows has its drives there.
                let inWSL = inFront?.command?.lowercased().hasPrefix("wsl") == true
                s.typeText(DroppedPaths.text(for: inWSL ? paths.map(TerminalLink.inWSL) : paths))
            } catch {
                appLog.info("upload into terminal \(t.value, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                let a = NSAlert()
                a.messageText = L("没能上传到 \(t.value)")
                a.informativeText = error.localizedDescription
                if let w = self?.view.window { a.beginSheetModal(for: w, completionHandler: nil) } else { a.runModal() }
            }
        }
        return true
    }

    /// The connection attempt that just ended showed something about logging in (a password
    /// asked for, refused): not a network failure, so not one to retry by itself (§5.3).
    var lastTryEndedAtLogin: Bool { AddressChooser.showsLogin(recentOutput.text) }

    private func nowConnected() {
        // Of a session on another machine (§23.11) this is only what else goes there from here.
        if keeper != nil, !isShownByKeeper {
            offerKeyLogin()
            if let target { ServerPrograms.shared.connected(target) }
            return
        }
        everConnected = true
        offerKeyLogin()
        recentOutput.loginOver()
        surface?.alwaysOutputLines = false
        AutoReconnect.shared.connected(self)
        if let target { ServerPrograms.shared.connected(target) }
    }
    /// Closed for good (tab gone).
    private(set) var isClosed = false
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
    var onOpenPath: ((ClickedPath) -> Void)?

    private(set) var terminalTitle: String?
    private(set) var connectionState: ConnectionState = .idle {
        didSet { if connectionState == .ready { route?.isSettled = true } }
    }
    /// Which of the host's addresses this connection takes (§5.12).
    private let route: RouteChoice?
    var routeIndexForTests: Int { route?.index ?? 0 }
    /// The last lines the terminal printed: what ssh said when it gave up (§5.12).
    private let recentOutput = RecentLines()
    private(set) var ended: SessionEnd?
    private(set) var summary: String?
    private(set) var pwd: String?
    private(set) var lastCommand: (exitCode: Int?, seconds: Double)?
    /// A bell or notification arrived while this tab was in the background (§5.9).
    private(set) var needsAttention = false { didSet { if needsAttention, !oldValue { waitingSince = Date() } } }
    /// When the program here last printed something (nil: not yet).
    private(set) var lastOutput: Date?
    /// OSC 9;4 progress reported by the program, until it removes it.
    private(set) var progress: TerminalProgress?
    /// What the program says it is doing (OSC 7501, §5.9): the record to show.
    private(set) var programStatus: ProgramReport? {
        didSet {
            if programStatus?.state != oldValue?.state { waitingSince = Date() }
            if programStatus?.state == .blocked || oldValue?.state == .blocked { (NSApp.delegate as? AppDelegate)?.waitingChanged() }
        }
    }
    private var waitingSince = Date()
    /// It has something for the user (§13 跳到在等你的标签): how urgent, the lowest first, and
    /// since when.
    var waiting: (rank: Int, since: Date)? {
        switch programStatus?.state {
        case .blocked?: (0, waitingSince)
        case .error?: (1, waitingSince)
        case .done?: (2, waitingSince)
        default: needsAttention ? (3, waitingSince) : nil
        }
    }
    private var statusBoard = ProgramStatusBoard() {
        didSet {
            guard programStatus != statusBoard.top else { return }
            programStatus = statusBoard.top
            onChange?()
        }
    }
    /// When the shell last reported its directory itself (OSC 7). Probing goes on regardless
    /// — one stray OSC 7 used to stop it for good (M5) — but stays quiet right after one, so
    /// the probe's physical path does not undo the shell's logical one.
    private var lastOSC7: ContinuousClock.Instant?
    var reportsDirectory: Bool { lastOSC7 != nil }
    /// The probe's own previous answer: it reports when that changes.
    private var lastProbe: String?
    /// Directory and foreground program last probed, to tell when something changed.
    private var lastProbeAnswer: (path: String?, command: String?) = (nil, nil)
    /// It was an agent (§14.8). In a tmux pane tmux says so.
    var lastSeenAgent: Bool { isTmux ? watch.current.map { AgentPrograms.isOne($0.command) } ?? false : probeSawAgent }
    private var probeSawAgent = false
    /// Marks this tab's remote processes for the zero-install directory probe.
    var sessionMarker: String { id.uuidString.lowercased() }
    /// On a Mac server, the tab's terminal there (`ttys003`): the marker cannot be read on
    /// macOS (§7.7). Learnt once per connection, from a mark the probe sends it.
    private(set) var remoteTTY: String?
    private var remoteTTYAsked = 0
    private var probing = false
    /// Return pressed in this tab, and the probe's answer changing: while either is recent the
    /// probe runs every second, otherwise every third (§7.1 按需查询).
    private(set) var lastReturn: ContinuousClock.Instant?
    private var lastProbeChange: ContinuousClock.Instant?
    /// The server load query to carry in the next probe (its directory, shell-quoted), and
    /// where its answer goes (§5.8 与目录查询合并).
    var pendingSampleDir: String?
    var onServerSample: ((SSHTarget, DirectoryProbe.Sample) -> Void)?
    static let returnPressed = Notification.Name("CarTermReturnPressed")
    /// The folder and the program in front on a machine without ssh, which says so by itself
    /// whenever that changes (§23.13): nobody asks it.
    private var inFront: DirectoryProbe.Result?
    private var saysWhatIsInFront: Bool { target?.page != nil }
    #if DEBUG
    static var remoteProbesForTests = 0
    #endif

    /// Whether a probe of this tab goes to the server (and can carry the load query).
    var probesRemotely: Bool { !isLocal && editingFile == nil && !isTmux && isConnected == true && target != nil && !saysWhatIsInFront }

    /// Due this tick (`tick` counts seconds)? Every second while something happened in the
    /// last 10 s — unless the shell reports its directory itself (OSC 7) — else every third.
    func probeDue(tick: Int) -> Bool {
        let now = ContinuousClock.now
        func recent(_ t: ContinuousClock.Instant?, _ s: Int) -> Bool { t.map { now - $0 < .seconds(s) } ?? false }
        let busy = recent(lastReturn, 10) || recent(lastProbeChange, 10)
        return (busy && !recent(lastOSC7, 30)) || tick % 3 == 0
    }

    private func returnPressed() {
        lastReturn = .now
        NotificationCenter.default.post(name: Self.returnPressed, object: self)
    }

    private var surface: TerminalSurface?
    private var eventsTask: Task<Void, Never>?
    private var connection: HostConnection?
    private var observerID: UUID?
    private var exitStatusFile: String?
    private let bar = ReconnectBar()
    /// Timestamps and line numbers left of the terminal (technical-design.md §4.9).
    private let gutter = LineGutterView()
    private let commandBar = CommandLineBar()
    private let segments = SegmentView()
    private var commandBarHeight: NSLayoutConstraint?
    private let stamps = LineStamps()
    private var scroll: (total: Int, offset: Int, length: Int)?
    private let scrollBar = TerminalScrollBar()
    private var wasAlternate = false
    private var terminalLeading: NSLayoutConstraint?
    /// Moved up while the 以后免密登录 hint shows, so it covers nothing (§5.4).
    private var terminalBottom: NSLayoutConstraint?
    private let keyHint = HintBar.keyLogin()
    /// After `rz` / `sz` was not found (§6.6); closed, it does not come back in this tab.
    private let transferHint = HintBar()
    private var transferHintClosed = false
    private var gutterWidth: NSLayoutConstraint?
    private var gutterObserver: NSObjectProtocol?
    private var gutterOn: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "selfTestNoGutter") { return false }
        #endif
        return AppContext.shared.settings.preferences.showLineGutter
    }
    /// A device shows them beside the same lines (§22.10): kept up to date for it, and it is
    /// told of what has changed.
    var marksWanted = false { didSet { if marksWanted, !oldValue { refreshGutter() } } }
    private var keepsMarks: Bool { gutterOn || marksWanted || isLoose }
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

    /// Set for a tab that shows a window of an attached tmux session. It has no terminal of
    /// its own: every pane of the window is a child session inside it (§15.10).
    let tmuxWindow: (controller: TmuxSessionController, window: Int)?
    /// The window's active pane: the one the tab's title, directory and keyboard follow.
    private(set) var tmuxPane: Int?
    var tmuxWindowName: String? { didSet { if tmuxWindowName != oldValue { onChange?() } } }
    private(set) var tmuxPanes: [Int: SessionViewController] = [:]
    private(set) var tmuxLayout: TmuxLayout?
    /// The zoomed pane alone, as tmux lays it out; nil while all panes show.
    private var tmuxZoomed: TmuxLayout?
    private func tmuxShows(_ pane: Int) -> Bool { tmuxZoomed?.panes.contains { $0.id == pane } ?? true }
    /// Panes out of sight behind the zoomed one.
    var tmuxHiddenPanes: Int { tmuxZoomed.map { max(0, tmuxPanes.count - $0.panes.count) } ?? 0 }
    private let tmuxArea = TmuxPaneArea()
    private var tmuxReported: (cols: Int, rows: Int)?
    private var tmuxDimmed = false

    /// Set for a pane of such a window: a terminal without a process, fed by the session's
    /// gateway tab. Not a tab itself; `tmuxHost` is the tab it sits in.
    let tmuxPaneOf: (controller: TmuxSessionController, pane: Int)?
    weak var tmuxHost: SessionViewController?
    private(set) var tmuxFeed: TerminalFeed?
    let tmuxInput = TmuxInput()
    private var tmuxPaneSize: (cols: Int, rows: Int)?
    /// The process its pane was made with, there.
    var tmuxPID: Int32?
    /// Either role.
    var isTmux: Bool { tmuxWindow != nil || tmuxPaneOf != nil }
    /// Watches this tab's own terminal for `tmux -CC`; the session it then becomes the gateway of.
    private var tmuxGateway: TmuxGateway?
    var tmuxSession: TmuxSessionController? {
        // Back at a shell: another tab may enter the session now.
        didSet {
            guard tmuxSession == nil, oldValue != nil else { return }
            surface?.keepAgain()
            Self.tmuxClaims = Self.tmuxClaims.filter { $0.value != id }
        }
    }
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
         tmux: (controller: TmuxSessionController, window: Int)? = nil,
         tmuxPane: (controller: TmuxSessionController, pane: Int)? = nil,
         kept: (tab: SavedTab, held: LeftProgram)? = nil, onServer: UUID? = nil, keeper: SSHTarget? = nil) {
        self.id = kept?.tab.program?.id ?? onServer ?? UUID()
        self.isOnServer = onServer != nil || kept?.tab.onServer != nil
        self.handovers = kept?.tab.times ?? 0
        if let k = keeper ?? kept?.tab.keeper.flatMap(AppContext.shared.target(for:)), k != target { self.keeper = k }
        self.kept = kept
        self.tmuxWindow = tmux
        self.tmuxPaneOf = tmuxPane
        self.target = target
        self.route = target.map(RouteChoice.init)
        // Remote "here": a command that cds first; a local one, and one without ssh, starts there.
        self.remoteCommandOverride = remoteCommand
            ?? target.flatMap { t in t.page != nil ? nil : startDirectory.map { ShellStart.command(in: $0, container: t.isContainer) } }
        self.fixedTitle = title
        self.editingFile = editing
        self.editingReadOnly = readOnly
        self.startDirectory = startDirectory
        super.init(nibName: nil, bundle: nil)
        if let editing { pwd = RemotePath.parent(editing) } else { pwd = startDirectory ?? kept?.tab.directory }
    }

    /// What to reopen next launch (§13 恢复窗口和标签): the host and directory, or the file of
    /// an editor tab. Files only shown (read-only) are not reopened.
    var savedTab: SavedTab? {
        if let t = tmuxWindow { return t.controller.savedTab(for: self) }
        if editingReadOnly { return nil }
        var t = SavedTab(host: target?.value, directory: editingFile == nil ? currentDirectory : nil, editing: editingFile)
        t.name = givenName
        if isOnServer { (t.onServer, t.keeper) = (id, keeper?.value) }
        if handovers > 0 { t.times = handovers }
        return t
    }

    /// The server keeps this tab's program when the connection drops (§23.7), under the tab's
    /// own id.
    private(set) var isOnServer: Bool
    /// Another machine keeps it, or is to, and goes on to this tab's own from there (§23.11).
    private(set) var keeper: SSHTarget?
    /// The machine that this tab's ssh connects to.
    var carrier: SSHTarget? { keeper ?? target }
    /// Its own machine's service is asked to keep what was started last.
    private var isKeptThere = false
    /// The machine whose service has its terminal (§23.14), by its key: its own, another that
    /// the user chose for it, or this Mac.
    var keptBy: String {
        guard let target, !target.isContainer else { return Machines.mac }
        if let keeper { return keeper.value }
        // A machine whose own program only holds the terminal (§23.14 "断线后程序继续运行") keeps
        // no tabs: whoever opened this one does.
        return Hub.shared.has(target) && (isOnServer || isKeptThere || target.page != nil) ? target.value : Machines.mac
    }
    /// How often this tab has gone from one service to another (§23.14 换手): of two that say
    /// they keep it, the one with the larger number does.
    private(set) var handovers = 0
    /// Where its program hangs when whoever keeps the tab is gone; nil: nothing that another
    /// one could keep (a window of a tmux session, a file that is edited, one command).
    var hangs: LinkedNet.Hangs? {
        guard tmuxPaneOf == nil else { return nil }
        guard let target, !target.isContainer else { return isTmux || editingFile != nil ? nil : .here }
        // On a machine with a service of its own it is that one's own terminal.
        guard !Hub.shared.has(target) else { return .here }
        guard !isTmux, tmuxSession == nil, editingFile == nil, !isOnce else { return nil }
        let s = AppContext.shared.settings.hostSettings(for: target.value), command = remoteCommandOverride == nil ? s.launchCommand : nil
        guard !TmuxLaunch.entersControlMode(command) else { return nil }
        return .init(local: false, tmux: command?.contains("tmux") == true, kept: s.keepsPrograms && (isOnServer || keeper != nil))
    }
    /// Another service, or this Mac, could keep it instead.
    var canBeHanded: Bool { !isClosed && [.tmux, .kept, .ssh].contains(hangs) }
    /// That machine is away (§23.14 热插拔), since then: the tab is grey until it is back. One
    /// that this Mac keeps is an ordinary tab that has lost its connection.
    var away: Date? { ended == .connectionLost && keptBy != Machines.mac ? HubWatch.shared.away(carrier) : nil }
    /// The session has come from there since this tab's terminal was started.
    private var isShownByKeeper = false
    /// The user wants this tab without the machine that has the service.
    private var isDirect = false
    /// Another carTerm has it now: closing this tab does not end it, reconnecting takes it back.
    private(set) var isTaken = false
    /// The machine without ssh that has it does not know this Mac (any more).
    private(set) var isUnpaired = false
    /// Remote keeper reported this tab as red/read-only (protects against local agents, §25.5).
    var isRemoteReadOnly = false

    // MARK: Over to the next run (technical-design.md §20)

    /// The program an earlier run left for this tab, until its terminal is there.
    private var kept: (tab: SavedTab, held: LeftProgram)?

    /// This tab with its program, for the run after this one. A tmux session's tabs come back
    /// by attaching again, as after a normal quit.
    func savedRun(times: Bool) -> SavedTab? {
        guard !isTmux, tmuxSession == nil, surface != nil, ended == nil else { return savedTab }
        var t = SavedTab(host: target?.value, directory: currentDirectory, editing: editingFile)
        t.name = givenName
        if isOnServer { (t.onServer, t.keeper) = (id, keeper?.value) }
        if handovers > 0 { t.times = handovers }
        t.program = SavedProgram(id: id, title: terminalTitle, fixedTitle: fixedTitle, readOnly: editingReadOnly ? true : nil, once: isOnce ? true : nil,
                                 command: launchCommand, exitStatusFile: exitStatusFile, times: times ? stamps.saved : nil)
        return t
    }

    /// A file is on its way through this tab's terminal (§6.6).
    var isTransferring: Bool { surface?.port.isTakenOver == true || tmuxPanes.values.contains(where: \.isTransferring) }

    /// `soon`: carTerm comes back at once.
    func handOver(soon: Bool) async {
        guard !isTmux, tmuxSession == nil, ended == nil, let s = surface else { return }
        // Its rows as they are now, for their times.
        lastHiddenStamp = .now - .seconds(2)
        refreshGutter()
        if !(await s.handOver(reports: statusBoard.all, soon: soon)) { appLog.info("tab \(self.id.uuidString, privacy: .public): handed over without its picture") }
    }

    /// Its program goes on here, in a terminal that shows what the last one showed.
    private func adoptTerminal(_ tab: SavedTab, _ held: LeftProgram) {
        guard let p = tab.program, let t = TerminalEngine.shared.adoptSurface(held, showing: KeptPrograms.shared.isShowing, grid: deviceGrid, onServer: isOnServer) else {
            KeptPrograms.shared.end(held)
            showBar(message: L("无法创建终端"))
            return
        }
        if isOnServer, keeper != nil { isShownByKeeper = true; countKeeper(keeper) }
        launchCommand = claimTmux(p.command) ?? p.command
        exitStatusFile = p.exitStatusFile
        terminalTitle = p.title
        stamps.carry(t.added.flatMap { p.times?.adding(rows: $0.rows, times: $0.times) })
        attach(t.surface)
        connection?.send(.terminalStarted)
        onChange?()
    }

    /// The directory now: a local tab's foreground process (exact, even in the background),
    /// else the last one reported or probed.
    var currentDirectory: String? { isLocal ? surface?.foregroundDirectory ?? pwd : pwd }

    /// Whether typing a shell command here reaches a shell: not in an editor tab, nor while a
    /// full-screen program (alternate screen: vim, htop, Claude Code) runs.
    var acceptsShellCommands: Bool {
        if tmuxWindow != nil { return tmuxActive?.acceptsShellCommands ?? false }
        return isRunning && editingFile == nil && surface?.isAlternateScreen != true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// The name the user gave this tab (§13 标签改名): it stays whatever runs here.
    private(set) var givenName: String?

    /// nil: named by what runs in it again. In a tmux session the window has the name.
    func rename(_ name: String?) {
        givenName = name.flatMap(SavedTab.cleanedName)
        if let t = tmuxWindow { t.controller.rename(t.window, givenName) }
        if isOnServer, keptBy != Machines.mac { ServerPrograms.shared.rename(id, to: givenName, on: keptBy) }
        onChange?()
    }
    /// The name it had before, or that its tmux window has.
    func takeName(_ name: String?) { givenName = name }

    var tabTitle: String {
        givenName ?? fixedTitle ?? terminalTitle.map(ShellTitle.inConsole).flatMap { $0.isEmpty || (isLocal && localName != nil && ShellTitle.isOnlyPlace($0)) ? nil : $0 } ?? tmuxWindowName.flatMap { $0.isEmpty ? nil : $0 } ?? localName ?? displayName
    }

    /// Its name where it stands alone: without the spinner a program draws in it, and without
    /// the host, except when that is all there is.
    var plainTitle: String {
        if let name = givenName ?? (isOnce ? fixedTitle : nil) { return name }
        let n = AgentTabs.name(host: displayName, title: tabTitle), host = displayName + " · "
        return n.hasPrefix(host) ? String(n.dropFirst(host.count)) : n
    }

    /// What tells a tab of this Mac from the others: the program that runs in it, or the
    /// folder its shell is in (§13 界面外观收拾). Its directory, for the tab's tooltip.
    private(set) var localName: String?
    private(set) var localDirectory: String?
    private var titledAt: Date?
    private var lastForeground: Int32?

    /// Every second from the window, and when a command ends or the directory changes: two
    /// looks into the process table.
    func nameTick() {
        guard isLocal, !isTmux, tmuxWindow == nil, editingFile == nil, ended == nil, let s = surface else { return }
        let dir = s.foregroundDirectory ?? localDirectory
        var name = dir.map(Self.folderName)
        // Seen twice: a loop in the shell, or a quick command, does not make the name flicker.
        let p = s.foregroundProcess
        if let p, p.pid == lastForeground, !CommandWatch.isShell(p.name) { name = WorkActivity.effective(command: p.name, args: p.args) }
        lastForeground = p?.pid
        guard name != localName || dir != localDirectory else { return }
        localName = name
        localDirectory = dir
        onChange?()
    }

    static func shortPath(_ path: String) -> String {
        let home = DemoMode.home ?? NSHomeDirectory()
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
    private static func folderName(_ path: String) -> String { RemotePathName.of(shortPath(path)) }

    /// "tmux：main" for a tab of an attached session.
    var tmuxLabel: String? { tmuxWindow.map { L("tmux：\($0.controller.sessionName)") } }

    /// A live terminal whose ssh has not exited (closing it would cut the session).
    var isRunning: Bool { tmuxWindow != nil ? !tmuxPanes.isEmpty : surface != nil && ended == nil }

    /// This Mac's shell, waiting for a command: nothing is lost with it.
    var isAtPrompt: Bool { isLocal && !isTmux && surface?.atShellPrompt == true }

    var isConnected: Bool? {
        if ended != nil { return false }
        switch connectionState {
        case .ready: return true
        case .disconnected, .failed: return false
        case .idle, .authenticating: return nil
        }
    }

    /// Whether the session is there; from this Mac nothing else may get to its machine (§23.11).
    var isLive: Bool? { isShownByKeeper && ended == nil ? true : isConnected }

    var stateText: String {
        if isLocal { return ended == nil ? L("本机终端") : L("已结束") }
        if let ended { return ended == .clean ? L("已结束") : L("已断开") }
        if tmuxWindow?.controller.state == .lost { return L("已断开") }
        if isShownByKeeper { return L("已连接") }
        switch connectionState {
        case .idle: return L("空闲")
        case .authenticating: return L("连接中…")
        case .ready: return L("已连接")
        case .disconnected: return L("已断开")
        case .failed: return L("连不上")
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
        keyHint.translatesAutoresizingMaskIntoConstraints = false
        keyHint.isHidden = true
        v.addSubview(keyHint)
        NSLayoutConstraint.activate([
            keyHint.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            keyHint.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            keyHint.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        keyHint.onClose = { [weak self] in self?.hideKeyHint() }
        transferHint.translatesAutoresizingMaskIntoConstraints = false
        transferHint.isHidden = true
        v.addSubview(transferHint)
        NSLayoutConstraint.activate([
            transferHint.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            transferHint.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            transferHint.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        transferHint.onClose = { [weak self] in
            self?.transferHintClosed = true
            self?.hideTransferHint()
        }
        keyHint.onGo = { [weak self] in
            guard let self, let wc = self.view.window?.windowController as? MainWindowController else { return }
            wc.keyLogin(for: self)
        }
        keyHint.onNeverAgain = { [weak self] in
            guard let self, let t = self.target else { return }
            KeyLoginFlow.neverHint(t)
            self.hideKeyHint()
        }
        search.install(in: v)
        gutter.translatesAutoresizingMaskIntoConstraints = false
        // Under the strips along the bottom: it covered their first words.
        v.addSubview(gutter, positioned: .below, relativeTo: bar)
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
        gutter.onCommand = { [weak self] row in self?.selectOutput(ofCommandAt: row) }
        commandBar.onClick = { [weak self] row in self?.goToCommand(row) }
        commandBar.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(commandBar)
        let bh = commandBar.heightAnchor.constraint(equalToConstant: 20)
        commandBarHeight = bh
        NSLayoutConstraint.activate([
            commandBar.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            commandBar.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            commandBar.topAnchor.constraint(equalTo: v.topAnchor),
            bh,
        ])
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
        bar.onReconnect = { [weak self] in
            guard let self else { return }
            if isHandedAway { return Linked.shared.hand(self, to: Machines.mac, in: view.window) }
            if isUnpaired, let t = carrier, let w = view.window { PageJoin.again(t, in: w) } else { reconnect() }
        }
        bar.onDirect = { [weak self] in
            guard let self else { return }
            // The one that keeps it is away: another one has it from now on (§23.14 换手).
            if let to = taker { taker = nil; return Linked.shared.hand(self, to: to, in: view.window) }
            isDirect = true
            reconnect()
        }
        bar.onClose = { [weak self] in self?.onCloseTab?() }
        if tmuxWindow != nil {
            // The panes' views live here, placed by tmux's layout (§15.10).
            tmuxArea.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(tmuxArea, positioned: .below, relativeTo: bar)
            NSLayoutConstraint.activate([
                tmuxArea.leadingAnchor.constraint(equalTo: v.leadingAnchor),
                tmuxArea.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                tmuxArea.topAnchor.constraint(equalTo: v.topAnchor),
                tmuxArea.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            ])
            tmuxArea.onLayout = { [weak self] in self?.tmuxPlacePanes() }
            tmuxArea.onDrag = { [weak self] pane, vertical, cells in
                self?.tmuxWindow?.controller.resizePane(pane, vertical ? .right : .down, cells)
            }
            gutter.isHidden = true
        }
    }

    // MARK: In no window (technical-design.md §22.5)

    /// The size the device has for this tab: opened there, it is in none of the Mac's windows,
    /// and shown (`view.isHidden`) while a device looks at it. nil: a tab of a window.
    var deviceGrid: TerminalGrid? {
        didSet {
            surface?.fixedGrid = deviceGrid
            if (oldValue == nil) != (deviceGrid == nil) { watchForTransfers() }
        }
    }
    var isLoose: Bool { deviceGrid != nil }
    /// Opened by a device for one command about a repository (§22.12).
    var isOnce = false

    /// ZMODEM, and a shell without rz / sz (§6.6). The files are chosen in this tab's window.
    private func watchForTransfers() {
        surface?.watchOutput(isLoose ? nil : TerminalTransfers.watch(for: WeakTab(self), remote: target != nil))
    }

    // MARK: Lifecycle

    func start() {
        _ = view
        if tmuxWindow != nil { startTmuxWindow(); return }
        if tmuxPaneOf != nil { startTmuxPane(); return }
        let kept = kept
        self.kept = nil
        guard let target else {
            if let kept { adoptTerminal(kept.tab, kept.held) } else { startTerminal() }
            return
        }
        let registry = AppContext.shared.registry!
        registry.tabOpened(target)
        let conn = registry.connection(for: target)
        connection = conn
        observerID = conn.observe { [weak self, target] s in
            appLog.info("connection \(target.value, privacy: .public): \(String(describing: s), privacy: .public)")
            // The session list shows whether a container runs (§5.11).
            if target.isContainer, s == .ready || s == .disconnected { AppContext.shared.refreshContainers() }
            self?.connectionState = s
            if s == .ready { AgentService.shared.shareConnections() }       // the address it took
            if s == .ready, let me = self, me.surface != nil, me.ended == nil { me.nowConnected() }
            self?.onChange?()
        }
        if let kept {
            // Connected as before: no address to choose, no container to look at.
            _ = newStart()
            summary = target.isContainer ? AppContext.shared.container(named: target.value)?.summary ?? L("容器") : target.page?.short
            if target.isSSH { showSummary(of: target) }
            adoptTerminal(kept.tab, kept.held)
            return
        }
        if target.isContainer {
            // Container (§5.11): the image in the tab's tooltip; note whether carTerm starts it.
            summary = AppContext.shared.container(named: target.value)?.summary ?? L("容器")
            let n = newStart()
            Task { [weak self, target] in
                await AppContext.shared.noteContainerStart(target)
                guard let self, self.isCurrent(n) else { return }
                self.startTerminal()
            }
            return
        }
        let n = newStart()
        takeKeeper()
        chooseRoute { [weak self, target] in
            guard let self, self.isCurrent(n) else { return }
            // After the route: the tab's tooltip shows the address actually used (§5.12).
            self.showSummary(of: target)
            self.startTerminal()
        }
    }

    private func showSummary(of target: SSHTarget) {
        if let p = target.page { summary = p.short; onChange?(); return }
        Task { [weak self] in
            let s = await AppContext.shared.registry.effectiveConfig(for: target)?.summary
            self?.summary = s
            self?.onChange?()
        }
    }

    /// Reclaiming this local terminal from another carTerm that took it over (§25.5).
    private var reattachesLocal = false
    /// Who is to keep what is started now; what is kept already stays where it is.
    private func takeKeeper() {
        if isTaken {
            if isLocal { reattachesLocal = true } else { isOnServer = true }
            isTaken = false
        }
        guard !isOnServer, let target else { return }
        var s = AppContext.shared.settings.hostSettings(for: target.value)
        s.remoteCommand = remoteCommandOverride ?? s.launchCommand
        // A file only shown does not come back in the next run: nothing to keep.
        let new = isDirect || editingReadOnly || !TerminalLaunch.canBeKept(target, s) ? nil : Hub.shared.keeper(for: target)
        if new != keeper { keeper = new }
    }
    /// Counted as one of that machine's tabs as well, whose connection it uses.
    private var keeperCounted: SSHTarget?
    private func countKeeper(_ t: SSHTarget?) {
        guard t != keeperCounted, let registry = AppContext.shared.registry else { return }
        if let old = keeperCounted { registry.tabClosed(old) }
        if let t { registry.tabOpened(t) }
        keeperCounted = t
    }

    /// Which of the host's addresses this connection takes (§5.12), then `go`. Only when the
    /// host has alternates and no master is up yet (another tab already chose one).
    private func chooseRoute(then go: @escaping () -> Void) {
        guard let keeper else { return chooseOwnRoute(then: go) }
        Task {
            // Without asking, if that can be; else its ssh asks in the terminal.
            _ = await Hub.reach(keeper)
            // As it is now, not as it was some seconds ago: else nobody would log in there.
            if connection?.state == .ready { _ = await connection?.checkOnce() }
            chooseOwnRoute(then: go)
        }
    }
    private func chooseOwnRoute(then go: @escaping () -> Void) {
        guard let target, let route, target.isSSH else { go(); return }
        let alternates = HostAddress.parseList(AppContext.shared.settings.hostSettings(for: target.value).alternates.joined(separator: " ")).addresses
        guard !alternates.isEmpty, connection?.state != .ready else { go(); return }
        Task {
            if await route.choose(alternates, config: { await AppContext.shared.registry.effectiveConfig(for: target) }) {
                appLog.info("route \(target.value, privacy: .public): \(route.list[route.index].description, privacy: .public) (\(route.inOrder ? "in order" : "probed", privacy: .public); candidates \(route.list.map(\.description).joined(separator: " "), privacy: .public))")
            }
            go()
        }
    }

    /// Through a jump host, the address could not be reached: the next one (§5.12). ssh's
    /// last words reach the screen just after it ends, so they are read a moment later.
    private func tryNextRoute(_ status: Int32?) {
        guard let route, let target, route.hasNext(after: status) else { return }
        let attempt = route.index, n = starts
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isCurrent(n), route.index == attempt, !route.isSettled, self.ended != nil else { return }
                let screen = self.recentOutput.text
                guard route.goOn(after: screen) else {
                    appLog.info("route \(target.value, privacy: .public): ended, not a network failure; staying (“\(screen.trimmingCharacters(in: .whitespacesAndNewlines).suffix(160), privacy: .public)”)")
                    return
                }
                appLog.info("route \(target.value, privacy: .public): \(route.list[attempt].description, privacy: .public) unreachable, trying \(route.list[route.index].description, privacy: .public)")
                if self.holdsKeyboard { self.wantKeyboard() }
                self.tearDownSurface()
                self.startTerminal()
                self.showSummary(of: target)
            }
        }
    }

    /// `logins`: the kept passwords this connection may need (§5.4), looked up first where
    /// there are any at all.
    private func startTerminal(_ logins: [Askpass.Login]? = nil) {
        if surface != nil { tearDownSurface() }
        recentOutput.clear()
        guard let target else { startLocalTerminal(); return }
        guard let connection else { return }
        if logins == nil, !target.isContainer, !AppContext.shared.passwords.names().isEmpty {
            let n = starts
            Task { [weak self] in
                var found: [Askpass.Login] = []
                for t in [target, self?.keeper].compactMap(\.self) where t.isSSH { found += await AppContext.shared.keptLogins(for: t) }
                if let self, self.isCurrent(n) { self.startTerminal(found) }
            }
            return
        }
        var settings = AppContext.shared.settings.hostSettings(for: target.value)
        if let remoteCommandOverride { settings.remoteCommand = remoteCommandOverride } else { settings.remoteCommand = settings.launchCommand }
        // Without ssh there is only its service: that has every tab, tmux too (§23.13).
        if target.page != nil { settings.remoteCommand = remoteCommandOverride == nil && startDirectory != nil ? nil : settings.remoteCommand.map(TmuxLaunch.plain) }
        settings.remoteCommand = claimTmux(settings.remoteCommand)
        // A new login after the tab changed hands begins where the shell was (§23.14).
        if let d = resumeDirectory, settings.remoteCommand == nil, target.page == nil { settings.remoteCommand = ShellStart.command(in: d, container: false) }
        resumeDirectory = nil
        let own = target.page != nil || Hub.shared.isJoined(target) && !editingReadOnly && TerminalLaunch.canBeKept(target, settings)
        // Or only its small program holds the terminal: "断线后程序继续运行".
        let kept = own || settings.keepsPrograms && !editingReadOnly && !isOnce && TerminalLaunch.canBeKept(target, settings)
        isKeptThere = own
        isShownByKeeper = false
        countKeeper(keeper)
        launchCommand = settings.remoteCommand
        tmuxFailure = nil
        remoteTTY = nil
        remoteTTYAsked = 0
        let statusFile = TerminalLaunch.newExitStatusFile()
        exitStatusFile = statusFile
        var launch = TerminalLaunch(target: target, controlPath: AppContext.shared.controlPath,
                                    settings: settings, exitStatusFile: statusFile, sessionMarker: sessionMarker, kept: kept, again: isOnServer, by: keeper, there: keeper.map { HubLogins.shared.name(of: target.value, on: $0) }, loggedIn: connection.state == .ready, folder: startDirectory)
        launch.environment.merge(Askpass.environment(for: logins ?? [], answered: TerminalLaunch.answeredFile(beside: statusFile), store: AppContext.shared.passwords,
                                                     program: Bundle.main.executablePath ?? CommandLine.arguments[0])) { $1 }
        appLog.info("connect \(target.value, privacy: .public): \(launch.command, privacy: .public)")
        guard let s = TerminalEngine.shared.makeSurface(command: launch.command, environment: launch.environment, grid: deviceGrid, id: id,
                                                        onServer: isOnServer || kept || keeper != nil) else {
            showBar(message: L("无法创建终端"))
            return
        }
        attach(s)
        connection.send(.terminalStarted)
        onChange?()
    }

    /// This Mac's login shell (libghostty runs it when no command is given).
    private func startLocalTerminal() {
        if reattachesLocal {
            reattachesLocal = false
            if let t = TerminalEngine.shared.adoptSurface(.init(inService: id, takesOver: true), grid: deviceGrid) {
                attach(t.surface)
                onChange?()
                return
            }
        }
        // remoteCommandOverride is the editor command for local editor tabs. A local shell
        // opened "here" is just the login shell started in that directory.
        // Demo mode (§9.7): a shell with nothing of the author's configuration.
        launchCommand = claimTmux(remoteCommandOverride ?? AppContext.shared.startCommand(on: nil))
        tmuxFailure = nil
        guard let s = TerminalEngine.shared.makeSurface(command: launchCommand ?? DemoMode.localShellCommand,
                                                        environment: AgentService.shared.environment(tab: id.uuidString.lowercased()),
                                                        workingDirectory: startDirectory ?? DemoMode.home, grid: deviceGrid, id: id) else {
            showBar(message: L("无法创建终端"))
            return
        }
        attach(s)
        onChange?()
    }

    private func attach(_ s: TerminalSurface) {
        // Read before the bar goes: its button may be what holds the keyboard.
        let keyboard = takesKeyboard
        keyboardPending = false
        surface = s
        ended = nil
        // A server's terminal: Finder files and images go up first (§6.4).
        if target != nil { s.onUpload = { [weak self, weak s] u in self?.uploadIntoTerminal(u, s) ?? false } }
        // The host's master is up already: this one joins it at once.
        if target != nil, connectionState == .ready { nowConnected() }
        bar.isHidden = true

        let tv = s.view
        tv.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tv, positioned: .below, relativeTo: bar)
        let lead = tv.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4 + (gutterOn ? LineGutterView.width : 0))
        terminalLeading = lead
        let bottom = tv.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -stripHeight)
        terminalBottom = bottom
        NSLayoutConstraint.activate([lead, tv.trailingAnchor.constraint(equalTo: view.trailingAnchor), tv.topAnchor.constraint(equalTo: view.topAnchor, constant: 2), bottom])
        if !isTmux, editingFile == nil { watchForTmux(s) }
        watchForTransfers()
        s.isHidden = view.isHidden
        // Over the terminal's text and the column's edge, under everything else.
        segments.translatesAutoresizingMaskIntoConstraints = false
        let below = [tv, gutter].max { (view.subviews.firstIndex(of: $0) ?? 0) < (view.subviews.firstIndex(of: $1) ?? 0) }
        view.addSubview(segments, positioned: .above, relativeTo: below)
        NSLayoutConstraint.activate([
            segments.leadingAnchor.constraint(equalTo: tv.leadingAnchor, constant: TerminalConfig.padding.left - SegmentView.textLeft),
            segments.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            segments.topAnchor.constraint(equalTo: view.topAnchor),
            segments.bottomAnchor.constraint(equalTo: tv.bottomAnchor),
        ])
        // Overlays stay above the terminal.
        view.addSubview(dim, positioned: .above, relativeTo: segments)
        view.addSubview(followMark, positioned: .above, relativeTo: dim)
        scrollBar.install(in: view, over: tv)
        scrollBar.onScroll = { [weak s] in s?.runBindingAction("scroll_to_row:\($0)") }
        search.attach(s)
        attachTriggers(s)
        // Return pressed: the window probes the directory shortly after (§7.1 按需查询).
        let me = WeakSession(self)
        s.onCommandTyped = { [weak self, weak s] text, row, marks in
            guard let self, let s else { return }
            let rows = s.rowMetrics.rows
            self.stamps.commandTyped(text, row: row + max(0, (s.position?.total ?? rows) - rows), promptRows: marks.promptRows, prompt: marks.prompt)
        }
        s.onReturnKey = { DispatchQueue.main.async { MainActor.assumeIsolated { me.value?.returnPressed() } } }
        // A tmux pane does not take the keyboard just by appearing: its tab decides (a pane
        // created in a tab in the background, or while the user types elsewhere, would
        // otherwise pull the view to itself).
        if keyboard, tmuxPaneOf == nil { s.focus() }

        eventsTask = Task { [weak self] in
            for await event in s.events {
                self?.handle(event)
            }
        }
    }

    /// Its session has ended, and another can take its place.
    var canReconnect: Bool { ended != nil || tmuxWindow?.controller.state == .lost }

    func reconnect() {
        if let t = tmuxWindow { t.controller.reconnect(); return }
        if holdsKeyboard { wantKeyboard() }
        let n = newStart()
        tearDownSurface()
        takeKeeper()
        // A new connection may take another of the host's addresses (§5.12).
        chooseRoute { [weak self] in
            guard let self, self.isCurrent(n) else { return }
            self.startTerminal()
        }
    }

    /// Counts starts: choosing a route takes a moment, the bar is still there meanwhile, and
    /// a second reconnect (Return twice, or the automatic one beside the user's) must not
    /// end as two terminals in one tab, the first left running underneath.
    private var starts = 0
    private func newStart() -> Int { starts += 1; return starts }
    private func isCurrent(_ n: Int) -> Bool { n == starts && !isClosed }

    /// True when this tab is kept by another service and can be removed from this window without
    /// ending the remote session (§25.1). Local Mac tabs and tmux windows are excluded.
    var canDetachFromWindow: Bool {
        !Hub.shared.isAlone && isOnServer && keptBy != Machines.mac && tmuxWindow == nil && editingFile == nil && !isTaken
    }

    /// Removes this server-kept tab from the Mac window without ending the remote session, and
    /// clears its Mac-exclusive size lock so phones and browsers can resize it (§25.1).
    func detachFromWindow() {
        guard canDetachFromWindow else { return }
        let keeperHost = keptBy, tabID = id
        isOnServer = false
        closeSession(byUser: false)
        ServerPrograms.shared.loosen(tabID, on: keeperHost)
    }

    /// Ends the session for good (tab closing). `byUser`: also what a server keeps (§23.7)
    /// when carTerm is just being quit.
    func closeSession(byUser: Bool = false) {
        isClosed = true
        styleObservers.forEach(NotificationCenter.default.removeObserver)
        styleObservers = []
        // One that only shows a file does not come back with the others. One taken over by another
        // client (`isTaken`) is never ended when this stub closes (§25.1).
        if isOnServer, !isTaken, byUser || editingReadOnly || !ServerPrograms.shared.isQuitting, let carrier {
            ServerPrograms.shared.end(id, on: carrier.value)
            // Where the machine's own program holds the terminal for whoever keeps the tab
            // (§23.14), that is told as well: the program there would go on for nobody.
            if let target, target != carrier, AppContext.shared.settings.hostSettings(for: target.value).keepsPrograms { ServerPrograms.shared.end(id, on: target.value) }
        }
        countKeeper(nil)
        for c in tmuxPanes.values {
            c.closeSession()
            c.view.removeFromSuperview()
            c.removeFromParent()
        }
        tmuxPanes = [:]
        tearDownSurface()
        Self.tmuxClaims = Self.tmuxClaims.filter { $0.value != id }
        if let id = observerID { connection?.removeObserver(id) }
        observerID = nil
        // A tmux window's tab holds no connection of its own: the gateway tab counts.
        if isTmux { connection = nil; return }
        if connection != nil, let target, AppContext.shared.registry.tabClosed(target) == 0 {
            AppContext.shared.containerTabsClosed(target)
        }
        connection = nil
    }

    // MARK: Triggers (§17)

    private var triggerRunner: TriggerRunner?
    private var styleObservers: [NSObjectProtocol] = []
    /// The palette of this host's profile, where it has colours of its own (§18.2).
    private var ownPalette: Palette?
    /// Lines this terminal's triggers did not see: too many were waiting (最近触发).
    var triggerDropped: Int { (triggerRunner?.dropped ?? 0) + tmuxPanes.values.reduce(0) { $0 + $1.triggerDropped } }
    #if DEBUG
    var triggerBacklogForTests: Int { triggerRunner?.waitingForTests ?? 0 }
    #endif

    /// The terminal's lines go to a runner of its own; what fires comes back here. Then the
    /// host's profile is put on the terminal, and again whenever something it rests on changes.
    private func attachTriggers(_ s: TerminalSurface) {
        let me = WeakTab(self)
        let runner = TriggerRunner(triggers: AppContext.shared.style(for: target).triggers, onFiring: { firings in
            DispatchQueue.main.async { MainActor.assumeIsolated { me.tab?.triggersFired(firings) } }
        }, onSlow: { t in
            DispatchQueue.main.async { MainActor.assumeIsolated { TriggerLog.shared.slow(t.id, highlight: false) } }
        })
        triggerRunner = runner
        let recent = recentOutput
        s.onOutputLines = { lines, unfinished in
            runner.submit(lines: lines, unfinished: unfinished)
            recent.add(lines)
        }
        // Until the host is connected the lines come whether or not a trigger wants them:
        // what a login printed decides the hint (§5.4), the next address (§5.12) and whether
        // a reconnect is tried again (§5.3). Without this they came only to users with a
        // notifying trigger, and for everyone else those three read nothing.
        s.alwaysOutputLines = target != nil && tmuxPaneOf == nil && connectionState != .ready
        if styleObservers.isEmpty {
            for name in [AppContext.triggersDidChange, AppContext.profilesDidChange, AppContext.preferencesDidChange, Palette.didChange] {
                styleObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { me.tab?.applyStyle() }
                })
            }
        }
        applyStyle()
        if textSizeChange != 0 { s.setFontSize(configuredTextSize + textSizeChange) }
    }

    /// How much ⌘+ and ⌘− have changed the size of the text here. A terminal that takes the
    /// place of this one (a reconnect) or is opened from it starts with the same (§13 字号).
    private var textSizeChange = 0.0
    private var configuredTextSize: Double {
        AppContext.shared.style(for: target).config?.fontSize ?? AppContext.shared.settings.preferences.fontSize
    }
    private func noteTextSize() { if let s = surface { textSizeChange = s.fontSize - configuredTextSize } }

    func takeTextSize(of other: SessionViewController?) {
        guard let other else { return }
        let o = other.tmuxActive ?? other
        o.noteTextSize()
        textSizeChange = o.textSizeChange
    }

    /// Puts the host's profile on this terminal: its colours and font, the colours of what
    /// carTerm draws around it, the output colouring's palette, and its triggers (§18.2).
    private func applyStyle() {
        let style = AppContext.shared.style(for: target)
        commandBar.fontFamily = style.config?.fontFamily ?? AppContext.shared.settings.preferences.fontFamily ?? TerminalConfig.defaultFontFamily
        if let s = surface {
            TerminalEngine.shared.setConfig(style.config, for: s)
            s.outputStyle = style.output
        }
        triggerRunner?.update(style.triggers)
        let own = style.palette
        guard own?.terminalBackground != ownPalette?.terminalBackground || (own == nil) != (ownPalette == nil) else { return }
        ownPalette = own
        (view as? SolidView)?.color = { own?.terminalBackground ?? $0.terminalBackground }
        gutter.palette = own
        scrollBar.palette = own
        segments.palette = own
        commandBar.palette = own
        dim.layer?.backgroundColor = (own ?? Palette.current).terminalBackground.withAlphaComponent(0.35).cgColor
    }

    private func triggersFired(_ firings: [TriggerFiring]) {
        let place = tabTitle == displayName ? displayName : "\(displayName) · \(tabTitle)"
        for f in firings {
            TriggerLog.shared.fired(f, in: place)
            if f.markTab { markAttention() }
            if f.bell { NSSound.beep() }
            if let r = f.run { Scripts.shared.run("script." + r, tab: id, text: f.line) }
            if let n = f.notify, n == .always || !isSeen {
                markAttention()
                let more = f.alsoMatched > 0 ? L("（另有 \(f.alsoMatched) 次）") : ""
                NotificationPresenter.shared.post(title: f.name.isEmpty ? place : "\(place) · \(f.name)", body: f.line + more, session: id)
            }
        }
    }

    private func tearDownSurface() {
        triggerRunner = nil
        eventsTask?.cancel()
        eventsTask = nil
        if let s = surface {
            noteTextSize()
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
        inFront = nil
        exitStatusFile.map(TerminalLaunch.removeFiles(of:))
        exitStatusFile = nil
        statusBoard = ProgramStatusBoard()
    }

    /// Shown/hidden as the selected tab changes; hidden terminals stop rendering.
    /// Shown with its tab (`focus`: this pane gets the keyboard).
    func setActive(_ active: Bool, focus wantsFocus: Bool = true) {
        let hadNotice = needsAttention || programStatus?.state == .done || programStatus?.state == .error
        if active && needsAttention { needsAttention = false; onChange?() }
        if active {
            statusBoard.seen()
            if hadNotice, isOnServer, keptBy != Machines.mac { ServerPrograms.shared.seen(id, on: keptBy) }
        }
        view.isHidden = !active
        if !active { keyboardPending = false }
        surface?.isHidden = !active
        for (id, c) in tmuxPanes { c.setActive(active && tmuxShows(id), focus: false) }
        if active && wantsFocus { focus() }
        if tmuxWindow != nil { tmuxPlacePanes() }
        // What was printed while it was away shows its times at once.
        if active { refreshGutter() }
    }

    /// The program in this tab asked for the mouse (it takes horizontal swipes, §13).
    var isMouseCaptured: Bool { (tmuxActive ?? self).surface?.isMouseCaptured ?? false }

    /// Shown beside the current tab while a swipe brings it in (§13), without the keyboard.
    func setSwipeVisible(_ on: Bool) {
        view.isHidden = !on
        surface?.isHidden = !on
        for (id, c) in tmuxPanes { c.setSwipeVisible(on && tmuxShows(id)) }
    }

    enum FollowMark { case hidden, followed, other }

    /// Split decorations: dim when another pane has the focus; the folder mark.
    func setSplitState(dimmed: Bool, mark: FollowMark) {
        if tmuxWindow != nil {
            // The tab's panes: all dimmed with the tab, else all but the active one.
            tmuxDimmed = dimmed
            for (id, c) in tmuxPanes { c.setSplitState(dimmed: dimmed || (tmuxPanes.count > 1 && id != tmuxPane), mark: .hidden) }
            return
        }
        dim.layer?.backgroundColor = (ownPalette ?? Palette.current).terminalBackground.withAlphaComponent(0.35).cgColor
        splitDimmed = dimmed
        dim.isHidden = !(dimmed || away != nil)
        followMark.isHidden = mark == .hidden
        let p = Palette.current
        let followed = mark == .followed
        followMark.image = NSImage(systemSymbolName: followed ? "folder.fill" : "folder", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        followMark.contentTintColor = followed ? p.accent : p.secondaryText
        followMark.layer?.backgroundColor = p.chrome.withAlphaComponent(followed ? 0.85 : 0.6).cgColor
        followMark.toolTip = followed ? L("文件面板跟随这个分屏") : L("让文件面板跟随这个分屏")
    }

    @objc private func followTapped() { onFollowTapped?() }

    func focus() {
        if !bar.isHidden {
            view.window?.makeFirstResponder(bar.reconnectButton)
        } else if let a = tmuxActive {
            a.focus()
        } else if let surface {
            surface.focus()
        } else {
            wantKeyboard()
        }
    }

    /// The keyboard is in this tab: its terminal, one of its panes, or its bar.
    private var holdsKeyboard: Bool {
        guard let r = view.window?.firstResponder as? NSView else { return false }
        return r.isDescendant(of: view)
    }
    /// Asked for the keyboard while there was no terminal to give it to (a tab just opened,
    /// one connecting again): its next terminal takes it, unless the user has moved the
    /// keyboard since (`keyboardWas`: what held it when asked).
    private var keyboardPending = false
    private weak var keyboardWas: NSResponder?
    private func wantKeyboard() {
        keyboardPending = true
        keyboardWas = view.window?.firstResponder
    }
    /// Nothing in the window holds the keyboard.
    private var keyboardFree: Bool {
        guard let w = view.window else { return false }
        guard let r = w.firstResponder as? NSView else { return true }
        return r.window !== w || r.isHiddenOrHasHiddenAncestor
    }
    /// Whether what this tab is about to show takes the keyboard. Being visible is not
    /// enough: every group shows a tab, and one that reconnects by itself, or whose program
    /// ends, must not pull the keyboard out of the pane the user types in (§13 键盘焦点).
    private var takesKeyboard: Bool {
        guard !view.isHidden else { return false }
        if holdsKeyboard { return true }
        guard keyboardPending, let w = view.window else { return false }
        return keyboardFree || w.firstResponder === keyboardWas
    }

    /// Types text into the live terminal, optionally pressing Return. Returns false if the
    /// session has ended.
    @discardableResult
    func typeInTerminal(_ text: String, pressReturn: Bool = true, focus: Bool = true) -> Bool {
        if tmuxWindow != nil { return tmuxActive?.typeInTerminal(text, pressReturn: pressReturn, focus: focus) ?? false }
        guard let surface, ended == nil else { return false }
        surface.typeText(text, pressReturn: pressReturn)
        if focus { surface.focus() }
        return true
    }

    func runBinding(_ action: String) { (tmuxActive ?? self).surface?.runBindingAction(action) }

    // MARK: For programs in local terminals (technical-design.md §14.7)

    /// The terminal's text: the last `lines` lines, its history included when the screen alone
    /// has fewer. A tmux window's tab reads its active pane.
    func recentText(lines: Int) -> String {
        guard let s = (tmuxActive ?? self).surface else { return "" }
        let screenOnly = s.isAlternateScreen || lines <= s.gridSize.rows
        return AgentTabs.tail(s.text(history: !screenOnly) ?? "", lines: lines)
    }

    /// What runs in a tab: the program, its command line where that is known, and whether it is
    /// the shell at its prompt. nil when it cannot be told.
    struct Program { var name: String; var args: [String] = []; var atPrompt: Bool; var directory: String? }

    func foregroundProgram() async -> Program? {
        if let pane = tmuxWindow != nil ? tmuxActive : nil { return await pane.foregroundProgram() }
        guard isRunning else { return nil }
        // tmux says which program a pane runs as it changes.
        if isTmux { return watch.current.map { Program(name: $0.command, atPrompt: $0.isShell) } }
        if isLocal {
            guard let s = surface, let p = s.foregroundProcess else { return nil }
            return Program(name: p.name, args: p.args, atPrompt: s.atShellPrompt)
        }
        guard isConnected == true, let target else { return nil }
        guard let found = await remoteProbe(target, runner: ImpatientRunner()).result, let command = found.command else { return nil }
        // A script's shell is not a shell at its prompt.
        return Program(name: command, args: found.args, atPrompt: CommandWatch.isShell(WorkActivity.effective(command: command, args: found.args)),
                       directory: found.path)
    }

    /// What a device asks about this tab goes on to the service of a machine without ssh, which has
    /// the terminal itself (§23.13); nil: no answer.
    private func passed(_ what: String, _ p: PastPlace = .init(), to page: ServicePage) async -> [String: JSONValue]? {
        var a: [String: JSONValue] = ["t": .string(what), "n": .number(0), "tab": .string(id.uuidString)]
        for (k, n) in [("before", p.before), ("after", p.after), ("seen", p.seen), ("have", p.have)] { a[k] = n.map { .number(Double($0)) } }
        if !p.not.isEmpty { a["not"] = .array(p.not.map { .string($0) }) }
        let i = page.at(["passed", String(decoding: (try? JSONEncoder().encode(a)) ?? Data(), as: UTF8.self)])
        let r = await TimedProcess.run(i.executable, i.arguments, timeout: 8)
        return r.status == 0 ? try? JSONDecoder().decode([String: JSONValue].self, from: Data(r.stdout.utf8)) : nil
    }

    /// What a device shows above this tab's full-screen program (§21.13). nil: the server did not
    /// answer.
    func past(_ p: PastPlace) async -> TabPast? {
        if let pane = tmuxWindow != nil ? tmuxActive : nil { return await pane.past(p) }
        guard isRunning else { return .nothing }
        guard let target else {
            if isTmux, let c = tmuxPID.flatMap({ TabPast.below($0, p) }) { return await TabPast.said(c, p) }
            guard !isTmux, let front = surface?.foregroundProcess?.pid else { return .nothing }
            return await TabPast.here(front, p)
        }
        guard isTmux || isConnected == true else { return nil }
        if let page = target.page { return await passed("past", p, to: page).map { .given($0) } }
        for _ in 0..<2 {
            let find = isTmux ? tmuxPID.map { "front \($0)" } : DirectoryProbe.script(marker: sessionMarker, tty: remoteTTY, purpose: .front(then: "front"))
            guard let find else { return .nothing }
            let ssh = SSHCommandLine.exec(target, controlPath: AppContext.shared.controlPath, command: p.put(in: TabPast.script(find: find)))
            let r = await TimedProcess.run(ssh.executable, ssh.arguments, timeout: 8)
            switch r.status {
            case DirectoryProbe.askedStatus where !isTmux: guard await hearsTTY() else { return .nothing }
            case DirectoryProbe.wrongTerminalStatus where !isTmux && remoteTTY != nil: remoteTTY = nil
            default: return TabPast.there(r.status, r.stdout, timedOut: r.timedOut)
            }
        }
        return nil
    }

    // MARK: Leaving tmux from a phone (technical-design.md §21.11)

    /// A tab of this Mac, or a tmux window's.
    var showsTmuxHere: Bool { tmuxWindow != nil ? tmuxWindow?.controller.state == .attached : isRunning && surface?.tmuxClient != nil }
    /// The full-screen program of such a tab shows running text (§21.4).
    var showsTextHere: Bool {
        if isTmux { return watch.current.map { RunningText.isWritten(by: $0.command) } ?? false }
        return seemsToRunAgent || liveSurface?.foregroundProcess.map { RunningText.isWritten(by: $0.name, args: $0.args) } == true
    }
    /// A host's tab: asks the host what is in front there. nil: no answer.
    func inFrontThere() async -> (tmux: Bool, text: Bool)? {
        guard isConnected == true, let target, let r = await remoteProbe(target, runner: ImpatientRunner()).result else { return nil }
        return (r.isInTmux, r.command.map { RunningText.isWritten(by: $0, args: r.args) } ?? false)
    }

    /// Ends this terminal's tmux client, and no other; the session goes on.
    func leaveTmux() async {
        if let w = tmuxWindow { return w.controller.detach() }
        if isLocal {
            guard let c = surface?.tmuxClient else { return }
            _ = await TimedProcess.run(c.executable, TmuxClientPanes.detach(client: c.args, tty: c.tty), timeout: 3)
        } else if let page = target?.page {
            _ = await passed("detach", to: page)
        } else if isConnected == true, let target {
            let script = DirectoryProbe.script(marker: sessionMarker, tty: remoteTTY, purpose: .leaveTmux)
            _ = await ImpatientRunner().run(SSHCommandLine.exec(target, controlPath: AppContext.shared.controlPath, command: SSHCommandLine.shCommand(script)))
        }
    }

    /// One run of the directory probe over the host's connection. On a Mac server the first
    /// one only finds out which terminal is this tab's (§7.7), and it is run again.
    private func remoteProbe(_ target: SSHTarget, sampleDir: String? = nil,
                             runner: any SSHRunner = ProcessSSHRunner()) async -> DirectoryProbe.Answer {
        if saysWhatIsInFront { return DirectoryProbe.Answer(inFront) }
        func run() async -> DirectoryProbe.Answer {
            await DirectoryProbe.probe(target: target, controlPath: AppContext.shared.controlPath, marker: sessionMarker,
                                       tty: remoteTTY, sampleDir: sampleDir, runner: runner)
        }
        var a = await run()
        if a.wrongTerminal { remoteTTY = nil }
        guard a.asked, await hearsTTY() else { return a }
        let sample = a.sample
        a = await run()
        if a.sample == nil { a.sample = sample }
        return a
    }

    /// The mark that a Mac server was asked for comes back through this tab's own output.
    private func hearsTTY() async -> Bool {
        guard remoteTTYAsked < 3 else { return false }
        remoteTTYAsked += 1
        for _ in 0..<10 where remoteTTY == nil { try? await Task.sleep(for: .milliseconds(50)) }
        return remoteTTY != nil
    }

    /// For a probe somebody waits for.
    private struct ImpatientRunner: SSHRunner {
        func run(_ arguments: [String]) async -> SSHRunResult { await run(Invocation(SSHCommandLine.sshPath, arguments)) }
        func run(_ inv: Invocation) async -> SSHRunResult {
            let r = await TimedProcess.run(inv.executable, inv.arguments, timeout: 3)
            return SSHRunResult(status: r.status, stdout: r.stdout, stderr: r.stderr)
        }
    }

    /// The terminal itself (a tmux window's tab: its active pane's).
    var liveSurface: TerminalSurface? { (tmuxActive ?? self).surface }

    /// The last non-empty lines on screen (what ssh said when it could not connect, a prompt).
    func lastScreenLines(_ n: Int) -> [String] {
        guard let surface else { return [] }
        let rows = surface.rowMetrics.rows
        return Array((0..<rows).map { surface.visibleRow($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(n))
    }

    #if DEBUG
    var scrollTotalForTests: Int { scroll?.total ?? 0 }
    var tmuxPaneSizeForTests: String { (tmuxActive ?? self).tmuxPaneSize.map { "\($0.cols)x\($0.rows)" } ?? "-" }
    var tmuxDividersForTests: [NSRect] { tmuxArea.dividerFramesForTests }
    var tmuxDividerViewsForTests: [TmuxDividerView] { tmuxArea.dividersForTests }
    var barMessageForTests: String? { bar.isHidden ? nil : bar.message }
    func connectDirectlyForTests() { if !bar.directButton.isHidden { bar.directButton.performClick(nil) } }
    var directTitleForTests: String? { bar.isHidden || bar.directButton.isHidden ? nil : bar.directButton.title }
    var keyHintShownForTests: Bool { !keyHint.isHidden }
    var terminalHeightForTests: CGFloat { surface?.view.frame.height ?? 0 }
    var surfaceForTests: TerminalSurface? { (tmuxActive ?? self).surface }
    var lastProbeForTests: String? { lastProbe }
    var sessionMarkerForTests: String { sessionMarker }
    var remoteTTYForTests: String? { remoteTTY }
    #endif

    // MARK: Search menu items (responder chain: the terminal or this tab's search field)

    @objc func terminalFind(_ sender: Any?) { search.find() }
    @objc func terminalFindSelection(_ sender: Any?) { search.findSelection() }
    @objc func terminalFindNext(_ sender: Any?) { search.next() }
    @objc func terminalFindPrevious(_ sender: Any?) { search.previous() }

    // MARK: Picking without the mouse (§13 快速选取)

    @objc func quickPick(_ sender: Any?) {
        if let p = tmuxActive { p.quickPick(sender); return }
        guard let surface else { return }
        commandBar.show(nil, cellWidth: 0)
        // Where the prompt is, when the view is at the end.
        let atEnd = scroll.map { $0.offset + $0.length >= $0.total } ?? true
        QuickPick.start(on: surface, cursor: atEnd ? surface.cursorRow : nil, palette: ownPalette ?? Palette.current, ended: { [weak self] in self?.refreshGutter() }) { [weak self] p in
            guard let self else { return false }
            switch p.kind {
            case .url: openURL(p.text)
            // A port on the server itself: like the address with http:// before it.
            case .address where p.text.contains(":"): openURL("http://" + p.text)
            case .path: Task { await self.openPath([.path(candidates: [p.text], line: p.line, column: p.column)], at: p.spans.first.map { ($0.row, $0.column) }) }
            default: return false
            }
            return true
        }
    }

    @objc func copyLastOutput(_ sender: Any?) {
        guard let surface = (tmuxActive ?? self).surface else { return }
        QuickPick.copyLastOutput(of: surface, ownPalette ?? Palette.current)
    }

    /// Zero-install follow: ask the server for this tab's directory; report it only when it
    /// changed, so browsing elsewhere in the files panel is not undone every second. The same
    /// answer names the foreground program, for 最近 (§6.4 收藏与最近).
    func probeDirectory() { probe(follow: true) }

    /// Only the foreground program (the panel does not follow): for 最近.
    func probeActivity() { probe(follow: false) }

    private func probe(follow: Bool) {
        // A tmux window's tab is told by tmux (tmuxReport).
        guard editingFile == nil, !isTmux else { return }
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
        let sampleDir = pendingSampleDir
        pendingSampleDir = nil
        #if DEBUG
        Self.remoteProbesForTests += 1
        #endif
        Task { [weak self] in
            guard let both = await self?.remoteProbe(target, sampleDir: sampleDir), let self else { return }
            let r = both.result
            self.probing = false
            if let sample = both.sample { self.onServerSample?(target, sample) }
            if r?.path != self.lastProbeAnswer.path || r?.command != self.lastProbeAnswer.command {
                self.lastProbeAnswer = (r?.path, r?.command)
                self.lastProbeChange = .now
            }
            if let r {
                self.probeSawAgent = r.command.map { AgentPrograms.isOne($0, args: r.args) } ?? false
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

    /// Seconds a command must have run to be worth a notification.
    private static var longCommandThreshold: Double {
        #if DEBUG
        // Self-tests: a shorter wait, without touching the author's setting.
        let t = UserDefaults.standard.double(forKey: "selfTestLongSeconds")
        if t > 0 { return t }
        #endif
        return Double(AppContext.shared.settings.preferences.longCommandSeconds)
    }

    /// On the screen, whether or not the keyboard is there or another app in front.
    var isOnScreen: Bool { isLoose ? !view.isHidden : view.window.map { $0.isVisible && !$0.isMiniaturized } == true && !view.isHiddenOrHasHiddenAncestor }

    /// In front of the user: the active app's key window shows this tab.
    var isSeen: Bool {
        if isLoose { return !view.isHidden }
        // Main as well as key: a sheet on the window takes the keyboard, not the view.
        guard NSApp.isActive, let w = view.window, w.isKeyWindow || w.isMainWindow, !w.isMiniaturized else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    /// Every second from the window. Out of sight, a local tab's foreground program is sampled
    /// every 2 s (the process table costs nothing); a remote one once, to name what runs, and,
    /// without the shell's marks, again while a program runs, to see it end.
    func alertTick() {
        if tmuxWindow != nil { for c in tmuxPanes.values { c.alertTick() }; return }
        guard AppContext.shared.settings.preferences.notifyLongCommands, isRunning, editingFile == nil else {
            awaySince = nil; return
        }
        if isSeen { awaySince = nil; return }
        let now = Date()
        if awaySince == nil { awaySince = now; lastAwaySample = nil }
        // tmux pushes the foreground program as it changes: nothing to sample.
        if isTmux { if lastAwaySample == nil { lastAwaySample = now }; return }
        if let last = lastAwaySample {
            let interval: TimeInterval
            if isLocal || saysWhatIsInFront { interval = 2 }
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
            if first { noteEnd(r) } else { consider(r) }
            return
        }
        guard !awayProbing, isConnected == true, let target else { return }
        awayProbing = true
        Task { [weak self] in
            guard let answer = await self?.remoteProbe(target), let self else { return }
            self.awayProbing = false
            guard let r = answer.result else { return }
            let o = self.watch.sample(command: r.command, args: r.args, pid: r.pid)
            if first { self.noteEnd(o) } else { self.consider(o) }
        }
    }

    /// A run that samples saw end: worth a notification only without the shell's marks, out
    /// of sight, and for a run that was going when the user looked away.
    private func consider(_ outcome: CommandWatch.Outcome?) {
        noteEnd(outcome)
        guard case .finished(let program, let seconds, let exact)? = outcome, !sendsMarks,
              awaySince != nil, lastAwaySample != nil, !isSeen else { return }
        let p = AppContext.shared.settings.preferences
        guard p.notifyLongCommands, seconds >= Self.longCommandThreshold else { return }
        postFinished(program: program, exitCode: nil, seconds: seconds, exact: exact)
    }

    /// A program that was killed cannot take back what it said (§5.9): the shell in front again
    /// says it is gone, where the shell sends no marks.
    private func noteEnd(_ outcome: CommandWatch.Outcome?) {
        if outcome != nil, watch.current?.isShell == true { statusBoard.programEnded() }
    }

    private func postFinished(program: String?, exitCode: Int?, seconds: Double, exact: Bool) {
        markAttention()
        let body = CommandWatch.message(program: program, exitCode: exitCode, seconds: seconds, exact: exact)
        appLog.info("command finished out of sight in \(self.displayName, privacy: .public): \(body, privacy: .public)")
        NotificationPresenter.shared.post(title: tabTitle == displayName ? displayName : "\(displayName) · \(tabTitle)",
                                          body: body, session: id)
    }

    // MARK: ⌘-click (§13 ⌘ 点击路径)

    /// In a server's tab, a page on the server's own loopback goes through a forward to this
    /// Mac first (§5.7 ⌘ 点击服务器上的本机网址).
    private func openPage(_ u: URL) {
        guard let t = target, !t.isContainer, let port = LoopbackURL.remotePort(u.absoluteString) else { return Links.hand(over: u) }
        Task {
            switch await AppContext.shared.registry.forwards(for: t).localPort(reaching: port) {
            case .success(let local):
                if let u = LoopbackURL.throughLocal(u.absoluteString, port: local) { Links.hand(over: u) }
            case .failure(let f):
                let a = NSAlert()
                a.messageText = L("无法把服务器的端口 \(port) 转发到本机")
                a.informativeText = f.message
                if let w = view.window { a.beginSheetModal(for: w, completionHandler: nil) } else { a.runModal() }
            }
        }
    }

    private func openURL(_ s: String, on click: CommandClick? = nil) {
        Links.open(s, on: click, in: view.window) { [weak self] in self?.openPage($0) }
    }

    #if DEBUG
    func openURLForTests(_ s: String) { openURL(s) }
    #endif

    private func open(_ click: CommandClick) {
        let readings = TerminalLink.readings(rows: click.rows, index: click.index, column: click.column,
                                             columns: click.columns, reported: click.reported)
        if case .url(let s)? = readings.first { openURL(s) }
        else if !readings.isEmpty { Task { await openPath(readings, at: (click.screenRow, click.column)) } }
    }

    /// The first reading of the path that exists on this tab's host, relative to the shell's
    /// directory now (in tmux on this Mac: the directory of the pane at `cell`).
    private func openPath(_ links: [TerminalLink], at cell: (row: Int, column: Int)? = nil) async {
        guard let (p, _) = await locate(links, at: cell) else {
            if let m = ClickedPath.missing(links), isLocal || isConnected == true { HintBar.notFound(m, in: view) }
            return
        }
        appLog.info("cmd-click \(self.displayName, privacy: .public): \(p.path, privacy: .public)\(p.line.map { ":\($0)" } ?? "", privacy: .public)")
        HintBar.notFound(nil, in: view)
        onOpenPath?(p)
    }

    /// Where it is now, for the list of files on a device (§22.11): a server is asked each time.
    /// `first`: if it does not say, what was heard last will do.
    func placeNow(first: Bool) async -> String? {
        if let pane = tmuxWindow != nil ? tmuxActive : nil { return await pane.placeNow(first: first) }
        if let f = editingFile { return RemotePath.parent(f) }
        if isLocal { return await PageFiles.place(surface?.tmuxClient, currentDirectory) }
        guard !isTmux, let t = target, isConnected == true else { return currentDirectory }
        return await remoteProbe(t, runner: ImpatientRunner()).result?.path ?? (first ? currentDirectory : nil)
    }

    /// The file or folder a word in this terminal means, and where it is.
    func locate(_ links: [TerminalLink], at cell: (row: Int, column: Int)?) async -> (ClickedPath, FileBackend)? {
        let backend: FileBackend, bases: [String?]
        if isLocal {
            backend = LocalBackend()
            bases = await ClickedPath.localBases(surface?.tmuxClient, editingFile.map(RemotePath.parent) ?? currentDirectory, links, at: cell)
        } else {
            guard let t = target, isConnected == true else { return nil }
            backend = RemoteBackend(service: AppContext.shared.registry.sftp(for: t), controlPath: AppContext.shared.controlPath)
            // A remote shell may have moved since the last report: ask (one command over the master).
            if editingFile == nil, ClickedPath.isRelative(links), let r = await remoteProbe(t).result { bases = [r.path] }
            else { bases = [editingFile.map(RemotePath.parent) ?? currentDirectory] }
        }
        guard let p = await ClickedPath.find(links, in: backend, from: bases) else {
            appLog.info("cmd-click \(self.displayName, privacy: .public): nothing at \(ClickedPath.candidates(links).map(\.path).joined(separator: " | "), privacy: .public) (from \(bases.map { $0 ?? "?" }.joined(separator: " | "), privacy: .public))")
            return nil
        }
        return (p, backend)
    }

    var notFoundShownForTests: Bool { HintBar.notFoundBar(in: view) != nil }

    // MARK: Terminal events

    private func isNow(in p: String) {
        guard p != pwd else { return }
        pwd = p
        onPwdChanged?(p)
        nameTick()
    }

    private func handle(_ event: TerminalEvent) {
        switch event {
        case .titleChanged(let t):
            terminalTitle = t
            titledAt = Date()
            onChange?()
        case .pwdChanged(let p):
            // tmux sends an empty path for a new pane before its shell reports (S3).
            guard !p.isEmpty else { return }
            lastOSC7 = .now
            isNow(in: p)
        case .commandFinished(let code, let seconds):
            lastCommand = (code, seconds)
            refreshGutter()
            findTypedCommand()
            stamps.commandEnded(code: code, seconds: seconds)
            refreshGutter()
            // A program that named the tab and left without taking its name along. A shell
            // that names tabs has just done it again.
            if isLocal, let at = titledAt, case let ago = Date().timeIntervalSince(at), ago > 0.3, ago < seconds + 0.3 { terminalTitle = nil }
            nameTick()
            statusBoard.programEnded()
            onChange?()
            sendsMarks = true
            let program = watch.commandFinished(seconds: seconds)
            let p = AppContext.shared.settings.preferences
            if p.notifyLongCommands, seconds >= Self.longCommandThreshold, !isSeen {
                postFinished(program: program, exitCode: code, seconds: seconds, exact: true)
            }
        case .programStatus(let r):
            var b = statusBoard
            if let r { b.apply(r) } else { b = ProgramStatusBoard() }
            // In front of the user: finishing is no news there.
            if !view.isHidden { b.seen() }
            statusBoard = b
        case .childExited(let code):
            statusBoard.programEnded()
            // The reader thread is done: an open control stream ends here (§15.2).
            tmuxGateway?.close()
            // libghostty's exit code is always 0 on macOS (login(1)); use the wrapper's file.
            // A local shell has no wrapper, except `Taken` when another carTerm reclaimed it (§25.5).
            let takenLocal = isLocal && Int32(bitPattern: code) == ServerService.takenStatus
            let status = isLocal ? (takenLocal ? ServerService.takenStatus : 0) : exitStatusFile.flatMap(TerminalLaunch.consumeExitStatus(at:))
            let end = SessionEnd(status: status)
            isUnpaired = status == ServicePage.unpairedStatus && carrier?.page != nil
            // Anything but a lost connection: it has ended, or another carTerm has it.
            if takenLocal {
                isTaken = true
            } else if isOnServer, end != .connectionLost, end != .unknown, !isUnpaired {
                isOnServer = false
                isTaken = status == ServerService.takenStatus
            }
            appLog.info("session ended \(self.displayName, privacy: .public) status=\(status.map(String.init) ?? "unknown", privacy: .public)")
            ended = end
            connection?.send(.terminalExited(code: status ?? 255))
            tryNextRoute(status)
            // Off the tab strip as a tmux session's gateway: the session decides what happens
            // to its tabs and to this one.
            let buried = tmuxSession?.isBuried == true
            if end == .clean && AppContext.shared.settings.preferences.closeTabOnCleanExit && !buried {
                closingItself = true
                onCloseTab?()
                return
            }
            switch end {
            case .clean: showBar(message: L("会话已结束"))
            case .connectionLost where !isShownByKeeper && keeper != nil: showBar(message: L("连不上后台 \(keeper!.value)"), direct: !isOnServer, lost: true)
            case .connectionLost: showBar(message: L("连接已断开"), lost: true)
            case .remoteFailure where isTaken: showBar(message: L("这个终端已在别处接着用"))
            case .remoteFailure where isUnpaired: showBar(message: L("\(carrier!.value) 不再认识这台 Mac，要重新配对"), again: L("重新配对…"))
            case .remoteFailure(let s): showBar(message: tmuxFailure.map { L("tmux：\($0)") } ?? L("远端命令已退出（状态 \(s)）"))
            case .unknown: showBar(message: L("会话已结束（状态未知）"))
            }
            if buried { tmuxSession?.gatewayExited(end) }
            // A drop after the Mac slept or the network changed reconnects by itself (§5.3).
            // One that a service keeps (§23.14) is attached again when that is back, also where it
            // was not there when carTerm started.
            if end == .connectionLost, everConnected || carrier?.page != nil || isOnServer, keeper == nil || isShownByKeeper || isOnServer { AutoReconnect.shared.connectionDropped(self) }
            onChange?()
        case .bell:
            Bell.ring()
            markAttention()
        case .progress(let p):
            progress = p == .remove ? nil : p
            onChange?()
        case .desktopNotification(let title, let body):
            markAttention()
            if isLoose ? view.isHidden : !NSApp.isActive || view.isHidden || !(view.window?.isKeyWindow ?? false) {
                NotificationPresenter.shared.post(
                    title: title.isEmpty ? displayName : title,
                    body: body,
                    session: id,
                    dedupKey: NotificationPresenter.dedupKey(id: id.uuidString, since: waiting?.since)
                )
            }
        case .commandPaletteRequested:
            NSApp.sendAction(#selector(MainWindowController.showCommandPalette(_:)), to: nil, from: self)
        case .openLink(let s, let click):
            switch TerminalLink.reported(s) {
            case .path(let c, let line, let column)?: Task { await openPath([.path(candidates: c, line: line, column: column)]) }
            case .url?, nil: openURL(s, on: click)
            }
        case .linkHovered(let s):
            LinkHint.show(s, over: view)
        case .commandClicked(let click):
            open(click)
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
            // Events arrive after the fact: one for a terminal that has since lost the
            // keyboard again must not make its tab the selected one (§15.10 焦点不能来回弹).
            if f, let v = surface?.view, let r = v.window?.firstResponder as? NSView, r.isDescendant(of: v) { onFocused?() }
        case .onServer(let what):
            isOnServer = true
            if let keeper, !isShownByKeeper {
                isShownByKeeper = true
                nowConnected()
                // What else goes to both of them from here.
                for t in [keeper, target].compactMap(\.self) { Task { await AppContext.shared.registry.connection(for: t).checkOnce() } }
                ServerPrograms.shared.connected(keeper)
            }
            // Nobody knows when its rows were written.
            if what == .back { stamps.carry(nil) }
            KeptPrograms.shared.changed()
        case .inFront(let said):
            inFront = DirectoryProbe.parse(said)
            // Also of a tab that nobody looks at.
            if editingFile == nil, let p = inFront?.path { isNow(in: p) }
            (view.window?.windowController as? MainWindowController)?.inFrontChanged(in: self)
        case .output:
            lastOutput = Date()
            refreshGutter()
        case .redrawn:
            // The column goes along at once, unless that takes long (a long history): then it
            // waits until the width stays.
            if gutterCost < .milliseconds(8) { gutterColumns = surface?.rowMetrics.columns ?? 0; widthSettles = .now }
            refreshGutter()
        case .scrollbar(let total, let offset, let length):
            // Of the empty terminal, before it shows what the last one did (§20).
            if surface?.isReplaying == true { return }
            scroll = (total, offset, length)
            scrollBar.update(total: total, offset: offset, length: length)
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
        guard target != nil else { s.tapOutput { gw.tap($0) }; return }
        // A Mac server's probe tells this tab which terminal it is on (§7.7).
        s.tapOutput { bytes in
            guard let (name, rest) = TerminalMark.take(bytes) else { return gw.tap(bytes) }
            DispatchQueue.main.async { MainActor.assumeIsolated { me.tab?.remoteTTY = name } }
            return rest.withUnsafeBytes { gw.tap($0) } ?? rest
        }
    }

    private func tmuxStarted(_ link: TmuxLink) {
        appLog.info("tmux control mode in \(self.displayName, privacy: .public)")
        // Its programs are the tmux server's: attached again by the next run, not left (§20.1).
        surface?.endsWithApp()
        if let c = tmuxSession { c.reattach(link); return }
        let c = TmuxSessionController(gateway: self, link: link)
        tmuxSession = c
        onTmuxSession?(c)
    }

    /// A tmux window's tab: no terminal of its own, on the gateway's connection. Its panes
    /// arrive with the layout (`tmuxSetLayout`).
    private func startTmuxWindow() {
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
        onChange?()
    }

    /// A pane: a terminal without a process.
    private func startTmuxPane() {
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
    }

    // MARK: A tmux window's tab and its panes (§15.10)

    /// The pane the keyboard and the tab's title follow.
    /// Opened from the Git panel to show what changed in a file of this repository.
    var diff: (root: String, file: String)?
    var tmuxActive: SessionViewController? { tmuxPane.flatMap { tmuxPanes[$0] } ?? tmuxPanes.values.first }

    /// tmux's layout for the window: panes that appeared get a child session (returned, for
    /// the session to connect), panes that are gone lose theirs (their ids returned).
    /// `active` is given when tmux has just said which pane is active (a listing); a layout
    /// change alone says nothing about that, and what the session remembered may be older
    /// than a pane the user has since clicked.
    func tmuxSetLayout(_ layout: TmuxLayout, visible: TmuxLayout?, active: Int?) -> (added: [SessionViewController], removed: [Int]) {
        guard let t = tmuxWindow else { return ([], []) }
        tmuxLayout = layout
        let wasZoomed = tmuxZoomed != nil
        tmuxZoomed = visible
        let now = layout.panes, zoomed = visible?.panes ?? []
        var removed: [Int] = []
        // A pane that goes may be the one with the keyboard: it stays in this tab.
        let keyboard = holdsKeyboard
        for (id, c) in tmuxPanes where !now.contains(where: { $0.id == id }) {
            c.closeSession()
            c.view.removeFromSuperview()
            c.removeFromParent()
            tmuxPanes[id] = nil
            removed.append(id)
        }
        var added: [SessionViewController] = []
        for p in now {
            let c: SessionViewController
            if let old = tmuxPanes[p.id] { c = old } else {
                c = SessionViewController(target: target, tmuxPane: (t.controller, p.id))
                c.tmuxHost = self
                c.takeTextSize(of: tmuxActive ?? self)
                addChild(c)
                tmuxWire(c, pane: p.id)
                // Placed by frame (tmuxPlacePanes), below the dividing lines.
                c.view.translatesAutoresizingMaskIntoConstraints = true
                c.view.autoresizingMask = []
                tmuxArea.addSubview(c.view, positioned: .below, relativeTo: nil)
                c.start()
                c.setActive(!view.isHidden, focus: false)
                tmuxPanes[p.id] = c
                added.append(c)
            }
            let size = (zoomed.first { $0.id == p.id } ?? p).frame
            c.tmuxPaneSize = (size.width, size.height)
            let shows = !view.isHidden && tmuxShows(p.id)
            if c.view.isHidden == shows { c.setActive(shows, focus: false) }
        }
        if let active { tmuxSetActive(active) }
        if tmuxPane.flatMap({ tmuxPanes[$0] }) == nil, let first = now.first?.id { tmuxSetActive(first) }
        if keyboard, !holdsKeyboard, !view.isHidden, bar.isHidden { tmuxActive?.focus() }
        tmuxArea.needsLayout = true
        tmuxPlacePanes()
        for (id, c) in tmuxPanes where tmuxShows(id) { c.tmuxGridChanged() }
        if wasZoomed != (visible != nil) { onChange?() }
        return (added, removed)
    }

    private func tmuxWire(_ c: SessionViewController, pane: Int) {
        guard let t = tmuxWindow else { return }
        let controller = t.controller, window = t.window
        c.onChange = { [weak self] in self?.tmuxMirror() }
        c.onPwdChanged = { [weak self] p in
            guard let self, self.tmuxPane == pane else { return }
            self.pwd = p
            self.onPwdChanged?(p)
        }
        c.onWork = { [weak self] w in self?.onWork?(w) }
        c.onCloseTab = { [weak self] in self?.onCloseTab?() }
        c.onNewTab = { [weak self] in self?.onNewTab?() }
        c.onNewWindow = { [weak self] in self?.onNewWindow?() }
        c.onGotoTab = { [weak self] target in self?.onGotoTab?(target) }
        c.onOpenPath = { [weak self] in self?.onOpenPath?($0) }
        c.onSplit = { [weak controller] d in controller?.splitPane(pane, d) }
        c.onGotoSplit = { [weak self] target in self?.onGotoSplit?(target) }
        c.onResizeSplit = { [weak controller] d, n in controller?.resizePane(pane, d, n) }
        c.onEqualizeSplits = { [weak controller] in controller?.equalize(window: window) }
        c.onFocused = { [weak self] in self?.tmuxPaneFocused(pane) }
    }

    /// tmux's active pane of the window changed (here or elsewhere).
    func tmuxSetActive(_ pane: Int) {
        guard tmuxPanes[pane] != nil else { return }
        let changed = tmuxPane != pane
        tmuxPane = pane
        setSplitState(dimmed: tmuxDimmed, mark: .hidden)
        guard changed else { return }
        let old = pwd
        tmuxMirror()
        if let p = pwd, p != old { onPwdChanged?(p) }
        // The keyboard follows if it is in this tab.
        if !view.isHidden, let w = view.window, let r = w.firstResponder as? NSView, r.isDescendant(of: view), bar.isHidden {
            tmuxActive?.focus()
        }
    }

    /// A pane's terminal took the keyboard: it becomes the window's active pane.
    ///
    /// Focus events arrive later than the focus changes themselves. One for a pane that no
    /// longer has the keyboard must be dropped: acting on it would move the keyboard back,
    /// which queues another event for the pane that just lost it, and the two panes then
    /// take the keyboard from each other without end (the author: the focus switched madly
    /// between panes after attaching).
    private func tmuxPaneFocused(_ pane: Int) {
        guard let v = tmuxPanes[pane]?.view, let r = v.window?.firstResponder as? NSView, r.isDescendant(of: v) else { return }
        if let t = tmuxWindow, !t.controller.isActiveInTmux(pane, window: t.window) { t.controller.selectPane(pane) }
        if tmuxPane != pane { tmuxSetActive(pane) }
        onFocused?()
    }

    /// A notification about one of the panes was clicked: that pane becomes the active one.
    func tmuxFocusPane(withID id: UUID) {
        guard let (pane, c) = tmuxPanes.first(where: { $0.value.id == id }) else { return }
        tmuxWindow?.controller.selectPane(pane)
        tmuxSetActive(pane)
        c.focus()
    }

    /// The tab shows what its active pane shows.
    private func tmuxMirror() {
        if let a = tmuxActive {
            terminalTitle = a.terminalTitle
            lastCommand = a.lastCommand
            progress = a.progress
            if let p = a.pwd { pwd = p }
        }
        needsAttention = tmuxPanes.values.contains { $0.needsAttention }
        // Any pane may be the one that waits for the user.
        programStatus = tmuxPanes.values.compactMap(\.programStatus).max { $0.urgency < $1.urgency }
        onChange?()
    }

    /// ⌃⌘arrows inside the tab: the pane in that direction, if there is one.
    func tmuxGoto(_ d: TmuxDirection) -> Bool {
        guard let layout = tmuxLayout, let p = tmuxPane, let next = layout.neighbour(of: p, d) else { return false }
        tmuxWindow?.controller.selectPane(next)
        tmuxSetActive(next)
        tmuxPanes[next]?.focus()
        return true
    }

    /// What a pane's view needs around its cells, from one of the panes' terminals.
    private var tmuxMetrics: TmuxPaneMetrics? {
        guard let c = tmuxPanes.values.first, let s = c.surface,
              let one = s.viewSize(cols: 1, rows: 1), let two = s.viewSize(cols: 2, rows: 2) else { return nil }
        let cw = two.width - one.width, ch = two.height - one.height
        guard cw > 1, ch > 1 else { return nil }
        // The pane's view insets its terminal: by the gutter and 4 pt on the left, 2 pt on top.
        return TmuxPaneMetrics(cellWidth: cw, cellHeight: ch, chromeWidth: one.width - cw + (c.terminalLeading?.constant ?? 4),
                               chromeHeight: one.height - ch + 2, divider: 1)
    }

    /// Places the panes by tmux's layout, and tells the session how big a window split like
    /// this one could be here (§15.10).
    private func tmuxPlacePanes() {
        guard let t = tmuxWindow, let layout = tmuxZoomed ?? tmuxLayout, let m = tmuxMetrics else { return }
        let size = tmuxArea.bounds.size
        var want: (cols: Int, rows: Int)?
        if !view.isHidden, view.window != nil, size.width > 60, size.height > 60 {
            want = layout.windowSize(fittingWidth: size.width, height: size.height, m)
        }
        if want?.cols != tmuxReported?.cols || want?.rows != tmuxReported?.rows {
            tmuxReported = want
            t.controller.tabGrid(self, want)
        }
        let placed = layout.place(width: size.width, height: size.height, m)
        for (id, f) in placed.panes {
            guard let v = tmuxPanes[id]?.view else { continue }
            let frame = NSRect(x: f.x, y: f.y, width: f.width, height: f.height)
            if v.frame != frame { v.frame = frame }
        }
        tmuxArea.setDividers(placed.dividers, cell: NSSize(width: m.cellWidth, height: m.cellHeight))
    }

    /// tmux says how big this pane is.
    func tmuxSetPaneSize(cols: Int, rows: Int) {
        tmuxPaneSize = (cols, rows)
        tmuxGridChanged()
    }

    /// The terminal's grid is the pane's: what tmux holds for the pane can be shown as it is.
    var tmuxGridMatches: Bool {
        guard let p = tmuxPaneSize, let g = surface?.gridSize else { return false }
        return g.cols == p.cols && g.rows == p.rows
    }

    private func tmuxGridChanged() {
        if tmuxGridMatches { tmuxPaneOf?.controller.tabGridSettled(self) } else { tmuxHost?.tmuxPlacePanes() }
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
        let keyboard = !view.isHidden && (holdsKeyboard || keyboardFree)
        bar.isHidden = true
        if keyboard { tmuxActive?.focus() }
        onChange?()
    }

    func tmuxChanged() { onChange?() }

    // MARK: Timestamp column (§4.9)

    private func applyGutterSetting() {
        // A tmux window's tab has no terminal of its own; its panes change width with their
        // gutters, so they are placed again once they have.
        if tmuxWindow != nil {
            DispatchQueue.main.async { [weak self] in self?.tmuxPlacePanes() }
            return
        }
        let on = gutterOn
        gutter.isHidden = !on
        if !on { commandBar.show(nil, cellWidth: 0); segments.set([], cellHeight: 16, top: 0) }
        gutterWidth?.constant = on ? LineGutterView.width : 0
        terminalLeading?.constant = 4 + (on ? LineGutterView.width : 0)
        if on { refreshGutter() }
    }

    private var lastHiddenStamp = ContinuousClock.now - .seconds(1)
    private var hiddenStampPending = false

    /// Reads the visible rows and updates the times (after output, on scroll).
    private var gutterColumns = 0
    private var widthSettles = ContinuousClock.now
    /// What reading the rows took last.
    private var gutterCost = Duration.zero

    /// `atOnce`: the terminal is known to have the size it says.
    private func refreshGutter(atOnce: Bool = false) {
        guard keepsMarks, let s = surface, !s.isReplaying else { return }
        // A tab in the background is read once a second, not ten times: its lines still get
        // the time they were printed at (not the time the tab is next looked at, which is
        // what a build left running in another tab used to show), for a tenth of the work.
        if view.isHidden, !marksWanted, !atOnce {
            let wait = Duration.seconds(1) - (ContinuousClock.now - lastHiddenStamp)
            if wait > .zero {
                if !hiddenStampPending {
                    hiddenStampPending = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(wait / .milliseconds(1)) + 1)) { [weak self] in
                        MainActor.assumeIsolated {
                            self?.hiddenStampPending = false
                            self?.refreshGutter()
                        }
                    }
                }
                return
            }
            lastHiddenStamp = .now
        }
        let m = s.rowMetrics
        guard m.rows > 0 else { return }
        // Another width: the terminal cuts its lines anew a moment later, and a window being
        // dragged has many widths. The column is read again once it stays.
        if m.columns != gutterColumns {
            if gutterColumns > 0 {
                widthSettles = .now + .milliseconds(120)
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(130)) { [weak self] in
                    MainActor.assumeIsolated { self?.refreshGutter() }
                }
            }
            gutterColumns = m.columns
        }
        guard atOnce || .now >= widthSettles else { return }
        let began = ContinuousClock.now
        defer { gutterCost = .now - began }
        var rows: [String] = [], at = (top: 0, total: m.rows)
        // The rows and their place belong together; output may come between the two.
        for _ in 0..<3 {
            at = s.position ?? at
            rows = (0..<m.rows).map { s.visibleRow($0) }
            if s.position.map({ $0 == at }) ?? true { break }
        }
        let now = Date()
        let alt = s.isAlternateScreen
        if alt != wasAlternate {
            if !alt { stamps.resetAlternate() }
            wasAlternate = alt
        }
        let marks: [LineStamps.Mark]
        var parts: [SegmentView.Segment] = [], current: Int?
        // The command whose output fills the view, when it is further up.
        var above: LineStamps.Line?
        if alt {
            stamps.updateAlternate(rows: rows, now: now)
            marks = stamps.alternateMarks
        } else {
            if scroll == nil, stamps.waitsForRows() {
                // A shell that stands at its prompt prints nothing that would bring us back here.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                    MainActor.assumeIsolated { self?.refreshGutter() }
                }
                return
            }
            let total = max(at.total, m.rows), offset = min(at.top, total - m.rows)
            stamps.isRunning = s.isCommandRunning
            if stamps.isRunning { findTypedCommand() }
            stamps.updatePrimary(rows: rows, wraps: s.visibleWraps(rows), columns: m.columns, offset: offset, total: total, now: now)
            marks = stamps.primaryMarks(offset: offset, count: m.rows)
            if offset + m.rows < total, QuickPick.current == nil { above = stamps.command(above: offset) }
            let shell = s.commandMarks
            var prompt: Int?
            if shell.known, !shell.running, let c = s.cursorRow {
                let row = c + total - m.rows
                prompt = row - max(1, shell.promptRows) + 1
                // Without its text the prompt came after the rows were read: the next reading has it.
                if row >= offset, row < offset + m.rows, !rows[row - offset].isEmpty { current = row - offset }
            }
            parts = stamps.segments(offset: offset, count: m.rows, prompt: prompt).map { g in
                let shown = g.row >= offset
                var note = g.seconds.flatMap { $0 < 0.001 ? nil : CenterViewController.duration($0) } ?? ""
                if g.failed, let c = g.code { note = L("退出 \(c)") + (note.isEmpty ? "" : " · " + note) }
                return .init(command: shown ? g.row - offset : nil, lines: g.lines, end: g.end - offset, isOpen: g.end >= offset + m.rows, failed: g.failed, note: note,
                             textEnd: shown ? CGFloat(TerminalLink.width(of: rows[g.row - offset])) * s.cellWidth : 0)
            }
        }
        if marksWanted { WebAccess.shared.marksChanged(self) }
        guard gutterOn else { return }
        // The terminal view sits 2 pt below the top; its padding is below that.
        let cellWidth = s.cellWidth
        withFrame(at: alt ? 0 : at.top) { [weak self] in
            guard let self else { return }
            gutter.set(marks: marks, current: current, cellHeight: m.cellHeight, top: 2 + m.top)
            segments.set(parts, current: current, cellHeight: m.cellHeight, top: 2 + m.top)
            commandBarHeight?.constant = 2 + m.top + m.cellHeight
            commandBar.textLeft = 4 + LineGutterView.width + TerminalConfig.padding.left
            commandBar.show(above, cellWidth: cellWidth)
        }
    }

    /// The commands from row `row` on, and the rows of the prompt that waits for the next.
    func commandMarks(from row: Int) -> (commands: [LineStamps.CommandMark], waiting: Int?) {
        let shell = surface?.commandMarks
        return (stamps.commandMarks(from: row), shell.map { $0.known && !$0.running && surface?.isAlternateScreen == false } == true ? max(1, shell!.promptRows) : nil)
    }
    /// All that stands beside rows `first` up to `total`.
    func marks(from first: Int, total: Int) -> WebMarks {
        refreshGutter(atOnce: true)
        let w = stamps.written(from: first, to: total), c = commandMarks(from: first)
        return WebMarks(times: w.runs.map { [total - $0[0], $0[1], $0[2]] }, last: w.last.map { [total - $0.row, $0.number] },
                        commands: c.commands.map { .init($0, total: total) }, waiting: c.waiting)
    }

    /// What goes along with the terminal's lines waits for the frame that shows them where
    /// they are now: the position is told a frame before the picture (measured: the bands ran
    /// ahead of their commands in 23 pictures of 40 while scrolling).
    private var placing: (() -> Void)?
    private var placedTop = 0, placings = 0
    private func withFrame(at top: Int, _ place: @escaping () -> Void) {
        guard let s = surface, s.isDrawing, top != placedTop || placing != nil else { placedTop = top; place(); return }
        if s.onFrame == nil { s.onFrame = { [weak self] in self?.placeNow() } }
        placedTop = top
        placing = place
        placings += 1
        let n = placings
        // The frame was quicker than the word of it, or none comes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { if let self, n == self.placings { self.placeNow() } }
        }
    }
    private func placeNow() {
        guard let p = placing else { return }
        placing = nil
        p()
    }

    /// The prompt may have moved its line on Return (§4.9 命令与结果).
    private func findTypedCommand() {
        guard let s = surface, let r = stamps.typedRows else { return }
        stamps.typedStands(r.map { s.row($0) }, now: Date())
    }

    // MARK: A command and its output (§4.9)

    /// Its number was clicked.
    private func selectOutput(ofCommandAt row: Int) {
        guard let s = surface, let at = s.position else { return }
        s.focus()
        var row = row
        // On the last row: what it printed is further down.
        if row + 1 >= s.rowMetrics.rows, at.top + s.rowMetrics.rows < at.total {
            s.runBindingAction("scroll_to_row:\(at.top + 1)")
            row -= 1
        }
        // It may have been typed on several rows; blank ones say nothing.
        let marks = stamps.primaryMarks(offset: s.position?.top ?? at.top, count: s.rowMetrics.rows)
        for r in (row + 1)..<max(row + 1, min(row + 12, s.rowMetrics.rows)) {
            if r < marks.count, marks[r].isCommand { break }
            if s.visibleRow(r).isEmpty { continue }
            if s.selectOutput(at: r) { return }
        }
        (view.window?.windowController as? MainWindowController)?.say(L("这条命令没有输出"), for: 3)
    }

    private func goToCommand(_ row: Int) {
        guard let s = surface else { return }
        s.runBindingAction("scroll_to_row:\(row)")
        s.focus()
        refreshGutter()
    }

    /// The command that printed a row, counted from the beginning of the history, and the one
    /// typed on a line (§14.8).
    func commandLine(above row: Int) -> LineStamps.Line? { stamps.command(above: row) }
    func commandLine(on text: String) -> LineStamps.Line? { stamps.command(on: text) }

    /// Where `previousFailure` went last; from there on, while the view stays.
    private var failure: (row: Int, top: Int)?
    @objc func previousFailure(_ sender: Any?) {
        if let p = tmuxActive { p.previousFailure(sender); return }
        guard let s = surface, let at = s.position else { return }
        let rows = s.rowMetrics.rows
        let from = failure.flatMap { $0.top == at.top ? $0.row : nil } ?? (at.top + rows >= at.total ? at.total : at.top)
        guard let row = stamps.failure(above: from) else {
            NSSound.beep()
            (view.window?.windowController as? MainWindowController)?.say(L("上面没有失败的命令"), for: 3)
            return
        }
        // A few rows from the top: what came before it helps to see what it was.
        if row < at.top || row >= at.top + rows { s.runBindingAction("scroll_to_row:\(max(0, row - 3))") }
        refreshGutter()
        let top = s.position?.top ?? 0, m = s.rowMetrics
        failure = (row, top)
        QuickPick.flash([NSRect(x: 2, y: m.top + CGFloat(row - top) * m.cellHeight, width: s.view.frame.width - 4, height: m.cellHeight)], on: s, ownPalette ?? Palette.current)
    }

    #if DEBUG
    /// The commands in view: their line's number, and whether it failed.
    var commandBarForTests: String { commandBar.textForTests ?? "-" }
    var commandRowsForTests: [(Int, Int)] {
        stamps.primaryMarks(offset: surface?.position?.top ?? 0, count: surface?.rowMetrics.rows ?? 0).enumerated().filter { $1.isCommand }.map { ($0, $1.number ?? 0) }
    }
    func clickCommandForTests(_ row: Int) { selectOutput(ofCommandAt: row) }
    var marksForTests: String {
        guard let s = surface else { return "-" }
        return stamps.primaryMarks(offset: s.position?.top ?? 0, count: s.rowMetrics.rows).enumerated().filter { $1.isCommand }
            .map { "\($1.number ?? 0)\($1.failed ? " failed" : "") “\(s.visibleRow($0).suffix(16))”" }.joined(separator: ", ")
    }
    /// The times beside the visible rows, and how many rows share each.
    /// How many rows were written in each second, the last ten.
    var secondsForTests: String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        var n: [Int: Int] = [:]
        for r in stamps.saved.runsForTests { n[r[2], default: 0] += r[1] }
        return n.sorted { $0.key < $1.key }.suffix(12).map { f.string(from: Date(timeIntervalSince1970: Double($0.key))) + "×\($0.value)" }.joined(separator: " ")
    }
    var gutterForTests: String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        var out: [(String, Int, Int?)] = []
        let rows = surface?.rowMetrics.rows ?? 0
        let marks = surface?.isAlternateScreen == true ? stamps.alternateMarks
            : stamps.primaryMarks(offset: scroll.map { min($0.offset, max(0, max($0.total, rows) - rows)) } ?? 0, count: rows)
        for m in marks {
            let t = m.time.map(f.string(from:)) ?? "-"
            if out.last?.0 == t { out[out.count - 1].1 += 1 } else { out.append((t, 1, m.number)) }
        }
        return out.map { "\($0.0) ×\($0.1)\($0.2.map { " from \($0)" } ?? "")" }.joined(separator: ", ")
    }
    #endif

    /// Background tabs get a badge until they are shown.
    func markAttention() {
        guard view.isHidden, !needsAttention else { return }
        needsAttention = true
        onChange?()
    }

    /// After a login that asked for a password (§5.4 以后免密登录): once per host per run.
    /// It was let in by a password, and a key of this Mac's could do that from now on; for a page,
    /// which asks by itself.
    var mayUseKey: Bool {
        guard let t = target, t.isSSH, isConnected == true, recentOutput.askedForPassword else { return false }
        return KeyLoginFlow.mayOffer(t)
    }

    private func offerKeyLogin() {
        guard let t = target, tmuxSession == nil, tmuxWindow == nil, tmuxPaneOf == nil, editingFile == nil, !isLoose,
              KeyLoginFlow.shouldHint(t) else { return }
        let screen = recentOutput.text + "\n" + lastScreenLines(40).joined(separator: "\n")
        // The prompt itself may be off the screen by now (a long greeting, a short terminal):
        // what was printed while logging in was watched for it too.
        guard recentOutput.askedForPassword || KeyLogin.askedForPassword(screen) else { return }
        KeyLoginFlow.hinted(t)
        hideTransferHint()
        keyHint.isHidden = false
        placeAboveStrips()
        appLog.info("key login hint for \(t.value, privacy: .public)")
    }

    func hideKeyHint() {
        guard !keyHint.isHidden else { return }
        keyHint.isHidden = true
        placeAboveStrips()
    }

    /// The strips under the terminal lie on one another; the lowest is seen.
    private var stripHeight: CGFloat { [transferHint, keyHint].first { !$0.isHidden }?.fittingSize.height ?? 0 }
    private func placeAboveStrips() { terminalBottom?.constant = -stripHeight }

    // MARK: Files through the terminal (§6.6)

    /// The shell said it has no rz (upload) or sz (download).
    func offerTerminalTransfer(_ d: Zmodem.Direction) {
        guard !transferHintClosed, surface != nil, bar.isHidden else { return }
        hideKeyHint()
        switch d {
        case .upload:
            transferHint.set(symbol: "arrow.up.doc", text: L("服务器上没有 rz。可以改用 carTerm 经终端上传，服务器上不用装任何东西。"),
                             go: L("经终端上传文件…"), never: false)
            transferHint.onGo = { [weak self] in self?.hideTransferHint(); self?.uploadThroughTerminal() }
        case .download:
            transferHint.set(symbol: "arrow.down.doc", text: L("服务器上没有 sz。可以改用 carTerm 经终端下载，服务器上不用装任何东西。"),
                             go: L("经终端下载文件…"), never: false)
            transferHint.onGo = { [weak self] in self?.hideTransferHint(); self?.downloadThroughTerminal() }
        }
        transferHint.isHidden = false
        placeAboveStrips()
    }

    private func hideTransferHint() {
        guard !transferHint.isHidden else { return }
        transferHint.isHidden = true
        placeAboveStrips()
    }

    var transferHintShownForTests: Bool { !transferHint.isHidden }

    /// A server's shell can take a transfer: not a full-screen program, none running already.
    var canTransferThroughTerminal: Bool {
        guard target != nil, let s = surface, bar.isHidden else { return false }
        return !s.isAlternateScreen && !s.port.isTakenOver
    }

    func uploadThroughTerminal() {
        guard canTransferThroughTerminal, let port = surface?.port else { NSSound.beep(); return }
        let window = view.window
        TerminalTransfers.chooseFiles(in: window, message: L("选择要经终端传到 shell 当前目录的文件")) { [weak self] urls in
            guard !urls.isEmpty, let self, self.canTransferThroughTerminal else { return }
            self.surface?.focus()
            TerminalTransfers.upload(urls, port: port, window: window)
        }
    }

    func downloadThroughTerminal() {
        guard canTransferThroughTerminal, let port = surface?.port else { NSSound.beep(); return }
        TerminalTransfers.askPath(in: view.window) { [weak self] path in
            guard let self, self.canTransferThroughTerminal else { return }
            self.surface?.focus()
            TerminalTransfers.download(path, port: port)
        }
    }

    /// What the bar said when the connection was lost, while it says that the machine which
    /// keeps the tab is away.
    private var lostMessage: String?
    /// Another pane has the focus.
    private var splitDimmed = false
    /// The machine whose service keeps the tab is away, or no longer (§23.14): the bar says
    /// which, and since when.
    func awayChanged() {
        // What it shows is from before, as with a pane that is not the one in use.
        dim.isHidden = !(splitDimmed || away != nil)
        guard ended == .connectionLost, !bar.isHidden, let lostMessage, let carrier else { return }
        let said = away.map { since in
            let at = HubPopover.time(since)
            guard keeper != nil, let machine = target?.value else { return L("\(carrier.value) 不在线（\(at) 起）。它回来后自动接上。") }
            // Where its program is meanwhile, when that is not on the machine that is away (图 2).
            switch hangs {
            case .tmux: return L("\(carrier.value) 不在线（\(at) 起），这个标签页由它保管。程序开在 \(machine) 的 tmux 里，还在运行。")
            case .kept: return L("\(carrier.value) 不在线（\(at) 起），这个标签页由它保管。程序由 \(machine) 自己拿着，还在运行。")
            default: return L("\(carrier.value) 不在线（\(at) 起），这个标签页由它保管。它回来后自动接上。")
            }
        } ?? lostMessage
        if bar.message != said { bar.message = said }
        // Another one can have it meanwhile, where its program is on a third machine.
        let to = away == nil ? nil : Linked.shared.taker(for: self)
        guard to != taker else { return }
        taker = to
        if let to {
            bar.directButton.title = to == Machines.mac ? L("由这台 Mac 接管") : L("由 \(Machines.name(to)) 接管")
            bar.directButton.toolTip = hangs == .ssh ? L("在它上面重新登录。正在运行的程序不会跟过去。") : L("程序接着跑，改由它保管这个标签页。")
            bar.directButton.isHidden = false
        } else {
            (bar.directButton.title, bar.directButton.toolTip) = (L("直接连接"), L("不经过后台，由这台 Mac 连接和保管"))
            bar.directButton.isHidden = !offersDirect
        }
    }
    /// Who would take this tab over, as the bar offers it; whether it offers to do without the
    /// service at all.
    private var taker: String?
    private var offersDirect = false

    // MARK: From one service to another (technical-design.md §23.14 换手)

    /// Where a new login begins once, after the tab has changed hands.
    private var resumeDirectory: String?

    /// Another service keeps this tab from now on, under the same id: it is shown from there.
    /// What ran here for it ends, unless the machine itself holds it. `opened`: that service
    /// has the terminal already; else it is opened through it now, where the shell was.
    func handed(to k: SSHTarget, times: Int, opened: Bool = true, in folder: String? = nil) {
        guard !isClosed, !isTmux, let target, k != target else { return }
        handovers = max(handovers, times)
        (isDirect, isTaken, isHandedAway) = (false, false, false)
        (isOnServer, keeper) = (true, k)
        if !opened { resumeDirectory = folder ?? pwd }
        appLog.info("tab \(self.id.uuidString, privacy: .public): \(k.value, privacy: .public) keeps it now (\(self.handovers))")
        // One that has not been started yet begins so.
        if connection != nil { reconnect() }
        onChange?()
    }
    /// This Mac keeps it from now on, as a tab that it has opened itself.
    func takeOver(times: Int, in folder: String? = nil) {
        guard !isClosed, !isTmux, let target else { return }
        let s = AppContext.shared.settings.hostSettings(for: target.value)
        handovers = max(handovers, times)
        (isDirect, isTaken, isHandedAway) = (true, false, false)
        // What the machine itself holds is found there under this tab's id; else a new login.
        (isOnServer, keeper) = (s.keepsPrograms, nil)
        if !s.keepsPrograms { resumeDirectory = folder ?? pwd }
        appLog.info("tab \(self.id.uuidString, privacy: .public): this Mac keeps it now (\(self.handovers))")
        // One that has not been started yet begins so.
        if connection != nil { reconnect() }
        onChange?()
    }
    /// A service that this Mac has no way to has it now: nothing is shown here any more.
    private var isHandedAway = false
    func handedAway(to name: String, times: Int) {
        guard !isClosed, !isTmux else { return }
        handovers = max(handovers, times)
        (isOnServer, isTaken, isHandedAway) = (false, false, true)
        _ = newStart()
        tearDownSurface()
        ended = .unknown
        showBar(message: L("这个标签页现在由 \(name) 保管"), again: L("由这台 Mac 接管 ⏎"))
        onChange?()
    }

    private func showBar(message: String, direct: Bool = false, again: String = L("重新连接 ⏎"), lost: Bool = false) {
        hideKeyHint()
        hideTransferHint()
        lostMessage = lost ? message : nil
        bar.message = message
        bar.reconnectButton.title = again
        (offersDirect, taker) = (direct, nil)
        (bar.directButton.title, bar.directButton.toolTip) = (L("直接连接"), L("不经过后台，由这台 Mac 连接和保管"))
        bar.directButton.isHidden = !direct
        // The bar takes the keyboard from its own dead terminal, not from another pane.
        let keyboard = takesKeyboard
        bar.isHidden = false
        if keyboard { view.window?.makeFirstResponder(bar.reconnectButton) }
        if lost { awayChanged() }
    }
}

/// A tab, for closures that run off the main thread and come back to it.
final class WeakTab: @unchecked Sendable {
    /// Main thread only.
    nonisolated(unsafe) weak var tab: SessionViewController?
    @MainActor init(_ tab: SessionViewController?) { self.tab = tab }
}

/// Return presses it only while it has the keyboard (or nothing has). A default button
/// answers Return from anywhere in the window that does not use the key itself: with two
/// panes disconnected the first bar in the window would reconnect, whichever was meant, and
/// so would Return in the file list.
private final class ReturnWhenFocusedButton: NSButton {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let r = window?.firstResponder as? NSView, r !== self { return false }
        return super.performKeyEquivalent(with: event)
    }
}

/// Bottom bar after the ssh exits. Takes first responder so keys never reach the dead
/// surface (which would otherwise ask to close on any key).
@MainActor
final class ReconnectBar: SolidView {
    var onReconnect: (() -> Void)?
    var onDirect: (() -> Void)?
    var onClose: (() -> Void)?
    let reconnectButton: NSButton = ReturnWhenFocusedButton(title: L("重新连接 ⏎"), target: nil, action: nil)
    /// Without the machine that has the service, where that cannot be reached (§23.11).
    let directButton = NSButton(title: L("直接连接"), target: nil, action: nil)
    private let label = NSTextField(labelWithString: "")

    var message: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.chrome }
        let icon = NSImageView(image: NSImage(systemSymbolName: "bolt.horizontal.circle", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = Palette.current.warn
        label.font = Fonts.ui
        reconnectButton.target = self
        reconnectButton.action = #selector(reconnect)
        reconnectButton.keyEquivalent = "\r"
        reconnectButton.controlSize = .small
        reconnectButton.bezelStyle = .rounded
        let close = NSButton(title: L("关闭标签页"), target: self, action: #selector(closeTab))
        close.controlSize = .small
        close.bezelStyle = .rounded
        directButton.target = self
        directButton.action = #selector(connectDirectly)
        directButton.controlSize = .small
        directButton.bezelStyle = .rounded
        directButton.toolTip = L("不经过后台，由这台 Mac 连接和保管")
        let spacer = NSView()
        let stack = NSStackView(views: [icon, label, spacer, close, directButton, reconnectButton])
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
    @objc private func connectDirectly() { onDirect?() }
    @objc private func closeTab() { onClose?() }
}

/// A view that never takes mouse events (overlays above the terminal).
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A weak reference to a session, to carry into a callback from another thread.
private struct WeakSession: @unchecked Sendable {
    weak var value: SessionViewController?
    init(_ v: SessionViewController) { value = v }
}

/// The last few lines a terminal printed, as plain text; filled on its reader thread.
final class RecentLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    /// From a start until the host is connected, every line is looked at for ssh's password
    /// prompt (§5.4 以后免密登录): by the time the connection is made a long greeting may
    /// have pushed it out of these few lines and off the screen. Not after that: the lines
    /// of a whole session are not worth a pattern match each.
    private var loggingIn = true
    private var asked = false
    func add(_ new: [[UInt8]]) {
        guard !new.isEmpty else { return }
        lock.withLock {
            if loggingIn, !asked, new.contains(where: { $0.count < 200 && KeyLogin.isPasswordPrompt(String(decoding: $0, as: UTF8.self)) }) {
                asked = true
            }
            lines += new.suffix(12).map { String(decoding: $0, as: UTF8.self) }
            if lines.count > 12 { lines.removeFirst(lines.count - 12) }
        }
    }
    var text: String { lock.withLock { lines.joined(separator: "\n") } }
    var askedForPassword: Bool { lock.withLock { asked } }
    func loginOver() { lock.withLock { loggingIn = false } }
    func clear() { lock.withLock { lines = []; loggingIn = true; asked = false } }
}
