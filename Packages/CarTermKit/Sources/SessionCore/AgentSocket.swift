import Darwin
import Foundation

/// The local socket between `CarTerm --mcp` and the running app (technical-design.md §14.1):
/// one JSON line per request and per reply, a fresh connection per tool call.
public enum AgentSocket {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case pathTooLong
        case connect(Int32)
        case io(String)
        public var description: String {
            switch self {
            case .pathTooLong: "socket path too long"
            case .connect(let e): "cannot connect (\(String(cString: strerror(e))))"
            case .io(let s): s
            }
        }
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: a.sun_path)
        guard bytes.count < cap else { throw Failure.pathTooLong }
        withUnsafeMutableBytes(of: &a.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return a
    }

    /// One request to carTerm that can be called off from another thread (§14.5a): closing
    /// the connection is how carTerm learns the program no longer waits for the answer.
    public final class Call: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32 = -1
        private var cancelled = false
        public init() {}

        public var isCancelled: Bool { lock.withLock { cancelled } }

        /// Connect, write `line` + "\n", read one line back (blocking).
        public func exchange(path: String, line: String, timeout: TimeInterval) throws -> String {
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            guard s >= 0 else { throw Failure.io("socket() failed") }
            let go = lock.withLock { () -> Bool in
                if cancelled { return false }
                fd = s
                return true
            }
            defer { lock.withLock { fd = -1 }; close(s) }
            guard go else { throw Failure.io("cancelled") }
            var addr = try address(path)
            let r = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard r == 0 else { throw Failure.connect(errno) }
            var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var nosig: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
            try writeAll(s, Data((line + "\n").utf8))
            guard let reply = try readLine(s, limit: 64 << 20) else { throw Failure.io(isCancelled ? "cancelled" : "no reply") }
            return reply
        }

        /// Ends the exchange: a blocked read returns, carTerm sees the connection close.
        public func cancel() {
            lock.withLock {
                cancelled = true
                // Only while the exchange holds the descriptor: never one reused since.
                if fd >= 0 { shutdown(fd, SHUT_RDWR) }
            }
        }
    }

    /// Blocking: connect, write `line` + "\n", read one line back.
    public static func send(path: String, line: String, timeout: TimeInterval) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.io("socket() failed") }
        defer { close(fd) }
        var addr = try address(path)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard r == 0 else { throw Failure.connect(errno) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        try writeAll(fd, Data((line + "\n").utf8))
        guard let reply = try readLine(fd, limit: 64 << 20) else { throw Failure.io("no reply") }
        return reply
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 { if errno == EINTR { continue }; throw Failure.io("write failed (\(errno))") }
                off += n
            }
        }
    }

    /// Reads up to the first newline (excluded). nil on EOF before any byte.
    static func readLine(_ fd: Int32, limit: Int) throws -> String? {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw Failure.io(errno == EAGAIN ? "timed out waiting for carTerm" : "read failed (\(errno))")
            }
            if n == 0 { return out.isEmpty ? nil : String(decoding: out, as: UTF8.self) }
            if let nl = buf[0..<n].firstIndex(of: 10) {
                out.append(contentsOf: buf[0..<nl])
                return String(decoding: out, as: UTF8.self)
            }
            out.append(contentsOf: buf[0..<n])
            if out.count > limit { throw Failure.io("request too large") }
        }
    }
}

/// Listens on a Unix socket (0600) and answers requests carrying the right token.
public final class AgentSocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (_ tool: String, _ args: JSONValue) async -> AgentWire.Reply

    public let path: String
    private let token: String
    private let handler: Handler
    private var fd: Int32 = -1

    public init(path: String, token: String, handler: @escaping Handler) {
        self.path = path
        self.token = token
        self.handler = handler
    }

    public func start() throws {
        // A client that is gone before it is accepted: SO_NOSIGPIPE cannot be set on that
        // connection any more, and answering it would end carTerm.
        signal(SIGPIPE, SIG_IGN)
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw AgentSocket.Failure.io("socket() failed") }
        var addr = try AgentSocket.address(path)
        // The socket lives in a 0700 directory (~/.carterm, or the per-user temp dir), so no
        // other user can reach it even before the chmod. umask is not touched: it is
        // process-wide and briefly broke other threads' file creation (seen in tests).
        let b = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard b == 0 else { close(s); throw AgentSocket.Failure.io("bind failed (\(errno))") }
        chmod(path, 0o600)
        guard listen(s, 16) == 0 else { close(s); throw AgentSocket.Failure.io("listen failed (\(errno))") }
        fd = s
        let thread = Thread { [weak self] in self?.acceptLoop(s) }
        thread.name = "carterm agent socket"
        thread.start()
    }

    public func stop() {
        if fd >= 0 { close(fd); fd = -1 }
        unlink(path)
    }

    private func acceptLoop(_ s: Int32) {
        while true {
            let c = accept(s, nil, nil)
            if c < 0 { if errno == EINTR { continue }; return }   // closed by stop()
            var nosig: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
            // A thread per request rather than a concurrent queue: GCD's shared pool is only
            // as wide as the core count, and on a busy 3-core CI runner requests sat in it
            // past the client's 5 s timeout.
            let t = Thread { [weak self] in
                if let self { self.serve(c) } else { close(c) }
            }
            t.name = "carterm agent request"
            t.start()
        }
    }

    private func serve(_ c: Int32) {
        let handler = self.handler, token = self.token
        guard let line = try? AgentSocket.readLine(c, limit: 64 << 20), let req = JSONValue.parse(line) else {
            Self.reply(c, .error("bad request"))
            return
        }
        guard let t = req["token"]?.string, Self.same(t, token) else {
            Self.reply(c, .error("carTerm refused the request (wrong or missing token)"))
            return
        }
        guard let tool = req["tool"]?.string else { Self.reply(c, .error("missing tool")); return }
        let args = req["args"] ?? [:]
        // The answer comes back to this thread, which also watches the connection: closed by
        // the program before then means it no longer wants the answer — the work is cancelled
        // (a command on a host stopped, §14.5a).
        let box = ReplyBox()
        let work = Task.detached { await handler(tool, args) }
        Task.detached {
            box.set(await work.value)
        }
        let began = Date()
        while !box.wait(Date().timeIntervalSince(began) > 60 ? 1 : 0.2) {
            var p = pollfd(fd: c, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 0) > 0 else { continue }
            var b: UInt8 = 0
            if recv(c, &b, 1, MSG_PEEK | MSG_DONTWAIT) <= 0 {
                work.cancel()
                close(c)
                return
            }
        }
        Self.reply(c, box.value ?? .error("no answer"))
    }

    /// The handler's answer, handed from its task to the request's thread.
    final class ReplyBox: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var reply: AgentWire.Reply?
        func set(_ r: AgentWire.Reply) { lock.withLock { reply = r }; done.signal() }
        func wait(_ seconds: Double) -> Bool { done.wait(timeout: .now() + seconds) == .success }
        var value: AgentWire.Reply? { lock.withLock { reply } }
    }

    private static func reply(_ c: Int32, _ r: AgentWire.Reply) {
        try? AgentSocket.writeAll(c, Data((r.json.line + "\n").utf8))
        close(c)
    }

    /// Constant-time comparison.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
