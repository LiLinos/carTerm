import Foundation

/// ZMODEM for files through a terminal (technical-design.md §6.6): as much of Chuck Forsberg's
/// protocol as lrzsz's `rz` and `sz` use. Bytes in, bytes out; the callers own the transport,
/// the files and the threads.
public enum Zmodem {
    static let pad: UInt8 = 0x2A       // ZPAD '*'
    static let dle: UInt8 = 0x18       // ZDLE, the same byte as CAN
    static let bin16: UInt8 = 0x41     // ZBIN 'A'
    static let hex: UInt8 = 0x42       // ZHEX 'B'
    static let bin32: UInt8 = 0x43     // ZBIN32 'C'

    // Frame types.
    static let rqinit: UInt8 = 0, rinit: UInt8 = 1, sinit: UInt8 = 2, ack: UInt8 = 3, file: UInt8 = 4
    static let skip: UInt8 = 5, nak: UInt8 = 6, abort: UInt8 = 7, fin: UInt8 = 8, rpos: UInt8 = 9
    static let data: UInt8 = 10, eof: UInt8 = 11, ferr: UInt8 = 12, command: UInt8 = 18

    // ZRINIT flags (ZF0).
    static let canFullDuplex: UInt8 = 0x01, canOverlapIO: UInt8 = 0x02, canCRC32: UInt8 = 0x20
    static let escapeControl: UInt8 = 0x40

    /// How a data subpacket ends.
    public enum End: UInt8, Sendable {
        case e = 0x68    // ZCRCE: frame ends, no reply
        case g = 0x69    // ZCRCG: more follows, no reply
        case q = 0x6A    // ZCRCQ: more follows, ZACK wanted
        case w = 0x6B    // ZCRCW: frame ends, ZACK wanted
    }

    /// A header: its type and four bytes, ZP0…ZP3 (ZF0 is the last).
    public struct Header: Equatable, Sendable {
        public var type: UInt8
        public var p: [UInt8]
        /// Sent, or to be sent, with CRC-32 (ZBIN32).
        public var crc32 = false

        init(_ type: UInt8, _ p: [UInt8] = [0, 0, 0, 0]) {
            self.type = type
            self.p = p
        }

        init(_ type: UInt8, position: UInt32) {
            self.init(type, [UInt8(position & 0xFF), UInt8(position >> 8 & 0xFF), UInt8(position >> 16 & 0xFF), UInt8(position >> 24)])
        }

        var position: UInt32 { UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | UInt32(p[3]) << 24 }
        var f0: UInt8 { p[3] }
    }

    // MARK: CRCs

    static let crc16Table: [UInt16] = (0..<256).map { i in
        var c = UInt16(i) << 8
        for _ in 0..<8 { c = c & 0x8000 != 0 ? c << 1 ^ 0x1021 : c << 1 }
        return c
    }

