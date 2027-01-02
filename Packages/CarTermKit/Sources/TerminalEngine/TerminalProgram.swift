import Darwin
import Foundation

/// A terminal's size in cells and in pixels.
typealias TerminalSize = (cols: UInt16, rows: UInt16, pxWidth: UInt32, pxHeight: UInt32)

/// All that a terminal's program is started with. How it is started is up to who does it
/// (technical-design.md §23.8).
struct ProgramRequest: Sendable {
    /// nil: the user's login shell.
    var command: String?
    /// Besides what every terminal's program gets.
    var environment: [String: String] = [:]
    /// nil: the user's home.
    var directory: String?
    var size: TerminalSize
    /// What it is known by if it outlives this run (§20).
    var id = UUID()
}

/// Runs the programs of terminals, or has them run.
protocol ProgramHost: AnyObject, Sendable {
    /// nil: it cannot be started (`errno`).
    func start(_ r: ProgramRequest) -> (any TerminalProgram)?
    /// One that an earlier run left; `want`: of what it printed since, when others have read
    /// it (§23.8). nil: it is gone.
    func adopt(_ p: LeftProgram, want: ProgramPast.What) -> (program: any TerminalProgram, past: ProgramPast?)?
    /// What a terminal showed last must be with somebody else, should carTerm end.
    var wantsMemory: Bool { get }
    /// carTerm is about to go: what programs print from now on is for the next run.
    func stopReading()
}

/// The program in a terminal, wherever it runs: all that the terminal knows of it. Thread-safe.
protocol TerminalProgram: AnyObject, Sendable {
    /// Reads until the program is gone: `output` for every chunk, then `exit` with its exit code
    /// (128 + signal when killed), both on a thread of the terminal's own. `first` runs there
    /// before anything is read and returns what the output begins with: the start of a sequence
    /// another run read (§20.3). `midway`: what was handed on so far ends inside a sequence.
    /// `waiting`: before each wait for more, with a way to see whether more comes within so many
    /// milliseconds. `alone`: who read the program's output is gone, and some of it may be
    /// missing; carTerm reads on itself.
    func start(first: (@Sendable () -> Data)?, midway: (@Sendable () -> Bool)?, waiting: (@Sendable (_ hasMore: (Int32) -> Bool) -> Void)?, alone: (@Sendable () -> Void)?,
               output: @escaping @Sendable (UnsafeRawBufferPointer) -> Void,
               exit: @escaping @Sendable (_ code: Int32, _ runtimeMs: UInt64) -> Void)
    /// What the terminal produced: keys, paste, replies to queries.
    func write(_ data: Data)
    /// Returns once the program's terminal has the bytes: a transfer sends no faster than the
    /// other side reads (§6.6). Never on libghostty's IO thread.
    func writeAndWait(_ data: Data)
    func resize(_ size: TerminalSize)

    /// The leader of the terminal's foreground process group, on this Mac.
    var foregroundPID: pid_t? { get }
    /// The terminal takes whole lines and does not show them.
    var readsSecret: Bool { get }

    /// Hangs up, like closing a terminal window; kills what is still there a second later.
    func terminate()

    // carTerm goes, the program stays (§20).

    /// It goes on without carTerm, and this is what it shows.
    func keep(_ memory: TerminalMemory?)
    /// It ends with carTerm (tmux in control mode, §15).
    func endWithApp()
    /// After `ProgramHost.stopReading()`, once nothing more is read: the end of what was read
    /// last, if that is the beginning of something. nil: the program has ended.
    func rest() async -> Data?
    /// After that: carTerm goes and does not come back soon, or (`soon`) at once. What is
    /// printed until then is read by the service, if there is one (§23.8).
    func leave(_ look: TerminalLook, showing: TerminalScreen?, soon: Bool)
}

extension TerminalProgram {
    /// At a shell prompt: the foreground process group is the shell alone (§4.10).
    var atShellPrompt: Bool { foregroundPID.map(SchemeReport.isLoneShell) ?? false }
    /// Its command is over; it may be running what its prompt needs.
    var shellInFront: Bool { foregroundPID.map(SchemeReport.isShell) ?? false }
}

/// The terminal of such a program, in this carTerm.
public struct AdoptedTerminal {
    public var surface: TerminalSurface
    /// Rows its history has grown by since it was handed over, and when they were written:
    /// [first row, counted from the end, how many, seconds since 1970]. nil: what it shows was
    /// not handed over, and nobody can tell which row is which.
    public var added: (rows: Int, times: [[Int]])?
}

/// A program that went on without the carTerm that started it.
public struct LeftProgram: Sendable {
    public var id: UUID
    var master: Int32
    /// Shared memory with what the terminal showed (`TerminalMemory`).
    var memory: Int32?
    /// The service has it (§23.8); `master` is -1 when nobody else does.
    var isInService = false
    /// Reclaim the terminal from another carTerm that is showing it now (`Ask::Attach { far: true }`).
    var takesOver = false

    init(id: UUID, master: Int32, memory: Int32?) { self.id = id; self.master = master; self.memory = memory }
    /// One of `ProgramService.left`, or a local terminal reclaimed after `Taken`.
    public init(inService id: UUID, takesOver: Bool = false) {
        self.init(id: id, master: -1, memory: nil)
        isInService = true
        self.takesOver = takesOver
    }
    public mutating func setInService() { isInService = true }

    /// Nobody shows it: it is hung up on.
    public func close() {
        for f in [master, memory ?? -1] where f >= 0 { _ = Darwin.close(f) }
    }
}
