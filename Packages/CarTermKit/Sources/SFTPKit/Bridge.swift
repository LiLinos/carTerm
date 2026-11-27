import Foundation

// SFTP bridge (technical-design.md §5.11 C): carTerm itself answers SFTP v3 requests and
// carries them out through a file-system backend — for containers without `sftp-server`,
// commands run in the container. The client and everything above it are unchanged.

// MARK: Backend

/// What the bridge needs from a file system. Errors should be `SFTPError.status`.
public protocol SFTPBridgeFileSystem: Sendable {
    /// Absolute, resolved path; "." is the starting directory.
    func realpath(_ path: String) async throws -> String
    func attributes(_ path: String, followLinks: Bool) async throws -> SFTPAttributes
    /// Entries without "." and "..", attributes not following links.
    func list(_ dir: String) async throws -> [SFTPEntry]
    func mkdir(_ path: String, permissions: UInt32) async throws
    func rmdir(_ path: String) async throws
    func remove(_ path: String) async throws
    /// `replacing`: posix-rename (replace an existing file); otherwise fail if `to` exists.
    func rename(_ from: String, to: String, replacing: Bool) async throws
    func symlink(target: String, link: String) async throws
    func setAttributes(_ path: String, _ attrs: SFTPAttributes) async throws
    /// The file's bytes from `offset` on.
    func readStream(_ path: String, from offset: UInt64) throws -> any SFTPByteSource
    /// A sink for the file; throws when it cannot be opened (missing directory, permission).
    func writeStream(_ path: String, flags: SFTPOpenFlags, permissions: UInt32?) async throws -> any SFTPByteSink
}

public protocol SFTPByteSource: AnyObject, Sendable {
    /// The next chunk; nil at the end. Not called concurrently.
    func next() async throws -> Data?
    func cancel()
}

public protocol SFTPByteSink: AnyObject, Sendable {
    /// Queues `data` behind earlier calls; `done` reports when it was written.
    func enqueue(_ data: Data, done: @escaping @Sendable ((any Error)?) -> Void)
    /// All data written: close and report the outcome.
    func finish() async throws
    func cancel()
}

extension SFTPError {
    /// An SFTP status from a failed command's message (`No such file`, `Permission denied`).
    public static func fromCommand(stderr: String, fallback: String) -> SFTPError {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = text.isEmpty ? fallback : text
        let code: SFTPStatusCode = text.contains("No such file") || text.contains("can't cd") || text.contains("can't open")
            ? .noSuchFile
            : text.contains("Permission denied") || text.contains("Operation not permitted") ? .permissionDenied : .failure
        return .status(code: code.rawValue, message: message)
    }

    static func failure(_ message: String) -> SFTPError {
        .status(code: SFTPStatusCode.failure.rawValue, message: message)
    }
}

// MARK: Transport

/// An in-process SFTP server over `fs`, as a transport for `SFTPClient`.
public final class SFTPBridgeTransport: SFTPTransport, @unchecked Sendable {
    private let session: BridgeSession
    private let lock = NSLock()
    private var framer = PacketFramer()
    private var onData: (@Sendable (Data) -> Void)?
    private var onEOF: (@Sendable () -> Void)?
    private var closed = false
    private let emitLock = NSLock()

    public init(fs: any SFTPBridgeFileSystem) {
        session = BridgeSession(fs: fs)
    }

    public func start(onData: @escaping @Sendable (Data) -> Void, onEOF: @escaping @Sendable () -> Void) throws {
        lock.withLock { self.onData = onData; self.onEOF = onEOF }
    }

    public func write(_ data: Data) throws {
        let packets: [(type: UInt8, payload: Data)] = try lock.withLock {
            guard !closed else { throw SFTPError.connectionLost("bridge closed") }
            return try framer.feed(data)
        }
        for p in packets {
            Task { [weak self] in
                guard let self, let reply = await self.session.handle(type: p.type, payload: p.payload) else { return }
                self.emit(reply)
            }
        }
    }

    private func emit(_ packet: Data) {
        guard let f = lock.withLock({ closed ? nil : onData }) else { return }
        emitLock.withLock { f(packet) }
    }