    static let crc32Table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? c >> 1 ^ 0xEDB8_8320 : c >> 1 }
        return c
    }

    /// CRC-16/XMODEM.
    static func crc16<S: Sequence>(_ bytes: S, _ start: UInt16 = 0) -> UInt16 where S.Element == UInt8 {
        var c = start
        for b in bytes { c = c << 8 ^ crc16Table[Int(UInt8(c >> 8) ^ b)] }
        return c
    }

    /// CRC-32 (IEEE), before the final inversion.
    static func crc32Update<S: Sequence>(_ bytes: S, _ start: UInt32 = 0xFFFF_FFFF) -> UInt32 where S.Element == UInt8 {
        var c = start
        for b in bytes { c = crc32Table[Int(UInt8(c & 0xFF) ^ b)] ^ c >> 8 }
        return c
    }

    // MARK: Writing

    /// Which bytes go out escaped. Besides what ZMODEM itself needs (ZDLE, XON/XOFF), every
    /// control character: no raw CR or LF lets ssh's `~` escape begin, and what reaches a
    /// shell after `rz` quit early runs nothing (§6.6). `all8`: the receiver asked for the
    /// control characters with the high bit set too (ESCCTL).
    struct Escaper {
        let table: [Bool]
        init(all8: Bool = false) {
            var t = [Bool](repeating: false, count: 256)
            for b in 0..<0x20 { t[b] = true }
            for b in [0x7F, 0x90, 0x91, 0x93] { t[b] = true }
            if all8 { for b in 0x80..<0xA0 { t[b] = true } }
            table = t
        }

        @inline(__always) func put(_ b: UInt8, _ out: inout [UInt8]) {
            if !table[Int(b)] {
                out.append(b)
            } else if b == 0x7F {
                out.append(Zmodem.dle); out.append(0x6C)    // ZRUB0
            } else {
                out.append(Zmodem.dle); out.append(b ^ 0x40)
            }
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// A hex header: what a receiver sends (lrzsz's own form: lower case, CR, LF with the
    /// high bit, then XON but after ZACK and ZFIN).
    static func hexHeader(_ h: Header) -> [UInt8] {
        var out: [UInt8] = [pad, pad, dle, hex]
        let body = [h.type] + h.p
        let crc = crc16(body)
        for b in body + [UInt8(crc >> 8), UInt8(crc & 0xFF)] {
            out.append(hexDigits[Int(b >> 4)])
            out.append(hexDigits[Int(b & 15)])
        }
        out += [0x0D, 0x8A]
        if h.type != fin && h.type != ack { out.append(0x11) }
        return out
    }

    static func binaryHeader(_ h: Header, _ esc: Escaper) -> [UInt8] {
        var out: [UInt8] = [pad, dle, h.crc32 ? bin32 : bin16]
        let body = [h.type] + h.p
        for b in body { esc.put(b, &out) }
        if h.crc32 {
            let c = ~crc32Update(body)
            for i in 0..<4 { esc.put(UInt8(c >> (8 * UInt32(i)) & 0xFF), &out) }
        } else {
            let c = crc16(body)
            esc.put(UInt8(c >> 8), &out)
            esc.put(UInt8(c & 0xFF), &out)
        }
        return out
    }

    static func subpacket<C: Collection>(_ bytes: C, end: End, crc32: Bool, _ esc: Escaper) -> [UInt8] where C.Element == UInt8 {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + bytes.count / 6 + 12)
        for b in bytes { esc.put(b, &out) }
        out.append(dle)
        out.append(end.rawValue)
        if crc32 {
            let c = ~crc32Update(CollectionOfOne(end.rawValue), crc32Update(bytes))
            for i in 0..<4 { esc.put(UInt8(c >> (8 * UInt32(i)) & 0xFF), &out) }
        } else {
            let c = crc16(CollectionOfOne(end.rawValue), crc16(bytes))
            esc.put(UInt8(c >> 8), &out)
            esc.put(UInt8(c & 0xFF), &out)
        }
        return out
    }

    /// What lrzsz sends to break off: eight CANs, then backspaces to rub them out of a line.
    static let abortSequence: [UInt8] = Array(repeating: 0x18, count: 8) + Array(repeating: 0x08, count: 10)

    // MARK: Reading

    /// Headers and data subpackets out of a byte stream; anything between frames is skipped.
    /// A class: what it reports may make the caller call `skipFrame` from inside `feed`.
    final class Reader {
        enum Event: Equatable {
            case header(Header)
            case data([UInt8], End)
            /// A header or subpacket failed its CRC, or was malformed.
            case bad
            /// Five CANs in a row: the other side gave up.
            case cancelled
        }

        private enum State { case seek, pad, padDle, hex, bin, data, dataCRC }
        private var state = State.seek
        private var buf: [UInt8] = []
        private var crc32 = false
        private var end = End.e
        private var escaped = false
        private var cans = 0
        private var nibble: UInt8?
        /// Longest subpacket accepted (lrzsz sends up to 8 KB).
        static let maxData = 8192
        /// What came since the last good frame outside any frame (the last 4 KB): a program
        /// that quit early leaves its messages and the shell's prompt here.
        private(set) var noise = Data()

        /// Drops the rest of a frame: after asking for a resend, only a new header counts.
        func skipFrame() {
            state = .seek
            escaped = false
        }

        /// Reads until `emit` returns false; returns how many bytes it read.
        @discardableResult
        func feed(_ bytes: UnsafeRawBufferPointer, _ emit: (Event) -> Bool) -> Int {
            var go = true
            var n = 0
            for b in bytes {
                n += 1
                step(b) { go = emit($0) }
                if !go { break }
            }
            return n
        }

        private func keep(_ b: UInt8) {
            // The end of a hex header (CR, LF with the high bit) and CANs are not anyone's text.
            if b == 0x8A || b == 0x8D || b == 0x18 { return }
            noise.append(b)
            if noise.count > 4096 { noise.removeFirst(noise.count - 4096) }
        }

        private enum Unescaped { case byte(UInt8), end(End), more, bad }

        private func unescape(_ b: UInt8) -> Unescaped {
            if !escaped {
                if b == Zmodem.dle { escaped = true; return .more }
                return .byte(b)
            }
            escaped = false
            switch b {
            case 0x68...0x6B: return .end(End(rawValue: b)!)
            case 0x6C: return .byte(0x7F)
            case 0x6D: return .byte(0xFF)
            default: return b & 0x60 == 0x40 ? .byte(b ^ 0x40) : .bad
            }
        }

        private func step(_ b: UInt8, _ emit: (Event) -> Void) {
            if b == Zmodem.dle {
                cans += 1
                if cans >= 5 {
                    cans = 0
                    state = .seek
                    escaped = false
                    emit(.cancelled)
                    return
                }
            } else {
                cans = 0
            }
            // Flow control characters are noise wherever they appear (data sends them escaped).
            if b == 0x11 || b == 0x13 || b == 0x91 || b == 0x93 { return }
            switch state {
            case .seek:
                if b == Zmodem.pad { state = .pad } else { keep(b) }
            case .pad:
                if b == Zmodem.dle { state = .padDle } else if b != Zmodem.pad { state = .seek; keep(Zmodem.pad); keep(b) }
            case .padDle:
                buf.removeAll(keepingCapacity: true)
                escaped = false
                switch b {
                case Zmodem.hex: state = .hex; nibble = nil
                case Zmodem.bin16: state = .bin; crc32 = false
                case Zmodem.bin32: state = .bin; crc32 = true
                default: state = .seek
                }
            case .hex:
                let v: UInt8
                switch b {
                case 0x30...0x39: v = b - 0x30
                case 0x61...0x66: v = b - 0x61 + 10
                case 0x41...0x46: v = b - 0x41 + 10
                default: state = .seek; emit(.bad); return
                }
                if let hi = nibble {
                    buf.append(hi << 4 | v)
                    nibble = nil
                } else {
                    nibble = v
                }
                if buf.count == 7 {
                    state = .seek
                    let crc = UInt16(buf[5]) << 8 | UInt16(buf[6])
                    if Zmodem.crc16(buf[0..<5]) == crc {
                        noise.removeAll()
                        emit(.header(Header(buf[0], Array(buf[1..<5]))))
                    } else {
                        emit(.bad)
                    }
                }
            case .bin:
                switch unescape(b) {
                case .more: return
                case .byte(let x): buf.append(x)
                case .end, .bad: state = .seek; emit(.bad); return
                }
                if buf.count == (crc32 ? 9 : 7) {
                    state = .seek
                    var good: Bool
                    if crc32 {
                        let c = UInt32(buf[5]) | UInt32(buf[6]) << 8 | UInt32(buf[7]) << 16 | UInt32(buf[8]) << 24
                        good = ~Zmodem.crc32Update(buf[0..<5]) == c
                    } else {
                        good = Zmodem.crc16(buf[0..<5]) == UInt16(buf[5]) << 8 | UInt16(buf[6])
                    }
                    guard good else { emit(.bad); return }
                    var h = Header(buf[0], Array(buf[1..<5]))
                    h.crc32 = crc32
                    noise.removeAll()
                    if [Zmodem.sinit, Zmodem.file, Zmodem.data, Zmodem.command].contains(h.type) {
                        state = .data
                        buf.removeAll(keepingCapacity: true)
                    }
                    emit(.header(h))
                }
            case .data:
                switch unescape(b) {
                case .more: return
                case .byte(let x):
                    buf.append(x)
                    if buf.count > Self.maxData { state = .seek; emit(.bad) }
                case .end(let e):
                    end = e
                    state = .dataCRC
                    dataLength = buf.count
                case .bad:
                    state = .seek
                    emit(.bad)
                }
            case .dataCRC:
                switch unescape(b) {
                case .more: return
                case .byte(let x): buf.append(x)
                case .end, .bad: state = .seek; emit(.bad); return
                }
                if buf.count == dataLength + (crc32 ? 4 : 2) {
                    let body = buf[0..<dataLength]
                    let good: Bool
                    if crc32 {
                        let c = UInt32(buf[dataLength]) | UInt32(buf[dataLength + 1]) << 8
                            | UInt32(buf[dataLength + 2]) << 16 | UInt32(buf[dataLength + 3]) << 24
                        good = ~Zmodem.crc32Update(CollectionOfOne(end.rawValue), Zmodem.crc32Update(body)) == c
                    } else {
                        let c = UInt16(buf[dataLength]) << 8 | UInt16(buf[dataLength + 1])
                        good = Zmodem.crc16(CollectionOfOne(end.rawValue), Zmodem.crc16(body)) == c
                    }
                    guard good else { state = .seek; emit(.bad); return }
                    let payload = Array(body)
                    buf.removeAll(keepingCapacity: true)
                    state = end == .g || end == .q ? .data : .seek
                    emit(.data(payload, end))
                }
            }
        }

        private var dataLength = 0
    }

    // MARK: Spotting a start in terminal output

    public enum Direction: Sendable, Equatable {
        /// `sz` on the server: files come to this Mac.
        case download
        /// `rz` on the server: it waits for files from this Mac.
        case upload
    }

    /// Where a ZRQINIT (`sz`) or ZRINIT (`rz`) hex header begins in a chunk: the offset of
    /// what the terminal no longer shows, and which way the files go. `sz`'s `rz\r` before the
    /// header is not shown either. Cheap when there is no ZDLE in the chunk.
    public static func findStart(_ bytes: UnsafeRawBufferPointer) -> (offset: Int, direction: Direction)? {
        guard let base = bytes.baseAddress, bytes.count >= 6 else { return nil }
        var from = 0
        while from < bytes.count {
            guard let hit = memchr(base + from, Int32(dle), bytes.count - from) else { return nil }
            let i = base.distance(to: UnsafeRawPointer(hit))
            from = i + 1
            guard i >= 1, i + 3 < bytes.count, bytes[i - 1] == pad, bytes[i + 1] == hex, bytes[i + 2] == 0x30,
                  bytes[i + 3] == 0x30 || bytes[i + 3] == 0x31 else { continue }
            var start = i - 1
            if start >= 1, bytes[start - 1] == pad { start -= 1 }
            let direction: Direction = bytes[i + 3] == 0x30 ? .download : .upload
            if direction == .download, start >= 3, bytes[start - 3] == 0x72, bytes[start - 2] == 0x7A, bytes[start - 1] == 0x0D {
                start -= 3
                return (start, direction)
            }
            return (start, direction)
        }
        return nil
    }
}

