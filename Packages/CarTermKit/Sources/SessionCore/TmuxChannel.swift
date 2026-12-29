import Foundation
import os
import SSHControl

/// The answer to one command.
public struct TmuxReply: Equatable, Sendable {
    public var ok: Bool
    public var lines: [String]
    public init(ok: Bool, lines: [String]) { self.ok = ok; self.lines = lines }
}

/// How `tmux -C` is started for a session (technical-design.md §15.2).
public enum TmuxLaunch {
    /// The command for the host's shell: attach to `session`, creating it if it does not
    /// exist. `-u`: UTF-8 whatever the non-interactive shell's locale says. `socket` names a
    /// separate tmux server (`-L`, tests).
    /// `-CC` because it runs in the tab's terminal: tmux then marks the start and end of
    /// the control stream (`TmuxGateway`) and turns echo off.
    /// `binary`: another tmux than the one on the PATH (tests of other versions).
    ///
    /// A login shell follows: detaching (or the session ending) leaves the tab at the host's
    /// shell, still connected, as when `tmux -CC` was typed there by hand — not with the
    /// connection gone because the remote command was over.
    public static func command(session: String, socket: String? = nil, binary: String = "tmux") -> String {
        precondition(TmuxCommand.isValidSessionName(session))
        // Not `exec /bin/sh`: the shell after it is still to come. Words no shell reads anything
        // into, so one pair of quotes holds for every login shell.
        return "/bin/sh -c '\(SSHCommandLine.findTmux); exec \(binary)\(option(socket)) -u -CC new-session -A -s \(session)'; \(shellAfter)"
    }

    static let loginShell = #"exec "${SHELL:-/bin/sh}" -l"#
    /// Through /bin/sh: the login shell may be fish or csh, which `${SHELL:-…}` stops (§5.1).
    static let shellAfter = "exec /bin/sh -c '" + loginShell + "'"

    /// Whether a tab's command goes on to a shell when tmux is done (`command(session:)` does,
    /// and did before 0.7.7 without the /bin/sh; a bare `tmux -CC …` someone set as a host's
    /// command does not).
    public static func returnsToShell(_ command: String?) -> Bool {
        guard let command else { return false }
        return command.contains("; ") && command.contains(loginShell)
    }

    /// Whether a tab's command starts tmux in control mode again when it is run again
    /// (a reconnect brings the session's tabs back).
    public static func entersControlMode(_ command: String?) -> Bool {
        guard let command else { return false }
        // Also inside a wrapper: `zsh -l -c 'tmux -CC …'`.
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.drop { $0 == "'" || $0 == "\"" } }
        guard let i = words.firstIndex(where: { $0 == "tmux" || $0.hasSuffix("/tmux") }) else { return false }
        return words[i...].contains("-CC")
    }

    /// The same for a terminal that nobody makes tabs of: tmux as it is by itself.
    public static func plain(_ command: String) -> String { entersControlMode(command) ? command.replacingOccurrences(of: " -CC", with: "") : command }

    /// The sessions on the host, one per line in `TmuxSessionInfo.format`; no server is no sessions.
    /// `-u`: where the login has no UTF-8, tmux would print `_` for the tabs between the fields.
    public static func listCommand(socket: String? = nil, binary: String = "tmux") -> String {
        SSHCommandLine.shCommand("\(SSHCommandLine.findTmux); \(binary)\(option(socket)) -u list-sessions -F \(SSHCommandLine.shellQuote(TmuxSessionInfo.format)) 2>/dev/null; true")
    }

    private static func option(_ socket: String?) -> String {
        guard let socket else { return "" }
        precondition(TmuxCommand.isValidSessionName(socket))
        return " -L \(socket)"
    }

    /// Runs `command` where the tab's shell lives: over the master, in the container, or
    /// (nil target) in this Mac's login shell, which knows where tmux is installed.
    public static func invocation(_ target: SSHTarget?, controlPath: String, command: String,
                                  localShell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") -> Invocation {
        if let target { return SSHCommandLine.exec(target, controlPath: controlPath, command: command) }
        return Invocation(localShell, ["-l", "-c", command])
    }

    /// The tmux sessions on a host (none when it has no tmux or no server running).
    public static func sessions(on target: SSHTarget?, controlPath: String, socket: String? = nil,
                                binary: String = "tmux") async -> [TmuxSessionInfo] {
        let inv = invocation(target, controlPath: controlPath, command: listCommand(socket: socket, binary: binary))
        let r = await TimedProcess.run(inv.executable, inv.arguments, timeout: 8)
        return r.status == 0 ? TmuxSessionInfo.parseList(r.stdout) : []
    }
}

/// The control stream of one attached tmux client: bytes in, events out, and commands whose
/// answers come back in the order they were sent [S4]. Whoever owns the transport calls
/// `receive` from its reader thread; panes' output and command answers are delivered there,
/// in stream order — a pane is rebuilt from a capture exactly between the output before it
/// and the output after (§15.6).
public final class TmuxChannel: @unchecked Sendable {
    public typealias Handler = @Sendable ([TmuxReply]) -> Void

