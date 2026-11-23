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
}

public struct TransferResult: Sendable {
    public var bytes: UInt64
    public var seconds: Double
    public var requests: Int
    public var mbPerSecond: Double { Double(bytes) / 1_048_576 / max(seconds, 1e-9) }
}

extension SFTPClient {
    /// §6.3 download: FSTAT for size, keep `window` READs in flight, pwrite by offset into
    /// `<local>.part`, then rename and restore mtime.
    public func download(_ remote: String, to local: URL, options: TransferOptions = .init()) async throws -> TransferResult {
        let start = Date()
        let handle = try await open(remote, [.read])
        let attrs: SFTPAttributes
        do { attrs = try await fstat(handle) } catch { try? await closeHandle(handle); throw error }
        let size = attrs.size ?? 0

        let part = local.appendingPathExtension("part")
        let fd = Darwin.open(part.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else {
            try? await closeHandle(handle)
            throw SFTPError.protocolError("open \(part.path): \(String(cString: strerror(errno)))")
        }

        var received: UInt64 = 0
        var requests = 0
        do {
            try await withThrowingTaskGroup(of: (UInt64, UInt32, Data).self) { group in
                var next: UInt64 = 0
                var inflight = 0
                let chunk = UInt64(options.chunk)
                while inflight < options.window && next < size {
                    let off = next, len = UInt32(min(chunk, size - next))
                    group.addTask { (off, len, try await self.read(handle, offset: off, length: len)) }
                    next += UInt64(len); inflight += 1; requests += 1
                }
                while let (off, len, data) = try await group.next() {
                    inflight -= 1
                    if !data.isEmpty {
                        let n = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, off_t(off)) }
                        guard n == data.count else { throw SFTPError.protocolError("pwrite failed") }
                        received += UInt64(n)
                        if data.count < Int(len) {
                            // Short read: ask for the rest of this range.
                            let roff = off + UInt64(data.count), rlen = len - UInt32(data.count)
                            group.addTask { (roff, rlen, try await self.read(handle, offset: roff, length: rlen)) }
                            inflight += 1; requests += 1
                        }
                    }
                    if next < size {
                        let off = next, len = UInt32(min(chunk, size - next))
                        group.addTask { (off, len, try await self.read(handle, offset: off, length: len)) }
                        next += UInt64(len); inflight += 1; requests += 1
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
            throw SFTPError.protocolError("rename: \(String(cString: strerror(errno)))")
        }
        if let mtime = attrs.mtime {
            let date = Date(timeIntervalSince1970: TimeInterval(mtime))
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: local.path)
        }
        return TransferResult(bytes: received, seconds: Date().timeIntervalSince(start), requests: requests)
    }

    /// §6.3 upload: write `.<name>.carterm-part` next to the target with `window` WRITEs in
    /// flight, then posix-rename over the target and set mtime.
    public func upload(_ local: URL, to remote: String, options: TransferOptions = .init()) async throws -> TransferResult {
        let start = Date()
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: local.path)
        let size = (fileAttrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (fileAttrs[.modificationDate] as? Date).map { UInt32($0.timeIntervalSince1970) }

        let dir = (remote as NSString).deletingLastPathComponent
        let name = (remote as NSString).lastPathComponent
        let tmp = (dir.isEmpty ? "" : dir + "/") + ".\(name).carterm-part"

        let fd = Darwin.open(local.path, O_RDONLY)
        guard fd >= 0 else { throw SFTPError.protocolError("open \(local.path): \(String(cString: strerror(errno)))") }
        defer { Darwin.close(fd) }

        let handle = try await open(tmp, [.write, .create, .truncate], attrs: SFTPAttributes(permissions: 0o644))
        var requests = 0
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                var next: UInt64 = 0
                var inflight = 0
                let chunk = UInt64(options.chunk)
                func readChunk(_ off: UInt64, _ len: Int) throws -> Data {
                    var d = Data(count: len)
                    let n = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, len, off_t(off)) }
                    guard n == len else { throw SFTPError.protocolError("pread short") }
                    return d
                }
                while next < size {
                    if inflight >= options.window {
                        try await group.next()
                        inflight -= 1
                    }
                    let off = next, len = Int(min(chunk, size - next))
                    let data = try readChunk(off, len)
                    group.addTask { try await self.write(handle, offset: off, data: data) }
                    next += UInt64(len); inflight += 1; requests += 1
                }
                try await group.waitForAll()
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
