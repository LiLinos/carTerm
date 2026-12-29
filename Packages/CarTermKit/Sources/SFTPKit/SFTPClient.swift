import Foundation

/// Minimal SFTP v3 client. A reader thread parses packets and resumes the waiting request
/// by request-id; writes are serialised by the transport. (§6.2 sketches an actor; for the
/// spike the request table sits behind a lock so the reader thread can resume directly.)
public final class SFTPClient: @unchecked Sendable {
    public typealias Response = (type: UInt8, body: Data)

    private let transport: any SFTPTransport
    private let lock = NSLock()
    private var nextID: UInt32 = 1
    /// Request id → who gets the response (a suspended `request`, or a `ResponseTicket`).
    private var pending: [UInt32: @Sendable (Result<Response, any Error>) -> Void] = [:]
    private var versionWaiter: CheckedContinuation<Data, any Error>?
    private var framer = PacketFramer()
    private var closedError: SFTPError?

    public private(set) var serverVersion: UInt32 = 0
    public private(set) var extensions: [String: String] = [:]
    /// Fires once, on any thread, when the connection ends (EOF, protocol error, close()).
    public var onClose: (@Sendable (SFTPError) -> Void)? {
        get { lock.withLock { _onClose } }
        set { lock.withLock { _onClose = newValue } }
    }
    private var _onClose: (@Sendable (SFTPError) -> Void)?

    public var isClosed: Bool { lock.withLock { closedError != nil } }

    private init(transport: any SFTPTransport) {
        self.transport = transport
    }

    /// Starts the transport and performs INIT / VERSION.
    public static func connect(_ transport: any SFTPTransport) async throws -> SFTPClient {
        signal(SIGPIPE, SIG_IGN)
        let client = SFTPClient(transport: transport)
        try transport.start(
            onData: { [weak client] d in client?.receive(d) },
            onEOF: { [weak client] in client?.fail(.connectionLost("EOF from sftp process")) })

        let versionBody: Data = try await withCheckedThrowingContinuation { cont in
            client.lock.withLock { client.versionWaiter = cont }
            var w = WireWriter()
            w.u32(5); w.u8(SFTPPacketType.initRequest); w.u32(3)
            do { try transport.write(w.data) } catch { client.fail(.connectionLost("\(error)")) }
        }
        var r = WireReader(versionBody)
        client.serverVersion = try r.u32()
        while !r.isAtEnd {
            let name = try r.string()
            let data = try r.string()
            client.extensions[name] = data
        }
        return client
    }

    public var stderrText: String { transport.stderrText }

    public func close() {
        fail(.connectionLost("closed"))
        transport.close()
    }

    // MARK: Reader side

    private func receive(_ chunk: Data) {
        let packets: [(type: UInt8, payload: Data)]
        do {
            lock.lock()
            packets = try framer.feed(chunk)
            lock.unlock()
        } catch {
            lock.unlock()
            fail(.protocolError("\(error)"))
            return
        }
        for p in packets {
            if p.type == SFTPPacketType.version {
                lock.lock(); let w = versionWaiter; versionWaiter = nil; lock.unlock()
                w?.resume(returning: p.payload)
                continue
            }
            guard p.payload.count >= 4 else { fail(.protocolError("short packet")); return }
            let b = p.payload
            let s = b.startIndex
            let id = UInt32(b[s]) << 24 | UInt32(b[s + 1]) << 16 | UInt32(b[s + 2]) << 8 | UInt32(b[s + 3])
            lock.lock(); let cont = pending.removeValue(forKey: id); lock.unlock()
            cont?(.success((p.type, b.subdata(in: s + 4..<b.endIndex))))
        }
    }

    private func fail(_ error: SFTPError) {
        lock.lock()
        let first = closedError == nil
        if first { closedError = error }
        let notify = first ? _onClose : nil
        let waiters = pending
        pending = [:]
        let v = versionWaiter
        versionWaiter = nil
        lock.unlock()
        for (_, c) in waiters { c(.failure(error)) }
        v?.resume(throwing: error)
        notify?(error)
    }

    // MARK: Requests

    public func request(_ type: UInt8, _ body: (inout WireWriter) -> Void) async throws -> Response {
        let (id, packet) = makePacket(type, body)
        return try await withCheckedThrowingContinuation { cont in
            submit(id, packet) { cont.resume(with: $0) }
        }
    }

