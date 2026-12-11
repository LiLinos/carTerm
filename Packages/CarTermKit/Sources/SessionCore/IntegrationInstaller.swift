import Foundation
import SFTPKit
import SSHControl

/// What the server looks like with respect to carTerm's integration (read-only check, the
/// in-app replacement for `carterm-doctor.sh`, technical-design.md §8.4).
public struct ServerInspection: Sendable, Equatable {
    public var shellPath = ""
    public var shell: ServerIntegration.Shell?
    public var tmuxVersion: String?
    public var tmuxRunning = false
    public var rcInstalled = false
    public var scriptVersion: Int?
    public var tmuxInstalled = false
    public var locales: [String] = []

    public var upToDate: Bool {
        rcInstalled && scriptVersion == ServerIntegration.version
    }

    /// tmux ≥ 3.7 gives applications synchronized output (technical-design.md §8.1).
    public var tmuxHasAppSync: Bool {
        guard let v = tmuxVersion?.split(separator: " ").last,
              let num = Double(v.prefix { "0123456789.".contains($0) }) else { return false }
        return num >= 3.7
    }

    static func parse(_ output: String) -> ServerInspection {
        var s = ServerInspection()
        for line in output.split(separator: "\n").map(String.init) {
            if line.hasPrefix("SHELL=") {
                s.shellPath = String(line.dropFirst(6))
                let name = (s.shellPath as NSString).lastPathComponent
                s.shell = ServerIntegration.Shell(rawValue: name)
            } else if line.hasPrefix("tmux ") {
                s.tmuxVersion = line
            } else if line == "TMUX_RUNNING=1" {
                s.tmuxRunning = true
            } else if line.hasPrefix("LOCALES=") {
                s.locales = line.dropFirst(8).split(separator: " ").map(String.init)
            }
        }
        return s
    }
}

/// Installs or removes the integration through SFTP. Every rc/tmux file is backed up to
/// `~/.config/carterm/backup/` before it is changed. Callers ask the user first.
public struct IntegrationInstaller: Sendable {
    public typealias Run = @Sendable (String) async -> SSHRunResult

    let sftp: SFTPClient
    let home: String
    let run: Run
    let now: @Sendable () -> Date

    public init(sftp: SFTPClient, home: String, run: @escaping Run, now: @escaping @Sendable () -> Date = Date.init) {
        self.sftp = sftp; self.home = home; self.run = run; self.now = now
    }

    public static let inspectCommand = SSHCommandLine.shCommand(SSHCommandLine.findTmux + "; " + #"printf 'SHELL=%s\n' "$SHELL"; command -v tmux >/dev/null 2>&1 && tmux -V; tmux ls >/dev/null 2>&1 && echo TMUX_RUNNING=1; printf 'LOCALES=%s\n' "$(locale -a 2>/dev/null | tr '\n' ' ')""#)

    private func path(_ rel: String) -> String { RemotePath.join(home, rel) }

    public func inspect() async throws -> ServerInspection {
        let r = await run(Self.inspectCommand)
        guard r.status == 0 else { throw SFTPError.protocolError("server check failed: \(r.stderr)") }
        var s = ServerInspection.parse(r.stdout)
        if let shell = s.shell {
            let rc = try await sftp.readFile(path(shell.rcFile)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            s.rcInstalled = ServerIntegration.hasBlock(rc)
            if let script = try await sftp.readFile(path("\(ServerIntegration.directory)/\(shell.scriptName)")) {
                let text = String(decoding: script, as: UTF8.self)
                if let r = text.range(of: #"integration v(\d+)"#, options: .regularExpression) {
                    s.scriptVersion = Int(text[r].dropFirst("integration v".count))
                }
            }
        }
        let tmuxConf = try await sftp.readFile(path(".tmux.conf")).map { String(decoding: $0, as: UTF8.self) } ?? ""
        s.tmuxInstalled = ServerIntegration.hasBlock(tmuxConf)
        return s
    }

    /// Returns a human-readable log of what was done.
    public func install(shell: ServerIntegration.Shell, tmux: ServerIntegration.TmuxOptions?, reloadTmux: Bool) async throws -> [String] {
        var log: [String] = []
        try await sftp.mkdirIfNeeded(path(".config"))
        try await sftp.mkdirIfNeeded(path(ServerIntegration.directory))
        let scriptPath = path("\(ServerIntegration.directory)/\(shell.scriptName)")
        try await sftp.writeFileAtomically(scriptPath, data: Data(ServerIntegration.script(for: shell).utf8))
        log.append(L("写入 ~/\(ServerIntegration.directory)/\(shell.scriptName)"))

        try await edit(shell.rcFile, log: &log) { ServerIntegration.installing(ServerIntegration.rcSnippet(for: shell), into: $0) }
        if let tmux {
            try await edit(".tmux.conf", log: &log) { ServerIntegration.installing(ServerIntegration.tmuxBlock(tmux), into: $0) }
            if reloadTmux { await reload(&log) }
        }
        return log
    }

    public func uninstall(reloadTmux: Bool) async throws -> [String] {
        var log: [String] = []
        for shell in ServerIntegration.Shell.allCases {
            try await edit(shell.rcFile, onlyIfExists: true, log: &log) { ServerIntegration.removing(from: $0) }
            let p = path("\(ServerIntegration.directory)/\(shell.scriptName)")
            if (try? await sftp.lstat(p)) != nil {
                try await sftp.remove(p)
                log.append(L("删除 ~/\(ServerIntegration.directory)/\(shell.scriptName)"))
            }
        }
        try await edit(".tmux.conf", onlyIfExists: true, log: &log) { ServerIntegration.removing(from: $0) }
        if reloadTmux { await reload(&log) }
        return log
    }

    /// Read-modify-write with a timestamped backup; skips writing when nothing changes.
    private func edit(_ rel: String, onlyIfExists: Bool = false, log: inout [String], _ change: (String) -> String) async throws {
        let p = path(rel)
        let existing = try await sftp.readFile(p)
        if existing == nil && onlyIfExists { return }
        let old = existing.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let new = change(old)
        guard new != old else { log.append(L("~/\(rel) 无需修改")); return }
        if let existing {
            let backupDir = path("\(ServerIntegration.directory)/backup")
            try await sftp.mkdirIfNeeded(backupDir)
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let name = "\(rel.replacingOccurrences(of: "/", with: "_")).\(f.string(from: now()))"
            try await sftp.writeFileAtomically(RemotePath.join(backupDir, name), data: existing, mode: 0o600)
            log.append(L("备份 ~/\(rel) → ~/\(ServerIntegration.directory)/backup/\(name)"))
        }
        try await sftp.writeFileAtomically(p, data: Data(new.utf8))
        log.append(existing == nil ? L("创建 ~/\(rel)") : L("修改 ~/\(rel)"))
    }

    private func reload(_ log: inout [String]) async {
        let r = await run(SSHCommandLine.shCommand(SSHCommandLine.findTmux + "; tmux ls >/dev/null 2>&1 || exit 0; tmux source-file ~/.tmux.conf"))
        log.append(r.status == 0 ? L("已让运行中的 tmux 重新加载 ~/.tmux.conf") : L("tmux 重新加载失败：\(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
    }
}
