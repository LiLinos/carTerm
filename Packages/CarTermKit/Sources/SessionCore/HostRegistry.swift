import Foundation
import SSHControl

/// One `HostConnection` per host, shared by all of that host's tabs.
@MainActor
public final class HostRegistry {
    public let controlPath: String
    private let runner: any SSHRunner
    private var connections: [SSHTarget: HostConnection] = [:]
    private var tabCounts: [SSHTarget: Int] = [:]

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
        for c in connections.values { await c.closeMaster() }
    }

    /// `ssh -G` summary for display.
    public func effectiveConfig(for target: SSHTarget) async -> SSHEffectiveConfig? {
        let r = await runner.run(["-G", "--", target.value])
        return r.status == 0 ? SSHEffectiveConfig(sshGOutput: r.stdout) : nil
    }
}