    /// Sends a request now, in the caller's order, and returns a ticket for the response.
    /// Pipelined WRITEs sent this way reach the server in offset order, so a partial upload
    /// has no gaps (§6.3 断点续传).
    public func send(_ type: UInt8, _ body: (inout WireWriter) -> Void) -> ResponseTicket {
        let (id, packet) = makePacket(type, body)
        let ticket = ResponseTicket()
        submit(id, packet) { ticket.complete($0) }
        return ticket
    }

    private func makePacket(_ type: UInt8, _ body: (inout WireWriter) -> Void) -> (UInt32, Data) {
        let id = lock.withLock {
            let id = nextID
            nextID &+= 1
            return id
        }
        var w = WireWriter()
        w.u32(0) // length placeholder
        w.u8(type)
        w.u32(id)
        body(&w)
        var packet = w.data
        let len = UInt32(packet.count - 4).bigEndian
        withUnsafeBytes(of: len) { packet.replaceSubrange(0..<4, with: $0) }
        return (id, packet)
    }

    private func submit(_ id: UInt32, _ packet: Data, _ deliver: @escaping @Sendable (Result<Response, any Error>) -> Void) {
        let closed: SFTPError? = lock.withLock {
            if let e = closedError { return e }
            pending[id] = deliver
            return nil
        }
        if let closed { deliver(.failure(closed)); return }
        do {
            try transport.write(packet)
        } catch {
            let c = lock.withLock { pending.removeValue(forKey: id) }
            c?(.failure(error))
        }
    }

    private static func statusError(_ body: Data) -> SFTPError {
        var r = WireReader(body)
        let code = (try? r.u32()) ?? SFTPStatusCode.failure.rawValue
        let msg = (try? r.string()) ?? ""
        return .status(code: code, message: msg)
    }

    private func expectStatusOK(_ resp: Response) throws {
        guard resp.type == SFTPPacketType.status else { throw SFTPError.unexpectedPacket(type: resp.type) }
        let e = Self.statusError(resp.body)
        if case let .status(code, _) = e, code == SFTPStatusCode.ok.rawValue { return }
        throw e
    }

    private func expect(_ type: UInt8, _ resp: Response) throws -> WireReader {
        if resp.type == type { return WireReader(resp.body) }
        if resp.type == SFTPPacketType.status { throw Self.statusError(resp.body) }
        throw SFTPError.unexpectedPacket(type: resp.type)
    }

    // MARK: Operations

    public func realpath(_ path: String) async throws -> String {
        var r = try expect(SFTPPacketType.name, try await request(SFTPPacketType.realpath) { $0.string(path) })
        guard try r.u32() >= 1 else { throw SFTPError.protocolError("empty NAME") }
        return try r.string()
    }

    public func stat(_ path: String) async throws -> SFTPAttributes {
        var r = try expect(SFTPPacketType.attrs, try await request(SFTPPacketType.stat) { $0.string(path) })
        return try r.attrs()
    }

    public func lstat(_ path: String) async throws -> SFTPAttributes {
        var r = try expect(SFTPPacketType.attrs, try await request(SFTPPacketType.lstat) { $0.string(path) })
        return try r.attrs()
    }

    public func open(_ path: String, _ flags: SFTPOpenFlags, attrs: SFTPAttributes = .init()) async throws -> Data {
        var r = try expect(SFTPPacketType.handle, try await request(SFTPPacketType.open) {
            $0.string(path); $0.u32(flags.rawValue); $0.attrs(attrs)
        })
        return try r.bytes()
    }

    public func closeHandle(_ handle: Data) async throws {
        try expectStatusOK(try await request(SFTPPacketType.close) { $0.bytes(handle) })
    }

    public func fstat(_ handle: Data) async throws -> SFTPAttributes {
        var r = try expect(SFTPPacketType.attrs, try await request(SFTPPacketType.fstat) { $0.bytes(handle) })
        return try r.attrs()
    }

    public func setstat(_ path: String, _ attrs: SFTPAttributes) async throws {
        try expectStatusOK(try await request(SFTPPacketType.setstat) { $0.string(path); $0.attrs(attrs) })
    }

    /// Returns empty Data at EOF.
    public func read(_ handle: Data, offset: UInt64, length: UInt32) async throws -> Data {
        try Self.piece(try await request(SFTPPacketType.read) { $0.bytes(handle); $0.u64(offset); $0.u32(length) })
    }
    static func piece(_ resp: Response) throws -> Data {
        if resp.type == SFTPPacketType.status {
            let e = statusError(resp.body)
            if e.isEOF { return Data() }
            throw e
        }
        guard resp.type == SFTPPacketType.data else { throw SFTPError.unexpectedPacket(type: resp.type) }
        var r = WireReader(resp.body)
        return try r.bytes()
    }