    public func close() {
        let eof: (@Sendable () -> Void)? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            defer { onEOF = nil; onData = nil }
            return onEOF
        }
        Task { await session.closeAll() }
        eof?()
    }

    public var stderrText: String { "" }
}

// MARK: Session

actor BridgeSession {
    private enum Handle {
        case dir(entries: [SFTPEntry], next: Int)
        case read(path: String, reader: StreamReader)
        case write(path: String, writer: OrderedWriter)
    }

    private let fs: any SFTPBridgeFileSystem
    private var handles: [UInt32: Handle] = [:]
    private var nextHandle: UInt32 = 1
    static let namesPerPacket = 256
    static let maxRead: UInt32 = 256 * 1024

    init(fs: any SFTPBridgeFileSystem) { self.fs = fs }

    func closeAll() {
        for h in handles.values {
            switch h {
            case .read(_, let r): Task { await r.cancel() }
            case .write(_, let w): Task { await w.cancel() }
            case .dir: break
            }
        }
        handles = [:]
    }

    /// One request in, one reply out (nil only for malformed packets without an id).
    func handle(type: UInt8, payload: Data) async -> Data? {
        var r = WireReader(payload)
        if type == SFTPPacketType.initRequest { return Self.version() }
        guard let id = try? r.u32() else { return nil }
        do {
            return try await dispatch(type, id, &r)
        } catch let e as SFTPError {
            if case let .status(code, message) = e { return Self.status(id, code, message) }
            return Self.status(id, SFTPStatusCode.failure.rawValue, e.description)
        } catch let e as WireError {
            return Self.status(id, SFTPStatusCode.badMessage.rawValue, "\(e)")
        } catch {
            return Self.status(id, SFTPStatusCode.failure.rawValue, "\(error)")
        }
    }

    private func dispatch(_ type: UInt8, _ id: UInt32, _ r: inout WireReader) async throws -> Data {
        switch type {
        case SFTPPacketType.realpath:
            let p = try await fs.realpath(try r.string())
            return Self.name(id, [SFTPEntry(filename: p, longname: p, attributes: SFTPAttributes())])
        case SFTPPacketType.stat, SFTPPacketType.lstat:
            return Self.attrs(id, try await fs.attributes(try r.string(), followLinks: type == SFTPPacketType.stat))
        case SFTPPacketType.fstat:
            return Self.attrs(id, try await fs.attributes(try path(of: try r.bytes()), followLinks: true))
        case SFTPPacketType.setstat:
            let p = try r.string()
            try await fs.setAttributes(p, try r.attrs())
            return Self.ok(id)
        case SFTPPacketType.fsetstat:
            let p = try path(of: try r.bytes())
            try await fs.setAttributes(p, try r.attrs())
            return Self.ok(id)
        case SFTPPacketType.opendir:
            let entries = try await fs.list(try r.string())
            return Self.handle(id, add(.dir(entries: entries, next: 0)))
        case SFTPPacketType.readdir:
            return try readdir(id, try r.bytes())
        case SFTPPacketType.open:
            let p = try r.string()
            let flags = SFTPOpenFlags(rawValue: try r.u32())
            let a = try r.attrs()
            return Self.handle(id, try await open(p, flags, a))
        case SFTPPacketType.read:
            let h = try r.bytes(), off = try r.u64(), len = min(try r.u32(), Self.maxRead)
            guard case .read(_, let reader)? = handles[try key(h)] else { throw SFTPError.failure(L("不是可读的句柄")) }
            guard let d = try await reader.read(offset: off, length: Int(len)) else {
                return Self.status(id, SFTPStatusCode.eof.rawValue, "EOF")
            }
            return Self.data(id, d)
        case SFTPPacketType.write:
            let h = try r.bytes(), off = try r.u64(), d = try r.bytes()
            guard case .write(_, let w)? = handles[try key(h)] else { throw SFTPError.failure(L("不是可写的句柄")) }
            try await w.write(offset: off, data: d)
            return Self.ok(id)
        case SFTPPacketType.close:
            let k = try key(try r.bytes())
            guard let h = handles.removeValue(forKey: k) else { throw SFTPError.failure(L("无效句柄")) }
            switch h {
            case .dir: break
            case .read(_, let reader): await reader.cancel()
            case .write(_, let w): try await w.finish()
            }
            return Self.ok(id)
        case SFTPPacketType.mkdir:
            let p = try r.string()
            try await fs.mkdir(p, permissions: (try r.attrs()).permissions.map { $0 & 0o7777 } ?? 0o755)
            return Self.ok(id)
        case SFTPPacketType.rmdir:
            try await fs.rmdir(try r.string())
            return Self.ok(id)
        case SFTPPacketType.remove:
            try await fs.remove(try r.string())
            return Self.ok(id)
        case SFTPPacketType.rename:
            let from = try r.string(), to = try r.string()
            try await fs.rename(from, to: to, replacing: false)
            return Self.ok(id)
        case SFTPPacketType.symlink:
            // OpenSSH order: target first, then the link's path.
            let target = try r.string(), link = try r.string()
            try await fs.symlink(target: target, link: link)
            return Self.ok(id)
        case SFTPPacketType.extended:
            switch try r.string() {
            case "posix-rename@openssh.com":
                let from = try r.string(), to = try r.string()
                try await fs.rename(from, to: to, replacing: true)
                return Self.ok(id)
            case "limits@openssh.com":
                var w = WireWriter()
                w.u32(id)
                w.u64(UInt64(Self.maxRead) + 1024); w.u64(UInt64(Self.maxRead)); w.u64(UInt64(Self.maxRead)); w.u64(0)
                return Self.packet(SFTPPacketType.extendedReply, w.data)
            default:
                return Self.status(id, SFTPStatusCode.opUnsupported.rawValue, "unsupported extension")
            }
        default:
            return Self.status(id, SFTPStatusCode.opUnsupported.rawValue, "unsupported request \(type)")
        }
    }

    private func open(_ p: String, _ flags: SFTPOpenFlags, _ a: SFTPAttributes) async throws -> UInt32 {
        if flags.contains(.write) || flags.contains(.append) {
            let sink = try await fs.writeStream(p, flags: flags, permissions: a.permissions.map { $0 & 0o7777 })
            let start: UInt64 = 0
            return add(.write(path: p, writer: OrderedWriter(sink: sink, start: start)))
        }
        // Fails here, not on the first read, for missing files and directories.
        let attrs = try await fs.attributes(p, followLinks: true)
        if attrs.isDirectory { throw SFTPError.failure("\(p): Is a directory") }
        let fs = self.fs
        return add(.read(path: p, reader: StreamReader { off in try fs.readStream(p, from: off) }))
    }

    private func readdir(_ id: UInt32, _ h: Data) throws -> Data {
        let k = try key(h)
        guard case .dir(let entries, let next)? = handles[k] else { throw SFTPError.failure(L("不是目录句柄")) }
        guard next < entries.count else { return Self.status(id, SFTPStatusCode.eof.rawValue, "EOF") }
        let end = min(entries.count, next + Self.namesPerPacket)
        handles[k] = .dir(entries: entries, next: end)
        return Self.name(id, Array(entries[next..<end]))
    }

    private func add(_ h: Handle) -> UInt32 {
        let k = nextHandle
        nextHandle &+= 1
        handles[k] = h
        return k
    }

    private func key(_ h: Data) throws -> UInt32 {
        guard h.count == 4 else { throw SFTPError.failure(L("无效句柄")) }
        var r = WireReader(h)
        return try r.u32()
    }

    private func path(of h: Data) throws -> String {
        switch handles[try key(h)] {
        case .read(let p, _)?, .write(let p, _)?: return p
        default: throw SFTPError.failure(L("无效句柄"))
        }
    }

    // MARK: Replies

    static func packet(_ type: UInt8, _ body: Data) -> Data {
        var w = WireWriter(capacity: body.count + 5)
        w.u32(UInt32(body.count + 1)); w.u8(type)
        var d = w.data
        d.append(body)
        return d
    }

    static func version() -> Data {
        var w = WireWriter()
        w.u32(3)
        w.string("posix-rename@openssh.com"); w.string("1")
        w.string("limits@openssh.com"); w.string("1")
        // Writes go to a stream from offset 0: no resumed uploads (§6.3 断点续传).
        w.string(SFTPClient.sequentialWriteExtension); w.string("1")
        return packet(SFTPPacketType.version, w.data)
    }

    static func status(_ id: UInt32, _ code: UInt32, _ message: String) -> Data {
        var w = WireWriter()
        w.u32(id); w.u32(code); w.string(message); w.string("")
        return packet(SFTPPacketType.status, w.data)
    }

    static func ok(_ id: UInt32) -> Data { status(id, SFTPStatusCode.ok.rawValue, "OK") }

    static func handle(_ id: UInt32, _ k: UInt32) -> Data {
        var h = WireWriter(); h.u32(k)
        var w = WireWriter(); w.u32(id); w.bytes(h.data)
        return packet(SFTPPacketType.handle, w.data)
    }

    static func data(_ id: UInt32, _ d: Data) -> Data {
        var w = WireWriter(capacity: d.count + 8); w.u32(id); w.bytes(d)
        return packet(SFTPPacketType.data, w.data)
    }

    static func attrs(_ id: UInt32, _ a: SFTPAttributes) -> Data {
        var w = WireWriter(); w.u32(id); w.attrs(a)
        return packet(SFTPPacketType.attrs, w.data)
    }

    static func name(_ id: UInt32, _ entries: [SFTPEntry]) -> Data {
        var w = WireWriter(); w.u32(id); w.u32(UInt32(entries.count))
        for e in entries { w.string(e.filename); w.string(e.longname); w.attrs(e.attributes) }
        return packet(SFTPPacketType.name, w.data)
    }
}

