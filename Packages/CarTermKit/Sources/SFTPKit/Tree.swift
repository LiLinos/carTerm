import Foundation

/// POSIX path helpers for remote paths (no Foundation URL semantics, no percent-encoding).
public enum RemotePath {
    public static func join(_ dir: String, _ name: String) -> String {
        if dir.isEmpty { return name }
        return dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    public static func parent(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        guard let i = p.lastIndex(of: "/") else { return "." }
        if i == p.startIndex { return "/" }
        return String(p[..<i])
    }

    public static func name(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p == "/" { return "/" }
        guard let i = p.lastIndex(of: "/") else { return p }
        return String(p[p.index(after: i)...])
    }

    /// A name usable as a single path component on both sides.
    public static func isSafeComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

/// One file or directory in a transfer plan.
public struct TransferItem: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case file, directory }
    public var kind: Kind
    public var remotePath: String
    public var localURL: URL
    public var size: UInt64
    /// Remote modification time (downloads), for skipping files a retry already has (§6.3).
    public var mtime: UInt32? = nil
}

public struct TransferPlan: Sendable, Equatable {
    /// Directories first (parents before children), then files.
    public var items: [TransferItem]
    /// Paths skipped (symlinked directories, special files, unsafe names).
    public var skipped: [String]

    public var totalBytes: UInt64 { items.reduce(0) { $0 + $1.size } }
    public var fileCount: Int { items.filter { $0.kind == .file }.count }
}

extension SFTPClient {
    /// Directory entries without `.` and `..`.
    public func entries(_ path: String) async throws -> [SFTPEntry] {
        try await list(path).filter { $0.filename != "." && $0.filename != ".." }
    }

    /// Download plan for `remote` (file or directory) into `localParent`. Symlinks to files
    /// are followed; symlinked directories are not descended (loops).
    public func planDownload(_ remote: String, into localParent: URL) async throws -> TransferPlan {
        var plan = TransferPlan(items: [], skipped: [])
        let attrs = try await lstat(remote)
        let local = localParent.appendingPathComponent(RemotePath.name(remote))
        try await addDownload(remote, attrs: attrs, local: local, plan: &plan)
        plan.items.sort { a, b in a.kind == .directory && b.kind == .file }
        return plan
    }

    private func addDownload(_ remote: String, attrs: SFTPAttributes, local: URL, plan: inout TransferPlan) async throws {
        try Task.checkCancellation()
        if attrs.isDirectory {
            plan.items.append(TransferItem(kind: .directory, remotePath: remote, localURL: local, size: 0))
            for e in try await entries(remote) {
                guard RemotePath.isSafeComponent(e.filename) else { plan.skipped.append(RemotePath.join(remote, e.filename)); continue }
                try await addDownload(RemotePath.join(remote, e.filename), attrs: e.attributes,
                                      local: local.appendingPathComponent(e.filename), plan: &plan)
            }
        } else if attrs.isSymlink {
            if let target = try? await stat(remote), !target.isDirectory, target.isRegularFile {
                plan.items.append(TransferItem(kind: .file, remotePath: remote, localURL: local, size: target.size ?? 0, mtime: target.mtime))
            } else {
                plan.skipped.append(remote)
            }
        } else if attrs.isRegularFile {
            plan.items.append(TransferItem(kind: .file, remotePath: remote, localURL: local, size: attrs.size ?? 0, mtime: attrs.mtime))
        } else {
            plan.skipped.append(remote)
        }
    }

