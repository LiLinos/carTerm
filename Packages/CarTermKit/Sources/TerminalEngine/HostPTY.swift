import CarTermPTY
import Darwin
import Foundation

/// How a terminal's process is started (technical-design.md §4.7): the same command line
/// libghostty's exec backend builds on macOS (`termio/Exec.zig` at 5ebe501a).
public enum HostLaunch {
    public struct User: Sendable, Equatable {
        public var name: String
        public var home: String
        public var shell: String
        public init(name: String, home: String, shell: String) { self.name = name; self.home = home; self.shell = shell }

        /// The current user from the password database.
        public static var current: User {
            guard let pw = getpwuid(getuid()) else {
                return User(name: NSUserName(), home: NSHomeDirectory(), shell: "/bin/zsh")
            }
            let shell = String(cString: pw.pointee.pw_shell)
            return User(name: String(cString: pw.pointee.pw_name), home: String(cString: pw.pointee.pw_dir),
                        shell: shell.isEmpty ? "/bin/zsh" : shell)
        }
    }

    /// `login(1)` for a real login shell (macOS users keep their setup in login files), with
    /// bash `exec -l` so the command replaces it; `-q` when the user has ~/.hushlogin.
    /// `command` nil: the user's login shell.
    public static func argv(command: String?, user: User, hushLogin: Bool) -> [String] {
        var a = ["/usr/bin/login"]
        if hushLogin { a.append("-q") }
        a += ["-flp", user.name, "/bin/bash", "--noprofile", "--norc", "-c", "exec -l \(command ?? user.shell)"]
        return a
    }

    /// The child's environment: the app's (already cleaned up at launch, §5.1), the terminal
    /// identity libghostty would set, zsh's integration directory for a local zsh, then the
    /// session's own variables.
    public static func environment(base: [String: String], command: String?, user: User, version: String,
                                   integrationDir: String?, extra: [String: String]) -> [String: String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "ghostty"
        env["TERM_PROGRAM_VERSION"] = version
        // Shell integration for a local zsh (libghostty's setupZsh): our ZDOTDIR first; the
        // integration's .zshenv restores the user's from GHOSTTY_ZSH_ZDOTDIR.
        if command == nil, let dir = integrationDir, (user.shell as NSString).lastPathComponent == "zsh" {
            if let old = env["ZDOTDIR"] { env["GHOSTTY_ZSH_ZDOTDIR"] = old }
            env["ZDOTDIR"] = dir + "/zsh"
        }
        for (k, v) in extra { env[k] = v }
        return env
    }
}

/// One pseudo-terminal child (technical-design.md §4.7). Output is read on a thread of its
/// own; input is written on a serial queue. Thread-safe.
final class HostPTY: @unchecked Sendable {
    let pid: pid_t
    private let master: Int32
    private let lock = NSLock()
    private var masterOpen = true
    /// Set once waitpid has collected the child: its pid may then belong to someone else.
    private var reaped = false
    private let writes = DispatchQueue(label: "dev.carterm.pty-write")
    private let started = ContinuousClock.now

    private init(pid: pid_t, master: Int32) {
        self.pid = pid
        self.master = master
    }