// MARK: Reading: one stream, requests by offset

/// Serves READs (pipelined, possibly out of order) from one sequential stream. Keeps a
/// window behind the furthest read; an offset before it restarts the stream there.
actor StreamReader {
    private let open: @Sendable (UInt64) throws -> any SFTPByteSource
    private var source: (any SFTPByteSource)?
    private var base: UInt64 = 0
    private var buffer = Data()
    private var eof = false
    private var pulling = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var failure: (any Error)?
    /// Kept behind the furthest served offset for out-of-order requests.
    static let history = 8 << 20
    /// Further ahead than this, restart the stream rather than read through.
    static let skipLimit: UInt64 = 64 << 20

    init(open: @escaping @Sendable (UInt64) throws -> any SFTPByteSource) { self.open = open }

    func read(offset: UInt64, length: Int) async throws -> Data? {
        if source == nil || offset < base || offset > base + UInt64(buffer.count) + Self.skipLimit {
            try restart(at: offset)
        }
        while base + UInt64(buffer.count) < offset + UInt64(length), !eof {
            if let failure { throw failure }
            if pulling {
                await withCheckedContinuation { waiters.append($0) }
                continue
            }
            pulling = true
            let s = source
            do {
                if let chunk = try await s?.next() { if s === source { buffer.append(chunk) } } else if s === source { eof = true }
            } catch {
                if s === source { failure = error }
            }
            pulling = false
            let w = waiters; waiters = []
            w.forEach { $0.resume() }
        }
        if let failure, base + UInt64(buffer.count) <= offset { throw failure }
        let end = base + UInt64(buffer.count)
        guard offset < end else { return nil }
        let from = Int(offset - base), to = Int(min(end, offset + UInt64(length)) - base)
        let out = buffer.subdata(in: buffer.startIndex + from..<buffer.startIndex + to)
        // Drop what lies well behind this read.
        let served = offset + UInt64(out.count)
        if served > base + UInt64(Self.history) {
            let cut = Int(served - base) - Self.history
            buffer.removeSubrange(buffer.startIndex..<buffer.startIndex + cut)
            base += UInt64(cut)
        }
        return out
    }

    private func restart(at offset: UInt64) throws {
        source?.cancel()
        source = nil
        buffer = Data()
        base = offset
        eof = false
        failure = nil
        source = try open(offset)
    }

    func cancel() {
        source?.cancel()
        source = nil
        let w = waiters; waiters = []
        w.forEach { $0.resume() }
    }
}

