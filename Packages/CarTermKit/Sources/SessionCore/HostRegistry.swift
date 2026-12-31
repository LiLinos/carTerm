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
    /// Applied to every SFTP service (preference "服务器有 rsync 时用 rsync", §6.3 rsync).
    public var useRsync = true {
        didSet { sftpServices.values.forEach { $0.useRsync = useRsync } }
    }

    public init(controlPath: String, runner: any SSHRunner = ProcessSSHRunner()) {
        self.controlPath = controlPath
        self.runner = runner
    }

    /// Whether carTerm holds a ready connection to `target` (creates nothing).
    public func isReady(_ target: SSHTarget) -> Bool { connections[target]?.state == .ready }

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
        s.useRsync = useRsync
        sftpServices[target] = s
        connection(for: target).observe { [weak s] state in
            guard let s else { return }
            switch state {
            case .ready:
                // The master is (re)made: name its socket the way ssh did (§5.1), then SFTP.
                Task { [controlPath = self.controlPath] in
                    await MasterSocket.refresh(target, pattern: controlPath)
                    s.connect()
                }
            case .disconnected: s.disconnect(reason: L("连接已断开"))
            case .failed(let why): s.disconnect(reason: why)
            case .idle, .authenticating: break
            }
        }
        return s
    }

    private var forwardManagers: [SSHTarget: PortForwards] = [:]
    /// Settings the forwardings are saved in (the app's store; tests inject their own).
    public var settingsStore = SettingsStore()

    /// The host's port forwardings (technical-design.md §5.7), following its connection.
    public func forwards(for target: SSHTarget) -> PortForwards {
        if let f = forwardManagers[target] { return f }
        let f = PortForwards(target: target, controlPath: controlPath, runner: runner, store: settingsStore,
                             connection: connection(for: target))
        forwardManagers[target] = f
        return f
    }

    /// Managers created so far (status line count, auto-start on launch).
    public var existingForwards: [PortForwards] { Array(forwardManagers.values) }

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
        // One that is reached by its page is asked for nothing: it says what changes, and goes on.
        if n == 0, target.page == nil { connections[target]?.stopPolling() }
        return n
    }

    public var activeTargets: [SSHTarget] { Array(connections.keys) }

    /// App quit: close every master this run used (§5.3). ControlPath is carTerm-private,
    /// so any master there is ours.
    /// App quit, synchronously: drops SFTP, then runs every `ssh -O exit` in parallel and
    /// waits at most `timeout` (a local socket answers in milliseconds). Synchronous on
    /// purpose: during `terminateLater` AppKit spins a nested run loop, and if quit was
    /// requested from a main-queue block (libghostty actions are) a main-actor Task never
    /// runs, so the reply never came and quit hung (M4).
    /// Returns how many exit commands finished in time.
    @discardableResult
    public func closeAllMastersForQuit(timeout: TimeInterval = 1.5) -> (finished: Int, total: Int) {
        var invocations: [Invocation] = []
        for (target, s) in sftpServices {
            s.disconnect(reason: L("退出"))
            if separateTransferConnection, target.isSSH {
                invocations.append(Invocation(SSHCommandLine.sshPath, SSHCommandLine.controlArguments(
                    target, controlPath: SSHCommandLine.transferControlPath(from: controlPath), .exit)))
            }
        }
        for (target, c) in connections {
            c.stopPolling()
            if let inv = SSHCommandLine.closeMaster(target, controlPath: controlPath) { invocations.append(inv) }
        }
        invocations += quitInvocations
        let procs: [Process] = invocations.compactMap { inv in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: inv.executable)
            p.arguments = inv.arguments
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            return (try? p.run()) != nil ? p : nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while procs.contains(where: \.isRunning), Date() < deadline { usleep(10_000) }
        let finished = procs.filter { !$0.isRunning }.count
        for p in procs where p.isRunning { p.terminate() }
        return (finished, procs.count)
    }

    public func closeAllMasters() async {
        for s in sftpServices.values {
            s.disconnect(reason: L("退出"))
            await s.closeSeparateConnection(runner: runner)
        }
        for c in connections.values { await c.closeMaster() }
    }

    /// Extra commands to run on quit (stopping containers carTerm started, §5.11).
    public var quitInvocations: [Invocation] = []

    /// `ssh -G` summary for display (none without ssh).
    public func effectiveConfig(for target: SSHTarget) async -> SSHEffectiveConfig? {
        guard target.isSSH else { return nil }
        let r = await runner.run(["-G"] + target.destination)
        return r.status == 0 ? SSHEffectiveConfig(sshGOutput: r.stdout) : nil
    }
}