    private let write: @Sendable (Data) -> Void
    private let lock = NSLock()
    /// Commands awaiting answers: how many blocks each expects, those so far, who wants them.
    private var pending: [(expected: Int, got: [TmuxReply], handler: Handler?)] = []
    private var closed = false
    /// Only the reader thread touches it.
    private var parser = TmuxLineParser()
    /// tmux said `%exit`: the control stream ends with the `ESC \` that follows. Reader thread.
    public private(set) var hasExited = false

    /// A pane's output. Reader thread.
    public var onOutput: (@Sendable (Int, Data) -> Void)?
    /// Everything else tmux says unasked, including the block that greets a new client
    /// (`.block(own: false)`: empty when attached, the reason when not). Reader thread.
    public var onEvent: (@Sendable (TmuxEvent) -> Void)?

    static let logger = Logger(subsystem: "dev.carterm.CarTerm", category: "tmux")

    /// `write` sends bytes to tmux; it must not block for long and must keep their order
    /// (a pty's write queue does both).
    public init(write: @escaping @Sendable (Data) -> Void) {
        self.write = write
    }

    /// Bytes from tmux, in order. One thread at a time.
    public func receive(_ bytes: UnsafeRawBufferPointer) {
        for e in parser.feed(bytes) { deliver(e) }
    }

    /// The stream is over: commands still waiting get no answer.
    public func finish() {
        let waiting = lock.withLock { () -> [Handler?] in
            closed = true
            defer { pending = [] }
            return pending.map(\.handler)
        }
        for h in waiting { h?([]) }
    }

    public var isClosed: Bool { lock.withLock { closed } }

    private func deliver(_ e: TmuxEvent) {
        switch e {
        case .output(let pane, let data):
            onOutput?(pane, data)
        case .block(let ok, true, let lines):
            // One command's answer; a list is complete at its count or its first failure [S4].
            let done = lock.withLock { () -> (Handler?, [TmuxReply])? in
                guard !pending.isEmpty else { return nil }
                pending[0].got.append(TmuxReply(ok: ok, lines: lines))
                guard !ok || pending[0].got.count == pending[0].expected else { return nil }
                let p = pending.removeFirst()
                return (p.handler, p.got)
            }
            if let (h, got) = done { h?(got) }
        default:
            if case .exit = e { hasExited = true }
            onEvent?(e)
        }
    }

    /// Sends one command; `reply` gets its answer on the reader thread (ok false with no
    /// lines if the stream ended first).
    public func send(_ command: String, reply: (@Sendable (TmuxReply) -> Void)? = nil) {
        var handler: Handler?
        if let reply { handler = { got in reply(got.first ?? TmuxReply(ok: false, lines: [])) } }
        send(list: [command], reply: handler)
    }

    /// Sends several commands as one line: tmux runs them together, so their answers
    /// describe one moment. `reply` gets an answer per command up to the first that failed
    /// (none if the stream ended first).
    public func send(list commands: [String], reply: Handler? = nil) {
        guard !commands.isEmpty else { reply?([]); return }
        let line = Data((commands.joined(separator: " ; ") + "\n").utf8)
        // Queued and written under one lock: answers are matched by order.
        let open = lock.withLock { () -> Bool in
            guard !closed else { return false }
            pending.append((commands.count, [], reply))
            write(line)
            return true
        }
        if !open { reply?([]) }
    }

    /// Leaves the session running: tmux detaches a control client on an empty line.
    public func detach() {
        lock.withLock { if !closed { write(Data("\n".utf8)) } }
    }
}

/// `tmux -C` as a child process on pipes (tests; the app's channel runs inside a tab's
/// terminal, `TmuxGateway`).
public final class TmuxProcess: @unchecked Sendable {
    private let process = Process()
    private let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
    private let writes = DispatchQueue(label: "dev.carterm.tmux-write")
    private let lock = NSLock()
    private var stderrTail = Data()
    public private(set) var channel: TmuxChannel!
    /// The process is gone: exit status and what it wrote to stderr. Reader thread.
    public var onClosed: (@Sendable (Int32, String) -> Void)?

    public init(_ invocation: Invocation) {
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let fd = stdinPipe.fileHandleForWriting.fileDescriptor
        channel = TmuxChannel { [writes] data in
            writes.async {
                data.withUnsafeBytes { raw in
                    var off = 0
                    while off < raw.count {
                        let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                        if n < 0 { if errno == EINTR { continue }; return }
                        off += n
                    }
                }
            }
        }
    }

    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, !d.isEmpty else { return }
            self.lock.withLock {
                self.stderrTail.append(d)
                if self.stderrTail.count > 4096 { self.stderrTail = self.stderrTail.suffix(4096) }
            }
        }
        try process.run()
        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        let t = Thread { [self] in
            let cap = 256 * 1024
            let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
            defer { buf.deallocate() }
            while true {
                let n = read(fd, buf, cap)
                if n > 0 {
                    // Panes' output is coloured here too: a pool per read (see HostPTY).
                    autoreleasepool { channel.receive(UnsafeRawBufferPointer(start: buf, count: n)) }
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            process.waitUntilExit()
            // What the handler has not delivered yet is read here: stdout's end can come first.
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            let rest = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            channel.finish()
            let err = lock.withLock { () -> String in
                stderrTail.append(rest)
                return String(decoding: stderrTail.suffix(4096), as: UTF8.self)
            }
            onClosed?(process.terminationStatus, err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        t.name = "carterm tmux \(process.processIdentifier)"
        t.start()
    }
}
