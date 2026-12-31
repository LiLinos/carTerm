import Darwin
import Foundation
import SSHControl

/// A host's port forwardings, applied to its running master (technical-design.md §5.7).
/// The saved list lives in `HostSettings.forwards`; what runs follows the connection: all
/// stop when it drops, and on reconnect the ones that were running (or auto-start) return.
@MainActor
public final class PortForwards {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    public struct Item: Equatable, Sendable {
        public var forward: PortForward
        public var autoStart: Bool
        public var state: State
    }

    public let target: SSHTarget
    private let controlPath: String
    private let runner: any SSHRunner
    private let store: SettingsStore
    /// Tests replace the local port check.
    var isLocalPortFree: (Int) -> Bool = PortForwards.localPortFree
    private var states: [PortForward: State] = [:]
    /// Should run whenever the connection is ready (started by the user, or auto-start).
    private var wanted = Set<PortForward>()
    private var connectionReady = false
    private let connection: HostConnection
    /// Without ssh (§23.13): the program that listens on this Mac, for each.
    private var listening: [PortForward: StandingProgram] = [:]
    private var observers: [UUID: () -> Void] = [:]

    public init(target: SSHTarget, controlPath: String, runner: any SSHRunner, store: SettingsStore, connection: HostConnection) {
        self.target = target
        self.controlPath = controlPath
        self.runner = runner
        self.store = store
        self.connection = connection
        wanted = Set(saved.filter(\.autoStart).map(\.forward))
        connection.observe { [weak self] state in self?.connectionChanged(state == .ready) }
    }

    // MARK: State

    private var saved: [SavedForward] { store.hostSettings(for: target.value).forwards }

    public var items: [Item] {
        saved.map { Item(forward: $0.forward, autoStart: $0.autoStart, state: states[$0.forward] ?? .stopped) }
    }

    public var runningCount: Int { states.values.filter { $0 == .running }.count }
    public var isConnected: Bool { connectionReady }

    @discardableResult
    public func observe(_ f: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }

    public func removeObserver(_ id: UUID) { observers[id] = nil }
    private func notify() { observers.values.forEach { $0() } }

    private func setState(_ f: PortForward, _ s: State) {
        states[f] = s
        notify()
    }

    private func connectionChanged(_ ready: Bool) {
        guard ready != connectionReady else { return }
        connectionReady = ready
        if ready {
            Task { for f in saved.map(\.forward) where wanted.contains(f) { await apply(f) } }
        } else {
            // The master is gone and its forwardings with it; `wanted` brings them back.
            for f in states.keys { states[f] = .stopped }
            listening.values.forEach { $0.end() }
            listening = [:]
            notify()
        }
    }

    /// Those that run now, for the next run of carTerm (§20); in it, those the master still has.
    public var running: [PortForward] {
        get { states.filter { $0.value == .running }.map(\.key).sorted { ($0.listenPort, $0.host) < ($1.listenPort, $1.host) } }
        set {
            // Without ssh they ended with the carTerm before.
            for f in newValue { if target.isSSH { states[f] = .running }; wanted.insert(f) }
            notify()
        }
    }

    // MARK: List

    /// Adds `f` to the saved list (no duplicates) and optionally starts it.
    public func add(_ f: PortForward, autoStart: Bool = false, start: Bool = true) async -> String? {
        var h = store.hostSettings(for: target.value)
        if !h.forwards.contains(where: { $0.forward == f }) {
            h.forwards.append(SavedForward(f, autoStart: autoStart))
            store.setHostSettings(h, for: target.value)
        }
        notify()
        return start ? await self.start(f) : nil
    }

    public func remove(_ f: PortForward) async {
        await stop(f)
        var h = store.hostSettings(for: target.value)
        h.forwards.removeAll { $0.forward == f }
        store.setHostSettings(h, for: target.value)
        states[f] = nil
        notify()
    }