// MARK: - Sessions

/// What a transfer in the terminal reports, for the line it keeps in the terminal.
public enum TransferNote: Sendable, Equatable {
    /// A file begins (size when known).
    case file(name: String, size: Int64?)
    case progress(done: Int64)
    /// The file is complete; `saved` is where it went on this Mac (downloads).
    case fileDone(saved: URL?)
    /// The other side already has a file of that name and kept it.
    case skipped
    /// An upload through carTerm's own command found a file of that name: ask, then again
    /// with overwriting.
    case exists
    case fileFailed(String)
    /// The upload side needs the files (show the open panel; answer with `begin`).
    case chooseFiles
    /// Over; nil when it went well.
    case finished(error: String?)
}

/// What a session made of a chunk of output: bytes for the terminal, and whether the
/// stream is the terminal's again.
public struct TransferOutput: Sendable, Equatable {
    public var show: Data
    public var ended: Bool
    public init(show: Data = Data(), ended: Bool = false) {
        self.show = show
        self.ended = ended
    }
}

/// A transfer that runs in a terminal's streams (§6.6): ZMODEM either way, carTerm's own
/// commands either way. All of it may be called from any thread.
public protocol TerminalTransferSession: AnyObject, Sendable {
    /// The program's output.
    func received(_ bytes: UnsafeRawBufferPointer) -> TransferOutput
    /// Called about twice a second: timeouts.
    func tick() -> TransferOutput
    /// The user pressed ⌃C.
    func cancel()
}