    /// Starts `argv[0]` on a new terminal of `cols` x `rows`.
    static func spawn(argv: [String], environment: [String: String], cwd: String,
                      cols: UInt16, rows: UInt16, pxWidth: UInt32 = 0, pxHeight: UInt32 = 0) -> HostPTY? {
        guard let path = argv.first else { return nil }
        // C strings, built before fork (the child may not allocate).
        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }
        var fd: Int32 = -1
        var pid: pid_t = 0
        let r = cArgs.withUnsafeBufferPointer { a in
            cEnv.withUnsafeBufferPointer { e in
                carterm_pty_spawn(path, a.baseAddress, e.baseAddress, cwd, max(cols, 1), max(rows, 1),
                                  UInt16(clamping: pxWidth), UInt16(clamping: pxHeight), &fd, &pid)
            }
        }
        guard r == 0 else { return nil }
        // Our end must not leak into later children.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return HostPTY(pid: pid, master: fd)
    }

    /// Reads until the child is gone: `output` for every chunk (on the reader thread), then
    /// `exit` with the exit code (128 + signal when killed), also on the reader thread.
    func start(output: @escaping @Sendable (UnsafeRawBufferPointer) -> Void,
               exit: @escaping @Sendable (_ code: Int32, _ runtimeMs: UInt64) -> Void) {
        let t = Thread { [self] in
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            // The beginning of a line at the start of `buf`, read but not handed on yet.
            var kept = 0
            while true {
                let first = kept > 0 ? kept : buf.withUnsafeMutableBytes { read(master, $0.baseAddress, $0.count) }
                if first > 0 {
                    let n = buf.withUnsafeMutableBytes { gather(first, into: $0) }
                    // Full: the line cut there goes with what follows.
                    var whole = n
                    if n >= Self.gatherLimit, let end = buf[..<n].lastIndex(of: 0x0A) { whole = end + 1 }
                    // A pool per read: colouring and triggers use NSRegularExpression and
                    // NSString, whose autoreleased objects a bare thread keeps until it ends —
                    // 2 GB for two million lines of output (§4.8).
                    autoreleasepool {
                        buf.withUnsafeBytes { output(UnsafeRawBufferPointer(rebasing: $0[0..<whole])) }
                    }
                    kept = n - whole
                    if kept > 0 { buf.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[whole..<n])) } }
                } else if first < 0 && errno == EINTR {
                    continue
                } else {
                    break    // EOF, or EIO once the slave side is gone
                }
            }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            lock.withLock {
                reaped = true
                masterOpen = false
                close(master)
            }
            let code: Int32
            let sig = status & 0x7f
            if sig == 0 { code = (status >> 8) & 0xff } else { code = 128 + sig }
            let ms = UInt64(max(0, (ContinuousClock.now - started).components.seconds) * 1000)
            exit(code, ms)
        }
        t.name = "carterm pty \(pid)"
        t.start()
    }

    /// The kernel hands output on in pieces of a few bytes (a median of 8 during `seq`), cut
    /// anywhere. What is there already, or follows within a millisecond while the line is
    /// unfinished, is read along with it: colouring needs whole words and lines (§4.8). The
    /// echo of typing goes on at once. Returns the bytes now in `buf`.
    private func gather(_ first: Int, into buf: UnsafeMutableRawBufferPointer) -> Int {
        var n = first
        let typed = isEchoing
        let deadline = DispatchTime.now().uptimeNanoseconds + Self.gatherTime
        while n < Self.gatherLimit {
            var p = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            let wait = !typed && buf[n - 1] != 0x0A && DispatchTime.now().uptimeNanoseconds < deadline
            guard poll(&p, 1, wait ? 1 : 0) > 0, p.revents & Int16(POLLIN) != 0 else { break }
            let more = read(master, buf.baseAddress! + n, Self.gatherLimit - n)
            guard more > 0 else { break }        // the end of the output: the next read meets it again
            n += more
        }
        return n
    }
    static let gatherLimit = 8 * 1024
    private static let gatherTime: UInt64 = 2_000_000       // ns, for all waits of one read together

    /// When a key other than Return went to the child. A lock of its own: `lock` is held for as
    /// long as the child takes to read what is written to it, and it may be waiting for us to
    /// read what it wrote.
    private let typedLock = NSLock()
    private var typedAt: UInt64 = 0
    private var isEchoing: Bool {
        let at = typedLock.withLock { typedAt }
        return at > 0 && DispatchTime.now().uptimeNanoseconds &- at < 50_000_000
    }

    /// Bytes the terminal produced (keys, paste, replies to queries).
    func write(_ data: Data) {
        let ran = data.contains(0x0D) || data.contains(0x0A)
        typedLock.withLock { typedAt = ran ? 0 : DispatchTime.now().uptimeNanoseconds }
        writes.async { [self] in put(data) }
    }

    /// Returns once the bytes are in the kernel: a transfer in the terminal sends no faster
    /// than the other side reads (technical-design.md §6.6). Never on libghostty's IO thread.
    func writeAndWait(_ data: Data) {
        writes.sync { put(data) }
    }

    private func put(_ data: Data) {
        lock.withLock {
            guard masterOpen else { return }
            data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(master, raw.baseAddress! + off, raw.count - off)
                    if n < 0 { if errno == EINTR { continue }; return }
                    off += n
                }
            }
        }
    }

    func resize(cols: UInt16, rows: UInt16, pxWidth: UInt32, pxHeight: UInt32) {
        lock.withLock {
            guard masterOpen else { return }
            _ = carterm_pty_resize(master, cols, rows, UInt16(clamping: pxWidth), UInt16(clamping: pxHeight))
        }
    }

    /// The terminal's foreground process group leader, for the local directory probe.
    var foregroundPID: pid_t? {
        lock.withLock {
            guard masterOpen else { return nil }
            let p = carterm_pty_foreground(master)
            return p > 0 ? p : nil
        }
    }

    /// At a shell prompt: the foreground process group is the shell alone (§4.10).
    var atShellPrompt: Bool { foregroundPID.map(SchemeReport.isLoneShell) ?? false }

    /// Hangs up on the child's session like closing a terminal window; kills it if it is
    /// still there a second later. The reader thread then finishes on its own.
    func terminate() {
        signal(SIGHUP)
        Self.timers.asyncAfter(deadline: .now() + 1) { [self] in signal(SIGKILL) }
    }

    /// Own serial queue: GCD's shared pool can be busy for seconds on a small machine.
    private static let timers = DispatchQueue(label: "dev.carterm.pty-timers")

    /// To the child's process group (it leads its own session) and the child, unless it has
    /// been reaped already.
    private func signal(_ sig: Int32) {
        lock.withLock {
            guard !reaped else { return }
            kill(-pid, sig)
            kill(pid, sig)
        }
    }
}