// MARK: Writing: requests by offset into one sequential sink

/// Puts WRITEs (pipelined, possibly out of order) into the sink in offset order; a write
/// waits for the ones before it. Rewriting an earlier offset is not supported.
actor OrderedWriter {
    private let sink: any SFTPByteSink
    private var next: UInt64
    private var waiting: [UInt64: (Data, CheckedContinuation<Void, any Error>)] = [:]
    private var failure: (any Error)?

    init(sink: any SFTPByteSink, start: UInt64) {
        self.sink = sink
        next = start
    }

    func write(offset: UInt64, data: Data) async throws {
        if let failure { throw failure }
        if offset < next { throw SFTPError.failure(L("不支持回写已写过的位置（offset \(offset) < \(next)）")) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            if offset > next {
                waiting[offset] = (data, c)
                return
            }
            // In order: queue it and every waiting write that now follows, without a
            // suspension in between so later calls queue behind them.
            var batch = [(data, c)]
            next += UInt64(data.count)
            while let w = waiting.removeValue(forKey: next) {
                batch.append(w)
                next += UInt64(w.0.count)
            }
            for (d, cont) in batch {
                sink.enqueue(d) { [weak self] error in
                    if let error {
                        Task { await self?.fail(error) }
                        cont.resume(throwing: error)
                    } else {
                        cont.resume()
                    }
                }
            }
        }
    }

    private func fail(_ error: any Error) {
        failure = failure ?? error
        let w = waiting; waiting = [:]
        for (_, (_, c)) in w { c.resume(throwing: error) }
    }

    func finish() async throws {
        if !waiting.isEmpty { fail(SFTPError.failure(L("写入不连续，文件不完整"))) }
        if let failure { sink.cancel(); throw failure }
        try await sink.finish()
    }

    func cancel() {
        fail(SFTPError.connectionLost("closed"))
        sink.cancel()
    }
}