/// `sz` on the server: we are the ZMODEM receiver.
public final class ZmodemDownload: TerminalTransferSession, @unchecked Sendable {
    /// Where a file of this name goes (nil: skip it). Called on the reading thread.
    public typealias Place = @Sendable (_ name: String) -> URL?

    private let lock = NSLock()
    private let reader = Zmodem.Reader()
    private let send: @Sendable (Data) -> Void
    private let place: Place
    private let note: @Sendable (TransferNote) -> Void
    private var lastHeard = Date()
    /// The last header from sz: a sz that could open none of its files sends ZRQINIT and
    /// quits, and what follows is the shell's (§6.6).
    private var lastFrame = Date()
    /// sz's ZRQINIT came then: the answer waits for a tick at least 0.3 s later, and is not
    /// given when the shell's text follows meanwhile (a ZRINIT typed into a shell is a line
    /// of garbage).
    private var asked: Date?
    private var answered = false
    private var file: FileHandle?
    private var url: URL?
    private var name = ""
    private var size: Int64?
    private var mtime: Date?
    private var mode: Int?
    private var pos: UInt32 = 0
    private var wantInfo = false
    private var errors = 0
    /// A resend was asked for: what is still on its way from before it is no error.
    private var resyncing = false
    /// `draining`: given up; what sz still had on its way is not shown (only a last line
    /// that reads like a prompt).
    private enum Phase { case running, closing(Date), draining(Date), over }
    private var drained = Data()
    private var oh = 0
    private var phase = Phase.running
    private var failure: String?
    private var lastNote = Date.distantPast

    /// `send` writes to the program without waiting (replies are small).
    public init(send: @escaping @Sendable (Data) -> Void, place: @escaping Place, note: @escaping @Sendable (TransferNote) -> Void) {
        self.send = send
        self.place = place
        self.note = note
    }

    public func received(_ bytes: UnsafeRawBufferPointer) -> TransferOutput {
        lock.withLock { process(bytes) }
    }

    private var running: Bool { if case .running = phase { return true } else { return false } }

    // With the lock held.
    private func process(_ bytes: UnsafeRawBufferPointer) -> TransferOutput {
        switch phase {
        case .over:
            return TransferOutput(show: Data(bytes), ended: true)
        case .closing:
            // The end of sz's ZFIN header, then its "OO"; what follows is the terminal's.
            var i = 0
            while i < bytes.count {
                let b = bytes[i]
                if b == 0x4F {
                    oh += 1
                    i += 1
                    if oh == 2 { return finish(rest: Data(bytes[i...])) }
                } else if oh == 0, b == 0x0D || b == 0x0A || b == 0x8D || b == 0x8A || b == 0x11 {
                    i += 1
                } else {
                    return finish(rest: Data(bytes[i...]))
                }
            }
            return TransferOutput()
        case .draining:
            phase = .draining(Date())
            // Not the rest of the CANs and the backspaces lrzsz erases them with.
            drained.append(contentsOf: bytes.lazy.filter { $0 != 0x18 && $0 != 0x08 })
            if drained.count > 4096 { drained = drained.suffix(4096) }
            return TransferOutput()
        case .running:
            lastHeard = Date()
            let n = reader.feed(bytes) { e in
                handle(e)
                return running
            }
            if !running { return process(UnsafeRawBufferPointer(rebasing: bytes[n...])) }
            return TransferOutput()
        }
    }

