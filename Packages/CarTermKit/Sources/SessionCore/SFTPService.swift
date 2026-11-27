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
    /// The container has no `sftp-server`: go straight to the bridge (§5.11).
    public private(set) var containerWithoutServer = false

    public init(target: SSHTarget, controlPath: String) {
        self.target = target
        self.controlPath = controlPath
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
            } catch {
                guard gen == self.generation else { return }
                self.state = .unavailable(String(describing: error))
            }
        }
    }

    /// The master went away: drop both channels, keep `home` for the UI.
    public func disconnect(reason: String) {
        generation += 1
        browse?.close(); browse = nil
        transfer?.close(); transfer = nil
        transferConnecting?.cancel(); transferConnecting = nil
        queue.cancelAll()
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
        let separate = separateTransferConnection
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
            self.queue.windowOverride = nil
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
        guard !target.isContainer else { return }
        _ = await runner.run(SSHCommandLine.controlArguments(
            target, controlPath: SSHCommandLine.transferControlPath(from: controlPath), .exit))
    }

    private func openClient(gen: Int, separate: Bool = false) async throws -> SFTPClient {
        let (c, bridged) = try await SFTPChannel.connect(target, controlPath: controlPath, separate: separate,
                                                         knownWithoutServer: containerWithoutServer)
        if bridged && !containerWithoutServer {
            containerWithoutServer = true
            SFTPChannel.log("\(target.value): no sftp-server in the container, using the SFTP bridge")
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