// MARK: Process-backed streams

/// A child process's exit status and stderr. Waits through `terminationHandler`:
/// `waitUntilExit()` on a background queue sometimes never returned once many short
/// processes ran at once (the child was already gone; found as a hanging unit test).
final class ChildProcess: @unchecked Sendable {
    let process = Process()
    private let err = Pipe()
    private let lock = NSLock()
    private var errData = Data()
    private var errDone = false
    private var status: Int32?
    private var waiters: [@Sendable () -> Void] = []

    /// Own serial queue: GCD's shared pool can be busy for seconds on a small machine.
    static let timers = DispatchQueue(label: "carterm.bridge.child-timers")

    init(executable: String, arguments: [String], stdin: Any, stdout: Any) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = err
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self else { h.readabilityHandler = nil; return }
            if d.isEmpty {
                h.readabilityHandler = nil
                self.update { $0.errDone = true }
            } else {
                self.lock.withLock { self.errData.append(d) }
            }
        }
        process.terminationHandler = { [weak self] p in
            let code = p.terminationStatus
            self?.update { $0.status = code }
            // stderr normally ends with the process; never wait for it more than a second.
            ChildProcess.timers.asyncAfter(deadline: .now() + 1) { [weak self] in self?.update { $0.errDone = true } }
        }
        try process.run()
    }

    private func update(_ change: (ChildProcess) -> Void) {
        lock.lock()
        change(self)
        let ready = status != nil && errDone
        let w = ready ? waiters : []
        if ready { waiters = [] }
        lock.unlock()
        w.forEach { $0() }
    }

    private func whenDone(_ f: @escaping @Sendable () -> Void) {
        lock.lock()
        if status != nil && errDone { lock.unlock(); f(); return }
        waiters.append(f)
        lock.unlock()
    }

    private var current: (Int32, String) {
        lock.withLock { (status ?? -1, String(decoding: errData, as: UTF8.self)) }
    }

    /// Exit status and stderr, once the process has ended.
    func result() async -> (status: Int32, stderr: String) {
        await withCheckedContinuation { c in whenDone { c.resume(returning: self.current) } }
    }

    /// Same, blocking (only on a queue of our own).
    func resultBlocking() -> (status: Int32, stderr: String) {
        let sem = DispatchSemaphore(value: 0)
        whenDone { sem.signal() }
        sem.wait()
        return current
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }
}

