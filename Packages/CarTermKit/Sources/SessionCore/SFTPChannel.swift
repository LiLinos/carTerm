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
        if known != .direct {
            let inv = SSHCommandLine.sftp(target, controlPath: controlPath, separate: separate)
            do {
                return (try await SFTPClient.connect(ProcessTransport(executable: inv.executable, arguments: inv.arguments)), .subsystem)
            } catch {
                if known == .subsystem { throw error }
                // Refused, or its program missing: the channel ends before VERSION. Run the
                // program directly; should that fail for another reason (no master, say), the
                // subsystem's error is the one to show.
                log("\(target.value): SFTP subsystem failed (\(error)); running sftp-server directly")
                do {
                    return try await direct(target, controlPath: controlPath, separate: separate)
                } catch let e as NoServer {
                    throw e
                } catch let other {
                    log("\(target.value): sftp-server directly failed too (\(other))")
                    throw error
                }
            }
        }
        return try await direct(target, controlPath: controlPath, separate: separate)
    }

    private static func direct(_ target: SSHTarget, controlPath: String, separate: Bool) async throws -> (SFTPClient, Route) {
        let inv = SSHCommandLine.sftp(target, controlPath: controlPath, separate: separate, direct: true)
        let transport = ProcessTransport(executable: inv.executable, arguments: inv.arguments)
        do {
            return (try await SFTPClient.connect(transport), .direct)
        } catch {
            // ssh passes the remote exit status on: 127 and the script's words mean "none".
            let status = await exitStatus(of: transport.process)
            if status == 127 || transport.stderrText.contains(SSHCommandLine.noSFTPServerMarker) {
                log("\(target.value): no sftp-server on the server")
                throw NoServer()
            }
            throw error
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