    public func write(_ handle: Data, offset: UInt64, data: Data) async throws {
        try expectStatusOK(try await request(SFTPPacketType.write) { $0.bytes(handle); $0.u64(offset); $0.bytes(data) })
    }

    /// Sends a WRITE now; `await ticket.value()` and `checkWrite` for its status.
    public func startWrite(_ handle: Data, offset: UInt64, data: Data) -> ResponseTicket {
        send(SFTPPacketType.write) { $0.bytes(handle); $0.u64(offset); $0.bytes(data) }
    }

    public func checkWrite(_ response: Response) throws { try expectStatusOK(response) }

    public func list(_ path: String) async throws -> [SFTPEntry] {
        var r = try expect(SFTPPacketType.handle, try await request(SFTPPacketType.opendir) { $0.string(path) })
        let handle = try r.bytes()
        var entries: [SFTPEntry] = []
        do {
            while true {
                let resp = try await request(SFTPPacketType.readdir) { $0.bytes(handle) }
                if resp.type == SFTPPacketType.status {
                    let e = Self.statusError(resp.body)
                    if e.isEOF { break }
                    throw e
                }
                var nr = try expect(SFTPPacketType.name, resp)
                let n = try nr.u32()
                for _ in 0..<n {
                    entries.append(SFTPEntry(filename: try nr.string(), longname: try nr.string(), attributes: try nr.attrs()))
                }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
        return entries
    }

    public func mkdir(_ path: String, permissions: UInt32 = 0o755) async throws {
        try expectStatusOK(try await request(SFTPPacketType.mkdir) {
            $0.string(path); $0.attrs(SFTPAttributes(permissions: permissions))
        })
    }

    public func rmdir(_ path: String) async throws {
        try expectStatusOK(try await request(SFTPPacketType.rmdir) { $0.string(path) })
    }

    public func remove(_ path: String) async throws {
        try expectStatusOK(try await request(SFTPPacketType.remove) { $0.string(path) })
    }

    public func rename(_ from: String, _ to: String) async throws {
        try expectStatusOK(try await request(SFTPPacketType.rename) { $0.string(from); $0.string(to) })
    }

    /// SSH_FXP_SYMLINK. OpenSSH's sftp-server reads the arguments in the opposite order
    /// to draft-02 (target first, then link path); this follows OpenSSH.
    public func symlink(target: String, link: String) async throws {
        try expectStatusOK(try await request(SFTPPacketType.symlink) { $0.string(target); $0.string(link) })
    }

    /// `posix-rename@openssh.com`: atomically replaces `to`.
    public func posixRename(_ from: String, _ to: String) async throws {
        guard extensions["posix-rename@openssh.com"] != nil else {
            throw SFTPError.status(code: SFTPStatusCode.opUnsupported.rawValue, message: "posix-rename not advertised")
        }
        try expectStatusOK(try await request(SFTPPacketType.extended) {
            $0.string("posix-rename@openssh.com"); $0.string(from); $0.string(to)
        })
    }

    public func limits() async throws -> SFTPLimits? {
        guard extensions["limits@openssh.com"] != nil else { return nil }
        var r = try expect(SFTPPacketType.extendedReply, try await request(SFTPPacketType.extended) {
            $0.string("limits@openssh.com")
        })
        return SFTPLimits(maxPacketLength: try r.u64(), maxReadLength: try r.u64(),
                          maxWriteLength: try r.u64(), maxOpenHandles: try r.u64())
    }
}

/// The response to a request sent with `send`, to be awaited later (any number of times).
public final class ResponseTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<SFTPClient.Response, any Error>?
    private var waiters: [CheckedContinuation<SFTPClient.Response, any Error>] = []

    func complete(_ r: Result<SFTPClient.Response, any Error>) {
        let w = lock.withLock { () -> [CheckedContinuation<SFTPClient.Response, any Error>] in
            result = r
            defer { waiters = [] }
            return waiters
        }
        w.forEach { $0.resume(with: r) }
    }

    public func value() async throws -> SFTPClient.Response {
        try await withCheckedThrowingContinuation { cont in
            let r = lock.withLock { () -> Result<SFTPClient.Response, any Error>? in
                if let result { return result }
                waiters.append(cont)
                return nil
            }
            if let r { cont.resume(with: r) }
        }
    }
}
