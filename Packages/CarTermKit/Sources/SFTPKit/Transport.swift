import Foundation

/// Byte pipe to an SFTP server. `onData` is called serially with whole or partial packets.
public protocol SFTPTransport: AnyObject, Sendable {
    func start(onData: @escaping @Sendable (Data) -> Void, onEOF: @escaping @Sendable () -> Void) throws
    /// One or more whole packets.
    func write(_ data: Data) throws
    func close()
    var stderrText: String { get }
}

/// Byte pipe to an SFTP server process: production = `ssh -s … sftp` through the
/// ControlMaster, or `sftp-server` in a container; tests = local `/usr/libexec/sftp-server`.
public final class ProcessTransport: SFTPTransport, @unchecked Sendable {
    public let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let writeLock = NSLock()
    private var closed = false
    private var stderrBuffer = Data()
    private let stderrLock = NSLock()

    public init(executable: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    /// `ssh` with arguments from `SSHCommandLine.sftpArguments` (SSHControl owns command lines).
    public static func ssh(arguments: [String]) -> ProcessTransport {
        ProcessTransport(executable: "/usr/bin/ssh", arguments: arguments)
    }

    /// `denied`: requests it refuses and does not offer, as a lesser server would.
    public static func localServer(denied: [String] = []) -> ProcessTransport {
        ProcessTransport(executable: "/usr/libexec/sftp-server",
                         arguments: ["-e", "-l", "ERROR"] + (denied.isEmpty ? [] : ["-P", denied.joined(separator: ",")]))
    }

    /// Starts the process and a dedicated thread that blocks on stdout and hands each
    /// chunk to `onData`; `onEOF` fires once when the pipe closes.
    public func start(onData: @escaping @Sendable (Data) -> Void, onEOF: @escaping @Sendable () -> Void) throws {
        try process.run()
        let outFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let reader = Thread {
            let cap = 256 * 1024
            let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
            defer { buf.deallocate() }
            while true {
                let n = read(outFD, buf, cap)
                if n > 0 {
                    // A long-lived bare thread: a pool per read so nothing autoreleased piles up.
                    autoreleasepool { onData(Data(bytes: buf, count: n)) }
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            onEOF()
        }
        reader.name = "sftp-reader"
        reader.qualityOfService = .userInitiated
        reader.start()

        let errHandle = stderrPipe.fileHandleForReading
        errHandle.readabilityHandler = { [weak self] h in
            let d = h.availableData
            // First: at the end it is called again and again until taken off, also when we are gone.
            if d.isEmpty { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.stderrLock.lock(); self.stderrBuffer.append(d); self.stderrLock.unlock()
        }
    }

    public var stderrText: String {
        stderrLock.lock(); defer { stderrLock.unlock() }
        return String(decoding: stderrBuffer, as: UTF8.self)
    }

    /// Whole-packet writes, serialised so packets never interleave.
    public func write(_ data: Data) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        guard !closed else { throw SFTPError.connectionLost("transport closed") }
        let fd = stdinPipe.fileHandleForWriting.fileDescriptor
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = Foundation.write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw SFTPError.connectionLost("write: \(String(cString: strerror(errno)))")
                }
                off += n
            }
        }
    }

    public func close() {
        writeLock.lock()
        let wasClosed = closed
        closed = true
        writeLock.unlock()
        if wasClosed { return }
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
}
