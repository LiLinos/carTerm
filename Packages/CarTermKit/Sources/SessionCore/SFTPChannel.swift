import Foundation
import os
import SFTPKit
import SSHControl

/// Opens a target's SFTP channel: `sftp-server` over ssh or in the container; for a
/// container without one, the in-process bridge (technical-design.md §5.11 A → C).
public enum SFTPChannel {
    /// Returns the client and whether it runs over the bridge.
    public static func connect(_ target: SSHTarget, controlPath: String, separate: Bool = false,
                               knownWithoutServer: Bool = false) async throws -> (SFTPClient, bridged: Bool) {
        if let c = target.container, knownWithoutServer {
            return (try await SFTPClient.connect(SFTPBridgeTransport(fs: await bridgeFileSystem(c))), true)
        }
        let inv = SSHCommandLine.sftp(target, controlPath: controlPath, separate: separate)
        do {
            return (try await SFTPClient.connect(ProcessTransport(executable: inv.executable, arguments: inv.arguments)), false)
        } catch {
            // The server script exits 127 before answering INIT when no sftp-server exists.
            guard let c = target.container else { throw error }
            return (try await SFTPClient.connect(SFTPBridgeTransport(fs: await bridgeFileSystem(c))), true)
        }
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
