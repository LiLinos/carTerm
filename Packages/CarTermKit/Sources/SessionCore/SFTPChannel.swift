import Foundation
import os
import SFTPKit
import SSHControl

/// Opens a target's SFTP channel: sshd's SFTP subsystem, else the server's `sftp-server` run
/// directly (§6.5 第 1 层); in a container its `sftp-server`, else the in-process bridge
/// (§5.11 A → C).
public enum SFTPChannel {
    /// How a target's channel was opened; remembered so later channels go straight there.
    public enum Route: Equatable, Sendable {
        case subsystem
        /// `sftp-server` run as a remote command (SSH), or in the container.
        case direct
        case bridge
    }

    /// The server has no `sftp-server` anywhere carTerm looks (§6.5 第 2 层).
    public struct NoServer: Error, CustomStringConvertible {
        public var description: String { L("服务器上没有 sftp-server") }
    }

    /// One attempt that ended before the server's VERSION: what ssh and the server said on
    /// stderr, and how ssh exited. "EOF from sftp process" alone tells the user nothing.
    public struct Attempt: Sendable, Equatable {
        public var said: String
        public var status: Int32?

        public init(said: String, status: Int32?) {
            self.said = said
            self.status = status
        }

        /// The last lines of what was said, short enough for the panel.
        public var words: String {
            // ssh ends its own lines with "\r\n".
            let lines = said.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let last = lines.suffix(2).joined(separator: " ")
            if !last.isEmpty { return last.count > 160 ? "…" + last.suffix(160) : last }
            return status.map { L("没有输出，退出码 \($0)") } ?? L("没有输出")
        }
    }

    /// Neither the subsystem nor `sftp-server` run directly answered (§6.5): both attempts'
    /// words, and what they most likely mean.
    public struct Failed: Error, CustomStringConvertible, Sendable {
        public var subsystem: Attempt?
        public var direct: Attempt?

        public init(subsystem: Attempt?, direct: Attempt?) {
            self.subsystem = subsystem
            self.direct = direct
        }

        /// A sentence for what the words point at, when carTerm recognises them.
        public var hint: String? {
            let all = [subsystem?.said, direct?.said].compactMap { $0 }.joined(separator: "\n").lowercased()
            if all.contains("session open refused") || all.contains("administratively prohibited") || all.contains("open failed") {
                return L("服务器拒绝在已有的连接上再开会话。常见原因：sshd 的 MaxSessions 设得太小（终端已经占了一个）。")
            }
            if all.contains("chroot") {
                return L("服务器给这个账号配置的 SFTP 目录限制（ChrootDirectory）有问题，需要服务器管理员检查。")
            }
            if all.contains("this service allows sftp connections only") || all.contains("this account is currently not available") {
                return L("服务器限定了这个账号能执行的命令。")
            }
            // No master to go through: background commands never connect on their own.
            if all.contains("control socket connect") || all.contains("connection closed by unknown port 65535") {
                return L("没能用上终端已经建立的连接（ControlMaster），carTerm 的后台命令不会自己另开连接。")
            }
            let attempts = [subsystem, direct].compactMap { $0 }
            let silent = attempts.allSatisfy { $0.said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            // ssh's own failures exit 255; quiet when the config lowers its LogLevel.
            if silent, attempts.allSatisfy({ $0.status == 255 }) {
                return L("ssh 自己出错退出（退出码 255），没有说明原因；可能是没能用上终端已经建立的连接。")
            }
            // Ended at once with nothing said: something on the server answered instead of
            // sftp-server, or ended the session.
            if silent {
                return L("服务器没有说明原因就关闭了通道。常见原因：登录 shell 的启动脚本（如 ~/.bashrc）在非交互登录时启动了别的程序或输出了文字，或 sshd 用 ForceCommand 限定了命令。")
            }
            return nil
        }

        public var description: String {
            var lines: [String] = []
            if let hint { lines.append(hint) }
            if let subsystem, let direct, subsystem.words == direct.words {
                // Both attempts were turned away the same way: once is enough.
                lines.append(L("ssh 的原话：\(direct.words)"))
            } else {
                if let subsystem { lines.append(L("SFTP 子系统：\(subsystem.words)")) }
                if let direct { lines.append(L("直接运行 sftp-server：\(direct.words)")) }
            }
            return lines.joined(separator: "\n")
        }
    }

    /// What a process transport's attempt left behind once ssh has ended.
    static func attempt(_ transport: ProcessTransport) async -> Attempt {
        let status = await exitStatus(of: transport.process)
        // stderr is read on its own handler: give it a moment to catch up after the exit.
        try? await Task.sleep(for: .milliseconds(60))
        return Attempt(said: transport.stderrText, status: status)
    }

