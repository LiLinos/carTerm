import CarTermPTY
import Darwin
import Foundation

/// How a terminal looks, for programs that ask while no carTerm shows it.
public struct TerminalLook: Encodable, Equatable, Sendable {
    public var foreground: [Int], background: [Int]
    public var dark: Bool
    public var name: String
}

/// What devices did with the terminals while no carTerm was there (technical-design.md §23.8).
public struct AwayChanges: Decodable, Sendable {
    public struct Tab: Decodable, Sendable {
        public var id: UUID
        /// nil: this Mac.
        public var host: String?
        /// Given there; "": taken back.
        public var name: String?
        /// Opened there.
        public var new: Bool
        /// Columns and rows, of those that go by a device.
        public var grid: [Int]?
        /// Where ssh's wrapper writes how it ended.
        public var status: String?
        /// For one command, and gone with it.
        public var once: Bool?
    }
    public var tabs: [Tab] = [], shut: [UUID] = []
    public init() {}
}

/// What a program printed before this carTerm came: the first bytes of its line.
struct ProgramPast {
    enum What: String, Codable {
        /// All since the last carTerm left, as it came.
        case rest
        /// The terminal as it stands, with its history.
        case picture
        case nothing
    }
    var what: What
    var length: Int
    var size: (columns: Int, rows: Int)
    /// Rows the history has grown by since, and when they were written: [first row, counted
    /// from the end, how many, seconds since 1970]. nil: nobody can tell.
    var written: (added: Int, times: [[Int]])?
    /// What is in front on a machine without ssh, as it says it (`ServerPast`).
    var front: String?
    /// The output itself. Once, by the terminal's reader, before it reads on.
    var bytes: @Sendable () -> Data
}

/// `carterm-service` (technical-design.md §23.8): has the programs of terminals, so that they
/// go on while carTerm is closed. Whatever is wrong with it, carTerm runs the programs itself.
/// Thread-safe.
public final class ProgramService: @unchecked Sendable {
    private let program: String, path: String
    private let lock = NSLock()
    private var on = false, failures = 0
    /// Terminals of this run.
    private var mine = Set<UUID>()

    /// nil: this carTerm was built without one.
    public init?(program: String, path: String) {
        guard access(program, X_OK) == 0 else { return nil }
        self.program = program
        self.path = path
    }

    /// Programs started from now on are its; it is started with the first of them.
    public var isOn: Bool {
        get { lock.withLock { on && failures < 2 } }
        set { lock.withLock { on = newValue } }
    }

    // MARK: Asking it

    private func failed(_ what: String) {
        lock.withLock { failures += 1 }
        engineLog.error("service: \(what, privacy: .public)")
    }

    private func start() {
        // One at a time: carTerm may be opened just when macOS starts the service at login.
        let folder = Darwin.open((path as NSString).deletingLastPathComponent, O_RDONLY | O_CLOEXEC)
        flock(folder, LOCK_EX)
        defer { close(folder) }
        let there = carterm_keep_connect(path)
        guard there < 0 else { close(there); return }
        let listener = carterm_keep_listen(path)
        guard listener >= 0 else { return failed("no socket at \(path): \(String(cString: strerror(errno)))") }
        var pid: pid_t = 0
        let e = carterm_keeper_start(program, listener, &pid)
        close(listener)
        guard e == 0 else { unlink(path); return failed("not started: \(String(cString: strerror(e)))") }
        engineLog.info("service \(pid) started")
        // Our child as long as we are here: collected when it ends.
        let end = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        end.setEventHandler {
            end.cancel()
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            if status != 0 { engineLog.error("service \(pid) ended (\(status))") }
        }
        end.resume()
    }

    /// A connection to it, and which build it is; nil: none runs, or not one to talk to.
    private func connect() -> (line: ServiceLine, build: String)? {
        let s = carterm_keep_connect(path)
        guard s >= 0 else { return nil }
        let l = ServiceLine(s)
        guard let hello = l.reply() else { return nil }
        guard hello.version == 1 else { failed("speaks version \(hello.version ?? 0)"); return nil }
        return (l, hello.build ?? "")
    }

    /// Started if need be. One that was just about to end is asked in vain, once.
    private func connectStarting(_ mayStart: Bool? = nil) -> (line: ServiceLine, build: String)? {
        for _ in 0..<2 {
            if let c = connect() { return c }
            guard mayStart ?? isOn else { return nil }
            start()
        }
        return connect()
    }

