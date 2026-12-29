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

    /// A part of a file: up to `count` bytes from `offset`, less at its end. Asked for in pieces
    /// that are under way together.
    public func readPart(_ path: String, from offset: UInt64, count: Int) async throws -> Data {
        let handle = try await open(path, [.read])
        var out = Data()
        do {
            let piece = 32 * 1024
            while out.count < count {
                let at = out.count, asked = stride(from: at, to: min(count, at + 16 * piece), by: piece).map { o in
                    (min(piece, count - o), send(SFTPPacketType.read) { $0.bytes(handle); $0.u64(offset + UInt64(o)); $0.u32(UInt32(min(piece, count - o))) })
                }
                // A server may send less than it was asked for: what comes after that is asked again.
                var whole = true, got = 0
                for (size, ticket) in asked {
                    let d = try Self.piece(try await ticket.value())
                    guard whole else { continue }
                    out.append(d)
                    got += d.count
                    whole = d.count == size
                }
                if got == 0 { break }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try? await closeHandle(handle)
        return out
    }

    /// Replaces `path` atomically: writes `.<name>.<random>.carterm-tmp` next to it (two writes
    /// at once each have their own), then moves it over. Keeps the original's permission bits (or uses `mode`).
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
        let tmp = Self.sibling(of: path, "carterm-tmp")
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
            try await moveOver(tmp, path)
        } catch {
            try? await closeHandle(handle)
            try? await remove(tmp)
            throw error
        }
    }

    /// `.<name>.<random>.<suffix>` next to `path`; a very long name is cut to stay a valid one.
    static func sibling(of path: String, _ suffix: String) -> String {
        RemotePath.join(RemotePath.parent(path), ".\(RemotePath.name(path).prefix(40)).\(String(format: "%08x", UInt32.random(in: .min ... .max))).\(suffix)")
    }

    /// Moves `new` to `path`, over the file there. A server that cannot rename over a file
    /// (no posix-rename) gets the old one put aside first, and back if the new one does not
    /// come: the old is never removed before the new is in its place (§14.5b).
    func moveOver(_ new: String, _ path: String) async throws {
        do {
            try await posixRename(new, path)
        } catch let SFTPError.status(code, message) {
            guard let old = try? await lstat(path) else { return try await rename(new, path) }
            guard !old.isDirectory else { throw SFTPError.status(code: code, message: message) }
            let aside = Self.sibling(of: path, "carterm-old")
            try await rename(path, aside)
            do { try await rename(new, path) } catch {
                try? await rename(aside, path)
                throw error
            }
            try? await remove(aside)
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
