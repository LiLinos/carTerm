import CarTermPTY
import Darwin
import Foundation
import os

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

/// The programs of this Mac's terminals: run by the service while it is on (technical-design.md
/// §23.8), else by carTerm itself (§4.7). Their pseudo-terminals are held by the keeper as well
/// (§20.2).
final class LocalPrograms: ProgramHost, @unchecked Sendable {
    private let version: String, integrationDir: String?
    private let stop = HostPTY.Stop()
    /// Set at launch, before the first program; nil: programs end with carTerm.
    var keeper: ProgramKeeper?
    /// Set at launch as well; nil: there is none.
    var service: ProgramService?
    var wantsMemory: Bool { keeper != nil }

    /// `version`, `integrationDir`: libghostty's, for `HostLaunch.environment`.
    init(version: String, integrationDir: String?) {
        self.version = version
        self.integrationDir = integrationDir
    }

    /// How a command, or nil: the login shell, is started.
    func launch(_ command: String?, _ environment: [String: String], in directory: String?) -> (argv: [String], environment: [String: String], directory: String) {
        let user = HostLaunch.User.current
        // login's "Last login: … on ttys…" only belongs above the user's own shell; ssh and
        // docker tabs would start with it (§5.11).
        let argv = HostLaunch.argv(command: command, user: user,
                                   hushLogin: command != nil || FileManager.default.fileExists(atPath: user.home + "/.hushlogin"))
        let env = HostLaunch.environment(base: ProcessInfo.processInfo.environment, command: command, user: user,
                                         version: version, integrationDir: integrationDir, extra: environment)
        return (argv, env, directory ?? user.home)
    }

    func start(_ r: ProgramRequest) -> (any TerminalProgram)? {
        let (argv, env, directory) = launch(r.command, r.environment, in: r.directory)
        if let service, let t = service.open(r.id, argv: argv, environment: env, directory: directory, size: r.size) {
            return HostPTY(t, id: r.id, keeper: keeper, service: service, stop: stop)
        }
        let p = HostPTY.spawn(argv: argv, environment: env, cwd: directory, cols: r.size.cols, rows: r.size.rows,
                             pxWidth: r.size.pxWidth, pxHeight: r.size.pxHeight, id: r.id, keeper: keeper, stop: stop)
        p?.service = service
        return p
    }

    func adopt(_ p: LeftProgram, want: ProgramPast.What) -> (program: any TerminalProgram, past: ProgramPast?)? {
        if p.isInService, let service, let (t, past) = service.attach(p.id, want: want, far: p.takesOver) {
            if p.master >= 0 { close(p.master) }
            return (HostPTY(t, id: p.id, keeper: keeper, service: service, stop: stop, isAdopted: true), past)
        }
        guard p.master >= 0 else { return nil }
        let own = HostPTY.adopt(p, keeper: keeper, stop: stop)
        own.service = service
        return (own, nil)
    }

    func stopReading() { stop.ask() }
}

/// One pseudo-terminal child (technical-design.md §4.7). Output is read on a thread of its
/// own; input is written on a serial queue. Thread-safe.
final class HostPTY: TerminalProgram, @unchecked Sendable {
    let pid: pid_t
    /// What the keeper knows it by (technical-design.md §20.2): the tab's id.
    private let id: UUID
    private let keeper: ProgramKeeper?
    /// Otherwise the service's, or that of a run before.
    private let isChild: Bool
    /// An earlier run left it.
    let isAdopted: Bool
    private let master: Int32
    private let lineLock = NSLock()
    private var _line: ServiceLine?
    /// To the service, when that has the program: output comes from there, and a new size goes
    /// there. Everything else is done on `master`, which it gave us (technical-design.md §23.8).
    private var line: ServiceLine? { lineLock.withLock { _line } }
    /// Where the program could go on; set before the terminal is used.
    var service: ProgramService?
    private let lock = NSLock()
    private var masterOpen = true
    /// Set once waitpid has collected the child: its pid may then belong to someone else.
    private var reaped = false
    private let writes = DispatchQueue(label: "dev.carterm.pty-write")
    private let started = ContinuousClock.now
    private let stop: Stop

    private init(pid: pid_t, isChild: Bool, master: Int32, id: UUID, keeper: ProgramKeeper?, stop: Stop) {
        self.pid = pid
        self.isChild = isChild
        isAdopted = !isChild
        self.master = master
        self.id = id
        self.keeper = keeper
        self.stop = stop
    }

    /// One that the service has.
    init(_ t: ProgramService.Terminal, id: UUID, keeper: ProgramKeeper?, service: ProgramService?, stop: Stop, isAdopted: Bool = false) {
        pid = t.pid
        isChild = false
        self.isAdopted = isAdopted
        master = t.master
        _line = t.line
        self.id = id
        self.keeper = keeper
        self.service = service
        self.stop = stop
    }

    /// The terminal of a program that went on without the carTerm that started it. Its exit
    /// status is not ours to have (login's is always 0 anyway, §4.7).
    static func adopt(_ held: LeftProgram, keeper: ProgramKeeper?, stop: Stop = Stop()) -> HostPTY {
        // -1 once the program has ended; what it printed last can still be read.
        HostPTY(pid: carterm_pty_session(held.master), isChild: false, master: held.master, id: held.id, keeper: keeper, stop: stop)
    }

