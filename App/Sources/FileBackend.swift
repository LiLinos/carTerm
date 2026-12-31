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
    /// The host's SFTP service; nil for this Mac.
    var sftpService: SFTPService? { get }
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
    var deleteVerb: String { L("删除") }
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
    var sftpService: SFTPService? { service }

    func runScript(_ script: String, arguments: [String]) async -> SSHRunResult {
        let line = (["sh", "-c", script, "sh"] + arguments).map(SSHCommandLine.shellQuote).joined(separator: " ")
        var r = await ProcessSSHRunner().run(SSHCommandLine.exec(target, controlPath: controlPath, command: line))
        if lacksShell(r) { r.stderr = L("这要用到 Git for Windows 带的命令，先在那台电脑上装好它") }
        return r
    }
    /// A Windows machine has no such shell of its own, nor an editor for a terminal: both come with
    /// Git for Windows (§23.13).
    func hasShell() async -> Bool {
        guard target.page != nil, AppContext.shared.registry.connection(for: target).system == "windows", !Self.withShell.contains(target) else { return true }
        guard await runScript("exit 0", arguments: []).status != 127 else { return false }
        Self.withShell.insert(target)
        return true
    }
    /// Those where one was found.
    private static var withShell: Set<SSHTarget> = []
    private func lacksShell(_ r: SSHRunResult) -> Bool { target.page != nil && r.status == 127 && r.stderr.contains("Git for Windows is not installed") }

    func move(_ from: String, _ to: String) async throws {
        do {
            try await c().rename(from, to)
        } catch {
            appLog.info("SFTP rename failed (\(String(describing: error), privacy: .public)); trying mv on the server")
            let r = await ProcessSSHRunner().run(SSHCommandLine.exec(
                target, controlPath: controlPath, command: RemoteEditor.moveCommand(from: from, to: to)))
            if lacksShell(r) { throw error }
            guard r.status == 0 else {
                let why = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw SFTPError.status(code: SFTPStatusCode.failure.rawValue, message: why.isEmpty ? L("mv 失败（\(r.status)）") : why)
            }
        }
    }
}

/// This Mac's file system.
@MainActor
final class LocalBackend: FileBackend {
    var isLocal: Bool { true }
    var home: String? { DemoMode.home ?? NSHomeDirectory() }
    var deleteVerb: String { L("移到废纸篓") }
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

    var hostLabel: String { L("这台 Mac") }
    var sftpService: SFTPService? { nil }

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

extension FileBackend {
    /// Same host (same SFTP service), or both this Mac: copies stay on that side (§6.4).
    func sameEnd(as other: FileBackend) -> Bool {
        isLocal ? other.isLocal : (sftpService != nil && sftpService === other.sftpService)
    }

    /// Copies each source to its destination on this side: `cp -Rp` there, FileManager here.
    func copyItems(_ pairs: [(from: String, to: String)]) async -> String? {
        if isLocal {
            return await Task.detached {
                for p in pairs {
                    do { try FileManager.default.copyItem(atPath: p.from, toPath: p.to) } catch { return "\(error.localizedDescription)" }
                }
                return nil
            }.value
        }
        let r = await runScript(FileSearch.copyScript, arguments: pairs.flatMap { [$0.from, $0.to] })
        return r.status == 0 ? nil : (r.stderr.isEmpty ? L("cp 失败（\(r.status)）") : r.stderr)
    }
}

/// Files copied or cut in a files panel (§6.4): app-wide, so a paste in another window or on
/// another tab finds them. Valid while the system clipboard is still what was written then.
@MainActor
final class FileClipboard {
    static let shared = FileClipboard()

    struct Item { let path: String; let name: String; let isDirectory: Bool }
    struct Clip {
        let items: [Item]
        let backend: FileBackend
        let cut: Bool
        let changeCount: Int
    }

    private(set) var clip: Clip?

    /// Records the items and puts their paths on the system clipboard (file URLs too for
    /// this Mac's files, so Finder can paste them).
    func set(_ items: [Item], from backend: FileBackend, cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        var objects: [NSPasteboardWriting] = []
        if backend.isLocal { objects += items.map { NSURL(fileURLWithPath: $0.path) } }
        pb.writeObjects(objects)
        pb.setString(items.map(\.path).joined(separator: "\n"), forType: .string)
        clip = Clip(items: items, backend: backend, cut: cut, changeCount: pb.changeCount)
    }

    /// The clip, if the system clipboard has not changed since.
    var current: Clip? {
        guard let c = clip, c.changeCount == NSPasteboard.general.changeCount else { return nil }
        return c
    }

    func clear() { clip = nil }
}
