import Foundation

/// Connection state for one host (technical-design.md §5.3).
///
///     idle ──terminal started──▶ authenticating ──(-O check ok)──▶ ready
///                                   │                               │
///                          ssh exits ≠0 / timeout            -O check fails
///                                   ▼                               ▼
///                                failed ◀─────────────────── disconnected ──reconnect──▶ authenticating
public enum ConnectionState: Equatable, Sendable {
    case idle
    case authenticating
    case ready
    case disconnected
    case failed(String)
}

public enum ConnectionEvent: Equatable, Sendable {
    case terminalStarted
    /// A terminal ssh for this host exited. Only meaningful while authenticating: once
    /// ready, other tabs may still hold the master, so state follows `-O check` instead.
    case terminalExited(code: Int32)
    case checkSucceeded
    case checkFailed
    case authenticationTimedOut
}

public enum ConnectionReducer {
    public static func reduce(_ state: ConnectionState, _ event: ConnectionEvent) -> ConnectionState {
        switch (state, event) {
        case (_, .checkSucceeded):
            return .ready
        case (.idle, .terminalStarted), (.disconnected, .terminalStarted), (.failed, .terminalStarted):
            return .authenticating
        case (.authenticating, .terminalExited(let code)):
            return code == 0 ? .idle : .failed("ssh exited with status \(code)")
        case (.authenticating, .authenticationTimedOut):
            return .failed("timed out waiting for authentication")
        case (.ready, .checkFailed):
            return .disconnected
        default:
            return state
        }
    }
}

public struct SSHRunResult: Sendable, Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String

    public init(status: Int32, stdout: String = "", stderr: String = "") {
        self.status = status; self.stdout = stdout; self.stderr = stderr
    }
}

/// Runs `/usr/bin/ssh` with arguments (or another program, §5.11). Injected for tests.
public protocol SSHRunner: Sendable {
    func run(_ arguments: [String]) async -> SSHRunResult
    func run(_ invocation: Invocation) async -> SSHRunResult
}

extension SSHRunner {
    /// Test runners see the arguments only.
    public func run(_ invocation: Invocation) async -> SSHRunResult { await run(invocation.arguments) }
}

public struct ProcessSSHRunner: SSHRunner {
    public var environment: [String: String]?

    /// A file that the program reads.
    public var input: URL?

    public init(environment: [String: String]? = nil, input: URL? = nil) { self.environment = environment; self.input = input }

    public func run(_ arguments: [String]) async -> SSHRunResult {
        await run(Invocation(SSHCommandLine.sshPath, arguments))
    }

    public func run(_ invocation: Invocation) async -> SSHRunResult {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: invocation.executable)
            p.arguments = invocation.arguments
            if let environment { p.environment = environment }
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = input.flatMap { try? FileHandle(forReadingFrom: $0) } ?? FileHandle.nullDevice
            // Read while it runs: it stands still when it has more to say than a pipe holds.
            let done = DispatchGroup(), said = Said()
            done.enter()
            p.terminationHandler = { _ in done.leave() }
            do { try p.run() } catch {
                p.terminationHandler = nil
                return cont.resume(returning: SSHRunResult(status: -1, stderr: "\(error)"))
            }
            for (pipe, place) in [(out, \Said.out), (err, \Said.err)] {
                done.enter()
                DispatchQueue.global().async {
                    let d = pipe.fileHandleForReading.readDataToEndOfFile()
                    said.lock.withLock { said[keyPath: place] = d }
                    done.leave()
                }
            }
            done.notify(queue: .global()) {
                cont.resume(returning: SSHRunResult(status: p.terminationStatus, stdout: String(decoding: said.out, as: UTF8.self), stderr: String(decoding: said.err, as: UTF8.self)))
            }
        }
    }
}

private final class Said: @unchecked Sendable {
    let lock = NSLock()
    var out = Data(), err = Data()
}