    // With the lock held.
    private func handle(_ e: Zmodem.Reader.Event) {
        switch e {
        case .cancelled:
            fail(L("对方取消了传输"))
            // What sz said before giving up ("cannot open …") is shown with what follows.
            drained = reader.noise
        case .bad:
            if resyncing { return }
            errors += 1
            if errors > 20 { abort(L("数据错误太多")); return }
            if file != nil {
                reader.skipFrame()
                resyncing = true
                reply(Zmodem.Header(Zmodem.rpos, position: pos))
            } else if wantInfo {
                reply(Zmodem.Header(Zmodem.nak))
            }
        case .header(let h):
            header(h)
        case .data(let bytes, let end):
            if wantInfo {
                wantInfo = false
                startFile(bytes)
                return
            }
            guard let file else { return }
            do {
                try file.write(contentsOf: bytes)
            } catch {
                abort(L("无法写入：\(error.localizedDescription)"))
                return
            }
            pos &+= UInt32(bytes.count)
            if end == .q || end == .w { reply(Zmodem.Header(Zmodem.ack, position: pos)) }
            let now = Date()
            if now.timeIntervalSince(lastNote) > 0.1 {
                lastNote = now
                note(.progress(done: Int64(pos)))
            }
        }
    }

    private func header(_ h: Zmodem.Header) {
        lastFrame = Date()
        switch h.type {
        case Zmodem.rqinit:
            if answered { reply(Self.rinit) } else if asked == nil { asked = Date() }
        case Zmodem.sinit:
            // Its attention string follows; nothing to keep.
            wantInfo = false
            reply(Zmodem.Header(Zmodem.ack))
        case Zmodem.file:
            closeFile(keep: false)
            wantInfo = true
        case Zmodem.data:
            guard file != nil else { reply(Zmodem.Header(Zmodem.rpos, position: 0)); reader.skipFrame(); return }
            if h.position != pos {
                reader.skipFrame()
                resyncing = true
                reply(Zmodem.Header(Zmodem.rpos, position: pos))
            } else {
                resyncing = false
            }
        case Zmodem.eof:
            guard file != nil else { return }
            guard h.position == pos else {
                // Sent before our ZRPOS arrived, or that ZRPOS was lost: ask again.
                if resyncing { reply(Zmodem.Header(Zmodem.rpos, position: pos)) }
                return
            }
            note(.progress(done: Int64(pos)))
            let saved = url
            closeFile(keep: true)
            note(.fileDone(saved: saved))
            reply(Self.rinit)
        case Zmodem.fin:
            reply(Zmodem.Header(Zmodem.fin))
            phase = .closing(Date())
        case Zmodem.abort, Zmodem.ferr:
            fail(L("对方中止了传输"))
        default:
            break
        }
    }

