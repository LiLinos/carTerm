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
            return (try await SFTPClient.connect(SFTPBridgeTransport(fs: ContainerFileSystem(container: c))), true)
        }
        let inv = SSHCommandLine.sftp(target, controlPath: controlPath, separate: separate)
        do {
            return (try await SFTPClient.connect(ProcessTransport(executable: inv.executable, arguments: inv.arguments)), false)
        } catch {
            // The server script exits 127 before answering INIT when no sftp-server exists.
            guard let c = target.container else { throw error }
            return (try await SFTPClient.connect(SFTPBridgeTransport(fs: ContainerFileSystem(container: c))), true)
        }
    }

    static let logger = Logger(subsystem: "dev.carterm.CarTerm", category: "SFTP")
    static func log(_ s: String) { logger.info("\(s, privacy: .public)") }
}
