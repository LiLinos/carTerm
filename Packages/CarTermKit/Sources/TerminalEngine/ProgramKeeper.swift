import CarTermPTY
import Darwin
import Foundation

/// Lets programs outlive carTerm (technical-design.md §20.2): a small process of its own,
/// `carterm-keeper`, holds a second descriptor of every terminal, so that a program is not hung
/// up on when carTerm goes, and hands them to the next carTerm. Thread-safe.
public final class ProgramKeeper: @unchecked Sendable {
    /// What a keeper held for a run that is gone.
    public struct Held: Sendable {
        public var id: UUID
        var master: Int32
        /// Shared memory with what the terminal showed (`TerminalMemory`).
        var memory: Int32?

        public func close() {
            Darwin.close(master)
            memory.map { _ = Darwin.close($0) }
        }
    }

    public let path: String
    /// Starts the keeper on a listening socket: an errno value, and its process.
    private let launch: @Sendable (_ listener: Int32) -> (error: Int32, pid: pid_t)
    private let queue = DispatchQueue(label: "dev.carterm.keeper")
    // On `queue`.
    private var socket: Int32 = -1
    private var watch: DispatchSourceRead?
    private var starts = 0
    private var ended = false
    /// The keeper went away and a new one runs: it has nothing yet.
    public var onRestart: (@Sendable () -> Void)?

    /// `program`: the keeper's executable; `path`: the socket to make.
    public convenience init(program: String, path: String) {
        self.init(path: path) { listener in
            var pid: pid_t = 0
            let e = carterm_keeper_start(program, listener, &pid)
            return (e, pid)
        }
    }

    init(path: String, launch: @escaping @Sendable (_ listener: Int32) -> (error: Int32, pid: pid_t)) {
        self.path = path
        self.launch = launch
        queue.async { [self] in start() }
    }

    private func start() {
        // One that ends at once is not started for ever.
        guard !ended, starts < 5 else { return }
        starts += 1
        let listener = carterm_keep_listen(path)
        guard listener >= 0 else {
            engineLog.error("keeper: no socket at \(self.path, privacy: .public): \(String(cString: strerror(errno)), privacy: .public)")
            return
        }
        let (e, pid) = launch(listener)
        close(listener)
        guard e == 0 else {
            engineLog.error("keeper not started: \(String(cString: strerror(e)), privacy: .public)")
            unlink(path)
            return
        }
        let s = Self.connect(path)
        engineLog.info("keeper \(pid) \(s >= 0 ? "started" : "does not answer", privacy: .public)")
        socket = s
        guard pid > 0 else { return }
        // Our child: collected when it ends.
        let end = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        end.setEventHandler { [weak self] in
            end.cancel()
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            guard let self, !self.ended else { return }
            engineLog.error("keeper \(pid) ended (\(status)); starting another")
            if self.socket >= 0 { close(self.socket); self.socket = -1 }
            self.start()
            if self.socket >= 0 { self.onRestart?() }
        }
        end.resume()
    }

    /// The socket; `patience`: how long to go on asking a keeper that serves another carTerm.
    private static func connect(_ path: String, patience: Double = 0) -> Int32 {
        let start = ContinuousClock.now
        while true {
            let s = carterm_keep_connect(path)
            guard s >= 0 else {
                engineLog.error("keeper at \(path, privacy: .public): \(String(cString: strerror(errno)), privacy: .public)")
                return -1
            }
            var m = carterm_keep_message(), fds: [Int32] = [-1, -1], n: Int32 = 0
            let got = carterm_keep_receive(s, &m, &fds, &n)
            let waited = (ContinuousClock.now - start) / .seconds(1)
            if got == 1, m.what == CChar(UInt8(ascii: "H")) {
                if waited > 0.01 { engineLog.info("keeper free after \(waited) s") }
                return s
            }
            close(s)
            guard got == 1, m.what == CChar(UInt8(ascii: "B")), waited < patience else {
                engineLog.error("keeper at \(path, privacy: .public): \(got == 1 ? "serves another" : "no answer", privacy: .public)")
                return -1
            }
            usleep(10_000)
        }
    }

    private static func message(_ what: Character, _ id: UUID? = nil) -> carterm_keep_message {
        var m = carterm_keep_message()
        m.what = CChar(what.asciiValue!)
        if let id { m.id = id.uuid }
        return m
    }

    /// Holds `id`'s terminal, and its memory, in place of what it held for it before.
    func keep(_ id: UUID, master: Int32, memory: Int32?) {
        // Copies: the terminal may be gone before this is sent.
        let fds = ([master] + (memory.map { [$0] } ?? [])).map { fcntl($0, F_DUPFD_CLOEXEC, 0) }
        queue.async { [self] in
            if socket >= 0, fds.allSatisfy({ $0 >= 0 }) {
                var m = Self.message("K", id)
                if carterm_keep_send(socket, &m, fds, Int32(fds.count)) != 0 {
                    engineLog.error("keeper: \(String(cString: strerror(errno)), privacy: .public)")
                }
            }
            for f in fds where f >= 0 { close(f) }
        }
    }

    /// One that an earlier run left.
    public func keep(_ h: Held) { keep(h.id, master: h.master, memory: h.memory) }

    /// The terminal is closed, or its program has ended.
    public func drop(_ id: UUID) {
        queue.async { [self] in
            guard socket >= 0 else { return }
            var m = Self.message("D", id)
            _ = carterm_keep_send(socket, &m, nil, 0)
        }
    }

    /// As when carTerm is gone without a word.
    func leaveForTests() { queue.sync { ended = true; if socket >= 0 { close(socket); socket = -1 } } }

    /// Everything asked for so far has reached the keeper.
    public func flush() { queue.sync {} }

    /// carTerm ends, and its programs with it.
    public func end() {
        queue.sync { [self] in
            ended = true
            guard socket >= 0 else { return }
            var m = Self.message("Q")
            _ = carterm_keep_send(socket, &m, nil, 0)
            close(socket)
            socket = -1
        }
        unlink(path)
    }

    // MARK: What an earlier run left

    /// The programs of a run that is gone, from its keeper; nil when that is gone as well.
    /// `isOver`: close it once they are held elsewhere. That run has let go of its lock, but
    /// its connection to the keeper may be closed a moment later: it is waited for.
    public static func take(from path: String) -> (held: [Held], isOver: () -> Void)? {
        let s = connect(path, patience: 5)
        guard s >= 0 else { return nil }
        var m = message("T")
        guard carterm_keep_send(s, &m, nil, 0) == 0 else { close(s); return nil }
        var held: [Held] = []
        while true {
            var fds: [Int32] = [-1, -1], n: Int32 = 0
            guard carterm_keep_receive(s, &m, &fds, &n) == 1, m.what == CChar(UInt8(ascii: "E")) else { break }
            guard n > 0 else { continue }
            held.append(Held(id: UUID(uuid: m.id), master: fds[0], memory: n > 1 ? fds[1] : nil))
        }
        return (held, {
            var m = message("Q")
            _ = carterm_keep_send(s, &m, nil, 0)
            close(s)
            unlink(path)
        })
    }
}
