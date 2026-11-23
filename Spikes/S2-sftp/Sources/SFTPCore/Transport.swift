import Foundation

/// Byte pipe to an SFTP server: production = `ssh -s … sftp` through the ControlMaster;
/// tests = local `/usr/libexec/sftp-server`.
public final class ProcessTransport: @unchecked Sendable {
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

    /// §5.1 SFTP command line. `controlPath` must match the terminal's (`<cm-dir>/%C`).
    public static func ssh(host: String, controlPath: String, extraOptions: [String] = []) -> ProcessTransport {
        var args = [
            "-o", "ControlMaster=no", "-o", "ControlPath=\(controlPath)",
            "-o", "BatchMode=yes", "-o", "ForwardX11=no", "-o", "ForwardAgent=no",
            "-o", "ClearAllForwardings=yes",
            // Without a live master, ControlMaster=no silently falls back to a direct
            // connection (and a second authentication). A failing ProxyCommand is never
            // used on the mux path but makes the fallback fail immediately. (S2 finding)
            "-o", "ProxyCommand=/usr/bin/false",
        ]
        args += extraOptions
        args += ["-s", "--", host, "sftp"]
        return ProcessTransport(executable: "/usr/bin/ssh", arguments: args)
    }

    public static func localServer() -> ProcessTransport {
        ProcessTransport(executable: "/usr/libexec/sftp-server", arguments: ["-e", "-l", "ERROR"])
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
                    onData(Data(bytes: buf, count: n))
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
            guard let self else { return }
            if d.isEmpty { h.readabilityHandler = nil; return }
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