    /// `old` becomes `new`, in its place in the list. It runs afterwards if `old` ran, or
    /// was meant to and failed (another port is what one changes then).
    @discardableResult
    public func replace(_ old: PortForward, with new: PortForward, autoStart: Bool) async -> String? {
        guard old != new else { setAutoStart(old, autoStart); return nil }
        let resume = wanted.contains(old)
        await stop(old)
        var h = store.hostSettings(for: target.value)
        // `new` may be in the list already: one of them is enough.
        h.forwards.removeAll { $0.forward == new }
        if let i = h.forwards.firstIndex(where: { $0.forward == old }) { h.forwards[i] = SavedForward(new, autoStart: autoStart) }
        store.setHostSettings(h, for: target.value)
        states[old] = nil
        notify()
        return resume ? await start(new) : nil
    }

    public func setAutoStart(_ f: PortForward, _ on: Bool) {
        var h = store.hostSettings(for: target.value)
        guard let i = h.forwards.firstIndex(where: { $0.forward == f }) else { return }
        h.forwards[i].autoStart = on
        store.setHostSettings(h, for: target.value)
        notify()
    }

    // MARK: Start / stop

    /// Returns an error message, or nil when the forwarding runs.
    @discardableResult
    public func start(_ f: PortForward) async -> String? {
        wanted.insert(f)
        guard connectionReady else {
            setState(f, .failed(L("未连接")))
            return L("未连接到 \(target.value)")
        }
        return await apply(f)
    }

    public func stop(_ f: PortForward) async {
        wanted.remove(f)
        guard states[f] == .running, connectionReady else { setState(f, .stopped); return }
        if target.page == nil { _ = await runner.run(SSHCommandLine.forwardArguments(target, controlPath: controlPath, .cancel, f)) }
        await listening.removeValue(forKey: f)?.over()
        setState(f, .stopped)
    }

    @discardableResult
    private func apply(_ f: PortForward) async -> String? {
        guard f.isValid else { setState(f, .failed(L("参数无效"))); return L("参数无效") }
        // Already applied, or being applied (the reconnect restore and a user start can race).
        if states[f] == .running || states[f] == .starting { return nil }
        // A busy local port would make the master print "bind: Address already in use"
        // into the host's first terminal; refuse it here instead.
        if f.kind != .remote && !isLocalPortFree(f.listenPort) {
            let why = L("本机端口 \(f.listenPort) 已被占用")
            setState(f, .failed(why))
            return why
        }
        setState(f, .starting)
        let why = if let page = target.page { await listen(page, f) } else { await forward(f) }
        if let why {
            setState(f, .failed(why))
            return why
        }
        setState(f, .running)
        return nil
    }
    private func forward(_ f: PortForward) async -> String? {
        let r = await runner.run(SSHCommandLine.forwardArguments(target, controlPath: controlPath, .forward, f))
        if r.status == 0 { return nil }
        let msg = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? L("ssh -O forward 失败（\(r.status)）") : msg
    }
    private func listen(_ p: ServicePage, _ f: PortForward) async -> String? {
        guard f.kind == .local else { return L("这台机器不走 ssh，只能把它的端口转到本机") }
        let its = StandingProgram(p.at(["forward", String(f.text.dropFirst(3))]))
        listening[f] = its
        return await withCheckedContinuation { (first: CheckedContinuation<String?, Never>) in
            var first: CheckedContinuation<String?, Never>? = first
            // It holds itself until it has ended.
            its.heard = { [weak self] line, complaint in
                let why = line == nil ? complaint.isEmpty ? L("已断开") : complaint : nil
                if line == nil { its.heard = { _, _ in } }
                if let f = first { first = nil; f.resume(returning: why) } else if let why, let self, listening[f] === its {
                    listening[f] = nil
                    setState(f, .failed(why))
                }
            }
        }
    }

    // MARK: Server listeners