/// Tracks one host's ControlMaster by polling `ssh -O check`; of a machine without ssh its
/// service, which says by itself how it stands (§23.13).
@MainActor
public final class HostConnection {
    public struct Timing: Sendable {
        public var authPollInterval: Duration = .milliseconds(300)
        public var authTimeout: Duration = .seconds(120)
        public var keepaliveInterval: Duration = .seconds(10)
        public init() {}
    }

    public let target: SSHTarget
    public let controlPath: String
    public private(set) var state: ConnectionState = .idle {
        didSet {
            guard state != oldValue else { return }
            if target.page == nil {
                if state == .ready, sshWatchInvocation != nil { startSSHWatch() }
                else if state != .ready { stopSSHWatchProcess() }
            }
            for o in observers.values { o(state) }
        }
    }

    private let runner: any SSHRunner
    private let timing: Timing
    private var observers: [UUID: (ConnectionState) -> Void] = [:]
    private var pollTask: Task<Void, Never>?

    // Standing terminal watch over ssh (§25.2).
    private var sshWatch: StandingProgram?
    private var sshWatchInvocation: Invocation?
    private var sshWatchRetry: Task<Void, Never>?
    private var sshWatchUnsupported = false

    // Without ssh.

    /// `carterm-service at … watch`.
    private var watch: StandingProgram?
    private var asked: [CheckedContinuation<Bool, Never>] = []
    /// What it runs on (`linux`, `windows`), once it has answered.
    public private(set) var system: String?
    /// It can be reached, but does not know this Mac (any more).
    public private(set) var isUnpaired = false
    /// Whenever other terminals are there: a list of `ServerService.Terminal`.
    public var onTerminals: ((String) -> Void)?

    public init(target: SSHTarget, controlPath: String, runner: any SSHRunner = ProcessSSHRunner(), timing: Timing = .init()) {
        self.target = target
        self.controlPath = controlPath
        self.runner = runner
        self.timing = timing
    }

    @discardableResult
    public func observe(_ f: @escaping (ConnectionState) -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        f(state)
        return id
    }

    public func removeObserver(_ id: UUID) { observers[id] = nil }

    public func send(_ event: ConnectionEvent) {
        state = ConnectionReducer.reduce(state, event)
        switch event {
        case .terminalStarted where state == .ready && !isWatched:
            // Ready as last seen, unchecked since the host's last tab closed (§5.3): if the
            // master expired meanwhile, this terminal is making a new one.
            Task {
                if await self.checkOnce() {
                    if !self.isWatched { self.startPolling() }
                } else {
                    self.send(.terminalStarted)
                }
            }
        case .terminalStarted where state == .authenticating:
            startPolling()
        case .terminalExited:
            // A tab's ssh ended: re-check right away (the master may be gone with it).
            if state == .ready { Task { await self.checkOnce() } }
            if case .failed = state { stopPolling() }
            if state == .idle { stopPolling() }
        default:
            break
        }
    }

    /// Whether something keeps checking the master (the host has a tab open).
    public var isWatched: Bool { pollTask != nil || watch != nil }

    /// `ready` confirmed (§5.3): with nothing polling since the host's last tab closed, the
    /// master may have expired (ControlPersist); then one check, and gone means disconnected.
    @discardableResult
    public func verify() async -> Bool {
        guard state == .ready else { return false }
        return isWatched ? true : await checkOnce()
    }

    /// One `-O check`; feeds the result into the state machine.
    @discardableResult
    public func checkOnce() async -> Bool {
        if target.page != nil {
            // One that is only being started says so by itself.
            if let watch { watch.ask() } else { startPolling() }
            let ok = await withCheckedContinuation { asked.append($0) }
            // Nobody waits for it to come.
            if case .idle = state { stopPolling() }
            return ok
        }
        let r = await runner.run(SSHCommandLine.check(target, controlPath: controlPath))
        let ok = SSHCommandLine.checkSucceeded(target, r)
        if ok {
            let wasReady = state == .ready
            send(.checkSucceeded)
            if !wasReady { startPolling() }
        } else if state == .ready {
            send(.checkFailed)
            stopPolling()
        }
        return ok
    }

