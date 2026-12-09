import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine

/// Local files and clipboard images into a server's terminal (technical-design.md §6.4
/// 本机文件、截图进服务器的终端): uploaded through the host's transfer queue to
/// `~/.cache/carterm/paste/<stamp>/`, then the server paths are typed at the prompt.
@MainActor
enum TerminalUploads {
    /// Under the server user's home.
    static let folder = ".cache/carterm/paste"
    /// Entries of the folder older than this many days go after each upload.
    static let keepDays = 7

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func stamp(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: d)
    }

    /// The server paths of what was uploaded, in order.
    static func upload(_ u: TerminalUpload, to target: SSHTarget) async throws -> [String] {
        let service = AppContext.shared.registry.sftp(for: target)
        try await ready(service)
        guard var home = service.home else { throw Failure(message: L("SFTP 未连接")) }
        // A container's SFTP starts in its working directory (often /, or the project
        // itself): the folder belongs in the user's own home there too.
        if target.isContainer {
            let r = await ProcessSSHRunner().run(SSHCommandLine.exec(target, controlPath: AppContext.shared.controlPath,
                                                                     command: #"printf %s "$HOME""#))
            if r.status == 0, r.stdout.hasPrefix("/") { home = r.stdout }
        }
        let c = try service.browser()
        // A second drop in the same second gets a folder of its own.
        var name = stamp()
        var n = 1
        while (try? await c.lstat(RemotePath.join(home, folder + "/" + name))) != nil { n += 1; name = stamp() + "-\(n)" }
        // Made one level at a time from the home (which may be "/").
        var dir = home
        for part in (folder + "/" + name).split(separator: "/") {
            dir = RemotePath.join(dir, String(part))
            if (try? await c.lstat(dir)) == nil { try await c.mkdir(dir, permissions: 0o700) }
        }
        var locals: [URL] = []
        var temp: URL?
        switch u {
        case .files(let urls):
            locals = urls
        case .image(let png):
            let t = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-paste-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
            let f = t.appendingPathComponent("image.png")
            try png.write(to: f)
            locals = [f]
            temp = t
        }
        defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
        var out: [String] = []
        for l in locals {
            let job = service.queue.upload(l, toDirectory: dir)
            await job.wait()
            switch job.state {
            case .done: out.append(RemotePath.join(dir, l.lastPathComponent))
            case .failed(let why): throw Failure(message: why)
            default: throw Failure(message: L("上传已取消"))
            }
        }
        // Old entries go afterwards: the paths are not kept waiting for it.
        let old = RemotePath.join(home, folder)
        Task { await prune(service, old) }
        return out
    }

    /// The browsing channel, opened if this host has none yet (files panel elsewhere).
    private static func ready(_ s: SFTPService) async throws {
        if s.state != .ready { s.connect() }
        for _ in 0..<150 {
            switch s.state {
            case .ready: return
            case .unavailable(let why): throw Failure(message: why)
            case .noServer: throw Failure(message: L("这台服务器上没有 SFTP 服务，无法上传"))
            default: try await Task.sleep(for: .milliseconds(100))
            }
        }
        throw Failure(message: L("SFTP 连接超时"))
    }

    /// Only that folder, only entries carTerm put there more than `keepDays` ago.
    private static func prune(_ s: SFTPService, _ dir: String) async {
        let script = "d=\"$1\"; [ -d \"$d\" ] && find \"$d\" -mindepth 1 -maxdepth 1 -mtime +$2 -exec rm -rf -- {} + 2>/dev/null; exit 0"
        _ = await RemoteBackend(service: s, controlPath: AppContext.shared.controlPath).runScript(script, arguments: [dir, String(keepDays)])
    }
}
