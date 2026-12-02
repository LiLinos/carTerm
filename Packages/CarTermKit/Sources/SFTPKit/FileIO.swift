import Foundation

extension SFTPClient {
    /// Whole small file (rc files, configs). nil if it does not exist.
    public func readFile(_ path: String, maxBytes: Int = 4 << 20) async throws -> Data? {
        let handle: Data
        do {
            handle = try await open(path, [.read])
        } catch let SFTPError.status(code, _) where code == SFTPStatusCode.noSuchFile.rawValue {
            return nil
        }
        var out = Data()
        do {
            while true {
                let chunk = try await read(handle, offset: UInt64(out.count), length: 32 * 1024)
                if chunk.isEmpty { break }
                out.append(chunk)
                if out.count > maxBytes { throw SFTPError.localIO("\(path) is larger than \(maxBytes) bytes") }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
        return out
    }

    /// Replaces `path` atomically: writes `.<name>.carterm-tmp` next to it, then
    /// posix-renames over it. Keeps the original's permission bits (or uses `mode`).
    /// Writes into the existing file instead when the replacement would not be the same file
    /// to others (technical-design.md §14.5a): the temp file cannot be made (the directory is
    /// not writable though the file is), or it comes out with another owner or group than the
    /// original (a file of another user, written through its group) — renaming over it would
    /// hand the file to us. Owner, group, mode and hard links then stay; the write is not
    /// atomic.
    public func writeFileAtomically(_ path: String, data: Data, mode: UInt32 = 0o644) async throws {
        var perms = mode
        let existing = try? await stat(path)
        if let p = existing?.permissions { perms = p & 0o7777 }
        let tmp = RemotePath.join(RemotePath.parent(path), ".\(RemotePath.name(path)).carterm-tmp")
        let handle: Data
        do {
            handle = try await open(tmp, [.write, .create, .truncate], attrs: SFTPAttributes(permissions: perms))
        } catch {
            guard existing != nil else { throw error }
            try await writeInPlace(path, data: data)
            return
        }
        do {
            try await writeAll(handle, data)
            try await closeHandle(handle)
            if let e = existing, let made = try? await stat(tmp), e.uid != made.uid || e.gid != made.gid {
                try? await remove(tmp)
                try await writeInPlace(path, data: data)
                return
            }
            try? await setstat(tmp, SFTPAttributes(permissions: perms))
            do {
                try await posixRename(tmp, path)
            } catch {
                try? await remove(path)
                try await rename(tmp, path)
            }
        } catch {
            try? await closeHandle(handle)
            try? await remove(tmp)
            throw error
        }
    }

    /// Truncates the file and writes `data` into it: the same file, owner and links kept.
    func writeInPlace(_ path: String, data: Data) async throws {
        let handle = try await open(path, [.write, .truncate])
        do {
            try await writeAll(handle, data)
            try await closeHandle(handle)
        } catch {
            try? await closeHandle(handle)
            throw error
        }
    }

    private func writeAll(_ handle: Data, _ data: Data) async throws {
        var off = 0
        while off < data.count {
            let n = min(32 * 1024, data.count - off)
            try await write(handle, offset: UInt64(off), data: data.subdata(in: off..<off + n))
            off += n
        }
    }
}