/// Joins one surface to its pseudo-terminal (technical-design.md §4.7). libghostty calls
/// `received` / `resized` on its IO thread; the reader thread calls `output`. The surface
/// pointer is dropped under the lock before the surface is freed, so no write reaches a
/// freed surface.
final class HostIOBridge: @unchecked Sendable {
    /// Held while output is written into the surface, and to drop the surface before it is
    /// freed. Nothing else may take it: the write waits for libghostty's terminal lock, and
    /// libghostty's IO thread calls `received` / `resized` while holding that lock — one lock
    /// for both was an ABBA deadlock (technical-design.md §4.7).
    private let writeLock = NSLock()
    private var surface: UnsafeMutableRawPointer?
    /// The pty and the size: callbacks and the main thread, never across a write.
    private let stateLock = NSLock()
    private var pty: HostPTY?
    private var _size: (cols: UInt16, rows: UInt16, pxWidth: UInt32, pxHeight: UInt32) = (80, 24, 0, 0)
    /// The grid libghostty reported last (the child starts with it).
    var size: (cols: UInt16, rows: UInt16, pxWidth: UInt32, pxHeight: UInt32) { stateLock.withLock { _size } }
    /// Applied to each chunk of output before it reaches the terminal (§4.8 highlighting).
    var transform: (@Sendable (UnsafeRawBufferPointer) -> Data?)?
    /// After each chunk reached the terminal (on the reader thread).
    var afterOutput: (@Sendable () -> Void)?
    /// A terminal without a pty (a tmux pane, technical-design.md §15.3): what the terminal
    /// produces and its grid go here instead. Set before the surface exists; called on
    /// libghostty's IO thread.
    var sink: (@Sendable (Data) -> Void)?
    var onResize: (@Sendable (_ cols: UInt16, _ rows: UInt16) -> Void)?
    /// Sees each chunk of the child's output first and returns what is the terminal's (nil:
    /// all of it). tmux's control stream is taken out here (§15.2). Reader thread.
    private var tap: (@Sendable (UnsafeRawBufferPointer) -> Data?)?
    func setTap(_ t: (@Sendable (UnsafeRawBufferPointer) -> Data?)?) { stateLock.withLock { tap = t } }

    /// Types into the child (commands for tmux in control mode); nothing without a pty.
    func writeToChild(_ data: Data) { stateLock.withLock { pty }?.write(data) }

