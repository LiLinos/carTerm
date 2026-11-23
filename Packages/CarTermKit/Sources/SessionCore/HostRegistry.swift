import Foundation
import SFTPKit
import SSHControl

/// One `HostConnection` per host, shared by all of that host's tabs.
@MainActor
public final class HostRegistry {
    public let controlPath: String
    private let runner: any SSHRunner
    private var connections: [SSHTarget: HostConnection] = [:]
    private var tabCounts: [SSHTarget: Int] = [:]
    private var sftpServices: [SSHTarget: SFTPService] = [:]
    /// Applied to every SFTP service (preference "传输使用独立连接").
    public var separateTransferConnection = false {
        didSet { sftpServices.values.forEach { $0.separateTransferConnection = separateTransferConnection } }
    }

    public init(controlPath: String, runner: any SSHRunner = ProcessSSHRunner()) {
        self.controlPath = controlPath
        self.runner = runner
    }

    public func connection(for target: SSHTarget) -> HostConnection {
        if let c = connections[target] { return c }
        let c = HostConnection(target: target, controlPath: controlPath, runner: runner)
        connections[target] = c
        return c
    }

    /// The host's SFTP service, following its connection: connects when the master is ready
    /// and drops when it goes away.
    public func sftp(for target: SSHTarget) -> SFTPService {
        if let s = sftpServices[target] { return s }
        let s = SFTPService(target: target, controlPath: controlPath)
        s.separateTransferConnection = separateTransferConnection
        sftpServices[target] = s
        connection(for: target).observe { [weak s] state in
            guard let s else { return }
            switch state {
            case .ready: s.connect()
            case .disconnected: s.disconnect(reason: "连接已断开")
            case .failed(let why): s.disconnect(reason: why)
            case .idle, .authenticating: break
            }
        }
        return s
    }

    /// Every SFTP service created so far (for the app-wide transfer list).
    public var allSFTPServices: [SFTPService] {
        sftpServices.values.sorted { $0.target.value < $1.target.value }
    }

    public func tabOpened(_ target: SSHTarget) {
        tabCounts[target, default: 0] += 1
    }

    /// Returns the number of tabs still open for the host. The master is kept
    /// (ControlPersist expires it) so reopening is instant.
    @discardableResult
    public func tabClosed(_ target: SSHTarget) -> Int {
        let n = max(0, (tabCounts[target] ?? 1) - 1)
        tabCounts[target] = n
        if n == 0 { connections[target]?.stopPolling() }
        return n
    }

    public var activeTargets: [SSHTarget] { Array(connections.keys) }

    /// App quit: close every master this run used (§5.3). ControlPath is carTerm-private,
    /// so any master there is ours.
    public func closeAllMasters() async {
        for s in sftpServices.values {
            s.disconnect(reason: "退出")
            await s.closeSeparateConnection(runner: runner)
        }
        for c in connections.values { await c.closeMaster() }
    }

    /// `ssh -G` summary for display.
    public func effectiveConfig(for target: SSHTarget) async -> SSHEffectiveConfig? {
        let r = await runner.run(["-G", "--", target.value])
        return r.status == 0 ? SSHEffectiveConfig(sshGOutput: r.stdout) : nil
    }
}
