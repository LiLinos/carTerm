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

    /// The running process's pid for a cancellation that comes from another thread.
    final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var pid: pid_t = 0
        private var cancelled = false
        /// Records the pid; true when it was cancelled before it got one (stop it now).
        func started(_ p: pid_t) -> Bool { lock.withLock { pid = p; return cancelled } }
        func finished() { lock.withLock { pid = 0 } }
        func cancel() {
            lock.withLock { cancelled = true }
            stop()
        }
        func stop() {
            let p = lock.withLock { pid }
            if p > 0 { kill(p, SIGTERM) }
        }
    }

    /// Runs the program to its end or `timeout`; cancelling the calling task stops it too
    /// (SIGTERM, as a timeout does).
    public static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                           environment: [String: String]? = nil, currentDirectory: String? = nil) async -> Result {
        let running = Running()
        return await withTaskCancellationHandler {
            await run(executable, arguments, timeout: timeout, environment: environment, currentDirectory: currentDirectory, running: running)
        } onCancel: {
            running.cancel()
        }
    }

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                    environment: [String: String]?, currentDirectory: String?, running: Running) async -> Result {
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
                running.finished()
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
            if running.started(pid) { running.stop() }
            // Weak: the deadline may be a day off (the local Git panel's commands), and a run
            // that has ended must not stay in memory until then. While it runs, the process's
            // termination handler holds these.
            deadlines.asyncAfter(deadline: .now() + timeout) { [weak finished, weak timedOut, weak running] in
                // Our own flag rather than `isRunning`.
                guard let finished, let timedOut, let running, finished.string.isEmpty else { return }
                timedOut.append(Data("1".utf8))
                running.stop()
            }
        }
    }
}