    func attach(surface: UnsafeMutableRawPointer) { writeLock.withLock { self.surface = surface } }
    func attach(pty: HostPTY) { stateLock.withLock { self.pty = pty } }

    // MARK: Output held back (technical-design.md §13 快速选取)

    /// While something is picked on the screen, what is on it stays: the reader thread waits
    /// before it goes on, and the program with it once the kernel's buffer is full.
    private let gate = NSCondition()
    private var held = false
    private var writing = false

    /// False: output is on its way in right now and does not end soon.
    func hold() -> Bool {
        gate.lock()
        defer { gate.unlock() }
        held = true
        let limit = Date(timeIntervalSinceNow: 0.2)
        while writing { if !gate.wait(until: limit) { held = false; gate.broadcast(); return false } }
        return true
    }
    func resume() {
        gate.lock()
        held = false
        gate.broadcast()
        gate.unlock()
    }
    private func passing(_ body: () -> Void) {
        gate.lock()
        while held || writing { gate.wait() }
        writing = true
        gate.unlock()
        body()
        gate.lock()
        writing = false
        gate.broadcast()
        gate.unlock()
    }

    /// Before the surface is freed: no more output (waits for a write in progress); returns
    /// the pty to hang up.
    func detach() -> HostPTY? {
        resume()
        writeLock.withLock { surface = nil }
        return stateLock.withLock {
            defer { pty = nil; takeover = nil; watch = nil }
            return pty
        }
    }

    var foregroundPID: pid_t? { stateLock.withLock { pty }?.foregroundPID }
    var atShellPrompt: Bool { stateLock.withLock { pty }?.atShellPrompt ?? false }

