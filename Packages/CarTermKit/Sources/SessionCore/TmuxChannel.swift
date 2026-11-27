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
    public static func command(session: String, socket: String? = nil) -> String {
        precondition(TmuxCommand.isValidSessionName(session))
        return "exec tmux\(option(socket)) -u -C new-session -A -s \(SSHCommandLine.shellQuote(session))"
    }

    /// The sessions on the host, one per line in `TmuxSessionInfo.format`; no server is no sessions.
    public static func listCommand(socket: String? = nil) -> String {
        "tmux\(option(socket)) list-sessions -F \(SSHCommandLine.shellQuote(TmuxSessionInfo.format)) 2>/dev/null; true"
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
}

/// One `tmux -C` process: a reader thread turning its output into events, and commands whose
/// answers come back in the order they were sent [S4]. Panes' output and command answers are
/// delivered on the reader thread, in stream order — a pane is rebuilt from a capture exactly
/// between the output before it and the output after (§15.6).
public final class TmuxChannel: @unchecked Sendable {
    public typealias Handler = @Sendable ([TmuxReply]) -> Void

    private let process = Process()
    private let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
    private let writes = DispatchQueue(label: "dev.carterm.tmux-write")
    private let lock = NSLock()
    /// Commands awaiting answers: how many blocks each expects, those so far, who wants them.
    private var pending: [(expected: Int, got: [TmuxReply], handler: Handler?)] = []
    private var closed = false
    private var stderrTail = Data()

    /// A pane's output. Reader thread.
    public var onOutput: (@Sendable (Int, Data) -> Void)?
    /// Everything else tmux says unasked, including the block that greets a new client
    /// (`.block(own: false)`: empty when attached, the reason when not). Reader thread.
    public var onEvent: (@Sendable (TmuxEvent) -> Void)?
    /// The process is gone: exit status and what it wrote to stderr. Reader thread.
    public var onClosed: (@Sendable (Int32, String) -> Void)?

    static let logger = Logger(subsystem: "dev.carterm.CarTerm", category: "tmux")

    public init(_ invocation: Invocation) {
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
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
            var parser = TmuxLineParser()
            let cap = 256 * 1024
            let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
            defer { buf.deallocate() }
            while true {
                let n = read(fd, buf, cap)
                if n > 0 {
                    for e in parser.feed(UnsafeRawBufferPointer(start: buf, count: n)) { deliver(e) }
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            process.waitUntilExit()
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            let (waiting, err) = lock.withLock { () -> ([Handler?], String) in
                closed = true
                defer { pending = [] }
                return (pending.map(\.handler), String(decoding: stderrTail, as: UTF8.self))
            }
            for h in waiting { h?([]) }
            onClosed?(process.terminationStatus, err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        t.name = "carterm tmux \(process.processIdentifier)"
        t.start()
    }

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
            onEvent?(e)
        }
    }

    /// Sends one command; `reply` gets its answer on the reader thread (ok false with no
    /// lines if the channel closed first).
    public func send(_ command: String, reply: (@Sendable (TmuxReply) -> Void)? = nil) {
        var handler: Handler?
        if let reply { handler = { got in reply(got.first ?? TmuxReply(ok: false, lines: [])) } }
        send(list: [command], reply: handler)
    }

    /// Sends several commands as one line: tmux runs them together, so their answers
    /// describe one moment. `reply` gets an answer per command up to the first that failed
    /// (none if the channel closed first).
    public func send(list commands: [String], reply: Handler? = nil) {
        guard !commands.isEmpty else { reply?([]); return }
        let line = Data((commands.joined(separator: " ; ") + "\n").utf8)
        writes.async { [self] in
            let open = lock.withLock { () -> Bool in
                guard !closed else { return false }
                pending.append((commands.count, [], reply))
                return true
            }
            guard open else { reply?([]); return }
            write(line)
        }
    }

    private func write(_ data: Data) {
        let fd = stdinPipe.fileHandleForWriting.fileDescriptor
        data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 { if errno == EINTR { continue }; return }
                off += n
            }
        }
    }

    /// Leaves the session running: an empty line on stdin detaches a control client, and the
    /// pipe closing does the same if tmux no longer reads.
    public func detach() {
        writes.async { [self] in
            guard !lock.withLock({ closed }) else { return }
            write(Data("\n".utf8))
            try? stdinPipe.fileHandleForWriting.close()
        }
    }

    /// Kills the process (the ssh; the tmux server keeps the session).
    public func terminate() {
        if process.isRunning { process.terminate() }
    }
}