    /// Closes the master (`-O exit`).
    public func closeMaster() async {
        stopPolling()
        if let inv = SSHCommandLine.closeMaster(target, controlPath: controlPath) { _ = await runner.run(inv) }
        state = .idle
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        watch?.end()
        watch = nil
        stopSSHWatchProcess()
        answer(false)
    }

    /// Starts standing terminal watching over an ssh ControlMaster (`carterm-service watch`).
    /// Starts immediately when ready, and automatically resumes whenever the connection becomes ready.
    public func watchTerminals(_ invocation: Invocation) {
        guard target.page == nil else { return }
        sshWatchInvocation = invocation
        sshWatchUnsupported = false
        if state == .ready, sshWatch == nil { startSSHWatch() }
    }

    /// Stops standing ssh terminal watching (e.g. when this Mac leaves the service).
    public func stopWatchingTerminals() {
        sshWatchInvocation = nil
        sshWatchUnsupported = false
        stopSSHWatchProcess()
    }

    private func stopSSHWatchProcess() {
        sshWatchRetry?.cancel()
        sshWatchRetry = nil
        sshWatch?.end()
        sshWatch = nil
    }

    private func startSSHWatch() {
        guard target.page == nil, state == .ready, sshWatch == nil, !sshWatchUnsupported, let inv = sshWatchInvocation else { return }
        sshWatchRetry?.cancel()
        sshWatchRetry = nil
        let its = StandingProgram(inv)
        var heardAny = false
        its.heard = { [weak self] line, complaint in
            guard let self, self.sshWatch === its else { return }
            if let line {
                if line.hasPrefix("terminals ") {
                    heardAny = true
                    self.onTerminals?(String(line.dropFirst("terminals ".count)))
                }
                return
            }
            self.sshWatch = nil
            // An older server that does not know `watch` exits immediately without output.
            if !heardAny || complaint.contains("unknown words") {
                self.sshWatchUnsupported = true
                return
            }
            guard self.state == .ready, self.sshWatchInvocation != nil else { return }
            self.sshWatchRetry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.startSSHWatch()
            }
        }
        sshWatch = its
    }

    /// Without ssh: `ready` comes by itself once it is there, also after a failure.
    public func keepWatching() { if target.page != nil { startPolling() } }

    private func answer(_ isThere: Bool) {
        let all = asked
        asked = []
        all.forEach { $0.resume(returning: isThere) }
    }
    /// It tries again by itself, however it stands.
    private func startWatching(_ p: ServicePage) {
        guard watch == nil else { return }
        let its = StandingProgram(p.at(["watch"]))
        its.heard = { [weak self] line, _ in
            guard let self else { return }
            let word = line?.prefix { $0 != " " } ?? "", rest = String(line?.dropFirst(word.count + 1) ?? "")
            switch word {
            case "on":
                (self.system, self.isUnpaired) = (rest, false)
                self.send(.checkSucceeded)
            case "terminals": self.onTerminals?(rest)
            default:
                self.isUnpaired = word == "unpaired"
                if line == nil { self.watch = nil }
                self.send(.checkFailed)
            }
            self.answer(word == "on" || word == "terminals")
        }
        watch = its
    }

    private func startPolling() {
        if let p = target.page { return startWatching(p) }
        pollTask?.cancel()
        pollTask = Task { [weak self, timing] in
            let start = ContinuousClock.now
            while !Task.isCancelled {
                guard let self else { return }
                switch self.state {
                case .authenticating:
                    if await self.checkOnce() { continue }
                    if ContinuousClock.now - start > timing.authTimeout {
                        self.send(.authenticationTimedOut)
                        return
                    }
                    try? await Task.sleep(for: timing.authPollInterval)
                case .ready:
                    try? await Task.sleep(for: timing.keepaliveInterval)
                    if Task.isCancelled { return }
                    await self.checkOnce()
                default:
                    return
                }
            }
        }
    }
}