    /// The build that belongs to this carTerm, whichever one was there.
    private func updated(_ c: (line: ServiceLine, build: String)) -> (line: ServiceLine, build: String)? {
        guard let build = ownBuild, build != c.build else { return c }
        let why = update(c.line)
        guard let again = connect() else { return nil }
        engineLog.info("service: build \(c.build, privacy: .public) became \(again.build, privacy: .public)\(why.map { ": " + $0 } ?? "", privacy: .public)")
        return again
    }

    // MARK: The page for other devices

    /// At login, without a carTerm.
    public func startIfGone() { if connect() == nil { start() } }

    /// A line for the page (technical-design.md §23.8), which the service has whether programs
    /// are its or not; `first` says how carTerm wants it. Takes a moment: not on the main
    /// thread. `received`: each message, on a thread of its own; `over`: once, at the end.
    public func webLine(_ first: Data, received: @escaping @Sendable (Data) -> Void, over: @escaping @Sendable () -> Void) -> ServiceWebLine? {
        guard let l = connectStarting(true).flatMap(updated)?.line else { return nil }
        l.send(kind: 0, first)
        let t = Thread {
            while let m = l.message() { received(m) }
            over()
        }
        t.name = "carterm-web"
        t.qualityOfService = .userInitiated
        t.start()
        return ServiceWebLine(l)
    }

    // MARK: The network of services (technical-design.md §23.14)

    /// One question about the network that the service is in (`Service/src/link.rs`), and what
    /// it answers, as it came; nil: there is no service to ask. Takes a moment: not on the main
    /// thread.
    public func asks(_ question: Data) -> Data? {
        guard let l = connectStarting(true).flatMap(updated)?.line else { return nil }
        defer { l.finish() }
        return l.send(kind: 0, question) ? l.message() : nil
    }

    /// A line on which the service goes on saying something, as it does after `first`: who is
    /// in the network, whenever that is another. As `webLine`.
    public func standingLine(_ first: Data, received: @escaping @Sendable (Data) -> Void, over: @escaping @Sendable () -> Void) -> ServiceWebLine? {
        guard let l = connectStarting(true).flatMap(updated)?.line else { return nil }
        l.send(kind: 0, first)
        let t = Thread {
            while let m = l.message() { received(m) }
            over()
        }
        t.name = "carterm-link"
        t.qualityOfService = .utility
        t.start()
        return ServiceWebLine(l)
    }

    private struct Open: Encodable {
        var t = "open"
        var id: UUID, argv: [String], env: [String: String], cwd: String
        var cols: UInt16, rows: UInt16, width: UInt32, height: UInt32
    }

    typealias Terminal = (line: ServiceLine, master: Int32, pid: pid_t)

    func open(_ id: UUID, argv: [String], environment: [String: String], directory: String, size z: TerminalSize) -> Terminal? {
        guard isOn else { return nil }
        guard let l = connectStarting()?.line else { failed("does not answer"); return nil }
        l.send(Open(id: id, argv: argv, env: environment, cwd: directory, cols: z.cols, rows: z.rows, width: z.pxWidth, height: z.pxHeight))
        guard let r = l.reply(), let pid = r.pid, let master = l.descriptor() else { failed("starts no program"); return nil }
        lock.withLock { _ = mine.insert(id) }
        return (l, master, pid)
    }

    private struct Attach: Encodable { var t = "attach"; var id: UUID, want: ProgramPast.What, far: Bool }

    func attach(_ id: UUID, want: ProgramPast.What, far: Bool = false) -> (terminal: Terminal, past: ProgramPast)? {
        guard let l = connect()?.line else { return nil }
        l.send(Attach(id: id, want: want, far: far))
        guard let r = l.reply(), let pid = r.pid, let what = r.what, let master = l.descriptor() else {
            engineLog.error("service: has no terminal \(id)")
            return nil
        }
        lock.withLock { _ = mine.insert(id) }
        let written = r.added.flatMap { $0 < 0 ? nil : (added: $0, times: r.times ?? []) }
        return ((l, master, pid), ProgramPast(what: what, length: r.length ?? 0, size: (r.cols ?? 0, r.rows ?? 0), written: written, front: r.front, bytes: { l.past(r.length ?? 0) }))
    }

    private struct Take: Encodable {
        var t = "take"
        var id: UUID, cols: UInt16, rows: UInt16, width: UInt32, height: UInt32, look: TerminalLook
    }

