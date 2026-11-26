import AppKit
import SessionCore
import SFTPKit
import SSHControl

/// What the files panel browses: the active SSH host over SFTP, or this Mac.
@MainActor
protocol FileBackend: AnyObject {
    var isLocal: Bool { get }
    var home: String? { get }
    func entries(_ dir: String) async throws -> [SFTPEntry]
    func stat(_ path: String) async throws -> SFTPAttributes
    func lstat(_ path: String) async throws -> SFTPAttributes
    func mkdir(_ path: String) async throws
    /// Rename without replacing an existing name.
    func rename(_ from: String, _ to: String) async throws
    /// Moves `from` to `to` (which must not exist), across filesystems if needed.
    func move(_ from: String, _ to: String) async throws
    /// Deletes (remote) or moves to the Trash (local).
    func delete(_ path: String) async throws
    /// Sets the permission bits (low 12 bits of `mode`).
    func setMode(_ path: String, _ mode: UInt32) async throws
    /// Up to `length` bytes from the start of a file (to tell text from binary, §6.4).
    func readPrefix(_ path: String, length: Int) async throws -> Data
    /// Creates an empty file; fails if the name exists.
    func createFile(_ path: String) async throws
    /// Runs a POSIX sh script where the files are (`sh -c SCRIPT sh ARGS…`): the host over
    /// the master, the container, or this Mac (§6.4 compress / extract / size).
    func runScript(_ script: String, arguments: [String]) async -> SSHRunResult
    /// The host alias shown with background commands ("本机" here).
    var hostLabel: String { get }
    var deleteVerb: String { get }
}

/// SFTP on the browsing channel; `mv` on the server when SFTP rename cannot cross
/// filesystems (SFTP v3 only says "Failure" for EXDEV).
@MainActor
final class RemoteBackend: FileBackend {
    let service: SFTPService
    private let target: SSHTarget
    private let controlPath: String

    init(service: SFTPService, controlPath: String) {
        self.service = service
        self.target = service.target
        self.controlPath = controlPath
    }

    var isLocal: Bool { false }
    var home: String? { service.home }
    var deleteVerb: String { "删除" }
    private func c() throws -> SFTPClient { try service.browser() }

    func entries(_ dir: String) async throws -> [SFTPEntry] { try await c().entries(dir) }
    func stat(_ path: String) async throws -> SFTPAttributes { try await c().stat(path) }
    func lstat(_ path: String) async throws -> SFTPAttributes { try await c().lstat(path) }
    func mkdir(_ path: String) async throws { try await c().mkdir(path) }
    func rename(_ from: String, _ to: String) async throws { try await c().rename(from, to) }
    func delete(_ path: String) async throws { try await c().removeRecursive(path) }
    func setMode(_ path: String, _ mode: UInt32) async throws {
        try await c().setstat(path, SFTPAttributes(permissions: mode & 0o7777))
    }

    func readPrefix(_ path: String, length: Int) async throws -> Data {
        let client = try c()
        let h = try await client.open(path, .read)
        var out = Data()
        do {
            // A server may return less than asked; a few reads at most.
            while out.count < length {
                let d = try await client.read(h, offset: UInt64(out.count), length: UInt32(length - out.count))
                if d.isEmpty { break }
                out.append(d)
            }
        } catch {
            try? await client.closeHandle(h)
            throw error
        }
        try? await client.closeHandle(h)
        return out
    }

    func createFile(_ path: String) async throws {
        let client = try c()
        let h = try await client.open(path, [.write, .create, .exclusive], attrs: SFTPAttributes(permissions: 0o644))
        try await client.closeHandle(h)
    }

    var hostLabel: String { target.value }

    func runScript(_ script: String, arguments: [String]) async -> SSHRunResult {
        let line = (["sh", "-c", script, "sh"] + arguments).map(SSHCommandLine.shellQuote).joined(separator: " ")
        return await ProcessSSHRunner().run(SSHCommandLine.exec(target, controlPath: controlPath, command: line))
    }

    func move(_ from: String, _ to: String) async throws {
        do {
            try await c().rename(from, to)
        } catch {
            appLog.info("SFTP rename failed (\(String(describing: error), privacy: .public)); trying mv on the server")
            let r = await ProcessSSHRunner().run(SSHCommandLine.exec(
                target, controlPath: controlPath, command: RemoteEditor.moveCommand(from: from, to: to)))
            guard r.status == 0 else {
                let why = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw SFTPError.status(code: SFTPStatusCode.failure.rawValue, message: why.isEmpty ? "mv 失败（\(r.status)）" : why)
            }
        }
    }
}

/// This Mac's file system.
@MainActor
final class LocalBackend: FileBackend {
    var isLocal: Bool { true }
    var home: String? { NSHomeDirectory() }
    var deleteVerb: String { "移到废纸篓" }
    private let fm = FileManager.default

    /// Off the main thread: a slow volume must not freeze the window.
    func entries(_ dir: String) async throws -> [SFTPEntry] {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.contentsOfDirectory(atPath: dir).map { name in
                let path = (dir as NSString).appendingPathComponent(name)
                return SFTPEntry(filename: name, longname: "", attributes: (try? localAttributes(path, follow: false)) ?? SFTPAttributes())
            }
        }.value
    }

    func stat(_ path: String) async throws -> SFTPAttributes { try localAttributes(path, follow: true) }
    func lstat(_ path: String) async throws -> SFTPAttributes { try localAttributes(path, follow: false) }

    func mkdir(_ path: String) async throws {
        try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    func rename(_ from: String, _ to: String) async throws { try fm.moveItem(atPath: from, toPath: to) }
    func move(_ from: String, _ to: String) async throws { try fm.moveItem(atPath: from, toPath: to) }
    func delete(_ path: String) async throws { try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) }
    func setMode(_ path: String, _ mode: UInt32) async throws {
        guard Darwin.chmod(path, mode_t(mode & 0o7777)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
    }

    func readPrefix(_ path: String, length: Int) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? h.close() }
            return try h.read(upToCount: length) ?? Data()
        }.value
    }

    var hostLabel: String { "本机" }

    func runScript(_ script: String, arguments: [String]) async -> SSHRunResult {
        let r = await TimedProcess.run("/bin/sh", ["-c", script, "sh"] + arguments, timeout: 24 * 3600)
        return SSHRunResult(status: r.status, stdout: r.stdout, stderr: r.stderr)
    }

    func createFile(_ path: String) async throws {
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        Darwin.close(fd)
    }

    /// Copies Finder items into `dir` (drops onto the local panel).
    func copy(_ urls: [URL], into dir: String) throws {
        for u in urls { try fm.copyItem(at: u, to: URL(fileURLWithPath: dir).appendingPathComponent(u.lastPathComponent)) }
    }
}

/// stat(2)/lstat(2) only. FileManager.attributesOfItem also reads extended attributes,
/// which blocked indefinitely on an item in the author's home folder (M4).
nonisolated func localAttributes(_ path: String, follow: Bool) throws -> SFTPAttributes {
    var st = stat()
    let r = follow ? stat(path, &st) : lstat(path, &st)
    guard r == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return SFTPAttributes(size: UInt64(st.st_size), uid: st.st_uid, gid: st.st_gid,
                          permissions: UInt32(st.st_mode),
                          atime: UInt32(truncatingIfNeeded: st.st_atimespec.tv_sec),
                          mtime: UInt32(truncatingIfNeeded: st.st_mtimespec.tv_sec))
}
