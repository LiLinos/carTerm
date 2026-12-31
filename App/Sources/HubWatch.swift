import AppKit
import SessionCore
import SSHControl

/// Whether the services that this Mac uses are there (technical-design.md §23.14 热插拔). One
/// that is reached by its page says so on its standing line. One over ssh is asked through the
/// shared connection; once that is gone a quiet login is tried now and then, at once at first,
/// then more and more rarely, and again at once when the network changes. When it is back, the
/// tabs that it keeps are attached again.
@MainActor
final class HubWatch {
    static let shared = HubWatch()
    static let didChange = Notification.Name("CarTermHubWatchDidChange")
    /// A lost one is left this long before its tabs say so: a network that only stumbles shows
    /// nothing.
    static let grace: TimeInterval = 4

    private struct Gone {
        var since: Date
        var retry = HubRetry()
        var next: DispatchWorkItem?
        /// It answers, and wants what only the user can give: a password, a host key.
        var asks = false
    }
    private var gone: [String: Gone] = [:]
    private var looking: Set<String> = []
    /// Whether the connection is gone is being asked.
    private var asking: Set<String> = []
    private var observers: [NSObjectProtocol] = []

    func start() {
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { HubWatch.shared.changed(after: 0) } })
        look()
    }

    /// Since when it has been away, once that has lasted a moment; nil: it is there, nobody
    /// has missed it, or only the user can get in.
    func away(_ name: String) -> Date? {
        guard let g = gone[name], !g.asks, Date().timeIntervalSince(g.since) >= Self.grace else { return nil }
        return g.since
    }
    func away(_ t: SSHTarget?) -> Date? { t.flatMap { away($0.value) } }

    /// How things stand on those that this Mac has joined is known, also with no tab there.
    func look() {
        for name in Hub.shared.names {
            guard let t = Hub.shared.target(name) else { continue }
            Task { if await Hub.reach(t) { ServerPrograms.shared.connected(t) } }
        }
    }

    /// Its tabs are looked after here: it is one of them, or was and still has some.
    private func watches(_ t: SSHTarget) -> Bool { Hub.shared.has(t) || Hub.shared.before.contains(t.value) }

    /// A tab that it keeps has lost its connection. That is the machine being away only where
    /// the connection to the machine is gone: a tab can fail alone, and counting that would
    /// have its tabs tried again for ever.
    func lost(_ t: SSHTarget) {
        guard watches(t), gone[t.value] == nil, !asking.contains(t.value) else { return }
        asking.insert(t.value)
        let since = Date()
        Task {
            let c = AppContext.shared.registry.connection(for: t)
            let up = t.page != nil && c.state != .ready ? false : await c.checkOnce()
            asking.remove(t.value)
            guard !up, gone[t.value] == nil, watches(t) else { return }
            gone[t.value] = Gone(since: since)
            appLog.info("service on \(t.value, privacy: .public): lost")
            let name = t.value
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.grace + 0.05) {
                MainActor.assumeIsolated { if HubWatch.shared.away(name) != nil { HubWatch.shared.say() } }
            }
            // One with a page says by itself when it is there again.
            if t.page == nil { again(t, after: 0.5) }
        }
    }

    /// It answers: what waits for it goes on.
    func there(_ t: SSHTarget) {
        guard let g = gone.removeValue(forKey: t.value) else { return }
        g.next?.cancel()
        appLog.info("service on \(t.value, privacy: .public): back after \(Int(Date().timeIntervalSince(g.since))) s")
        say()
        AutoReconnect.shared.back(t)
    }

    /// The network has changed, the Mac woke, or the user came back: those that are missed
    /// are tried now, whatever the wait had come to.
    func changed(after seconds: TimeInterval) {
        for (name, g) in gone {
            guard let t = Hub.shared.target(name), t.page == nil else { continue }
            gone[name]?.retry.reset()
            gone[name]?.asks = false
            if g.asks { say() }
            again(t, after: seconds)
        }
    }

    /// The machine is no longer one of them, or out of the list.
    func forget(_ name: String) {
        guard let g = gone.removeValue(forKey: name) else { return }
        g.next?.cancel()
        say()
    }
    func renamed(_ old: String, _ new: String) { if let g = gone.removeValue(forKey: old) { gone[new] = g } }

    private func again(_ t: SSHTarget, after seconds: TimeInterval) {
        guard gone[t.value] != nil else { return }
        gone[t.value]?.next?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { HubWatch.shared.tries(t) } }
        gone[t.value]?.next = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func tries(_ t: SSHTarget) {
        gone[t.value]?.next = nil
        guard gone[t.value] != nil, !looking.contains(t.value), watches(t) else { return }
        looking.insert(t.value)
        Task {
            let r = await Self.reach(t)
            looking.remove(t.value)
            guard gone[t.value] != nil else { return }
            switch r {
            case .there: ServerPrograms.shared.connected(t)
            case .asks:
                gone[t.value]?.asks = true
                say()
            case .gone:
                // Nobody waits for it: until something changes.
                guard AutoReconnect.shared.waits(for: t), let s = gone[t.value]?.retry.next() else { return }
                again(t, after: s)
            }
        }
    }

    private enum Reach { case there, asks, gone }
    /// As `Hub.reach`, and why not.
    private static func reach(_ t: SSHTarget) async -> Reach {
        #if DEBUG
        if shared.unreachableForTests.contains(t.value) { return .gone }
        #endif
        let c = AppContext.shared.registry.connection(for: t)
        if await c.checkOnce() { return .there }
        guard t.isSSH else { return .gone }
        let alternates = HostAddress.parseList(AppContext.shared.settings.hostSettings(for: t.value).alternates.joined(separator: " ")).addresses
        if !alternates.isEmpty { _ = await RouteChoice(target: t).choose(alternates) { await AppContext.shared.registry.effectiveConfig(for: t) } }
        let r = await ProcessSSHRunner().run(SSHCommandLine.quietLogin(t, controlPath: AppContext.shared.controlPath))
        if await c.checkOnce() { return .there }
        return !AddressChooser.isNetworkFailure(r.stderr) && AddressChooser.showsLogin(r.stderr) ? .asks : .gone
    }

    private func say() { NotificationCenter.default.post(name: Self.didChange, object: nil) }

    // MARK: How far away

    /// What a round trip to it takes; none: nobody knows (through a jump host or a proxy), or
    /// it does not answer.
    private(set) var delay: [String: TimeInterval] = [:]
    private var measured = Date.distantPast
    private var measuring = false
    /// A test's own numbers stay.
    private var isFixed = false

    /// While somebody looks at them: half a minute apart at most.
    func measure() {
        guard !measuring, !isFixed, Date().timeIntervalSince(measured) > 30 else { return }
        let all = Hub.shared.machines.compactMap(Hub.shared.target)
        guard !all.isEmpty else { return }
        (measuring, measured) = (true, Date())
        Task {
            var now: [String: TimeInterval] = [:]
            await withTaskGroup(of: (String, TimeInterval?).self) { g in
                for t in all { g.addTask { (t.value, await Self.delay(to: t)) } }
                for await (name, d) in g { now[name] = d }
            }
            measuring = false
            guard now != delay, !isFixed else { return }
            delay = now
            say()
        }
    }

    private static func delay(to t: SSHTarget) async -> TimeInterval? {
        if t.page != nil {
            // Over the line that stands anyway.
            let c = AppContext.shared.registry.connection(for: t)
            guard c.state == .ready else { return nil }
            let from = Date()
            return await c.checkOnce() ? Date().timeIntervalSince(from) : nil
        }
        guard t.isSSH, let c = await AppContext.shared.registry.effectiveConfig(for: t), c.proxyJump == nil, c.proxyCommand == nil, let host = c.hostname else { return nil }
        // One echo by the system's own ping. Not a connection to its sshd: one that says nothing
        // is what a guard there (fail2ban, sshd's own penalties) counts against this Mac.
        let v6 = host.contains(":")
        let r = await TimedProcess.run(v6 ? "/sbin/ping6" : "/sbin/ping", v6 ? ["-c", "1", "-n", host] : ["-c", "1", "-t", "2", "-n", host], timeout: 3)
        return HubRetry.pinged(r.stdout)
    }

    /// "3 ms"; nothing where none is known.
    static func text(_ d: TimeInterval?) -> String { d.map { "\(max(1, Int(($0 * 1000).rounded()))) ms" } ?? "" }

    #if DEBUG
    /// As if no way led there.
    var unreachableForTests: Set<String> = []
    /// As if it had been away since then, or not at all.
    func setAwayForTests(_ name: String, since: Date?) {
        gone[name]?.next?.cancel()
        gone[name] = since.map { Gone(since: $0) }
        say()
    }
    var delayForTests: [String: TimeInterval] { get { delay } set { delay = newValue; isFixed = true; say() } }
    #endif
}
