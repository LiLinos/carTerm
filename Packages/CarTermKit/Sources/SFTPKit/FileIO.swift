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
    public func writeFileAtomically(_ path: String, data: Data, mode: UInt32 = 0o644) async throws {
        var perms = mode
        if let a = try? await stat(path), let p = a.permissions { perms = p & 0o7777 }
        let tmp = RemotePath.join(RemotePath.parent(path), ".\(RemotePath.name(path)).carterm-tmp")
        let handle = try await open(tmp, [.write, .create, .truncate], attrs: SFTPAttributes(permissions: perms))
        do {
            var off = 0
            while off < data.count {
                let n = min(32 * 1024, data.count - off)
                try await write(handle, offset: UInt64(off), data: data.subdata(in: off..<off + n))
                off += n
            }
            try await closeHandle(handle)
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
}