/// Bytes from a process's stdout (`cat`, `tail -c +N` in a container).
public final class ProcessByteSource: SFTPByteSource, @unchecked Sendable {
    private let child: ChildProcess
    private let out = Pipe()
    private let queue = DispatchQueue(label: "carterm.bridge.source")

    public init(executable: String, arguments: [String]) throws {
        child = try ChildProcess(executable: executable, arguments: arguments, stdin: FileHandle.nullDevice, stdout: out)
    }

    public func next() async throws -> Data? {
        let fd = out.fileHandleForReading.fileDescriptor
        let chunk: Data = await withCheckedContinuation { cont in
            queue.async {
                let cap = 256 * 1024
                let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
                defer { buf.deallocate() }
                var n: Int
                repeat { n = Darwin.read(fd, buf, cap) } while n < 0 && errno == EINTR
                cont.resume(returning: n > 0 ? Data(bytes: buf, count: n) : Data())
            }
        }
        if !chunk.isEmpty { return chunk }
        let r = await child.result()
        guard r.status == 0 else { throw SFTPError.fromCommand(stderr: r.stderr, fallback: L("读取失败（\(r.status)）")) }
        return nil
    }

    public func cancel() { child.terminate() }
}

/// Bytes into a process's stdin (`cat > file` in a container). The process prints one
/// byte on stdout once the file is open, so open errors surface at OPEN.
public final class ProcessByteSink: SFTPByteSink, @unchecked Sendable {
    private let child: ChildProcess
    private let input = Pipe()
    private let out = Pipe()
    private let queue = DispatchQueue(label: "carterm.bridge.sink")
    private var broken: SFTPError?

    public init(executable: String, arguments: [String]) throws {
        child = try ChildProcess(executable: executable, arguments: arguments, stdin: input, stdout: out)
    }

    /// Waits for the ready byte; throws the command's error if it exits instead.
    public func waitReady() async throws {
        let fd = out.fileHandleForReading.fileDescriptor
        let ready: Bool = await withCheckedContinuation { cont in
            queue.async {
                var b: UInt8 = 0
                var n: Int
                repeat { n = Darwin.read(fd, &b, 1) } while n < 0 && errno == EINTR
                cont.resume(returning: n == 1)
            }
        }
        if ready { return }
        let r = await child.result()
        throw SFTPError.fromCommand(stderr: r.stderr, fallback: L("无法打开文件（\(r.status)）"))
    }

    public func enqueue(_ data: Data, done: @escaping @Sendable ((any Error)?) -> Void) {
        queue.async {
            if let b = self.broken { done(b); return }
            let fd = self.input.fileHandleForWriting.fileDescriptor
            var failed: Int32 = 0
            data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                    if n < 0 { if errno == EINTR { continue }; failed = errno; return }
                    off += n
                }
            }
            if failed != 0 {
                let r = self.child.resultBlocking()
                let e = SFTPError.fromCommand(stderr: r.stderr, fallback: L("写入失败：\(String(cString: strerror(failed)))"))
                self.broken = e
                done(e)
            } else {
                done(nil)
            }
        }
    }

    public func finish() async throws {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                try? self.input.fileHandleForWriting.close()
                cont.resume()
            }
        }
        let r = await child.result()
        if let broken = queue.sync(execute: { self.broken }) { throw broken }
        guard r.status == 0 else { throw SFTPError.fromCommand(stderr: r.stderr, fallback: L("写入失败（\(r.status)）")) }
    }

    public func cancel() {
        queue.async { try? self.input.fileHandleForWriting.close() }
        child.terminate()
    }
}