    /// The keeper holds this terminal too, with what it shows.
    func keep(_ memory: TerminalMemory?) {
        lock.withLock { if masterOpen, !hungUp { keeper?.keep(id, master: master, memory: memory?.fd) } }
    }
    func endWithApp() {
        line?.bind()
        lock.withLock { if !hungUp { keeper?.drop(id) } }
    }
    /// Closed here, or its program has ended. The tab's next terminal has the same id: what is
    /// left of this one must not take that away from the keeper.
    private var hungUp = false
    private func leaveKeeper() {
        lock.withLock {
            guard !hungUp else { return }
            hungUp = true
            keeper?.drop(id)
            service?.gone(id)
        }
    }

    /// Starts `argv[0]` on a new terminal of `cols` x `rows`.
    static func spawn(argv: [String], environment: [String: String], cwd: String,
                      cols: UInt16, rows: UInt16, pxWidth: UInt32 = 0, pxHeight: UInt32 = 0,
                      id: UUID = UUID(), keeper: ProgramKeeper? = nil, stop: Stop = Stop()) -> HostPTY? {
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
        return HostPTY(pid: pid, isChild: true, master: fd, id: id, keeper: keeper, stop: stop)
    }

    func start(first begin: (@Sendable () -> Data)? = nil,
               midway: (@Sendable () -> Bool)? = nil, waiting: (@Sendable (_ hasMore: (Int32) -> Bool) -> Void)? = nil,
               alone: (@Sendable () -> Void)? = nil,
               output: @escaping @Sendable (UnsafeRawBufferPointer) -> Void,
               exit: @escaping @Sendable (_ code: Int32, _ runtimeMs: UInt64) -> Void) {
        let t = Thread { [self] in
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            // The beginning of a line at the start of `buf`, read but not handed on yet.
            var kept = 0
            // What the last read ended with stands in `buf` until the next one.
            var last = 0
            if let d = begin?(), !d.isEmpty, d.count < Self.gatherLimit {
                buf.replaceSubrange(0..<d.count, with: d)
                kept = d.count
            }
            var patience = Self.patience
            while true {
                if kept == 0 { waiting?(hasMore) }
                if kept == 0, isStopped() {
                    let cut = buf.withUnsafeBytes { TerminalScreen.unfinished(UnsafeRawBufferPointer(rebasing: $0[0..<last])) }
                    // A sequence that began before the last read (an image, a long copy): its
                    // end comes first, if it comes soon.
                    if cut == 0, patience > 0, midway?() == true {
                        patience -= 1
                        guard hasMore(within: 10) else { continue }
                    } else {
                        park(Data(buf[(last - cut)..<last]))
                    }
                }
                let first = kept > 0 ? kept : buf.withUnsafeMutableBytes { read($0) }
                if first > 0 {
                    let n = buf.withUnsafeMutableBytes { gather(first, into: $0) }
                    // Full: the line cut there goes with what follows.
                    var whole = n
                    if n >= Self.gatherLimit, !stop.isSet, let end = buf[..<n].lastIndex(of: 0x0A) { whole = end + 1 }
                    // A pool per read: colouring and triggers use NSRegularExpression and
                    // NSString, whose autoreleased objects a bare thread keeps until it ends —
                    // 2 GB for two million lines of output (§4.8).
                    autoreleasepool {
                        buf.withUnsafeBytes { output(UnsafeRawBufferPointer(rebasing: $0[0..<whole])) }
                    }
                    kept = n - whole
                    last = whole
                    if kept > 0 { buf.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[whole..<n])) } }
                } else if first < 0 && errno == EINTR {
                    continue
                } else if lineIsLost() {
                    alone?()
                } else {
                    break    // EOF, or EIO once the slave side is gone
                }
            }
            let end = line?.exit
            let taken = line?.isTaken == true
            var status: Int32 = 0
            while isChild, waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            leaveKeeper()
            lock.withLock {
                reaped = true
                masterOpen = false
                close(master)
            }
            line?.finish()
            restLock.withLock { hasEnded = true }
            if let end { return exit(end.status, end.ms) }
            let ms = UInt64(max(0, (ContinuousClock.now - started).components.seconds) * 1000)
            if taken { return exit(Self.takenStatus, ms) }
            let code: Int32
            let sig = status & 0x7f
            if sig == 0 { code = (status >> 8) & 0xff } else { code = 128 + sig }
            exit(code, ms)
        }
        t.name = "carterm pty \(pid)"
        t.start()
    }

    // MARK: Where the output comes from

    private func read(_ b: UnsafeMutableRawBufferPointer) -> Int {
        line?.read(b.baseAddress!, b.count) ?? Darwin.read(master, b.baseAddress, b.count)
    }

    private func hasMore(within ms: Int32) -> Bool {
        if let line { return line.ready(within: ms) }
        var p = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, ms) > 0
    }

    /// Waits for something to read; true: the word to stop has come first.
    private func isStopped() -> Bool {
        guard let line else { return stop.comesBefore(master) }
        while !line.ready(within: 0) { if stop.comesBefore(line.fd) { return true } }
        return stop.isSet
    }

    /// Status when another carTerm took over the terminal (`ServerService.takenStatus`).
    static let takenStatus: Int32 = 253

    /// The line has ended, but not the program: the service is gone. The program's terminal is
    /// open here as well.
    private func lineIsLost() -> Bool {
        guard let l = line, l.exit == nil, !l.isTaken else { return false }
        lineLock.withLock { _line = nil }
        service?.lost()
        // It cannot do that any more.
        if lock.withLock({ hungUp }) { signal(SIGKILL) }
        return true
    }

    // MARK: Between two reads (technical-design.md §20.3)

    /// Wakes every reader thread out of its wait: carTerm is about to go, and what is not read
    /// stays for the next one.
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var ends: (read: Int32, write: Int32)?
        private var set = false
        var isSet: Bool { lock.withLock { set } }

        private func descriptors() -> (read: Int32, write: Int32)? {
            lock.withLock {
                if ends == nil {
                    var p: [Int32] = [-1, -1]
                    guard pipe(&p) == 0 else { return nil }
                    p.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
                    ends = (p[0], p[1])
                }
                return ends
            }
        }

        func ask() {
            guard let e = descriptors() else { return }
            lock.withLock { set = true }
            var b: UInt8 = 1
            _ = Darwin.write(e.write, &b, 1)
        }

        /// Waits until there is something to read from `fd`, or the word to stop: true then.
        func comesBefore(_ fd: Int32) -> Bool {
            guard let e = descriptors() else { return false }
            var p = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0), pollfd(fd: e.read, events: Int16(POLLIN), revents: 0)]
            while poll(&p, 2, -1) < 0 && errno == EINTR {}
            return p[1].revents != 0 && isSet
        }
    }
    private static let patience = 20

    private let restLock = NSLock()
    private var parked: Data?
    private var hasEnded = false

    /// For good: the process is about to end.
    private func park(_ unfinished: Data) -> Never {
        restLock.withLock { parked = unfinished }
        while true { sleep(1000) }
    }

    /// The reader thread stands between two reads, or gets there within a second.
    func rest() async -> Data? {
        for _ in 0..<500 {
            let (end, over) = restLock.withLock { (parked, hasEnded) }
            if end != nil || over { return end }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return nil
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
            let wait = !typed && buf[n - 1] != 0x0A && DispatchTime.now().uptimeNanoseconds < deadline
            guard hasMore(within: wait ? 1 : 0) else { break }
            let more = read(UnsafeMutableRawBufferPointer(rebasing: buf[n..<Self.gatherLimit]))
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

    func resize(_ s: TerminalSize) {
        size.withLock { $0 = s }
        if let line, line.resize(s) { return }
        lock.withLock {
            guard masterOpen else { return }
            _ = carterm_pty_resize(master, s.cols, s.rows, UInt16(clamping: s.pxWidth), UInt16(clamping: s.pxHeight))
        }
    }

    var foregroundPID: pid_t? {
        lock.withLock {
            guard masterOpen else { return nil }
            let p = carterm_pty_foreground(master)
            return p > 0 ? p : nil
        }
    }

    var readsSecret: Bool {
        lock.withLock {
            var t = termios()
            return masterOpen && tcgetattr(master, &t) == 0 && t.c_lflag & tcflag_t(ICANON) != 0 && t.c_lflag & tcflag_t(ECHO) == 0
        }
    }

    func leave(_ look: TerminalLook, showing: TerminalScreen?, soon: Bool) {
        if let line {
            _ = line.leave(seen: line.seen, look)
        } else if !soon, let service, let s = showing {
            var z = size.withLock { $0 }
            (z.cols, z.rows) = (UInt16(clamping: s.columns), UInt16(clamping: s.rows))
            lock.withLock { if masterOpen, !hungUp { service.take(id, master: master, size: z, look: look, shown: s.sequences(columns: s.columns, rows: s.rows) + s.unfinished) } }
        }
    }
    private let size = OSAllocatedUnfairLock<TerminalSize>(initialState: (80, 24, 0, 0))

    /// The reader thread then finishes on its own.
    func terminate() {
        leaveKeeper()
        // It hangs up, and sees to the rest.
        if let line, line.hangUp() { return }
        signal(SIGHUP)
        Self.timers.asyncAfter(deadline: .now() + 1) { [self] in signal(SIGKILL) }
    }

    /// Own serial queue: GCD's shared pool can be busy for seconds on a small machine.
    private static let timers = DispatchQueue(label: "dev.carterm.pty-timers")

    /// To the child's process group (it leads its own session) and the child, unless it has
    /// been reaped already.
    private func signal(_ sig: Int32) {
        lock.withLock {
            // One that is not our child may have ended, and its number be another's by now.
            guard !reaped, pid > 1, isChild || carterm_pty_session(master) == pid else { return }
            kill(-pid, sig)
            kill(pid, sig)
        }
    }
}
