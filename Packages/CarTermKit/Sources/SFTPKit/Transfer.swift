import Foundation

public struct TransferOptions: Sendable {
    /// Bytes per READ/WRITE request.
    public var chunk: Int
    /// Outstanding requests kept in flight.
    public var window: Int

    public init(chunk: Int = 32 * 1024, window: Int = 16) {
        self.chunk = chunk
        self.window = window
    }

    /// §6.3: the server's `limits@openssh.com` length with 4 requests in flight (~1 MiB);
    /// without limits, 32 KiB × 32. M2 measured on the author's link: window 4 keeps upload
    /// at full speed and download at ~85%, while halving keystroke echo latency on the
    /// shared connection compared with window 16 (S2's throughput-only choice).
    public static func recommended(for limits: SFTPLimits?) -> TransferOptions {
        guard let l = limits else { return TransferOptions(chunk: 32 * 1024, window: 32) }
        let len = Int(min(l.maxReadLength, l.maxWriteLength, 1 << 20))
        return TransferOptions(chunk: max(len, 4096), window: 4)
    }

    /// Bytes one file can have outstanding.
    public var bytesInFlight: Int { chunk * window }
}

public struct TransferResult: Sendable {
    public var bytes: UInt64
    public var seconds: Double
    public var requests: Int
    public var mbPerSecond: Double { Double(bytes) / 1_048_576 / max(seconds, 1e-9) }
}

/// Called with the number of bytes just transferred (a delta), from any thread.
public typealias TransferProgress = @Sendable (UInt64) -> Void

extension SFTPClient {
    /// §6.3 download: FSTAT for size, keep `window` READs in flight, pwrite by offset into
    /// `<local>.part`, then rename and restore mtime. Cancellation removes the `.part`.
    public func download(_ remote: String, to local: URL, options: TransferOptions = .init(),
                         progress: TransferProgress? = nil) async throws -> TransferResult {
        let start = Date()
        let handle = try await open(remote, [.read])
        let attrs: SFTPAttributes
        do { attrs = try await fstat(handle) } catch { try? await closeHandle(handle); throw error }
        let size = attrs.size ?? 0

        let part = local.appendingPathExtension("part")
        let fd = Darwin.open(part.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else {
            try? await closeHandle(handle)
            throw SFTPError.localIO("open \(part.path): \(String(cString: strerror(errno)))")
        }

        var received: UInt64 = 0
        var requests = 0
        do {
            try await withThrowingTaskGroup(of: (UInt64, UInt32, Data).self) { group in
                var next: UInt64 = 0
                let chunk = UInt64(options.chunk)
                func enqueue(_ off: UInt64, _ len: UInt32) {
                    group.addTask { (off, len, try await self.read(handle, offset: off, length: len)) }
                    requests += 1
                }
                while requests < options.window && next < size {
                    let len = UInt32(min(chunk, size - next))
                    enqueue(next, len)
                    next += UInt64(len)
                }
                while let (off, len, data) = try await group.next() {
                    try Task.checkCancellation()
                    if !data.isEmpty {
                        let n = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, off_t(off)) }
                        guard n == data.count else { throw SFTPError.localIO("pwrite: \(String(cString: strerror(errno)))") }
                        received += UInt64(n)
                        progress?(UInt64(n))
                        if data.count < Int(len) {
                            // Short read: ask for the rest of this range.
                            enqueue(off + UInt64(data.count), len - UInt32(data.count))
                        }
                    }
                    if next < size {
                        let len = UInt32(min(chunk, size - next))
                        enqueue(next, len)
                        next += UInt64(len)
                    }
                }
            }
        } catch {
            Darwin.close(fd)
            unlink(part.path)
            try? await closeHandle(handle)
            throw error
        }
        Darwin.close(fd)
        try await closeHandle(handle)

        if Foundation.rename(part.path, local.path) != 0 {
            throw SFTPError.localIO("rename: \(String(cString: strerror(errno)))")
        }
        if let mtime = attrs.mtime {
            let date = Date(timeIntervalSince1970: TimeInterval(mtime))
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: local.path)
        }
        return TransferResult(bytes: received, seconds: Date().timeIntervalSince(start), requests: requests)
    }

    /// §6.3 upload: write `.<name>.carterm-part` next to the target with `window` WRITEs in
    /// flight, then posix-rename over the target and set mtime. Cancellation removes the part.
    public func upload(_ local: URL, to remote: String, options: TransferOptions = .init(),
                       progress: TransferProgress? = nil) async throws -> TransferResult {
        let start = Date()
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: local.path)
        let size = (fileAttrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (fileAttrs[.modificationDate] as? Date).map { UInt32($0.timeIntervalSince1970) }
        let perms = (fileAttrs[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644

        let tmp = RemotePath.join(RemotePath.parent(remote), ".\(RemotePath.name(remote)).carterm-part")

        let fd = Darwin.open(local.path, O_RDONLY)
        guard fd >= 0 else { throw SFTPError.localIO("open \(local.path): \(String(cString: strerror(errno)))") }
        defer { Darwin.close(fd) }

        let handle = try await open(tmp, [.write, .create, .truncate], attrs: SFTPAttributes(permissions: perms & 0o7777))
        var requests = 0
        do {
            try await withThrowingTaskGroup(of: Int.self) { group in
                var next: UInt64 = 0
                var inflight = 0
                let chunk = UInt64(options.chunk)
                while next < size {
                    try Task.checkCancellation()
                    if inflight >= options.window, let n = try await group.next() {
                        inflight -= 1
                        progress?(UInt64(n))
                    }
                    let off = next, len = Int(min(chunk, size - next))
                    var d = Data(count: len)
                    let n = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, len, off_t(off)) }
                    guard n == len else { throw SFTPError.localIO("pread: short read of \(local.path)") }
                    let data = d
                    group.addTask { try await self.write(handle, offset: off, data: data); return len }
                    next += UInt64(len); inflight += 1; requests += 1
                }
                while let n = try await group.next() { progress?(UInt64(n)) }
            }
            try await closeHandle(handle)
        } catch {
            try? await closeHandle(handle)
            try? await remove(tmp)
            throw error
        }

        if let mtime { try? await setstat(tmp, SFTPAttributes(atime: mtime, mtime: mtime)) }
        do {
            try await posixRename(tmp, remote)
        } catch {
            try? await remove(remote)
            try await rename(tmp, remote)
        }
        return TransferResult(bytes: size, seconds: Date().timeIntervalSince(start), requests: requests)
    }
}
