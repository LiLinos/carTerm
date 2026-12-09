import Foundation

/// Something that runs a terminal's byte streams for a while: a file transfer in the terminal
/// (ZMODEM, or carTerm's own commands; technical-design.md §6.6). While it does, the
/// program's output goes to it instead of the terminal, and what the terminal produces
/// (keys, paste, replies to queries) goes to it instead of the program.
public protocol TerminalTakeover: AnyObject, Sendable {
    /// The program's output, on the thread that feeds the terminal (its reader thread, or a
    /// tmux gateway's). Shows what it wants shown through its port.
    func output(_ bytes: UnsafeRawBufferPointer)
    /// What the terminal produced, on libghostty's IO thread while it holds the terminal's
    /// lock: nothing may be shown from here (that waits for the same lock, §4.7) — note it and
    /// act on another queue.
    func input(_ bytes: UnsafeRawBufferPointer)
}

/// Looks at a chunk of output for the start of a transfer: how many of its bytes the terminal
/// shows first, and the takeover that gets the rest. Called on the feeding thread for every
/// chunk, so it must be cheap.
public typealias TerminalWatch = @Sendable (UnsafeRawBufferPointer, TerminalPort) -> (shown: Int, takeover: TerminalTakeover)?

/// A takeover's way to its terminal. Every call is a no-op once the terminal is closed.
public final class TerminalPort: @unchecked Sendable {
    weak var bridge: HostIOBridge?

    /// Text (and escape sequences) for the terminal to show. Never from `input`.
    public func show(_ data: Data) { bridge?.show(data) }
    public func show(_ text: String) { show(Data(text.utf8)) }

    /// Bytes for the program, as if typed. `wait`: return once a pty has taken them, which
    /// paces a sender to the other side; never from `input`.
    public func send(_ data: Data, wait: Bool = false) { bridge?.send(data, wait: wait) }

    /// Starts a takeover carTerm began itself; false while another one runs.
    public func takeOver(_ t: TerminalTakeover) -> Bool { bridge?.take(t) ?? false }

    /// The terminal is the program's again (only if `t` is still the one running).
    public func release(_ t: TerminalTakeover) { bridge?.release(t) }

    public var isTakenOver: Bool { bridge?.isTakenOver ?? false }

    /// The terminal's width in cells, from any thread.
    public var columns: Int { bridge.map { Int($0.size.cols) } ?? 80 }
}