    /// The terminal of a program that carTerm started itself: it is to go on there. `shown`:
    /// what it shows.
    func take(_ id: UUID, master: Int32, size z: TerminalSize, look: TerminalLook, shown: Data) {
        guard isOn, let l = connectStarting()?.line else { return }
        l.send(Take(id: id, cols: z.cols, rows: z.rows, width: z.pxWidth, height: z.pxHeight, look: look), descriptor: master)
        l.send(bytes: shown)
        if l.reply() == nil { failed("does not take \(id)") }
    }

    /// It went away in the middle of its work.
    func lost() { failed("is gone; its programs go on here") }
    /// The program has ended, or was hung up on.
    func gone(_ id: UUID) { lock.withLock { _ = mine.remove(id) } }

    // MARK: Launch and quit

    private struct Word: Encodable { var t: String }
    private struct End: Encodable { var t = "end"; var ids: [UUID] }
    private struct Update: Encodable { var t = "update"; var path: String }

    /// The programs that go on in one that runs, for a carTerm that has just been opened. One of
    /// another version is replaced first; programs do not notice.
    public func left() -> (ids: [UUID], away: AwayChanges) {
        guard let l = connect().flatMap(updated)?.line else { return ([], .init()) }
        l.send(Word(t: "left"))
        let r = l.reply()
        return ((r?.ids ?? []).compactMap(UUID.init), r?.away ?? .init())
    }

    /// Its connections end when it becomes the new one; else it says why not.
    private func update(_ l: ServiceLine) -> String? {
        l.send(Update(path: program))
        return l.reply(orWhy: true)?.why
    }
    func update() -> String? { connect().map { update($0.line) } ?? "gone" }

    private var ownBuild: String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = ["--build"]
        p.standardOutput = out
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func end(_ ids: [UUID]) {
        guard !ids.isEmpty, let l = connect()?.line else { return }
        l.send(End(ids: ids))
        _ = l.reply()
    }

    /// carTerm ends, and its programs with it.
    public func endAll() { end(lock.withLock { Array(mine) }) }
}

/// What carTerm says to devices goes over this one (`Service/src/web.rs`). From any thread.
public final class ServiceWebLine: Sendable {
    private let line: ServiceLine
    fileprivate init(_ l: ServiceLine) { line = l }
    public func send(_ message: Data) { line.send(kind: 0, message) }
    /// What is for a device: `WebRelay` puts it together.
    public func send(bytes: Data) { line.send(kind: 2, bytes) }
    public func close() { line.finish() }
}

/// One connection to the service: for a terminal's line, for as long as carTerm shows it. Read
/// on one thread; anything may be sent from any.
final class ServiceLine: @unchecked Sendable {
    /// The service's answers and messages, all in one: what is not there is nil.
    struct Reply: Decodable {
        var t: String
        var version: Int?, build: String?
        var pid: pid_t?
        var cols: Int?, rows: Int?, what: ProgramPast.What?, length: Int?, added: Int?, times: [[Int]]?, front: String?
        var ids: [String]?, away: AwayChanges?
        var why: String?
        var status: Int32?, ms: UInt64?
    }