    private func startFile(_ info: [UInt8]) {
        let nul = info.firstIndex(of: 0) ?? info.endIndex
        let raw = String(decoding: info[..<nul], as: UTF8.self)
        name = Self.safeName(raw)
        let fields = nul < info.endIndex
            ? String(decoding: info[(nul + 1)...].prefix { $0 != 0 }, as: UTF8.self).split(separator: " ")
            : []
        size = fields.first.flatMap { Int64($0) }
        mtime = fields.count > 1 ? Int(fields[1], radix: 8).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil } : nil
        mode = fields.count > 2 ? Int(fields[2], radix: 8) : nil
        note(.file(name: name, size: size))
        guard let dest = place(name) else {
            note(.skipped)
            reply(Zmodem.Header(Zmodem.skip))
            return
        }
        guard FileManager.default.createFile(atPath: dest.path, contents: nil), let h = try? FileHandle(forWritingTo: dest) else {
            note(.fileFailed(L("无法创建 \(dest.path)")))
            reply(Zmodem.Header(Zmodem.skip))
            return
        }
        file = h
        url = dest
        pos = 0
        reply(Zmodem.Header(Zmodem.rpos, position: 0))
    }

    private func closeFile(keep: Bool) {
        guard let f = file else { return }
        try? f.close()
        file = nil
        if let url {
            if keep {
                var attrs: [FileAttributeKey: Any] = [:]
                if let mtime { attrs[.modificationDate] = mtime }
                if let mode, mode & 0o777 != 0 { attrs[.posixPermissions] = mode & 0o777 }
                try? FileManager.default.setAttributes(attrs, ofItemAtPath: url.path)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        url = nil
    }

    /// sz quit (it could open none of its files): what it and the shell said is the terminal's.
    private func gone() -> TransferOutput {
        phase = .over
        note(.finished(error: L("sz 没有发来文件")))
        // sz's messages end in a bare LF (its terminal was raw).
        var text = Data()
        var last: UInt8 = 0
        for b in reader.noise {
            if b == 0x0A, last != 0x0D { text.append(0x0D) }
            text.append(b)
            last = b
        }
        return TransferOutput(show: text, ended: true)
    }

    /// Printable text other than the line ends and XONs around hex headers.
    static func saysSomething(_ d: Data) -> Bool {
        d.contains { $0 >= 0x20 && $0 != 0x7F }
    }

    /// The last part of what the other side calls the file, without anything that would
    /// reach outside the folder.
    static func safeName(_ raw: String) -> String {
        let last = raw.split(separator: "/").last.map(String.init) ?? ""
        let clean = String(last.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
        return clean.isEmpty || clean == "." || clean == ".." ? "download" : clean
    }

    private static var rinit: Zmodem.Header {
        Zmodem.Header(Zmodem.rinit, [0, 0, 0, Zmodem.canFullDuplex | Zmodem.canOverlapIO | Zmodem.canCRC32])
    }

    private func reply(_ h: Zmodem.Header) { send(Data(Zmodem.hexHeader(h))) }

    private func fail(_ message: String) {
        closeFile(keep: false)
        failure = message
        phase = .draining(Date())
        note(.finished(error: message))
    }

    private func abort(_ message: String) {
        send(Data(Zmodem.abortSequence))
        fail(message)
    }

    /// The end of what was drained when it reads as text: sz's last words and the shell's
    /// prompt, without the data that was still on its way. Bare LFs (sz's terminal was raw)
    /// get their CR.
    static func lastLine(_ d: Data) -> Data {
        var i = d.endIndex
        while i > d.startIndex, d.endIndex - i < 1024 {
            let b = d[d.index(before: i)]
            guard b >= 0x20 && b != 0x7F || b == 0x0D || b == 0x0A || b == 0x09 || b == 0x1B || b == 0x07 else { break }
            i = d.index(before: i)
        }
        var t = Data(d[i...])
        // Binary before it may run into the first line: drop that line unless it reads as text.
        if i > d.startIndex {
            let nl = t.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) ?? t.endIndex
            if String(data: Data(t[..<nl]), encoding: .utf8) == nil { t = Data(t[nl...]) }
        }
        while !t.isEmpty, String(data: t, encoding: .utf8) == nil { t = Data(t.dropFirst()) }
        while let f = t.first, f == 0x0D || f == 0x0A { t = Data(t.dropFirst()) }
        guard !t.isEmpty else { return Data() }
        var out = Data("\r\n".utf8)
        var last: UInt8 = 0
        for b in t {
            if b == 0x0A, last != 0x0D { out.append(0x0D) }
            out.append(b)
            last = b
        }
        return out
    }

    private func finish(rest: Data) -> TransferOutput {
        phase = .over
        note(.finished(error: nil))
        return TransferOutput(show: rest, ended: true)
    }

    public func tick() -> TransferOutput {
        lock.withLock {
            switch phase {
            case .over: return TransferOutput(ended: true)
            case .closing(let since):
                return Date().timeIntervalSince(since) > 1 ? finish(rest: Data()) : TransferOutput()
            case .draining(let last):
                guard Date().timeIntervalSince(last) > 0.4 else { return TransferOutput() }
                phase = .over
                return TransferOutput(show: Self.lastLine(drained), ended: true)
            case .running:
                if !answered, let a = asked {
                    if Self.saysSomething(reader.noise) { return gone() }
                    guard Date().timeIntervalSince(a) >= 0.3 else { return TransferOutput() }
                    answered = true
                    reply(Self.rinit)
                    lastFrame = Date()
                    return TransferOutput()
                }
                if file == nil, !wantInfo, Date().timeIntervalSince(lastFrame) > 5 { return gone() }
                if Date().timeIntervalSince(lastHeard) > 30 {
                    abort(L("对方 30 秒没有回应"))
                    return TransferOutput(ended: true)
                }
                return TransferOutput()
            }
        }
    }

    public func cancel() {
        lock.withLock {
            guard case .running = phase else { return }
            abort(L("已取消"))
        }
    }
}

/// `rz` on the server: we are the ZMODEM sender. The files come from `begin` (after the
/// open panel); a thread of its own sends them, paced by `send`, which returns once the
/// bytes are on their way.
public final class ZmodemUpload: TerminalTransferSession, @unchecked Sendable {
    private let cond = NSCondition()
    private let reader = Zmodem.Reader()
    private let send: @Sendable (Data) -> Void
    private let note: @Sendable (TransferNote) -> Void
    private var inbox: [Zmodem.Header] = []
    private var lastHeard = Date()
    private var receiverFlags: UInt8 = 0
    private var receiverBuffer = 0
    private var asked = false
    private var started = false
    private var cancelled = false
    private var theyCancelled = false
    private var over = false
    private var running = false
    /// Asks for the files. Its own queue: GCD's shared pool can be busy for seconds on a
    /// small machine.
    private let asking = DispatchQueue(label: "dev.carterm.zmodem-ask")
    /// Subpacket size, ZCRCQ spacing, and how far ahead of the receiver's last ZACK to go.
    static let block = 1024, ackEvery = 16 * 1024, window = 64 * 1024

    public init(send: @escaping @Sendable (Data) -> Void, note: @escaping @Sendable (TransferNote) -> Void) {
        self.send = send
        self.note = note
    }

    public func received(_ bytes: UnsafeRawBufferPointer) -> TransferOutput {
        cond.lock()
        defer { cond.unlock() }
        if over { return TransferOutput(show: Data(bytes), ended: true) }
        lastHeard = Date()
        reader.feed(bytes) { e in
            switch e {
            case .header(let h):
                if h.type == Zmodem.rinit {
                    receiverFlags = h.f0
                    receiverBuffer = Int(h.p[0]) | Int(h.p[1]) << 8
                    if !asked {
                        asked = true
                        // Not under this lock: the answer comes back through `begin`.
                        asking.async { [note] in note(.chooseFiles) }
                        return true
                    }
                }
                inbox.append(h)
            case .cancelled:
                theyCancelled = true
            case .bad, .data:
                break
            }
            return true
        }
        cond.broadcast()
        return TransferOutput()
    }

    /// The files to send; none ends the session as rz expects.
    public func begin(_ files: [URL]) {
        cond.lock()
        guard !started, !over else { cond.unlock(); return }
        started = true
        // ZRINITs repeated while the panel was open are stale.
        inbox.removeAll()
        running = true
        cond.unlock()
        let t = Thread { [self] in
            let error = run(files)
            cond.lock()
            over = true
            running = false
            cond.unlock()
            note(.finished(error: error))
        }
        t.name = "dev.carterm.zmodem-send"
        t.start()
    }

    public func tick() -> TransferOutput {
        cond.lock()
        defer { cond.unlock() }
        if over { return TransferOutput(ended: true) }
        // Waiting for files: rz gives up by itself after a while (CANs end it here).
        if !started, theyCancelled {
            over = true
            note(.finished(error: L("对方取消了传输")))
            return TransferOutput(ended: true)
        }
        if !started, Date().timeIntervalSince(lastHeard) > 60 {
            over = true
            send(Data(Zmodem.abortSequence))
            note(.finished(error: L("对方没有回应")))
            return TransferOutput(ended: true)
        }
        return TransferOutput()
    }

    public func cancel() {
        cond.lock()
        cancelled = true
        let idle = !started && !over
        if idle { over = true }
        cond.broadcast()
        cond.unlock()
        if idle {
            send(Data(Zmodem.abortSequence))
            note(.finished(error: L("已取消")))
        }
    }

    // MARK: The sending thread

    private enum Stop: Error { case cancelled, theyCancelled, silent }

    /// The next header from the receiver, or nil after `timeout` seconds.
    private func next(timeout: TimeInterval) throws -> Zmodem.Header? {
        cond.lock()
        defer { cond.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while inbox.isEmpty {
            if cancelled { throw Stop.cancelled }
            if theyCancelled { throw Stop.theyCancelled }
            if !cond.wait(until: deadline) { break }
        }
        if cancelled { throw Stop.cancelled }
        if theyCancelled { throw Stop.theyCancelled }
        if Date().timeIntervalSince(lastHeard) > 30 { throw Stop.silent }
        return inbox.isEmpty ? nil : inbox.removeFirst()
    }

    /// Headers already here, without waiting.
    private func pending() throws -> [Zmodem.Header] {
        cond.lock()
        defer { cond.unlock() }
        if cancelled { throw Stop.cancelled }
        if theyCancelled { throw Stop.theyCancelled }
        let h = inbox
        inbox.removeAll()
        return h
    }

    private var escaper: Zmodem.Escaper { Zmodem.Escaper(all8: receiverFlags & Zmodem.escapeControl != 0) }
    private var crc32: Bool { receiverFlags & Zmodem.canCRC32 != 0 }

    private func header(_ type: UInt8, position: UInt32 = 0, _ p: [UInt8]? = nil) -> [UInt8] {
        var h = p.map { Zmodem.Header(type, $0) } ?? Zmodem.Header(type, position: position)
        h.crc32 = crc32
        return Zmodem.binaryHeader(h, escaper)
    }

    private func run(_ files: [URL]) -> String? {
        do {
            var left = files.count
            var bytesLeft = files.reduce(Int64(0)) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0) }
            for url in files {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                try sendFile(url, size: size, filesLeft: left, bytesLeft: bytesLeft)
                left -= 1
                bytesLeft -= size
            }
            try finishSession()
            return nil
        } catch Stop.cancelled {
            send(Data(Zmodem.abortSequence))
            return L("已取消")
        } catch Stop.theyCancelled {
            return L("对方取消了传输")
        } catch Stop.silent {
            send(Data(Zmodem.abortSequence))
            return L("对方 30 秒没有回应")
        } catch {
            send(Data(Zmodem.abortSequence))
            return error.localizedDescription
        }
    }

    private func sendFile(_ url: URL, size: Int64, filesLeft: Int, bytesLeft: Int64) throws {
        let name = url.lastPathComponent
        note(.file(name: name, size: size))
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            note(.fileFailed(L("无法读取 \(url.path)")))
            return
        }
        defer { try? fh.close() }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = Int((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let perms = (attrs?[.posixPermissions] as? Int) ?? 0o644
        let info = "\(size) \(String(mtime, radix: 8)) \(String(0o100000 | perms & 0o777, radix: 8)) 0 \(filesLeft) \(bytesLeft)"
        var body = Array(name.utf8) + [0] + Array(info.utf8) + [0]
        if body.count > 1000 { body = Array(body.prefix(1000)) }
        // ZF0 = ZCBIN: binary, as it is.
        let offer = header(Zmodem.file, [0, 0, 0, 1]) + Zmodem.subpacket(body, end: .w, crc32: crc32, escaper)
        var tries = 0
        var start: UInt32?
        while start == nil {
            send(Data(offer))
            tries += 1
            var answered = false
            while let h = try next(timeout: 10) {
                switch h.type {
                case Zmodem.rpos: start = h.position
                case Zmodem.skip:
                    note(.skipped)
                    return
                case Zmodem.rinit, Zmodem.nak: break    // it missed the offer: again
                case Zmodem.fin: throw Stop.theyCancelled
                default: continue
                }
                answered = true
                break
            }
            if start == nil, tries >= 5 || !answered && tries >= 3 {
                throw NSError(domain: "carTerm", code: 1, userInfo: [NSLocalizedDescriptionKey: L("对方没有接受文件")])
            }
        }
        try stream(fh, from: start ?? 0, size: size)
        note(.fileDone(saved: nil))
    }

    private func stream(_ fh: FileHandle, from offset: UInt32, size: Int64) throws {
        var pos = offset
        var acked = offset
        var lastNote = Date.distantPast
        try fh.seek(toOffset: UInt64(pos))
        send(Data(header(Zmodem.data, position: pos)))
        while true {
            for h in try pending() {
                switch h.type {
                case Zmodem.rpos:
                    // A resend from where the receiver still has it.
                    pos = h.position
                    acked = pos
                    try fh.seek(toOffset: UInt64(pos))
                    send(Data(header(Zmodem.data, position: pos)))
                case Zmodem.ack:
                    acked = max(acked, h.position)
                case Zmodem.skip:
                    note(.skipped)
                    return
                case Zmodem.fin:
                    throw Stop.theyCancelled
                default:
                    break
                }
            }
            // Not too far ahead of what the receiver has confirmed.
            let limit = receiverBuffer > 0 ? receiverBuffer : Self.window
            if Int(pos &- acked) >= limit {
                guard let h = try next(timeout: 10) else { continue }
                cond.lock(); inbox.insert(h, at: 0); cond.unlock()
                continue
            }
            let want = receiverBuffer > 0 ? min(Self.block, receiverBuffer - Int(pos &- acked)) : Self.block
            let chunk = try fh.read(upToCount: want) ?? Data()
            let last = chunk.count < want && Int64(pos) + Int64(chunk.count) >= size
            var end: Zmodem.End = .g
            let after = pos &+ UInt32(chunk.count)
            if last {
                end = .e
            } else if receiverBuffer > 0, Int(after &- acked) >= receiverBuffer {
                end = .w
            } else if after / UInt32(Self.ackEvery) != pos / UInt32(Self.ackEvery) {
                end = .q
            }
            send(Data(Zmodem.subpacket(chunk, end: end, crc32: crc32, escaper)))
            pos = after
            let now = Date()
            if now.timeIntervalSince(lastNote) > 0.1 {
                lastNote = now
                note(.progress(done: Int64(pos)))
            }
            if end == .w {
                // The receiver's buffer is full: wait for its ZACK, then a new frame.
                var ok = false
                while let h = try next(timeout: 10) {
                    if h.type == Zmodem.ack { acked = max(acked, h.position); ok = true; break }
                    cond.lock(); inbox.insert(h, at: 0); cond.unlock()
                    break
                }
                if ok { send(Data(header(Zmodem.data, position: pos))) }
                continue
            }
            if last {
                note(.progress(done: Int64(pos)))
                if try endFile(at: pos, fh: fh, size: size) { return }
                // A resend was asked for: carry on from there.
                cond.lock()
                let h = inbox.first
                cond.unlock()
                if let h, h.type == Zmodem.rpos { continue }
                return
            }
        }
    }

    /// ZEOF until the receiver says it has the file (ZRINIT). False when it wants part of it
    /// again (the ZRPOS is left in the inbox).
    private func endFile(at pos: UInt32, fh: FileHandle, size: Int64) throws -> Bool {
        for _ in 0..<5 {
            send(Data(header(Zmodem.eof, position: pos)))
            while let h = try next(timeout: 10) {
                switch h.type {
                case Zmodem.rinit: return true
                case Zmodem.skip: note(.skipped); return true
                case Zmodem.rpos:
                    cond.lock(); inbox.insert(h, at: 0); cond.unlock()
                    return false
                case Zmodem.fin: throw Stop.theyCancelled
                default: continue
                }
            }
        }
        throw NSError(domain: "carTerm", code: 2, userInfo: [NSLocalizedDescriptionKey: L("对方没有确认文件结束")])
    }

    private func finishSession() throws {
        for _ in 0..<3 {
            send(Data(Zmodem.hexHeader(Zmodem.Header(Zmodem.fin))))
            while let h = try next(timeout: 5) {
                if h.type == Zmodem.fin {
                    // From here rz's output (its exit, the prompt) is the terminal's.
                    cond.lock(); over = true; cond.unlock()
                    send(Data("OO".utf8))
                    return
                }
            }
        }
    }
}
