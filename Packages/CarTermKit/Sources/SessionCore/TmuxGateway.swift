import Foundation

/// Watches a terminal's output for `tmux -CC` (technical-design.md §15.2). tmux announces
/// control mode with `ESC P 1000 p` and ends it with `%exit` and `ESC \`; in between everything
/// is the control stream, which goes to a `TmuxChannel` instead of the terminal. Pane output
/// is escaped in it, but the answers to commands are not: a captured screen arrives with its
/// escape sequences as they are, so an ESC alone ends nothing. Runs on the terminal's reader
/// thread.
public final class TmuxGateway: @unchecked Sendable {
    private static let marker: [UInt8] = [0x1B, 0x50, 0x31, 0x30, 0x30, 0x30, 0x70]      // ESC P 1000 p
    private static let escape: [UInt8] = [0x1B]

    private let write: @Sendable (Data) -> Void
    /// `tap` runs on the reader thread, `close` wherever the terminal is torn down.
    private let lock = NSLock()
    private var channel: TmuxChannel?
    /// A prefix of the marker (outside control mode) or the ESC that may start the end
    /// (inside), held until the next bytes decide.
    private var held: [UInt8] = []

    /// Control mode began: the channel for it. Reader thread, before any of its events.
    public var onStart: (@Sendable (TmuxChannel) -> Void)?
    /// Control mode ended (detached, session gone); the terminal gets its output again.
    public var onEnd: (@Sendable (TmuxChannel) -> Void)?

    /// `write` types into the terminal's process (commands for tmux).
    public init(write: @escaping @Sendable (Data) -> Void) {
        self.write = write
    }

    /// The terminal's process ended or its output stops for good: an open control stream is over.
    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard let c = channel else { return }
        channel = nil
        held = []
        c.finish()
        onEnd?(c)
    }

    /// Looks at a chunk of output before the terminal does. Returns nil when the terminal
    /// should get all of it (the usual case, nothing copied), else the part that is its own.
    public func tap(_ bytes: UnsafeRawBufferPointer) -> Data? {
        lock.lock(); defer { lock.unlock() }
        if channel == nil, held.isEmpty {
            // Fast path: no ESC P anywhere, and no ESC at the very end that could start one.
            guard let esc = Self.find(0x1B, in: bytes, from: 0) else { return nil }
            if !Self.couldStart(bytes, at: esc) && Self.nextCandidate(bytes, from: esc + 1) == nil { return nil }
        }
        var out = Data()
        var i = 0
        let n = bytes.count
        while i < n {
            if let c = channel {
                // Everything is control stream, raw ESC included (a captured screen carries
                // its colour sequences as they are). Only `ESC \` after tmux's %exit ends it.
                if !held.isEmpty {
                    // An ESC ended the last chunk.
                    held = []
                    if bytes[i] == 0x5C, c.hasExited { i += 1; end(c); continue }
                    Self.escape.withUnsafeBytes { c.receive($0) }
                    continue
                }
                // Up to the next `ESC \` (or an ESC cut off by the end of the chunk).
                var stop = n
                var k = i
                while let esc = Self.find(0x1B, in: bytes, from: k) {
                    if esc + 1 == n || bytes[esc + 1] == 0x5C { stop = esc; break }
                    k = esc + 1
                }
                if stop > i { c.receive(UnsafeRawBufferPointer(rebasing: bytes[i..<stop])) }
                i = stop
                if i < n {
                    if i + 1 == n {
                        held = [0x1B]; i += 1
                    } else if c.hasExited {
                        i += 2; end(c)
                    } else {
                        // `ESC \` inside a command's answer: data like the rest.
                        c.receive(UnsafeRawBufferPointer(rebasing: bytes[i..<(i + 2)]))
                        i += 2
                    }
                }
            } else {
                // Match the marker byte by byte, across chunks.
                let b = bytes[i]
                if b == Self.marker[held.count] {
                    held.append(b)
                    i += 1
                    if held.count == Self.marker.count {
                        held = []
                        let c = TmuxChannel(write: write)
                        channel = c
                        onStart?(c)
                    }
                } else if !held.isEmpty {
                    // Not the marker: what was held is the terminal's; look at this byte again.
                    out.append(contentsOf: held)
                    held = []
                } else {
                    // Copy plain bytes up to the next ESC in one go.
                    let esc = Self.find(0x1B, in: bytes, from: i) ?? n
                    if esc > i { out.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[i..<esc])); i = esc } else { out.append(b); i += 1 }
                }
            }
        }
        return out
    }

    private func end(_ c: TmuxChannel) {
        channel = nil
        c.finish()
        onEnd?(c)
    }

    private static func find(_ byte: UInt8, in bytes: UnsafeRawBufferPointer, from: Int) -> Int? {
        guard from < bytes.count, let base = bytes.baseAddress else { return nil }
        guard let p = memchr(base + from, Int32(byte), bytes.count - from) else { return nil }
        return base.distance(to: UnsafeRawPointer(p))
    }

    /// Whether the bytes at `i` are the marker or a prefix of it cut by the end of the chunk.
    private static func couldStart(_ bytes: UnsafeRawBufferPointer, at i: Int) -> Bool {
        var k = 0
        while k < marker.count, i + k < bytes.count {
            if bytes[i + k] != marker[k] { return false }
            k += 1
        }
        return true
    }

    private static func nextCandidate(_ bytes: UnsafeRawBufferPointer, from: Int) -> Int? {
        var i = from
        while let esc = find(0x1B, in: bytes, from: i) {
            if couldStart(bytes, at: esc) { return esc }
            i = esc + 1
        }
        return nil
    }
}

/// One pane's output on its way to a terminal: queries tmux answers are taken out, and while
/// the pane is being rebuilt from a capture nothing gets through (§15.6). `output` and
/// `restore` run on the channel's reader thread.
public final class TmuxPaneStream: @unchecked Sendable {
    private let lock = NSLock()
    private var filter: TmuxQueryFilter
    private var gated = true
    private let write: @Sendable (Data) -> Void

    /// Starts closed: a pane shows nothing until it has been rebuilt once.
    public init(policy: TmuxQueryFilter.Policy, write: @escaping @Sendable (Data) -> Void) {
        filter = TmuxQueryFilter(policy: policy)
        self.write = write
    }

    /// From now on output is dropped, until `restore` (the capture that follows includes it).
    public func gate() { lock.withLock { gated = true } }

    public func output(_ data: Data) {
        let d = lock.withLock { () -> Data? in gated ? nil : filter.filter(data) }
        if let d, !d.isEmpty { write(d) }
    }

    /// The rebuilt pane; output after it flows again.
    public func restore(_ bytes: Data) {
        lock.withLock {
            gated = false
            filter = TmuxQueryFilter(policy: filter.policy)
        }
        write(bytes)
    }
}

/// The panes that are shown somewhere, by id; output for others is dropped.
public final class TmuxPaneRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var streams: [Int: TmuxPaneStream] = [:]

    public init() {}

    public func set(_ s: TmuxPaneStream?, for pane: Int) { lock.withLock { streams[pane] = s } }
    public func stream(for pane: Int) -> TmuxPaneStream? { lock.withLock { streams[pane] } }
    public func removeAll() { lock.withLock { streams.removeAll() } }

    public func output(pane: Int, _ data: Data) {
        stream(for: pane)?.output(data)
    }
}