    let fd: Int32
    private let sending = NSLock()
    private let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 16)
    private var from = 0, to = 0
    /// Of the message that `from` is in: what is still to come, and whether it is output.
    private var rest = 0, isOutput = false
    private var json = Data()
    private var replies: [Reply] = []
    private var descriptors: [Int32] = []
    /// Bytes of output given out.
    private(set) var seen: UInt64 = 0
    /// How the program ended; nil at the end of the line: the service is gone, not the program.
    private(set) var exit: (status: Int32, ms: UInt64)?
    /// Another carTerm took over this terminal (`Tell::Taken`): the service is fine, the program goes on elsewhere.
    private(set) var isTaken = false
    private(set) var isOver = false

    init(_ fd: Int32) { self.fd = fd }
    deinit {
        close(fd)
        descriptors.forEach { close($0) }
        buf.deallocate()
    }

    // MARK: Receiving

    var hasBuffered: Bool { isOver || isOutput && rest > 0 && to > from }

    /// Output is there, or comes within so many milliseconds (-1: however long), or the end.
    func ready(within ms: Int32) -> Bool { wait(ms) { false } }

    private func wait(_ ms: Int32, or done: () -> Bool) -> Bool {
        while true {
            if hasBuffered || done() { return true }
            let have = to - from
            if rest == 0, have >= 5 {
                let n = (0..<4).reduce(0) { $0 << 8 | Int(buf[from + $1]) }
                isOutput = buf[from + 4] == 1
                rest = max(0, n - 1)
                from += 5
                continue
            }
            if rest > 0, have > 0, !isOutput {
                let n = min(rest, have)
                json.append(contentsOf: buf[from..<(from + n)])
                from += n; rest -= n
                if rest == 0 {
                    if messages != nil { messages!.append(json) } else if let r = try? JSONDecoder().decode(Reply.self, from: json) {
                        if r.t == "exit" { exit = (r.status ?? 0, r.ms ?? 0); isOver = true }
                        else if r.t == "taken" { isTaken = true; isOver = true }
                        else { replies.append(r) }
                    }
                    json = Data()
                }
                continue
            }
            // At most the beginning of a message is left.
            if from > 0 { memmove(buf.baseAddress!, buf.baseAddress! + from, have); from = 0; to = have }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let k = poll(&p, 1, ms)
            if k < 0, errno == EINTR { continue }
            guard k > 0 else { return false }
            var fds: [Int32] = [-1, -1], nfds: Int32 = 0
            let n = carterm_line_receive(fd, buf.baseAddress! + to, buf.count - to, &fds, &nfds)
            descriptors += fds.prefix(Int(nfds))
            if n > 0 { to += n } else { isOver = true }
        }
    }

    /// Output, waiting for some: 0 at the end.
    func read(_ p: UnsafeMutableRawPointer, _ max: Int) -> Int {
        _ = ready(within: -1)
        let n = min(max, rest, to - from)
        guard !isOver || isOutput, n > 0 else { return 0 }
        memcpy(p, buf.baseAddress! + from, n)
        from += n; rest -= n
        seen += UInt64(n)
        return n
    }

    /// The next message as it came, waiting for it; nil: this line is over.
    func message() -> Data? {
        if messages == nil { messages = [] }
        guard wait(-1, or: { !messages!.isEmpty }), !messages!.isEmpty else { return nil }
        return messages!.removeFirst()
    }
    private var messages: [Data]?

    /// The first `n` bytes: those from before this carTerm came.
    func past(_ n: Int) -> Data {
        var d = Data(count: n), got = 0
        d.withUnsafeMutableBytes { b in
            while got < n {
                let m = read(b.baseAddress! + got, n - got)
                guard m > 0 else { break }
                got += m
            }
        }
        seen = 0
        return d.prefix(got)
    }

    /// The next answer, within two seconds; nil also for one that says no.
    func reply(orWhy: Bool = false) -> Reply? {
        guard wait(2000, or: { !replies.isEmpty }), !replies.isEmpty else { return nil }
        let r = replies.removeFirst()
        if let why = r.why { engineLog.info("service: \(why, privacy: .public)") }
        return r.t == "failed" && !orWhy ? nil : r
    }
    func descriptor() -> Int32? { descriptors.isEmpty ? nil : descriptors.removeFirst() }

    // MARK: Sending

    @discardableResult
    fileprivate func send(kind: UInt8, _ body: Data, descriptor: Int32? = nil) -> Bool {
        var d = withUnsafeBytes(of: UInt32(body.count + 1).bigEndian) { Data($0) }
        d.append(kind)
        d.append(body)
        let fds = [descriptor ?? -1]
        return sending.withLock { d.withUnsafeBytes { carterm_line_send(fd, $0.baseAddress!, $0.count, fds, descriptor == nil ? 0 : 1) == 0 } }
    }
    @discardableResult
    func send(_ m: some Encodable, descriptor: Int32? = nil) -> Bool {
        guard let d = try? JSONEncoder().encode(m) else { return false }
        return send(kind: 0, d, descriptor: descriptor)
    }
    func send(bytes: Data) { send(kind: 1, bytes) }

    private struct Size: Encodable { var t = "size"; var cols: UInt16, rows: UInt16, width: UInt32, height: UInt32 }
    private struct Leave: Encodable { var t = "leave"; var seen: UInt64, look: TerminalLook }
    private struct Word: Encodable { var t: String }

    func resize(_ z: TerminalSize) -> Bool { send(Size(cols: z.cols, rows: z.rows, width: z.pxWidth, height: z.pxHeight)) }
    /// carTerm goes, and has shown the output up to `seen`.
    func leave(seen: UInt64, _ look: TerminalLook) -> Bool { send(Leave(seen: seen, look: look)) }
    /// Hangs up on the program.
    func hangUp() -> Bool { send(Word(t: "close")) }
    /// Nothing more to say. It is closed once nobody has it any more.
    func finish() { shutdown(fd, SHUT_RDWR) }
    /// The program ends when this line does.
    func bind() { send(Word(t: "bound")) }
}
