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
        stopWaiting()
        pass?.cancel()
        let w = DispatchWorkItem {
            MainActor.assumeIsolated {
                let s = AutoReconnect.shared
                s.reconnect(s.dropped.values.compactMap(\.tab.tab))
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
        guard let t = s.target, !t.isContainer else { return }
        let k = ObjectIdentifier(s)
        let e = dropped[k] ?? Entry(tab: WeakTab(s))
        dropped[k] = e
        let d = policy.onDrop(now: Date(), lastEvent: lastEvent, networkUp: networkUp, attempts: e.attempts)
        appLog.info("auto reconnect: \(t.value, privacy: .public) “\(s.tabTitle, privacy: .public)” dropped after \(e.attempts) tries: \(String(describing: d), privacy: .public)")
        switch d {
        case .reconnect(let after):
            let w = WeakTab(s)
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                MainActor.assumeIsolated { if let s = w.tab { AutoReconnect.shared.reconnect([s]) } }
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

    private func reconnect(_ tabs: [SessionViewController]) {
        dropped = dropped.filter { $0.value.tab.tab.map { !$0.isClosed } ?? false }
        let live = tabs.filter(stillDropped)
        for (target, group) in Dictionary(grouping: live, by: { $0.target! }) {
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
        let lead = group.first { !$0.view.isHiddenOrHasHiddenAncestor && $0.view.window?.isKeyWindow == true } ?? group[0]
        let id = AppContext.shared.registry.connection(for: target).observe { state in
            guard state == .ready else { return }
            MainActor.assumeIsolated { AutoReconnect.shared.hostConnected(target) }
        }
        waiting[target] = (id, WeakTab(lead))
        fire(lead)
    }

    /// The first tab got through: the host's other dropped tabs follow.
    private func hostConnected(_ target: SSHTarget) {
        // Not from inside the connection's own observer call.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let s = AutoReconnect.shared
                guard s.waiting[target] != nil else { return }
                s.stopWaiting(target)
                s.dropped.values.compactMap(\.tab.tab).filter { $0.target == target && s.stillDropped($0) }.forEach(s.fire)
            }
        }
    }

    private func fire(_ s: SessionViewController) {
        let k = ObjectIdentifier(s)
        // Two paths can ask for the same tab at once (a drop's retry, the event's pass).
        guard stillDropped(s), dropped[k]?.lastTry.map({ Date().timeIntervalSince($0) > 1 }) ?? true else { return }
        dropped[k, default: Entry(tab: WeakTab(s))].attempts += 1
        dropped[k]?.lastTry = Date()
        appLog.info("auto reconnect: \(s.target?.value ?? "-", privacy: .public) “\(s.tabTitle, privacy: .public)” try \(self.dropped[k]?.attempts ?? 0)")
        if let ts = s.tmuxSession, ts.isLost { ts.reconnect() } else { s.reconnect() }
    }

    #if DEBUG
    var droppedCountForTests: Int { dropped.values.compactMap(\.tab.tab).filter(stillDropped).count }
    #endif
}
