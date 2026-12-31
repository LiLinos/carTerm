import Foundation
import SFTPKit
import SSHControl

/// The SFTP side of one host: a browsing channel and a transfer channel, both joined to the
/// ControlMaster (technical-design.md §6.3 通道), plus the host's transfer queue.
@MainActor
public final class SFTPService {
    public enum State: Equatable, Sendable {
        case idle
        case connecting
        case ready
        case unavailable(String)
        /// The server has no `sftp-server` (§6.5); `installPlan` says how to install it, if
        /// carTerm can tell.
        case noServer
    }

    public let target: SSHTarget
    public private(set) var state: State = .idle { didSet { if state != oldValue { notify() } } }
    public private(set) var home: String?
    public private(set) lazy var queue = TransferQueue { [weak self] in
        guard let self else { throw SFTPError.connectionLost("service gone") }
        return try await self.transferClient()
    }

    private let controlPath: String
    /// Transfers over a connection of their own (preference). Takes effect for the next
    /// transfer channel; falls back to the shared connection if it cannot authenticate.
    public var separateTransferConnection = false {
        didSet {
            guard separateTransferConnection != oldValue, queue.activeJobs.isEmpty else { return }
            transfer?.close(); transfer = nil
        }
    }
    /// Why the separate connection was not used, if it failed.
    public private(set) var transferFallbackReason: String?
    private var browse: SFTPClient?
    private var transfer: SFTPClient?
    private var transferConnecting: Task<SFTPClient, Error>?
    private var observers: [UUID: (State) -> Void] = [:]
    private var generation = 0
    /// How the channel was opened last time (§6.5, §5.11): later channels go straight there.
    public private(set) var route: SFTPChannel.Route?
    /// The container has no `sftp-server`: the bridge is in use (§5.11).
    public var containerWithoutServer: Bool { route == .bridge }
    /// For a server without `sftp-server`: the command that installs it (§6.5 第 2 层).
    public private(set) var installPlan: SFTPServerInstall.Plan?
    /// Transfers go through rsync when the server has it (preference, §6.3 rsync).
    public var useRsync = true
    /// Whether this connection's server has a working rsync; nil until probed.
    private var rsyncAvailable: Bool?
    private var rsyncProbe: Task<Bool, Never>?

    public init(target: SSHTarget, controlPath: String) {
        self.target = target
        self.controlPath = controlPath
        queue.rsyncRoute = { [weak self] in await self?.rsyncRoute() }
    }

    /// rsync for this host's transfers, or nil for SFTP (§6.3 rsync): not containers, only
    /// when the preference is on, this Mac has rsync and the server does (probed once per
    /// connection with `command -v rsync`).
    func rsyncRoute() async -> RsyncRoute? {
        guard useRsync, target.isSSH, state == .ready,
              FileManager.default.isExecutableFile(atPath: Rsync.path) else { return nil }
        if rsyncAvailable == nil {
            let probe = rsyncProbe ?? Task { [target, controlPath] in
                let r = await ProcessSSHRunner().run(SSHCommandLine.exec(target, controlPath: controlPath,
                                                                       command: "command -v rsync >/dev/null 2>&1 && echo yes"))
                return r.status == 0 && r.stdout.contains("yes")
            }
            rsyncProbe = probe
            let gen = generation
            let found = await probe.value
            rsyncProbe = nil
            guard gen == generation else { return nil }
            rsyncAvailable = found
            SFTPChannel.logger.info("rsync on \(self.target.value, privacy: .public): \(found ? "yes" : "no", privacy: .public)")
        }
        guard rsyncAvailable == true else { return nil }
        let separate = separateTransferConnection && transferFallbackReason == nil
        let ssh = [SSHCommandLine.sshPath] + SSHCommandLine.rsyncShellArguments(
            target, controlPath: separate ? controlPath : MasterSocket.path(for: target, pattern: controlPath), separate: separate)
        return RsyncRoute(ssh: ssh) { [weak self] in self?.rsyncAvailable = false }
    }

    @discardableResult
    public func observe(_ f: @escaping (State) -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        f(state)
        return id
    }

    public func removeObserver(_ id: UUID) { observers[id] = nil }

    private func notify() { for o in observers.values { o(state) } }

