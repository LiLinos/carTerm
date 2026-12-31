import AppKit
import Network
import SessionCore
import SSHControl

/// Reconnects server tabs that dropped because the network went away: after the Mac wakes,
/// or the network comes back or changes (technical-design.md §5.3 睡眠、断网回来后自动重连).
/// One tab per host first, the rest once the host is connected, so a password is asked once.
@MainActor
final class AutoReconnect {
    static let shared = AutoReconnect()

    private let policy = AutoReconnectPolicy()
    private let monitor = NWPathMonitor()
    private var networkUp = true
    /// The interfaces in use; nil until the first report.
    private var pathKey: String?
    private var lastEvent: Date?
    private struct Entry {
        let tab: WeakTab
        /// Automatic tries since the tab was last connected.
        var attempts = 0
        var lastTry: Date?
    }
    /// Tabs whose connection dropped and that have not been connected since.
    private var dropped: [ObjectIdentifier: Entry] = [:]
    /// Hosts whose first tab is reconnecting, and that tab; the rest go when the host is
    /// connected.
    private var waiting: [SSHTarget: (observer: UUID, lead: WeakTab)] = [:]
    private var pass: DispatchWorkItem?

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AutoReconnect.shared.networkEvent("wake") }
        }
        monitor.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            let key = up ? path.availableInterfaces.map(\.name).sorted().joined(separator: ",") : "-"
            DispatchQueue.main.async { MainActor.assumeIsolated { AutoReconnect.shared.pathChanged(up: up, key: key) } }
        }
        monitor.start(queue: DispatchQueue(label: "dev.carterm.network-path"))
    }

    private func pathChanged(up: Bool, key: String) {
        let first = pathKey == nil, changed = key != pathKey
        networkUp = up
        pathKey = key
        if !first, changed, up { networkEvent("network \(key)") }
    }

    /// The Mac woke or the network came back or changed: tabs already dropped reconnect
    /// once it settles; drops in the next while count as caused by it.
    func networkEvent(_ why: String) {
        appLog.info("auto reconnect: \(why, privacy: .public)")
        lastEvent = Date()
        for k in dropped.keys { dropped[k]?.attempts = 0 }
        // A host whose first tab is in the middle of logging in keeps waiting for it: a
        // second event (the VPN coming up a few seconds after Wi-Fi) must not start another
        // login, with a second password prompt, in another tab.
        for (t, w) in waiting where !(w.lead.tab.map { !$0.isClosed && $0.ended == nil } ?? false) { stopWaiting(t) }
        pass?.cancel()
        let w = DispatchWorkItem {
            MainActor.assumeIsolated {
                let s = AutoReconnect.shared
                s.reconnect(s.dropped.values.compactMap(\.tab.tab))
                HubWatch.shared.look()
                HubWatch.shared.changed(after: 0)
            }
        }
        pass = w
        DispatchQueue.main.asyncAfter(deadline: .now() + policy.settle, execute: w)
    }

    /// A server tab is connected (again): its next drop is a new one.
    func connected(_ s: SessionViewController) {
        dropped[ObjectIdentifier(s)] = nil
    }

    /// From a server tab whose ssh exited with 255 after having been connected.
    func connectionDropped(_ s: SessionViewController) {
        // The machine that its ssh goes to: with the service elsewhere (§23.11) that one.
        guard let t = s.carrier, !t.isContainer else { return }
        let k = ObjectIdentifier(s)
        let e = dropped[k] ?? Entry(tab: WeakTab(s))
        dropped[k] = e
        // Its service has the terminal (§23.14): looked for until it is back, whatever took it away.
        HubWatch.shared.lost(t)
        // One without ssh says by itself when it is there again (§23.13): the tab waits for that.
        let d = t.page != nil ? .reconnect(after: 0) : policy.onDrop(now: Date(), lastEvent: lastEvent, networkUp: networkUp, attempts: e.attempts)
        appLog.info("auto reconnect: \(t.value, privacy: .public) “\(s.tabTitle, privacy: .public)” dropped after \(e.attempts) tries: \(String(describing: d), privacy: .public)")
        switch d {
        case .reconnect(let after):
            let w = WeakTab(s), retry = e.attempts > 0
            // A host's tabs drop together (its master died): a moment for all of them to be
            // in, so the first to reconnect is chosen among them and not by whose exit was
            // handled first.
            DispatchQueue.main.asyncAfter(deadline: .now() + max(after, policy.gather)) {
                MainActor.assumeIsolated {
                    let me = AutoReconnect.shared
                    guard let s = w.tab, me.stillDropped(s) else { return }
                    // A try that ended at the login (a password not given, refused, a locked
                    // key) is not the network: asking again and again would not help.
                    if retry, s.lastTryEndedAtLogin {
                        appLog.info("auto reconnect: \(t.value, privacy: .public) “\(s.tabTitle, privacy: .public)” ended at the login; leaving it")
                        if me.waiting[t]?.lead.tab === s { me.stopWaiting(t) }
                        return
                    }
                    me.reconnect(me.dropped.values.compactMap(\.tab.tab).filter { $0.carrier == t })
                }
            }
        case .whenNetworkReturns:
            break
        case .leave:
            // Given up: the bar is the way now, for every tab of the host.
            if waiting[t]?.lead.tab === s { stopWaiting(t) }
        }
    }

    private func stopWaiting(_ only: SSHTarget? = nil) {
        for (t, w) in waiting where only == nil || only == t {
            AppContext.shared.registry.connection(for: t).removeObserver(w.observer)
            waiting[t] = nil
        }
    }

    private func stillDropped(_ s: SessionViewController) -> Bool { !s.isClosed && s.ended == .connectionLost }

    /// Tabs wait for that machine to be there again.
    func waits(for t: SSHTarget) -> Bool { dropped.values.contains { $0.tab.tab.map { $0.carrier == t && stillDropped($0) } ?? false } }

    /// The machine whose service keeps them (§23.14) answers again: its tabs are attached again.
    func back(_ t: SSHTarget) {
        let all = dropped.values.compactMap(\.tab.tab).filter { $0.carrier == t && stillDropped($0) }
        guard !all.isEmpty else { return }
        stopWaiting(t)
        all.forEach(fire)
    }

    private func reconnect(_ tabs: [SessionViewController]) {
        dropped = dropped.filter { $0.value.tab.tab.map { !$0.isClosed } ?? false }
        let live = tabs.filter(stillDropped)
        for (target, group) in Dictionary(grouping: live, by: { $0.carrier! }) {
            let ws = group.map(WeakTab.init)
            Task { @MainActor in
                // "Connected" outlives the master by up to one poll (10 s): ask it.
                let conn = AppContext.shared.registry.connection(for: target)
                let up = conn.state == .ready ? await conn.checkOnce() : false
                AutoReconnect.shared.reconnect(target, ws.compactMap(\.tab), hostUp: up)
            }
        }
    }

    private func reconnect(_ target: SSHTarget, _ tabs: [SessionViewController], hostUp: Bool) {
        let group = tabs.filter(stillDropped)
        guard !group.isEmpty else { return }
        if hostUp { group.forEach(fire); return }
        if let w = waiting[target] {
            // Its first tab again (a retry); the others still wait for it.
            if let lead = w.lead.tab, group.contains(where: { $0 === lead }) { fire(lead) }
            return
        }
        // Somebody is logging in to this host already (the user pressed the bar's button in
        // one tab): the others wait for that, like for a first tab of our own choosing.
        let conn = AppContext.shared.registry.connection(for: target)
        conn.keepWatching()
        let lead = conn.state == .authenticating || target.page != nil ? nil : Self.lead(of: group)
        let id = conn.observe { state in
            guard state == .ready else { return }
            MainActor.assumeIsolated { AutoReconnect.shared.hostConnected(target) }
        }
        waiting[target] = (id, lead.map(WeakTab.init) ?? WeakTab(nil))
        if let lead { fire(lead) }
    }

    /// The tab that logs in first, where a password prompt will be seen: the one with the
    /// keyboard, else one shown in the key window, else one shown at all; a tab in the
    /// background (or a tmux session's gateway, which is on no screen) only when there is
    /// no other.
    static func lead(of group: [SessionViewController]) -> SessionViewController {
        func rank(_ s: SessionViewController) -> Int {
            guard let w = s.view.window, !s.view.isHiddenOrHasHiddenAncestor else { return 3 }
            guard w.isKeyWindow else { return 2 }
            return (w.firstResponder as? NSView)?.isDescendant(of: s.view) == true ? 0 : 1
        }
        return group.enumerated().min { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }!.element
    }

    /// The first tab got through: the host's other dropped tabs follow.
    private func hostConnected(_ target: SSHTarget) {
        // Not from inside the connection's own observer call.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let s = AutoReconnect.shared
                guard s.waiting[target] != nil else { return }
                s.stopWaiting(target)
                s.dropped.values.compactMap(\.tab.tab).filter { $0.carrier == target && s.stillDropped($0) }.forEach(s.fire)
            }
        }
    }

    private func fire(_ s: SessionViewController) {
        let k = ObjectIdentifier(s)
        // Two paths can ask for the same tab at once (a drop's retry, the event's pass).
        guard stillDropped(s), dropped[k]?.lastTry.map({ Date().timeIntervalSince($0) > 1 }) ?? true else { return }
        dropped[k, default: Entry(tab: WeakTab(s))].attempts += 1
        dropped[k]?.lastTry = Date()
        appLog.info("auto reconnect: \(s.carrier?.value ?? "-", privacy: .public) “\(s.tabTitle, privacy: .public)” try \(self.dropped[k]?.attempts ?? 0)")
        if let ts = s.tmuxSession, ts.isLost { ts.reconnect() } else { s.reconnect() }
    }

    #if DEBUG
    var droppedCountForTests: Int { dropped.values.compactMap(\.tab.tab).filter(stillDropped).count }
    #endif
}