    /// Upload plan for a local file or directory into `remoteParent`.
    public static func planUpload(_ local: URL, into remoteParent: String) throws -> TransferPlan {
        var plan = TransferPlan(items: [], skipped: [])
        let fm = FileManager.default
        let rootRemote = RemotePath.join(remoteParent, local.lastPathComponent)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: local.path, isDirectory: &isDir) else {
            throw SFTPError.localIO("no such file: \(local.path)")
        }
        if !isDir.boolValue {
            let size = (try fm.attributesOfItem(atPath: local.path)[.size] as? NSNumber)?.uint64Value ?? 0
            plan.items.append(TransferItem(kind: .file, remotePath: rootRemote, localURL: local, size: size))
            return plan
        }
        plan.items.append(TransferItem(kind: .directory, remotePath: rootRemote, localURL: local, size: 0))
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let e = fm.enumerator(at: local, includingPropertiesForKeys: keys, options: []) else { return plan }
        let base = local.standardizedFileURL.pathComponents.count
        for case let url as URL in e {
            let v = try url.resourceValues(forKeys: Set(keys))
            let rel = url.standardizedFileURL.pathComponents.dropFirst(base)
            let remote = rel.reduce(rootRemote) { RemotePath.join($0, $1) }
            if v.isSymbolicLink == true {
                // Upload what a symlinked file points to; never descend symlinked dirs.
                let resolved = url.resolvingSymlinksInPath()
                var d: ObjCBool = false
                if fm.fileExists(atPath: resolved.path, isDirectory: &d), !d.boolValue {
                    let size = (try? fm.attributesOfItem(atPath: resolved.path)[.size] as? NSNumber)?.uint64Value ?? 0
                    plan.items.append(TransferItem(kind: .file, remotePath: remote, localURL: resolved, size: size))
                } else {
                    plan.skipped.append(url.path)
                }
            } else if v.isDirectory == true {
                plan.items.append(TransferItem(kind: .directory, remotePath: remote, localURL: url, size: 0))
            } else if v.isRegularFile == true {
                plan.items.append(TransferItem(kind: .file, remotePath: remote, localURL: url, size: UInt64(v.fileSize ?? 0)))
            } else {
                plan.skipped.append(url.path)
            }
        }
        plan.items.sort { a, b in a.kind == .directory && b.kind == .file }
        return plan
    }

    /// Creates a directory unless it already exists as one.
    public func mkdirIfNeeded(_ path: String) async throws {
        do {
            try await mkdir(path)
        } catch {
            if let a = try? await stat(path), a.isDirectory { return }
            throw error
        }
    }

    /// `rm -r` without following symlinks.
    public func removeRecursive(_ path: String) async throws {
        let a = try await lstat(path)
        if a.isDirectory {
            for e in try await entries(path) {
                try Task.checkCancellation()
                try await removeRecursive(RemotePath.join(path, e.filename))
            }
            try await rmdir(path)
        } else {
            try await remove(path)
        }
    }
}

extension SFTPAttributes {
    public var isRegularFile: Bool { (permissions ?? 0o100000) & 0o170000 == 0o100000 }

    /// `drwxr-xr-x` style.
    public var permissionString: String {
        guard let p = permissions else { return "" }
        let type: Character = switch p & 0o170000 {
        case 0o040000: "d"
        case 0o120000: "l"
        case 0o010000: "p"
        case 0o140000: "s"
        case 0o060000: "b"
        case 0o020000: "c"
        default: "-"
        }
        var s = String(type)
        for shift in [6, 3, 0] {
            let bits = (p >> UInt32(shift)) & 7
            s += (bits & 4 != 0 ? "r" : "-") + (bits & 2 != 0 ? "w" : "-") + (bits & 1 != 0 ? "x" : "-")
        }
        return s
    }
}

extension RemotePath {
    /// Whether moving `source` into directory `dir` is meaningful: not into itself, not into
    /// one of its own descendants, and not into the directory it is already in.
    public static func canMove(_ source: String, into dir: String) -> Bool {
        let s = source.hasSuffix("/") && source.count > 1 ? String(source.dropLast()) : source
        let d = dir.hasSuffix("/") && dir.count > 1 ? String(dir.dropLast()) : dir
        if d == s || d.hasPrefix(s == "/" ? "/" : s + "/") { return false }
        return parent(s) != d
    }
}
