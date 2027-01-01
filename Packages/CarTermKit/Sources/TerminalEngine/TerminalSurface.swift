import AppKit
import os

let engineLog = Logger(subsystem: "dev.carterm.CarTerm", category: "TerminalEngine")

/// A ⌘-click on terminal text: the clicked row with a few around it, as a program may have
/// wrapped a path over them.
public struct CommandClick: Sendable, Equatable {
    public var rows: [String]
    /// The clicked one of `rows`.
    public var index: Int
    /// The cell clicked: its row on the screen, and its column (wide characters take two).
    public var screenRow: Int
    public var column: Int
    /// Width of the terminal in cells.
    public var columns: Int
    /// The path libghostty itself saw there, if any.
    public var reported: String?
}

/// Events a surface reports to its owner (technical-design.md §3.3, §4.5).
public enum TerminalEvent: Sendable, Equatable {
    case pwdChanged(String)
    case titleChanged(String)
    case childExited(code: UInt32)
    case bell
    case desktopNotification(title: String, body: String)
    /// libghostty asked to close the surface (e.g. Cmd+W binding).
    case closeRequested(processAlive: Bool)
    case newTabRequested
    case newWindowRequested
    case closeTabRequested
    case closeWindowRequested
    case gotoTab(TabTarget)
    case secureInput(Bool?)
    /// OSC 133 D from the shell integration: exit status (nil if not reported) and runtime.
    case commandFinished(exitCode: Int?, seconds: Double)
    /// libghostty's ⇧⌘P binding: carTerm's command palette (§13 命令面板).
    case commandPaletteRequested
    /// ⌘-click on a link libghostty found itself (a URL, or a path it recognises), and the
    /// text it was on: a program can make any text a link.
    case openLink(String, on: CommandClick?)
    /// ⌘ held over text that is a link to somewhere it does not say (OSC 8); nil: no more.
    case linkHovered(String?)
    /// ⌘-click on anything else (technical-design.md §13 ⌘ 点击路径).
    case commandClicked(CommandClick)
    /// A binding asked to show this terminal's search (⌘F, or ⌘E with the selection as
    /// `needle`). technical-design.md §4.6.
    case searchStarted(needle: String?)
    /// `end_search` ran (reported whether or not a search was running).
    case searchEnded
    /// Matches found by the running search; nil while unknown or stopped.
    case searchTotal(Int?)
    /// 0-based index of the selected match; nil when none is selected.
    case searchSelected(Int?)
    /// libghostty's `toggle_split_zoom` (⇧⌘↩): the host maximises the pane instead.
    case zoomRequested
    /// OSC 9;4 progress from the running program (technical-design.md §5.9).
    case progress(TerminalProgress)
    /// OSC 7501: what the program says it is doing (§5.9); nil: the terminal was reset.
    case programStatus(ProgramReport?)
    /// Split bindings (technical-design.md §13 标签页分屏): ⌘D / ⇧⌘D and friends.
    case newSplit(SplitDirection)
    case gotoSplit(SplitTarget)
    case resizeSplit(SplitDirection, amount: Int)
    case equalizeSplits
    /// The terminal gained or lost keyboard focus.
    case focusChanged(Bool)
    /// The child wrote output (at most every 100 ms; technical-design.md §4.9).
    case output
    /// Scrollback position: rows in total, first visible row, visible rows.
    case scrollbar(total: Int, offset: Int, length: Int)
    /// The lines stand as another size cuts them, and the shell has drawn its prompt for it.
    case redrawn
    /// A server that keeps its programs has said which one this terminal shows (§23.7).
    case onServer(ServerTerminal)
    /// The folder and the program in front there, whenever they change (§23.13): what
    /// `DirectoryProbe` parses.
    case inFront(String)
}

public enum ServerTerminal: Sendable, Equatable {
    case new
    /// The one it was to show is gone: this is a new one.
    case missing
    /// As it was left; all that it showed is there again.
    case back
}

public enum SplitDirection: Sendable, Equatable {
    case right, down, left, up
}

public enum SplitTarget: Sendable, Equatable {
    case previous, next
    case direction(SplitDirection)
}