    public static func connect(_ target: SSHTarget, controlPath: String, separate: Bool = false,
                               known: Route? = nil) async throws -> (SFTPClient, Route) {
        if let c = target.container {
            if known == .bridge { return (try await SFTPClient.connect(SFTPBridgeTransport(fs: await bridgeFileSystem(c))), .bridge) }
            let inv = SSHCommandLine.sftp(target, controlPath: controlPath)
            do {
                return (try await SFTPClient.connect(ProcessTransport(executable: inv.executable, arguments: inv.arguments)), .direct)
            } catch {
                // The server script exits 127 before answering INIT when no sftp-server exists.
                return (try await SFTPClient.connect(SFTPBridgeTransport(fs: await bridgeFileSystem(c))), .bridge)
            }
        }
        if let p = target.page {
            let inv = p.at(["files"]), transport = ProcessTransport(executable: inv.executable, arguments: inv.arguments)
            do { return (try await SFTPClient.connect(transport), .direct) } catch { throw Failed(subsystem: nil, direct: await attempt(transport)) }
        }
        if known != .direct {
            let inv = SSHCommandLine.sftp(target, controlPath: controlPath, separate: separate)
            let transport = ProcessTransport(executable: inv.executable, arguments: inv.arguments)
            do {
                return (try await SFTPClient.connect(transport), .subsystem)
            } catch {
                let sub = await attempt(transport)
                if known == .subsystem { throw Failed(subsystem: sub, direct: nil) }
                // Refused, or its program missing: the channel ends before VERSION. Run the
                // program directly; should that fail too, both attempts' words are shown.
                log("\(target.value): SFTP subsystem failed (\(error); exit \(sub.status.map(String.init) ?? "-"); said “\(sub.said.trimmingCharacters(in: .whitespacesAndNewlines))”); running sftp-server directly")
                do {
                    return try await direct(target, controlPath: controlPath, separate: separate)
                } catch let e as NoServer {
                    throw e
                } catch let d as DirectFailed {
                    throw Failed(subsystem: sub, direct: d.attempt)
                }
            }
        }
        do {
            return try await direct(target, controlPath: controlPath, separate: separate)
        } catch let d as DirectFailed {
            throw Failed(subsystem: nil, direct: d.attempt)
        }
    }

    private struct DirectFailed: Error {
        var attempt: Attempt
    }

    private static func direct(_ target: SSHTarget, controlPath: String, separate: Bool) async throws -> (SFTPClient, Route) {
        let inv = SSHCommandLine.sftp(target, controlPath: controlPath, separate: separate, direct: true)
        let transport = ProcessTransport(executable: inv.executable, arguments: inv.arguments)
        do {
            return (try await SFTPClient.connect(transport), .direct)
        } catch {
            // ssh passes the remote exit status on: 127 and the script's words mean "none".
            let a = await attempt(transport)
            if a.status == 127 || a.said.contains(SSHCommandLine.noSFTPServerMarker) {
                log("\(target.value): no sftp-server on the server")
                throw NoServer()
            }
            log("\(target.value): sftp-server directly failed too (\(error); exit \(a.status.map(String.init) ?? "-"); said “\(a.said.trimmingCharacters(in: .whitespacesAndNewlines))”)")
            throw DirectFailed(attempt: a)
        }
    }

    /// The process's exit status once it has ended (up to 3 s); nil if it has not.
    static func exitStatus(of p: Process) async -> Int32? {
        for _ in 0..<150 {
            if !p.isRunning { return p.terminationStatus }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    /// What a server without `sftp-server` runs and how it would install it (§6.5 第 2 层).
    public static func probe(_ target: SSHTarget, controlPath: String) async -> SFTPServerInstall.Probe? {
        let r = await ProcessSSHRunner().run(SSHCommandLine.exec(target, controlPath: controlPath,
                                                               command: SSHCommandLine.shCommand(SFTPServerInstall.probeScript)))
        guard r.status == 0 else { return nil }
        return SFTPServerInstall.parse(r.stdout)
    }

    /// Commands in the container, with its bind mounts read and written here directly (§5.11 B).
    static func bridgeFileSystem(_ c: ContainerRef) async -> any SFTPBridgeFileSystem {
        let base = ContainerFileSystem(container: c)
        let map = await MountedFileSystem.mounts(of: c)
        if map.mounts.isEmpty { return base }
        log("\(c.sessionName): bind mounts on this Mac: \(map.mounts.map { "\($0.container) ← \($0.host)\($0.writable ? "" : " (ro)")" }.joined(separator: ", "))")
        return MountedFileSystem(container: base, map: map)
    }

    static let logger = Logger(subsystem: "dev.carterm.CarTerm", category: "SFTP")
    static func log(_ s: String) { logger.info("\(s, privacy: .public)") }
}
