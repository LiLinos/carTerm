import Foundation

/// When a tab whose connection dropped reconnects by itself (technical-design.md §5.3
/// 睡眠、断网回来后自动重连): only around a change of network, a few times at most.
public struct AutoReconnectPolicy: Sendable {
    /// Wait after a network event before reconnecting.
    public var settle: TimeInterval = 3
    /// A drop this long after a network event counts as caused by it (ssh notices a dead
    /// connection only after its keepalives, 15 s × 3).
    public var window: TimeInterval = 120
    /// Before a dropped tab reconnects: time for the host's other tabs to be found dropped too.
    public var gather: TimeInterval = 0.4
    /// Further tries after an automatic reconnect drops again before it got connected.
    public var retries: [TimeInterval] = [5, 15, 30]

    public init() {}

    public enum Decision: Equatable, Sendable {
        case reconnect(after: TimeInterval)
        /// The network is down: the next network event does it.
        case whenNetworkReturns
        /// Not about the network (a server restart): the reconnect bar, as always.
        case leave
    }

    /// A connection dropped at `now`. `attempts`: automatic tries since this tab was last
    /// connected (0: it was connected, this is a new drop).
    public func onDrop(now: Date, lastEvent: Date?, networkUp: Bool, attempts: Int) -> Decision {
        if attempts > 0 {
            guard attempts <= retries.count else { return .leave }
            return networkUp ? .reconnect(after: retries[attempts - 1]) : .whenNetworkReturns
        }
        if !networkUp { return .whenNetworkReturns }
        if let e = lastEvent, now >= e, now.timeIntervalSince(e) <= window {
            return .reconnect(after: max(0, settle - now.timeIntervalSince(e)))
        }
        return .leave
    }
}