public enum TerminalProgress: Sendable, Equatable {
    case remove
    /// 0…100.
    case value(Int)
    case indeterminate
    case error(Int?)
    case paused(Int?)
}

public enum TabTarget: Sendable, Equatable {
    case previous, next, last
    /// 1-based.
    case index(Int)
}

/// Actions libghostty targets at the whole app rather than a surface.
public enum TerminalAppAction: Sendable, Equatable {
    case quit
    case newWindow
}

/// Writes a detached terminal's output (a tmux pane's `%output`, §15.3). Like a pty's reader
/// thread: any thread, one at a time; nothing is written once the surface is closed.
public final class TerminalFeed: Sendable {
    private let bridge: HostIOBridge
    init(bridge: HostIOBridge) { self.bridge = bridge }

    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { bridge.output($0, write: TerminalEngine.write) }
    }
}

/// The rows a terminal shows (technical-design.md §13 快速选取).
public struct ScreenText: Sendable {
    /// Without trailing blanks.
    public var rows: [String]
    /// Row i goes on in the next: the terminal cut the line there, not the program.
    public var wraps: [Bool]
    public var columns: Int
    /// In points.
    public var cell: CGSize
    /// The first cell's upper left corner, from that of the terminal's view.
    public var origin: CGPoint
}

public struct TerminalGrid: Equatable, Sendable {
    public var columns, rows: Int
    public init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }
}

/// One terminal: an NSView plus an event stream. Main-thread only.
@MainActor
public final class TerminalSurface {
    public let view: NSView
    public let events: AsyncStream<TerminalEvent>
    public private(set) var isClosed = false

    private let surfaceView: SurfaceView
    private let continuation: AsyncStream<TerminalEvent>.Continuation

    init(surfaceView: SurfaceView) {
        self.surfaceView = surfaceView
        self.view = surfaceView
        (events, continuation) = AsyncStream<TerminalEvent>.makeStream()
        surfaceView.emit = { [continuation] event in continuation.yield(event) }
    }

    var isValid: Bool { surfaceView.surface != nil }

    func applyConfig(_ update: (SurfaceView) -> Void) { update(surfaceView) }

    /// Makes the terminal the window's first responder.
    public func focus() {
        surfaceView.window?.makeFirstResponder(surfaceView)
    }

    /// Inactive tabs are hidden: libghostty stops rendering them.
    public var isHidden: Bool {
        get { surfaceView.hiddenByHost }
        set {
            surfaceView.isHidden = newValue
            surfaceView.hiddenByHost = newValue
        }
    }

