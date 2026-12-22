import CarTermPTY
import Darwin
import Foundation

/// Shared memory the keeper holds beside a terminal (technical-design.md §20.4, §20.5), so that
/// what the terminal showed is there for the next carTerm and nowhere on disk: either its last
/// output, written as it comes, or a `TerminalScreen` taken on purpose.
final class TerminalMemory: @unchecked Sendable {
    let fd: Int32
    private let base: UnsafeMutableRawPointer
    private let size: Int

    /// The first page; everything after it is the content.
    private struct Header {
        var magic: UInt64 = 0x6361_7254_6572_6D31           // "carTerm1"
        var kind: UInt32
        var capacity: UInt32
        /// Bytes written in all; a screen's length.
        var written: UInt64 = 0
        var columns: UInt32 = 0
        var rows: UInt32 = 0
        /// `TerminalOutput.State`, as text after this header.
        var stateLength: UInt32 = 0
        var reserved: UInt32 = 0
    }
    private static let page = 16384
    private static let stateRoom = 4096
    private enum Kind: UInt32 { case output = 1, screen = 2 }

    /// Enough for the last few thousand lines; only what is written takes memory.
    static let outputCapacity = 256 * 1024

    private init?(kind: Kind, capacity: Int) {
        size = Self.page + capacity
        fd = carterm_shared_memory(size)
        guard fd >= 0 else { return nil }
        guard let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), p != MAP_FAILED else { close(fd); return nil }
        base = p
        p.storeBytes(of: Header(kind: kind.rawValue, capacity: UInt32(capacity)), as: Header.self)
    }

    deinit {
        munmap(base, size)
        close(fd)
    }

    private var header: UnsafeMutablePointer<Header> { base.assumingMemoryBound(to: Header.self) }

    // MARK: The last output

    static func forOutput() -> TerminalMemory? { TerminalMemory(kind: .output, capacity: outputCapacity) }

    /// One thread at a time (what feeds the terminal).
    func append(_ bytes: UnsafeRawBufferPointer) {
        let capacity = Int(header.pointee.capacity)
        guard let from = bytes.baseAddress, bytes.count > 0 else { return }
        let n = min(bytes.count, capacity)
        let at = Int((header.pointee.written + UInt64(bytes.count - n)) % UInt64(capacity))
        let first = min(n, capacity - at)
        let source = from + (bytes.count - n)
        memcpy(base + Self.page + at, source, first)
        if first < n { memcpy(base + Self.page, source + first, n - first) }
        header.pointee.written += UInt64(bytes.count)
    }

    func set(columns: Int, rows: Int) {
        header.pointee.columns = UInt32(clamping: columns)
        header.pointee.rows = UInt32(clamping: rows)
    }

    func set(_ state: TerminalOutput.State) {
        var t = state.text
        let n = t.utf8.count
        guard n <= Self.stateRoom else { return }
        t.withUTF8 { _ = memcpy(base + MemoryLayout<Header>.size, $0.baseAddress!, n) }
        header.pointee.stateLength = UInt32(n)
    }

    // MARK: A screen

    static func holding(_ screen: TerminalScreen) -> TerminalMemory? {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        guard let d = try? e.encode(screen), let m = TerminalMemory(kind: .screen, capacity: d.count) else { return nil }
        d.withUnsafeBytes { _ = memcpy(m.base + page, $0.baseAddress!, d.count) }
        m.header.pointee.written = UInt64(d.count)
        return m
    }

    // MARK: Read back

    enum Content {
        case screen(TerminalScreen)
        case output(TerminalOutput)
    }

    /// What is in the memory behind `fd`; nil when it is not ours to understand.
    static func content(of fd: Int32) -> Content? {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= Int64(page), let p = mmap(nil, Int(st.st_size), PROT_READ, MAP_SHARED, fd, 0), p != MAP_FAILED else { return nil }
        defer { munmap(p, Int(st.st_size)) }
        let h = p.load(as: Header.self), capacity = Int(h.capacity)
        guard h.magic == Header(kind: 0, capacity: 0).magic, page + capacity <= Int(st.st_size) else { return nil }
        let bytes = UnsafeRawBufferPointer(start: p + page, count: capacity)
        switch Kind(rawValue: h.kind) {
        case .screen?:
            guard h.written <= UInt64(capacity) else { return nil }
            let d = Data(bytes[0..<Int(h.written)])
            return (try? PropertyListDecoder().decode(TerminalScreen.self, from: d)).flatMap { $0.version <= TerminalScreen.current ? .screen($0) : nil }
        case .output?:
            var out = TerminalOutput(columns: Int(h.columns), rows: Int(h.rows))
            if h.stateLength <= stateRoom, h.stateLength > 0 {
                let t = UnsafeRawBufferPointer(start: p + MemoryLayout<Header>.size, count: Int(h.stateLength))
                out.state = TerminalOutput.State(text: String(decoding: t, as: UTF8.self)) ?? .init()
            }
            let n = Int(min(h.written, UInt64(capacity)))
            out.isCut = h.written > UInt64(capacity)
            let at = out.isCut ? Int(h.written % UInt64(capacity)) : 0
            out.bytes = Data(bytes[at..<n]) + (at > 0 ? Data(bytes[0..<at]) : Data())
            return .output(out)
        case nil: return nil
        }
    }
}

