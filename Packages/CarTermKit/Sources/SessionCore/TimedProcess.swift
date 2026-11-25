import Foundation

/// Runs a process to completion or a deadline, collecting stdout and stderr without
/// deadlocking on full pipes (agent `run_command`, technical-design.md §14.2).
public enum TimedProcess {
    public struct Result: Sendable, Equatable {
        public var status: Int32
        public var stdout: String
        public var stderr: String
        public var timedOut: Bool
    }

    final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ d: Data) { lock.withLock { data.append(d) } }
        var string: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    /// Deadlines run on their own serial queue: on a busy machine (a 3-core CI runner
    /// running tests in parallel) a deadline on the shared global queue never fired.
    static let deadlines = DispatchQueue(label: "dev.carterm.TimedProcess.deadlines")

    public static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                           environment: [String: String]? = nil, currentDirectory: String? = nil) async -> Result {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            if let environment { p.environment = environment }
            if let currentDirectory { p.currentDirectoryURL = URL(fileURLWithPath: currentDirectory) }
            p.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            let ob = Buffer(), eb = Buffer()
            out.fileHandleForReading.readabilityHandler = { h in ob.append(h.availableData) }
            err.fileHandleForReading.readabilityHandler = { h in eb.append(h.availableData) }
            let timedOut = Buffer(), finished = Buffer()
            p.terminationHandler = { proc in
                finished.append(Data("1".utf8))
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                ob.append(out.fileHandleForReading.readDataToEndOfFile())
                eb.append(err.fileHandleForReading.readDataToEndOfFile())
                cont.resume(returning: Result(status: proc.terminationStatus, stdout: ob.string, stderr: eb.string,
                                              timedOut: !timedOut.string.isEmpty))
            }
            do { try p.run() } catch {
                cont.resume(returning: Result(status: -1, stdout: "", stderr: "\(error)", timedOut: false))
                return
            }
            let pid = p.processIdentifier
            deadlines.asyncAfter(deadline: .now() + timeout) {
                // Our own flag rather than `isRunning`; SIGTERM to the pid as `terminate()` does.
                guard finished.string.isEmpty else { return }
                timedOut.append(Data("1".utf8))
                kill(pid, SIGTERM)
            }
        }
    }
}