    /// Listening TCP ports on the server (read-only command over the master).
    public func listeners() async -> Result<[RemoteListener], ListenerError> {
        guard connectionReady else { return .failure(.notConnected) }
        let r = await runner.run(RemoteListeners.invocation(on: target, controlPath: controlPath, system: connection.system))
        guard r.status == 0 else { return .failure(.command(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))) }
        return .success(RemoteListeners.parse(r.stdout))
    }

    public enum ListenerError: Error, Equatable {
        case notConnected
        case command(String)
    }

    /// A forward for `l` on the same local port, or the first free one above it.
    public func suggestedForward(for l: RemoteListener) -> PortForward {
        var port = l.port < 1024 ? l.port + 8000 : l.port
        while port <= 65535 && (!isLocalPortFree(port) || saved.contains(where: { $0.forward.kind != .remote && $0.forward.listenPort == port })) {
            port += 1
        }
        return .local(min(port, 65535), to: l.forwardHost, l.port)
    }

    /// A failure to forward, said as ssh or carTerm put it.
    public struct Failure: Error, Equatable, Sendable {
        public let message: String
    }

    /// The port on this Mac that reaches the server's own `port` (§5.7 ⌘ 点击服务器上的本机
    /// 网址): a running forward of it; else a saved one started again; else a new one, chosen
    /// like `suggestedForward` and saved with the host's list as if added by hand.
    public func localPort(reaching port: Int) async -> Result<Int, Failure> {
        // Not connected: nothing is saved or left waiting to start by itself at the next
        // connection, after the user was told it failed.
        guard connectionReady else { return .failure(Failure(message: L("未连接到 \(target.value)"))) }
        let loopback: Set<String> = ["localhost", "127.0.0.1", "::1"]
        let mine = saved.map(\.forward).filter { $0.kind == .local && $0.hostPort == port && loopback.contains($0.host) }
        if let f = mine.first(where: { states[$0] == .running }) { return .success(f.listenPort) }
        var why: String?
        for f in mine {
            why = await start(f)
            if why == nil { return .success(f.listenPort) }
            if !connectionReady { return .failure(Failure(message: why ?? "")) }
        }
        let f = suggestedForward(for: RemoteListener(address: "127.0.0.1", port: port))
        why = await add(f)
        return why.map { .failure(Failure(message: $0)) } ?? .success(f.listenPort)
    }

    // MARK: Local ports

    /// Whether `port` is free on this Mac's loopback right now, on both 127.0.0.1 and ::1.
    /// A forward listens on 127.0.0.1, but what uses it says `localhost`, and a browser
    /// tries ::1 first: with this Mac's own dev server on [::1]:port only (Node's default)
    /// the page shown would be the Mac's, not the server's.
    public nonisolated static func localPortFree(_ port: Int) -> Bool {
        localPortFree4(port) && localPortFree6(port)
    }

    private nonisolated static func localPortFree6(_ port: Int) -> Bool {
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(UInt16(truncatingIfNeeded: port)).bigEndian
        addr.sin6_addr = in6addr_loopback
        // No IPv6 at all: nothing can be listening there.
        return isFree(AF_INET6, addr) ?? true
    }

    private nonisolated static func localPortFree4(_ port: Int) -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(truncatingIfNeeded: port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return isFree(AF_INET, addr) ?? false
    }

    /// nil: no such sockets here, or an address that cannot be had for another reason.
    private nonisolated static func isFree<A>(_ family: Int32, _ address: A) -> Bool? {
        /// 0, or errno.
        func attempt(reusing: Bool = false, _ call: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32? {
            let fd = socket(family, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            if reusing {
                var on: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
            }
            return withUnsafePointer(to: address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call(fd, $0, socklen_t(MemoryLayout<A>.size)) }
            } == 0 ? 0 : errno
        }
        switch attempt({ bind($0, $1, $2) }) {
        case 0: return true
        case EADDRINUSE: break
        default: return nil
        }
        // Taken, or only the ends of closed connections that linger for half a minute. ssh
        // listens over those (SO_REUSEADDR), and must: the forwarding that carried them comes
        // back with the connection. That option alone also passes over a listener on all
        // addresses, so nobody may answer either.
        return attempt(reusing: true, { bind($0, $1, $2) }) == 0 && attempt({ connect($0, $1, $2) }) == ECONNREFUSED
    }
}