    /// Working directory of the terminal's foreground process (local shells; reads the
    /// process table, so it needs no shell integration).
    public var foregroundDirectory: String? { surfaceView.foregroundPID.flatMap(Self.directory) }
    public static func directory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// The terminal's foreground process: pid, name and command line (local shells; for
    /// 最近, §6.4).
    public var foregroundProcess: (pid: Int32, name: String, args: [String])? {
        guard let pid = surfaceView.foregroundPID else { return nil }
        var buf = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return Self.shortName(of: pid).map { (pid, $0, []) } }
        return (pid, String(cString: buf), Self.arguments(of: pid))
    }

    /// Of root's processes (top, sudo) macOS tells others only this.
    private static func shortName(of pid: pid_t) -> String? {
        var k = kinfo_proc(), n = MemoryLayout<kinfo_proc>.stride, mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &k, &n, nil, 0) == 0, n > 0 else { return nil }
        let s = withUnsafeBytes(of: k.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return s.isEmpty ? nil : s
    }

    /// The tmux client drawing in this terminal: the foreground process, or one below it that
    /// runs tmux in a terminal of its own and passes it through (agent-deck). Control-mode
    /// clients draw nothing.
    public var tmuxClient: TmuxClient? { surfaceView.foregroundPID.flatMap { Self.tmuxClient(from: $0) } }
    public typealias TmuxClient = (pid: Int32, tty: String, executable: String, args: [String])
    public static func tmuxClient(from first: Int32) -> TmuxClient? {
        self.first(from: first) { pid in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            let executable = String(cString: path)
            guard (executable as NSString).lastPathComponent == "tmux" else { return nil }
            let args = Self.arguments(of: pid)
            guard !args.contains(where: { $0.hasPrefix("-C") }), let tty = Self.terminal(of: pid) else { return nil }
            return (pid, tty, executable, args)
        }
    }

    /// Of a process and those below it, nearest first, the first that `look` has an answer for.
    public static func first<T>(from pid: Int32, _ look: (Int32) -> T?) -> T? {
        var queue = [pid], seen = 0
        while !queue.isEmpty, seen < 200 {
            let pid = queue.removeFirst()
            seen += 1
            if let t = look(pid) { return t }
            var children = [pid_t](repeating: 0, count: 256)
            let n = proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size))
            queue += children.prefix(max(0, min(Int(n), children.count))).filter { $0 > 0 }
        }
        return nil
    }

    private static func about(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }
    private static func terminal(of pid: Int32) -> String? {
        about(pid).flatMap { devname(dev_t(bitPattern: $0.e_tdev), S_IFCHR) }.map { "/dev/" + String(cString: $0) }
    }
    /// When a process began.
    public static func since(_ pid: Int32) -> Date? {
        about(pid).map { Date(timeIntervalSince1970: TimeInterval($0.pbi_start_tvsec) + TimeInterval($0.pbi_start_tvusec) / 1_000_000) }
    }

    /// A process's argv (`KERN_PROCARGS2`: argc, the executable path, padding, argv, then the
    /// environment), or [] when it cannot be read.
    public static func arguments(of pid: Int32) -> [String] { strings(of: pid).args }

    /// What a process of this user was started with in its environment.
    public static func environment(of pid: Int32, _ name: String) -> String? {
        strings(of: pid).environment.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
    }

    private static func strings(of pid: Int32) -> (args: [String], environment: [String]) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return ([], []) }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return ([], []) }
        let argc = buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        while i < size && buf[i] != 0 { i += 1 }        // executable path
        while i < size && buf[i] == 0 { i += 1 }        // padding
        var all: [String] = []
        // The environment ends with an empty string. A program that has given itself a shorter name,
        // as Pi does, leaves zeros between that and its environment.
        while i < size {
            if all.count == Int(argc) { while i < size && buf[i] == 0 { i += 1 } }
            guard i < size, all.count < Int(argc) || buf[i] != 0 else { break }
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            all.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return (Array(all.prefix(Int(argc))), Array(all.dropFirst(Int(argc))))
    }

    /// A server's terminal (§6.4): Finder files and images dropped on it, or pasted when the
    /// clipboard holds no text, go here instead of becoming local paths. Return false to
    /// let the terminal do what it does without it.
    public var onUpload: ((TerminalUpload) -> Bool)? {
        get { surfaceView.onUpload }
        set { surfaceView.onUpload = newValue }
    }

    /// Bracketed paste (not typing).
    public func paste(_ text: String) {
        surfaceView.pasteText(text)
    }

    /// Types text into the terminal as keyboard input (not a paste), optionally followed by
    /// Return — e.g. `cd '/path'` from the file sidebar.
    public func typeText(_ text: String, pressReturn: Bool = false) {
        surfaceView.typeText(text, pressReturn: pressReturn)
    }

    /// Presses a key for a program (technical-design.md §14.7).
    public func press(_ key: TerminalKey) { surfaceView.press(key) }

    /// A program reads a line without showing it: a password (§21.9). Only one of this Mac's
    /// programs, ssh among them, can be seen to.
    public var readsSecret: Bool { surfaceView.hostIO.readsSecret }

    /// The live screen, wherever the view is scrolled to, with all of the history above it or
    /// without: soft-wrapped rows are one line.
    public func text(history: Bool) -> String? { surfaceView.text(history: history) }

    /// A local terminal's shell is at its prompt: it alone is in the foreground.
    public var atShellPrompt: Bool { surfaceView.hostIO.atShellPrompt }

    /// A ghostty binding action, e.g. `copy_to_clipboard`, `increase_font_size:1`.
    public func runBindingAction(_ name: String) {
        surfaceView.bindingAction(name)
    }

    /// The size of the text now, in points: the configuration's, or what ⌘+ and ⌘− made of it.
    public var fontSize: Double { surfaceView.fontSize }
    /// Another size than the configuration's, as ⌘+ sets it: ⌘0 goes back.
    public func setFontSize(_ points: Double) { surfaceView.bindingAction("set_font_size:\(points)") }

    // MARK: Search (technical-design.md §4.6). Each surface searches its own scrollback.

    /// Asks libghostty to start a search; it answers with `.searchStarted`.
    public func startSearch() { surfaceView.bindingAction("start_search") }
    /// Starts a search for the selected text (`.searchStarted` carries it).
    public func searchSelection() { surfaceView.bindingAction("search_selection") }
    /// Searches for `needle` (ASCII case-insensitive); an empty needle stops the search.
    public func search(_ needle: String) {
        let flat = needle.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        surfaceView.bindingAction("search:" + flat)
    }
    public func searchNext() { surfaceView.bindingAction("navigate_search:next") }
    public func searchPrevious() { surfaceView.bindingAction("navigate_search:previous") }
    public func endSearch() { surfaceView.bindingAction("end_search") }

    /// Looks at the process's output before the terminal does (on the terminal's reader
    /// thread) and returns the part that is the terminal's; nil leaves the chunk as it is.
    public func tapOutput(_ tap: (@Sendable (UnsafeRawBufferPointer) -> Data?)?) { surfaceView.hostIO.setTap(tap) }

    /// A transfer in the terminal (technical-design.md §6.6): what looks at the output for one
    /// starting (after the tap, on the same thread).
    public func watchOutput(_ watch: TerminalWatch?) { surfaceView.hostIO.setWatch(watch) }
    /// The way in for a transfer carTerm starts itself, and for the watch's takeovers.
    public var port: TerminalPort { surfaceView.hostIO.port }

    /// Writes to the terminal's process as if typed, from any thread.
    public var processWriter: @Sendable (Data) -> Void {
        let io = surfaceView.hostIO
        return { io.writeToChild($0) }
    }

    /// The grid a terminal view of `size` (points) would have, and the size whose grid is
    /// exactly `cols` x `rows`: cells plus libghostty's 2 pt padding on each side. nil until
    /// the cell size is known.
    public func grid(for size: NSSize) -> (cols: Int, rows: Int)? { surfaceView.grid(for: size) }
    public func viewSize(cols: Int, rows: Int) -> NSSize? { surfaceView.viewSize(cols: cols, rows: rows) }

    /// The terminal has so many cells, whatever its view's size; nil: as many as fit the view
    /// (technical-design.md §22.5).
    public var fixedGrid: TerminalGrid? {
        get { surfaceView.fixedGrid }
        set { surfaceView.fixedGrid = newValue }
    }
    /// The mouse of another device, on a cell: nothing for programs that do not use it.
    public func click(column: Int, row: Int) { surfaceView.click(column: column, row: row) }
    /// Its wheel, by so many lines, up when positive; for full-screen programs.
    public func wheel(lines: Int, column: Int, row: Int) { surfaceView.wheel(lines: lines, column: column, row: row) }

    /// Columns and rows of the grid libghostty last reported.
    public var gridSize: (cols: Int, rows: Int) { let z = surfaceView.hostIO.size; return (Int(z.cols), Int(z.rows)) }

    /// The program asked for mouse events (mouse reporting on): it gets wheel events, horizontal
    /// ones included.
    public var isMouseCaptured: Bool { surfaceView.isMouseCaptured }

    #if DEBUG
    /// The visible screen as text (debug self-tests).
    public var selectedTextForTests: String? { surfaceView.selectedText }
    public var visibleTextForTests: String? { surfaceView.visibleText() }
    /// The middle of a cell, in the terminal view's coordinates (the inverse of SurfaceView.cell(at:)).
    public func pointForTests(row: Int, column: Int) -> NSPoint {
        let m = surfaceView.rowMetrics
        let scale = surfaceView.window?.backingScaleFactor ?? 2
        let cw = surfaceView.cellWidthPixels / scale
        return NSPoint(x: TerminalConfig.padding.left + (CGFloat(column) + 0.5) * cw, y: surfaceView.frame.height - TerminalConfig.padding.top - (CGFloat(row) + 0.5) * m.cellHeight)
    }
    public var gridForTests: String { let z = surfaceView.hostIO.size; return "\(z.cols)x\(z.rows)" }
    public var isAdoptedForTests: Bool { (surfaceView.hostIO.itsProgram as? HostPTY)?.isAdopted ?? false }
    public var leaderForTests: pid_t { (surfaceView.hostIO.itsProgram as? HostPTY)?.pid ?? 0 }
    public var foregroundForTests: String { surfaceView.foregroundPID.map(Self.name(of:)) ?? "" }
    private static func name(of pid: pid_t) -> String {
        var b = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &b, 256) > 0 ? b.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : ""
    }

    /// What this terminal shows, against what the run before took from its own.
    public func differenceForTests() async -> String? {
        let io = surfaceView.hostIO
        // Output that comes while the terminal is asked goes nowhere: the reader waits.
        guard let before = adoptedForTests, io.hold() else { return nil }
        defer { io.resume() }
        guard let now = await surfaceView.screen(palette: TerminalEngine.shared.palette(of: self)) else { return nil }
        await Task.detached { io.replay(now.fullAgain) }.value
        func lines(_ d: Data) -> [String] { String(decoding: d, as: UTF8.self).components(separatedBy: "\r\n") }
        func compare(_ a: TerminalScreen.Side?, _ b: TerminalScreen.Side?, _ name: String) -> String {
            guard let a, let b else { return (a == nil) == (b == nil) ? "" : "\(name): only one; " }
            let x = lines(a.text), y = lines(b.text)
            var s = "\(name) \(x.count) rows "
            if a.text == b.text { s += "same" } else if let i = zip(x, y).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
                s += "differ at \(i) of \(y.count): \(x[i].debugDescription.prefix(160)) | \(y[i].debugDescription.prefix(160))"
            } else { s += "against \(y.count)" }
            var p = a, q = b
            p.text = Data(); q.text = Data()
            return s + (p == q ? "; " : " cursor and pen \(p) | \(q); ")
        }
        return compare(before.main, now.main, "main") + compare(before.full, now.full, "full")
            + (before.modes == now.modes ? "modes same" : "modes \(before.modes) | \(now.modes)")
            + (before.region == now.region ? "" : " region \(before.region ?? "-") | \(now.region ?? "-")")
            + (before.marks == now.marks ? "" : " marks \(before.marks) | \(now.marks)") + (before.typed == now.typed ? "" : " typed \(before.typed.count) | \(now.typed.count)")
    }
    var adoptedForTests: TerminalScreen?
    /// What an update takes over of this terminal, and how long it takes to get and to show.
    public func costForTests() async -> (bytes: Int, get: Duration, show: Duration)? {
        let io = surfaceView.hostIO
        guard io.hold() else { return nil }
        defer { io.resume() }
        let t = ContinuousClock.now
        guard let s = await surfaceView.screen(palette: TerminalEngine.shared.palette(of: self)) else { return nil }
        let u = ContinuousClock.now, size = io.size
        let d = s.sequences(columns: Int(size.cols), rows: Int(size.rows))
        await Task.detached { io.replay(d) }.value
        return (d.count, t.duration(to: u), u.duration(to: .now))
    }
    public var marksForTests: CommandMarks { surfaceView.commandMarks() }
    /// Whether the terminal itself would act on this key press (a libghostty binding).
    public func isBindingForTests(_ event: NSEvent) -> Bool { surfaceView.isBinding(event) }
    /// Columns x rows the pty was last given.
    public var gridSizeForTests: String { let z = surfaceView.hostIO.size; return "\(z.cols)x\(z.rows)" }
    #endif

    /// Colours and trigger rules of this terminal alone (its profile's, technical-design.md
    /// §18.2); nil: the app's.
    public var outputStyle: OutputStyle? {
        get { outputStyleBox?.value }
        set { outputStyleBox?.value = newValue }
    }
    var outputStyleBox: OutputStyleBox?

    /// Set by the engine: the output stream's parser (alternate screen state).
    var highlighter: OutputHighlighter?

    /// A full-screen program (tmux, vim) is on the alternate screen.
    public var isAlternateScreen: Bool { highlighter?.isAlternateScreen ?? false }

    /// The terminal's plain output by line, for triggers (technical-design.md §17.3): called
    /// on the reader thread once per read, with the lines that ended and what stands
    /// unfinished at its end (when some rule asks for that), as bytes.
    /// `onOutputLines` gets the lines even when no trigger asks for them (while logging in).
    public var alwaysOutputLines: Bool {
        get { highlighter?.linesAlways ?? false }
        set { highlighter?.linesAlways = newValue }
    }

    public var onOutputLines: (@Sendable (_ lines: [[UInt8]], _ unfinished: [UInt8]?) -> Void)? {
        get { highlighter?.onLines }
        set { highlighter?.onLines = newValue }
    }

    /// Return was pressed (or a paste held one) in this terminal: called on libghostty's IO
    /// thread. For probing the directory just after a command (technical-design.md §7.1).
    public var onReturnKey: (@Sendable () -> Void)? {
        get { surfaceView.hostIO.onReturn }
        set { surfaceView.hostIO.onReturn = newValue }
    }

    /// What the view shows now, to find things in and to draw over. Output waits until
    /// `resumeOutput()`, so that it stays true; nil when the screen does not come to rest.
    public func holdScreen() -> ScreenText? {
        guard surfaceView.hostIO.hold() else { return nil }
        guard let s = surfaceView.screenText() else { surfaceView.hostIO.resume(); return nil }
        return s
    }
    public func resumeOutput() { surfaceView.hostIO.resume() }
    /// The same while the output is held, after scrolling.
    public func heldScreen() -> ScreenText? { surfaceView.screenText() }

    // MARK: On a phone (technical-design.md §21.3)

    /// What the terminal shows, with up to `lines` lines, and from there on every change, to
    /// `mirror` (one for each `id`): nothing is missing between the two, and nothing comes twice.
    /// nil: the terminal does not come to rest just now.
    public func picture(lines: Int, id: Int, mirror: @escaping @Sendable (TerminalMirrorEvent) -> Void) async -> TerminalPicture? {
        let io = surfaceView.hostIO
        // One at a time: two phones may look at the same tab.
        guard !takesPicture else { return nil }
        takesPicture = true
        defer { takesPicture = false }
        io.setMirror(id, nil)
        var rests = false
        for _ in 0..<30 {
            if isClosed { return nil }
            if io.hold(.picture) {
                if !io.endsMidway { rests = true; break }
                io.resume(.picture)
            }
            try? await Task.sleep(for: .milliseconds(3))
        }
        guard rests else { return nil }
        defer { io.resume(.picture) }
        guard let p = await surfaceView.picture(lines: lines, palette: TerminalEngine.shared.palette(of: self)), !isClosed else { return nil }
        io.setMirror(id, mirror)
        return TerminalPicture(columns: p.screen.columns, rows: p.screen.rows, data: p.screen.sequences(columns: p.screen.columns, rows: p.screen.rows) + io.pictureNotes,
                               isFullScreen: p.screen.full != nil, hasMore: p.more, total: surfaceView.position?.total)
    }
    private var takesPicture = false
    public func endMirror(_ id: Int) { surfaceView.hostIO.setMirror(id, nil) }

    /// The output of the last command that printed something (technical-design.md §13).
    public func lastOutput() -> LastOutput.Found? {
        LastOutput.find(lines: surfaceView.linesToCursor(), typed: surfaceView.typedLines, marks: surfaceView.commandMarks())
    }
    /// What is selected, and the row of the view it begins on (nil: it begins elsewhere).
    public var selection: (text: String, row: Int?, last: Int?)? { surfaceView.selection }
    /// The live screen's row the cursor's line begins on.
    public var cursorRow: Int? { surfaceView.cursorLine()?.first }

    /// Text of visible row `y` (0 = top), trailing blanks removed.
    public func visibleRow(_ y: Int) -> String { surfaceView.viewportRow(y) ?? "" }
    /// The row at the top of the view and how many there are with the history, now (the
    /// `.scrollbar` event tells a frame later).
    public var position: (top: Int, total: Int)? { surfaceView.position }
    /// Whether each of these, all the visible rows, goes on in the next.
    public func visibleWraps(_ rows: [String]) -> [Bool] { surfaceView.viewportWraps(rows) }
    /// Text of a row counted from the beginning of the history.
    public func row(_ y: Int) -> String { surfaceView.screenRow(y) ?? "" }
    /// Selects the whole output that visible row `y` is in; false when no command printed it.
    public func selectOutput(at y: Int) -> Bool { surfaceView.selectOutput(at: y) }
    /// The width of a cell in points, at the font size of the moment.
    public var cellWidth: CGFloat { surfaceView.cellWidthPixels / (surfaceView.window?.backingScaleFactor ?? 2) }
    /// Return at the prompt of a shell that marks its commands: the line, the row of the live
    /// screen it starts in, and what is known of the prompt.
    public var onCommandTyped: ((String, Int, CommandMarks) -> Void)? {
        get { surfaceView.onCommandTyped }
        set { surfaceView.onCommandTyped = newValue }
    }
    /// A command is running, by the shell's own marks.
    public var isCommandRunning: Bool { surfaceView.commandMarks().running }
    public var commandMarks: CommandMarks { surfaceView.commandMarks() }

    /// Each frame, as it gets on the screen; only while `isDrawing`.
    public var onFrame: (() -> Void)? {
        get { surfaceView.onFrame }
        set { surfaceView.onFrame = newValue }
    }
    public var isDrawing: Bool { surfaceView.rendering }

    #if DEBUG
    /// Whether libghostty was told this terminal is on screen (it draws only then).
    public var isRenderingForTests: Bool { surfaceView.rendering }
    #endif

    // MARK: Programs that outlive carTerm (technical-design.md §20.3)

    /// Hands what the terminal shows to the keeper, which holds its program: carTerm is about
    /// to go. After `TerminalEngine.stopReading()`. `reports`: what the program said of itself
    /// (§5.9). `soon`: carTerm comes back at once. false: the program goes on without its
    /// picture (or has just ended).
    public func handOver(reports: [ProgramReport], soon: Bool = true) async -> Bool {
        isHandedOver = true
        let io = surfaceView.hostIO
        // A picker (§13 快速选取) may hold the output back.
        io.resumeAll()
        guard let program = io.itsProgram, let rest = await program.rest() else { return false }
        let look = TerminalEngine.shared.look(of: self)
        guard var s = await surfaceView.screen(palette: TerminalEngine.shared.palette(of: self)) else {
            program.leave(look, showing: nil, soon: soon)
            return false
        }
        s.unfinished = rest
        s.reports = reports
        let m = TerminalMemory.holding(s)
        if let m { program.keep(m) }
        program.leave(look, showing: s, soon: soon)
        guard m != nil else { return false }
        return true
    }

    /// What an earlier run showed is being put back.
    public var isReplaying: Bool { surfaceView.isReplaying }

    /// The keeper forgets this program: it ends with carTerm.
    public func endsWithApp() { surfaceView.hostIO.itsProgram?.endWithApp() }

    /// To the keeper (again), with its last output.
    public func keepAgain() { surfaceView.hostIO.keepAgain() }

    /// Rows on screen, row height in points, and the first row's top inside the view.
    public var rowMetrics: (rows: Int, columns: Int, cellHeight: CGFloat, top: CGFloat) { surfaceView.rowMetrics }

    /// Frees the libghostty surface (terminating its child) and ends the event stream.
    /// Its program is to go on without this carTerm.
    private(set) var isHandedOver = false

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        surfaceView.emit = nil
        surfaceView.free()
        continuation.finish()
        TerminalEngine.shared.surfaceClosed(self)
    }
}