    /// Starts the browsing channel. Call once the ControlMaster is ready.
    public func connect() {
        guard state != .ready && state != .connecting else { return }
        generation += 1
        let gen = generation
        state = .connecting
        Task {
            do {
                let c = try await self.openClient(gen: gen)
                let home = try await c.realpath(".")
                guard gen == self.generation else { c.close(); return }
                self.browse = c
                self.home = home
                self.state = .ready
                // Back after a disconnect: transfers it cut off go on where they stopped (§6.3).
                self.queue.retryInterrupted()
            } catch is SFTPChannel.NoServer {
                let probe = await SFTPChannel.probe(self.target, controlPath: self.controlPath)
                guard gen == self.generation else { return }
                self.installPlan = probe.flatMap(SFTPServerInstall.plan)
                SFTPChannel.log("\(self.target.value): install plan \(self.installPlan?.command ?? "none") (probe \(probe.map { "\($0)" } ?? "failed"))")
                self.state = .noServer
            } catch {
                guard gen == self.generation else { return }
                self.state = .unavailable(String(describing: error))
            }
        }
    }

    /// After installing `sftp-server` (or anything else that may have changed the server):
    /// forget how the channel was opened and open it again.
    public func reopen() {
        guard state != .connecting else { return }
        browse?.close(); browse = nil
        transfer?.close(); transfer = nil
        route = nil
        installPlan = nil
        state = .idle
        connect()
    }

    /// The master went away: drop both channels, keep `home` for the UI.
    public func disconnect(reason: String) {
        generation += 1
        browse?.close(); browse = nil
        // Running transfers fail with "connection lost" rather than being cancelled: their
        // partial files stay and they go on when the host is back (§6.3 断点续传). Queued
        // ones fail the same way when they start.
        transfer?.close(); transfer = nil
        transferConnecting?.cancel(); transferConnecting = nil
        rsyncAvailable = nil
        state = .unavailable(reason)
    }

    public func browser() throws -> SFTPClient {
        guard state == .ready, let browse, !browse.isClosed else {
            throw SFTPError.connectionLost(L("SFTP 未连接"))
        }
        return browse
    }

    /// The second channel, opened on first transfer.
    public func transferClient() async throws -> SFTPClient {
        if let t = transfer, !t.isClosed { return t }
        if let pending = transferConnecting { return try await pending.value }
        guard state == .ready else { throw SFTPError.connectionLost(L("SFTP 未连接")) }
        let gen = generation
        let separate = separateTransferConnection && target.isSSH
        let task = Task { () throws -> SFTPClient in
            if separate {
                do {
                    let c = try await self.openClient(gen: gen, separate: true)
                    self.transferFallbackReason = nil
                    self.queue.windowOverride = 16 // own TCP connection: full-throughput window
                    return c
                } catch {
                    self.transferFallbackReason = String(describing: error)
                }
            }
            // Without ssh each has its own.
            self.queue.windowOverride = self.target.page != nil ? 16 : nil
            return try await self.openClient(gen: gen)
        }
        transferConnecting = task
        defer { transferConnecting = nil }
        let c = try await task.value
        transfer = c
        return c
    }

    /// `-O exit` for the separate transfer connection's master, if one was started.
    public func closeSeparateConnection(runner: any SSHRunner) async {
        guard target.isSSH else { return }
        _ = await runner.run(SSHCommandLine.controlArguments(
            target, controlPath: SSHCommandLine.transferControlPath(from: controlPath), .exit))
    }

    private func openClient(gen: Int, separate: Bool = false) async throws -> SFTPClient {
        let (c, how) = try await SFTPChannel.connect(target, controlPath: controlPath, separate: separate, known: route)
        if how != route {
            if how == .bridge { SFTPChannel.log("\(target.value): no sftp-server in the container, using the SFTP bridge") }
            if how == .direct, target.isSSH { SFTPChannel.log("\(target.value): sftp-server runs directly (no SFTP subsystem)") }
            route = how
        }
        c.onClose = { [weak self] error in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                if self.browse === c {
                    self.browse = nil
                    self.state = .unavailable(String(describing: error))
                }
                if self.transfer === c { self.transfer = nil }
            }
        }
        return c
    }
}