/// The last output of a terminal whose carTerm ended without warning (technical-design.md §20.5).
struct TerminalOutput: Equatable, Sendable {
    /// What the output itself may no longer say, its beginning being gone. Kept by
    /// `OutputHighlighter`, which reads every sequence on its way.
    struct State: Equatable, Sendable {
        /// A full-screen program is showing.
        var full = false
        var modes = TerminalModes()
        /// Keyboard flags asked for (`CSI > flags u`), of the main screen and of the other.
        var mainKeys: [Int] = [], fullKeys: [Int] = []
        var keys: [Int] {
            get { full ? fullKeys : mainKeys }
            set { if full { fullKeys = newValue } else { mainKeys = newValue } }
        }

        /// Written at every change, while the program prints: a line of numbers, not JSON.
        var text: String {
            ([[full ? 1 : 0], modes.on, modes.off, modes.ansi, mainKeys, fullKeys] as [[Int]])
                .map { $0.map(String.init).joined(separator: ",") }.joined(separator: ";")
        }
        init() {}
        init?(text: String) {
            let f = text.split(separator: ";", omittingEmptySubsequences: false).map { $0.split(separator: ",").compactMap { Int($0) } }
            guard f.count == 6 else { return nil }
            (full, modes, mainKeys, fullKeys) = (f[0] == [1], TerminalModes(on: f[1], off: f[2], ansi: f[3]), f[4], f[5])
        }
    }
    var columns: Int
    var rows: Int
    var state = State()
    var bytes = Data()
    /// The beginning was overwritten.
    var isCut = false

    init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }
    /// Nothing but the state.
    init(_ state: State) { self.init(columns: 0, rows: 0); self.state = state; isCut = true }

    /// What to show in a new terminal before the program goes on. The rows of a full-screen
    /// program are left to it: it is made to draw again.
    var sequences: Data {
        var text = bytes[...]
        if isCut {
            let leave = Self.find("l", in: text), enter = Self.find("h", in: text)
            if let leave, leave.lowerBound < enter?.lowerBound ?? Int.max {
                // It begins in the middle of what a full-screen program drew.
                text = text[leave.upperBound...]
            } else if let line = text.firstIndex(of: 0x0A) {
                // Not in the middle of a line, or of a sequence.
                text = text[(line + 1)...]
            }
        }
        if state.full { text = Self.find("h", in: text, last: true).map { text[text.startIndex..<$0.lowerBound] } ?? Data() }
        var out = Data(text)
        func add(_ s: String) { out.append(contentsOf: s.utf8) }
        func keys(_ k: [Int]) { for n in k { add("\u{1B}[>\(n)u") } }
        if state.full {
            // All of the main screen's own sequences may be gone with its text.
            add("\u{1B}[=0;1u")
            keys(state.mainKeys)
            add("\u{1B}[0m\u{1B}[?1049h\u{1B}[2J\u{1B}[H")
            keys(state.fullKeys)
        } else if isCut {
            add("\u{1B}[=0;1u")
            keys(state.mainKeys)
        }
        // Said again: harmless where the output says it as well.
        if state.full || isCut { add(state.modes.sequences) }
        return out
    }

    /// Where the output goes to the other screen (`h`) or comes back from it (`l`).
    private static func find(_ how: String, in d: Data.SubSequence, last: Bool = false) -> Range<Data.Index>? {
        let all = [47, 1047, 1049].compactMap { d.range(of: Data("\u{1B}[?\($0)\(how)".utf8), options: last ? .backwards : []) }
        return last ? all.max { $0.lowerBound < $1.lowerBound } : all.min { $0.lowerBound < $1.lowerBound }
    }
}
