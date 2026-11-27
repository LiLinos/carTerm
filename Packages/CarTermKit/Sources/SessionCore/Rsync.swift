import Foundation
import SSHControl

/// rsync for transfers when the server has it (technical-design.md §6.3 rsync): the pure
/// parts — command line, the remote-shell wrapper, progress parsing, what an exit means.
public enum Rsync {
    public static let path = "/usr/bin/rsync"
    /// Where rsync keeps an interrupted file, next to its destination.
    public static let partialDir = ".carterm-partial"
    /// The host rsync is given; the wrapper ignores it.
    static let host = "carterm"

    public enum Direction: Sendable { case upload, download }

    /// rsync's arguments. `local` is absolute; `remote` is the remote path; `isDirectory`
    /// says what the source is. Folders go as `source/ → destination/<name>/`.
    public static func arguments(_ direction: Direction, local: String, remote: String,
                                 isDirectory: Bool, rsh: String) -> [String] {
        let slash = isDirectory ? "/" : ""
        let (from, to) = direction == .upload
            ? (local + slash, "\(host):" + remote + slash)
            : ("\(host):" + remote + slash, local + slash)
        // A single file that is a symlink arrives as its content (-L); in folders links stay
        // links (-l), so a link to a folder cannot loop.
        return [isDirectory ? "-rlpt" : "-Lpt", "--partial-dir=\(partialDir)", "--timeout=60", "--progress", "-e", rsh, from, to]
    }

    /// The `-e` program: drops the host rsync passes first, single-quotes every other word
    /// for the remote shell, and runs `ssh` (whole command line, destination included).
    public static func shellScript(ssh: [String]) -> String {
        """
        #!/bin/sh
        # carTerm: rsync's remote shell (technical-design.md §6.3 rsync). The connection is
        # fixed here; rsync's host argument is dropped and its words are quoted for the remote shell.
        shift
        q=""
        for a in "$@"; do q="$q '$(printf '%s' "$a" | sed "s/'/'\\\\\\\\''/g")'"; done
        exec \(ssh.map(SSHCommandLine.shellQuote).joined(separator: " ")) "$q"

        """
    }

    // MARK: Progress

    public enum ProgressEvent: Equatable, Sendable {
        /// A new item started (directories end in `/`).
        case item(String)
        /// Bytes of the current file so far.
        case bytes(UInt64)
    }

    /// Splits `--progress` output into events. Lines end in `\r` (progress updates) or `\n`.
    public struct ProgressParser: Sendable {
        private var pending = Data()

        public init() {}

        public mutating func feed(_ d: Data) -> [ProgressEvent] {
            pending.append(d)
            var out: [ProgressEvent] = []
            while let i = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let line = String(decoding: pending[pending.startIndex..<i], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...i)
                if let e = Self.event(line) { out.append(e) }
            }
            return out
        }

        /// `   3,000,000 100%  219.76MB/s   00:00:00 (xfer#1, to-check=1/4)` → bytes; other
        /// non-empty lines are item names.
        static func event(_ line: String) -> ProgressEvent? {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            let words = t.split(separator: " ", omittingEmptySubsequences: true)
            if words.count >= 2, words[1].hasSuffix("%"), Int(words[1].dropLast()) != nil {
                let digits = words[0].filter { $0 != "," }
                if let n = UInt64(digits) { return .bytes(n) }
            }
            return .item(line)
        }
    }

    // MARK: Exit

    public enum Outcome: Equatable, Sendable {
        case done
        case cancelled
        /// The connection went away or timed out: retry when the host is back.
        case interrupted(String)
        /// rsync cannot work with this server (missing, incompatible): use SFTP instead.
        case unusable(String)
        case failed(String)
    }

    public static func outcome(status: Int32, stderr: String, cancelled: Bool, sawData: Bool) -> Outcome {
        let why = stderr.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
        if cancelled { return .cancelled }
        switch status {
        case 0: return .done
        case 127, 2, 5: return .unusable(why.isEmpty ? "rsync exit \(status)" : why)
        case 12 where !sawData: return .unusable(why.isEmpty ? "rsync exit 12" : why)
        case 10, 12, 30, 35, 255: return .interrupted(why.isEmpty ? "rsync exit \(status)" : why)
        case 20: return .cancelled
        default: return .failed(why.isEmpty ? "rsync exit \(status)" : why)
        }
    }
}

/// rsync failed for a reason other than the connection (its own error output).
public struct RsyncError: Error, CustomStringConvertible, Sendable {
    public var message: String
    public var description: String { "rsync: " + message }
}

/// How a job can go through rsync (§6.3 rsync): ssh up to the destination, and what to do
/// when rsync turns out not to work with the server.
public struct RsyncRoute: Sendable {
    public var ssh: [String]
    public var executable: String
    /// Added before rsync's own options (tests: `--bwlimit`, `--rsync-path`).
    public var extraArguments: [String]
    public var unusable: @Sendable @MainActor () -> Void

    public init(ssh: [String], executable: String = Rsync.path, extraArguments: [String] = [],
                unusable: @escaping @Sendable @MainActor () -> Void = {}) {
        self.ssh = ssh
        self.executable = executable
        self.extraArguments = extraArguments
        self.unusable = unusable
    }
}

/// Runs one rsync, turning its progress into the job's counter.
final class RsyncRun: @unchecked Sendable {
    private let lock = NSLock()
    private var parser = Rsync.ProgressParser()
    private var current: UInt64 = 0
    private var currentIsFile = false
    private var stderr = Data()
    private(set) var sawData = false
    let counter: TransferCounter

    init(counter: TransferCounter) { self.counter = counter }

    func stdout(_ d: Data) {
        lock.withLock {
            for e in parser.feed(d) {
                switch e {
                case .item(let name):
                    if currentIsFile { counter.fileDone() }
                    currentIsFile = !name.hasSuffix("/")
                    current = 0
                case .bytes(let n):
                    if n > current { counter.add(bytes: n - current); current = n; sawData = true }
                }
            }
        }
    }

    func stderr(_ d: Data) { lock.withLock { stderr.append(d) } }
    var stderrText: String { lock.withLock { String(decoding: stderr, as: UTF8.self) } }

    /// Runs `executable` to its end; terminating it when the task is cancelled.
    func run(_ executable: String, _ arguments: [String]) async throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if !d.isEmpty { self?.stdout(d) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if !d.isEmpty { self?.stderr(d) }
        }
        let exited = AsyncStream<Int32> { cont in
            p.terminationHandler = { cont.yield($0.terminationStatus); cont.finish() }
        }
        try p.run()
        let status = await withTaskCancellationHandler {
            var it = exited.makeAsyncIterator()
            return await it.next() ?? -1
        } onCancel: {
            p.terminate()
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        // What was still buffered.
        stdout(out.fileHandleForReading.readDataToEndOfFile())
        stderr(err.fileHandleForReading.readDataToEndOfFile())
        return status
    }
}