    /// Light/dark reports (technical-design.md §4.10) say what the terminal's colours are.
    private var dark = true
    /// Until then (uptime ns), reports were caused by carTerm's own config change: they do not
    /// go to a shell at its prompt, nor to a tmux pane, whose theme notices tmux sends itself.
    private var quietUntil: UInt64 = 0
    /// The terminal's colours are about to change to `dark` (or light) by carTerm.
    func schemeChanging(dark: Bool, quietFor seconds: Double = 2) {
        stateLock.withLock {
            self.dark = dark
            quietUntil = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1e9)
        }
    }
    /// A new terminal's colours (nothing to quiet: no program has asked yet).
    func setScheme(dark: Bool) { stateLock.withLock { self.dark = dark } }

    /// A carriage return went to the child (Return pressed, or pasted): a command may have
    /// run. libghostty's IO thread.
    private var _onReturn: (@Sendable () -> Void)?
    var onReturn: (@Sendable () -> Void)? {
        get { stateLock.withLock { _onReturn } }
        set { stateLock.withLock { _onReturn = newValue } }
    }

    // MARK: A transfer in the terminal (technical-design.md §6.6)

    /// Sees each chunk of output (after the tap, before colouring) for the start of a
    /// transfer. Reader thread.
    private var watch: TerminalWatch?
    func setWatch(_ w: TerminalWatch?) { stateLock.withLock { watch = w } }
    /// While set, it gets the output instead of the terminal and the input instead of the child.
    private var takeover: TerminalTakeover?
    /// For the takeover: show, send, release.
    let port = TerminalPort()
    init() { port.bridge = self }

    var isTakenOver: Bool { stateLock.withLock { takeover != nil } }

    func take(_ t: TerminalTakeover) -> Bool {
        stateLock.withLock {
            guard takeover == nil else { return false }
            takeover = t
            return true
        }
    }

    func release(_ t: TerminalTakeover?) {
        stateLock.withLock { if t == nil || takeover === t { takeover = nil } }
    }

    /// Text for the terminal from the takeover, on any thread but libghostty's IO thread
    /// (which calls `received` while holding the terminal's lock this write waits for).
    func show(_ data: Data) {
        guard !data.isEmpty else { return }
        passing {
            writeLock.withLock {
                guard let s = surface else { return }
                data.withUnsafeBytes { TerminalEngine.write(s, $0) }
            }
        }
        afterOutput?()
    }

    /// Bytes for the child from the takeover. `wait`: until they are in the kernel (a pty);
    /// a tmux pane's input is queued either way.
    func send(_ data: Data, wait: Bool) {
        guard !data.isEmpty else { return }
        if let p = stateLock.withLock({ pty }) {
            if wait { p.writeAndWait(data) } else { p.write(data) }
        } else {
            sink?(data)
        }
    }

    /// libghostty → child (keys, paste, replies). On libghostty's IO thread.
    func received(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.count > 0 else { return }
        if let t = stateLock.withLock({ takeover }) {
            t.input(bytes)
            return
        }
        if bytes.contains(0x0D), let r = onReturn { r() }
        let (p, quiet, dark) = stateLock.withLock { (pty, DispatchTime.now().uptimeNanoseconds < quietUntil, self.dark) }
        var data = Data(bytes)
        if SchemeReport.contains(data) {
            data = quiet && p?.atShellPrompt ?? true ? SchemeReport.strip(data) : SchemeReport.setting(data, dark: dark)
            if data.isEmpty { return }
        }
        if let p { p.write(data) } else { sink?(data) }
    }

    /// On libghostty's IO thread.
    func resized(cols: UInt16, rows: UInt16, pxWidth: UInt32, pxHeight: UInt32) {
        let p = stateLock.withLock { () -> HostPTY? in
            _size = (cols, rows, pxWidth, pxHeight)
            return pty
        }
        p?.resize(cols: cols, rows: rows, pxWidth: pxWidth, pxHeight: pxHeight)
        onResize?(cols, rows)
    }

    /// Child → terminal, on the reader thread. Colouring happens before the write lock.
    func output(_ bytes: UnsafeRawBufferPointer, write: (UnsafeMutableRawPointer, UnsafeRawBufferPointer) -> Void) {
        if let t = stateLock.withLock({ tap }), let own = t(bytes) {
            if !own.isEmpty { own.withUnsafeBytes { deliver($0, write: write) } }
            return
        }
        deliver(bytes, write: write)
    }

    private func deliver(_ bytes: UnsafeRawBufferPointer, write: (UnsafeMutableRawPointer, UnsafeRawBufferPointer) -> Void) {
        let (w, current) = stateLock.withLock { (watch, takeover) }
        if let current {
            current.output(bytes)
            return
        }
        if let w, let (shown, t) = w(bytes, port), take(t) {
            let n = max(0, min(shown, bytes.count))
            if n > 0 { plain(UnsafeRawBufferPointer(rebasing: bytes[..<n]), write: write) }
            if n < bytes.count { t.output(UnsafeRawBufferPointer(rebasing: bytes[n...])) }
            return
        }
        plain(bytes, write: write)
    }

    /// What a program says about itself (OSC 7501, §5.9), nil when the terminal was reset.
    /// Reader thread; the same report twice in a row comes once.
    var onProgramReport: (@Sendable (ProgramReport?) -> Void)?
    private var statusScanner = ProgramStatusScanner()
    private var lastReport: ProgramReport??

    private func plain(_ bytes: UnsafeRawBufferPointer, write: (UnsafeMutableRawPointer, UnsafeRawBufferPointer) -> Void) {
        for f in statusScanner.scan(bytes) {
            let report: ProgramReport?
            switch f {
            // Before libghostty sees this chunk: a program that asks for the device attributes
            // right after takes their answer coming first for a no. In a tmux pane tmux itself
            // gives that answer at once; ours would come too late, as stray input.
            case .query: stateLock.withLock({ pty })?.write(ProgramStatusScanner.answer); continue
            case .report(let r): report = r
            case .reset: report = nil
            }
            guard lastReport != .some(report) else { continue }
            lastReport = .some(report)
            onProgramReport?(report)
        }
        passing {
            let coloured = transform?(bytes)
            writeLock.withLock {
                guard let s = surface else { return }
                if let coloured {
                    coloured.withUnsafeBytes { write(s, $0) }
                } else {
                    write(s, bytes)
                }
            }
        }
        afterOutput?()
    }
}
