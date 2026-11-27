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

/// What a resumable download keeps in its `.part` file's `dev.carterm.partial` attribute
/// (technical-design.md §6.3 断点续传).
struct PartialDownload: Codable, Equatable {
    var size: UInt64
    var mtime: UInt32?
    /// Bytes from 0 that are all written.
    var done: UInt64
}

extension SFTPClient {
    /// Files at least this large keep their partial data when a transfer fails (§6.3).
    public static let resumeThreshold: UInt64 = 4 << 20
    /// Advertised by servers that can only write a file from offset 0 in order (the
    /// container bridge): uploads there never resume.
    public static let sequentialWriteExtension = "sequential-write@carterm.dev"
    static let partialAttribute = "dev.carterm.partial"
    /// How far a download's recorded progress may lag behind.
    static let partialSaveStep: UInt64 = 4 << 20
    /// Bytes compared at the end of a remote partial upload before resuming it.
    static let resumeCheckBytes: UInt64 = 64 << 10

    /// §6.3 download: FSTAT for size, keep `window` READs in flight, pwrite by offset into
    /// `<local>.part`, then rename and restore mtime. A large file's `.part` survives errors
    /// with its progress recorded, and the next download of the same, unchanged file goes on
    /// from there (`resumed` gets the bytes taken over). Cancellation removes the `.part`.
    public func download(_ remote: String, to local: URL, options: TransferOptions = .init(),
                         progress: TransferProgress? = nil, resumed: TransferProgress? = nil) async throws -> TransferResult {
        let start = Date()
        let handle = try await open(remote, [.read])
        let attrs: SFTPAttributes
        do { attrs = try await fstat(handle) } catch { try? await closeHandle(handle); throw error }
        let size = attrs.size ?? 0
        let resumable = size >= Self.resumeThreshold

        let part = local.appendingPathExtension("part")
        var from: UInt64 = 0
        var fd: Int32 = -1
        if resumable, let rec = Self.readPartial(part), rec.size == size, rec.mtime == attrs.mtime, rec.done <= size {
            fd = Darwin.open(part.path, O_WRONLY)
            if fd >= 0, ftruncate(fd, off_t(rec.done)) == 0 { from = rec.done } else if fd >= 0 { Darwin.close(fd); fd = -1 }
        }
        if fd < 0 { fd = Darwin.open(part.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644) }
        guard fd >= 0 else {
            try? await closeHandle(handle)
            throw SFTPError.localIO("open \(part.path): \(String(cString: strerror(errno)))")
        }
        if from > 0 { resumed?(from) }

        var received: UInt64 = 0
        var requests = 0
        // READs finish out of order: only the prefix with no gaps counts as done.
        var done = from
        var pending: [UInt64: UInt64] = [:]
        var saved = from
        func record() {
            guard resumable else { return }
            Self.writePartial(fd: fd, PartialDownload(size: size, mtime: attrs.mtime, done: done))
            saved = done
        }
        if resumable { record() }
        do {
            try await withThrowingTaskGroup(of: (UInt64, UInt32, Data).self) { group in
                var next = from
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
                        let end = off + UInt64(n)
                        if off == done {
                            done = end
                            while let e = pending.removeValue(forKey: done) { done = e }
                        } else {
                            pending[off] = end
                        }
                        if done - saved >= Self.partialSaveStep { record() }
                        if data.count < Int(len) {
                            // Short read: ask for the rest of this range.
                            enqueue(end, len - UInt32(data.count))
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
            let keep = resumable && !(error is CancellationError) && !Task.isCancelled
            if keep { record() }
            Darwin.close(fd)
            if !keep { unlink(part.path) }
            try? await closeHandle(handle)
            throw error
        }
        Darwin.close(fd)
        try await closeHandle(handle)

        removexattr(part.path, Self.partialAttribute, 0)
        if Foundation.rename(part.path, local.path) != 0 {
            throw SFTPError.localIO("rename: \(String(cString: strerror(errno)))")
        }
        if let mtime = attrs.mtime {
            let date = Date(timeIntervalSince1970: TimeInterval(mtime))
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: local.path)
        }
        return TransferResult(bytes: received, seconds: Date().timeIntervalSince(start), requests: requests)
    }

    static func readPartial(_ part: URL) -> PartialDownload? {
        var buf = [UInt8](repeating: 0, count: 512)
        let n = getxattr(part.path, partialAttribute, &buf, buf.count, 0, 0)
        guard n > 0 else { return nil }
        return try? JSONDecoder().decode(PartialDownload.self, from: Data(buf[0..<n]))
    }

    static func writePartial(fd: Int32, _ p: PartialDownload) {
        guard let d = try? JSONEncoder().encode(p) else { return }
        _ = d.withUnsafeBytes { fsetxattr(fd, partialAttribute, $0.baseAddress, d.count, 0, 0) }
    }

    /// The remote partial-upload name for `name`: carries the local size and mtime so a
    /// changed file never continues an old partial. nil when too long for a file name.
    static func partialUploadName(_ name: String, size: UInt64, mtime: UInt32) -> String? {
        let n = ".\(name).\(size)-\(mtime).carterm-part"
        return n.utf8.count <= 255 ? n : nil
    }

    /// Any partial upload of `name` (another size/mtime, or the pre-resume `.<name>.carterm-part`).
    static func isPartialUpload(_ entry: String, of name: String) -> Bool {
        if entry == ".\(name).carterm-part" { return true }
        let prefix = ".\(name).", suffix = ".carterm-part"
        guard entry.hasPrefix(prefix), entry.hasSuffix(suffix), entry.count > prefix.count + suffix.count else { return false }
        let mid = entry.dropFirst(prefix.count).dropLast(suffix.count)
        let parts = mid.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    /// §6.3 upload: write a partial file next to the target with `window` WRITEs in flight,
    /// then posix-rename over the target and set mtime. A large file's partial
    /// (`.<name>.<size>-<mtime>.carterm-part`) survives errors; the next upload of the same,
    /// unchanged file goes on from its size once its last bytes match the local file.
    /// Cancellation removes the partial.
    public func upload(_ local: URL, to remote: String, options: TransferOptions = .init(),
                       progress: TransferProgress? = nil, resumed: TransferProgress? = nil) async throws -> TransferResult {
        let start = Date()
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: local.path)
        let size = (fileAttrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (fileAttrs[.modificationDate] as? Date).map { UInt32($0.timeIntervalSince1970) }
        let perms = (fileAttrs[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644

        let dir = RemotePath.parent(remote), name = RemotePath.name(remote)
        let resumableName = size >= Self.resumeThreshold && extensions[Self.sequentialWriteExtension] == nil
            ? Self.partialUploadName(name, size: size, mtime: mtime ?? 0) : nil
        let tmp = RemotePath.join(dir, resumableName ?? ".\(name).carterm-part")

        let fd = Darwin.open(local.path, O_RDONLY)
        guard fd >= 0 else { throw SFTPError.localIO("open \(local.path): \(String(cString: strerror(errno)))") }
        defer { Darwin.close(fd) }

        var from: UInt64 = 0
        if let resumableName, let entries = try? await list(dir) {
            for e in entries where e.filename != resumableName && Self.isPartialUpload(e.filename, of: name) {
                try? await remove(RemotePath.join(dir, e.filename))
            }
            if let mine = entries.first(where: { $0.filename == resumableName }), let have = mine.attributes.size,
               have > 0, have <= size, await tailMatches(tmp, fd: fd, at: have) {
                from = have
            }
        }

        let handle = try await open(tmp, from > 0 ? [.write] : [.write, .create, .truncate],
                                    attrs: SFTPAttributes(permissions: perms & 0o7777))
        if from > 0 { resumed?(from) }
        var requests = 0
        do {
            // WRITEs are sent here, in offset order (the server applies them in that order,
            // so an interrupted partial has no gaps), with `window` awaiting their status.
            var inflight: [(ticket: ResponseTicket, bytes: Int)] = []
            var next = from
            let chunk = UInt64(options.chunk)
            while next < size {
                try Task.checkCancellation()
                if inflight.count >= options.window {
                    let w = inflight.removeFirst()
                    try checkWrite(try await w.ticket.value())
                    progress?(UInt64(w.bytes))
                }
                let off = next, len = Int(min(chunk, size - next))
                var d = Data(count: len)
                let n = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, len, off_t(off)) }
                guard n == len else { throw SFTPError.localIO("pread: short read of \(local.path)") }
                inflight.append((startWrite(handle, offset: off, data: d), len))
                next += UInt64(len); requests += 1
            }
            for w in inflight {
                try checkWrite(try await w.ticket.value())
                progress?(UInt64(w.bytes))
            }
            try await closeHandle(handle)
        } catch {
            try? await closeHandle(handle)
            let keep = resumableName != nil && !(error is CancellationError) && !Task.isCancelled
            if !keep { try? await remove(tmp) }
            throw error
        }

        if let mtime { try? await setstat(tmp, SFTPAttributes(atime: mtime, mtime: mtime)) }
        do {
            try await posixRename(tmp, remote)
        } catch {
            try? await remove(remote)
            try await rename(tmp, remote)
        }
        return TransferResult(bytes: size - from, seconds: Date().timeIntervalSince(start), requests: requests)
    }

    /// The last bytes (up to `resumeCheckBytes`) before `at` in the remote file equal the
    /// local file's at the same offsets.
    private func tailMatches(_ remote: String, fd: Int32, at: UInt64) async -> Bool {
        let n = min(Self.resumeCheckBytes, at), off = at - n
        guard let h = try? await open(remote, [.read]) else { return false }
        defer { Task { try? await self.closeHandle(h) } }
        var theirs = Data()
        while UInt64(theirs.count) < n {
            guard let d = try? await read(h, offset: off + UInt64(theirs.count), length: UInt32(n) - UInt32(theirs.count)),
                  !d.isEmpty else { return false }
            theirs.append(d)
        }
        var mine = Data(count: Int(n))
        let got = mine.withUnsafeMutableBytes { pread(fd, $0.baseAddress, Int(n), off_t(off)) }
        return got == Int(n) && mine == theirs
    }
}
