import Foundation
import SSHControl

/// What was typed into the port page's field, when it names a port or a forwarding
/// (technical-design.md §5.7).
public enum TypedForward: Equatable, Sendable {
    /// `3000`, `db:5432`: a port as the server reaches it; the port on this Mac is carTerm's to choose.
    case port(host: String, Int)
    /// `8080:3000`, `8080:db:5432`, `-R 9000:localhost:3000`, `-D 1080`.
    case exact(PortForward)

    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("-") {
            guard let f = PortForward(text: t) else { return nil }
            self = .exact(f)
            return
        }
        if let f = PortForward(text: "-L " + t) { self = .exact(f); return }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, let port = Self.number(last) else { return nil }
        switch parts.count {
        case 1:
            self = .port(host: "localhost", port)
        case 2:
            if let here = Self.number(parts[0]) { self = .exact(.local(here, port)); return }
            guard PortForward.local(1, to: parts[0], port).isValid, Int(parts[0]) == nil else { return nil }
            self = .port(host: parts[0], port)
        default:
            return nil
        }
    }

    /// Digits only: `Int` also takes "+80".
    private static func number(_ s: String) -> Int? {
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(s), (1...65535).contains(n) else { return nil }
        return n
    }
}

/// A line of the port page: a forwarding, a port the server listens on, or both at once.
public struct PortRow: Equatable, Sendable {
    /// Saved forwarding, with its state.
    public var item: PortForwards.Item?
    /// The server's program at the other end, as far as it is known.
    public var listener: RemoteListener?
    /// Typed and not in the list: what Return would set up.
    public var proposal: PortForward?
    /// The system's own, or nobody knows whose: shown last, and dimmer.
    public var isBackground = false

    public init(item: PortForwards.Item? = nil, listener: RemoteListener? = nil, proposal: PortForward? = nil, isBackground: Bool = false) {
        self.item = item; self.listener = listener; self.proposal = proposal; self.isBackground = isBackground
    }

    /// What it leads to, as the server sees it (nil: -R and -D).
    public struct Destination: Hashable, Sendable {
        public var host: String
        public var port: Int
        init(_ host: String, _ port: Int) {
            self.host = ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) ? "localhost" : host.lowercased()
            self.port = port
        }
    }

    public var destination: Destination? {
        if let f = item?.forward ?? proposal { return Self.destination(f) }
        return listener.map { Destination($0.forwardHost, $0.port) }
    }

    static func destination(_ f: PortForward) -> Destination? {
        f.kind == .local ? Destination(f.host, f.hostPort) : nil
    }

    /// Services every server runs: rarely what someone came for.
    static let systemServices: Set<String> = [
        "sshd", "sshd-session", "systemd", "systemd-resolve", "systemd-resolved", "rpcbind", "cupsd", "launchd", "chronyd",
        "dnsmasq", "avahi-daemon", "rpc.statd", "rpc.mountd", "tailscaled", "ControlCenter", "rapportd",
    ]

    /// The lines for `items` (in their order) and `listeners`, narrowed by `query`. `suggest`
    /// chooses the port on this Mac for one that is not forwarded yet.
    public static func rows(items: [PortForwards.Item], listeners: [RemoteListener], query: String = "",
                            suggest: (RemoteListener) -> PortForward) -> [PortRow] {
        var byDestination: [Destination: RemoteListener] = [:]
        var order: [Destination] = []
        for l in listeners {
            let d = Destination(l.forwardHost, l.port)
            if let known = byDestination[d] {
                if known.process == nil, l.process != nil { byDestination[d]?.process = l.process }
            } else {
                byDestination[d] = l
                order.append(d)
            }
        }
        let forwarded = items.map { PortRow(item: $0, listener: destination($0.forward).flatMap { byDestination[$0] }) }
        // Without a single name (no `ss`, §5.7) having none says nothing about a port.
        let namesKnown = listeners.contains { $0.process != nil }
        let taken = Set(forwarded.compactMap(\.destination))
        let rest = order.filter { !taken.contains($0) }.compactMap { byDestination[$0] }.map { l in
            PortRow(listener: l, isBackground: l.process.map(systemServices.contains) ?? namesKnown)
        }
        let all = forwarded + rest.filter { !$0.isBackground } + rest.filter(\.isBackground)

        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        let found = all.filter { $0.matches(q) }
        switch TypedForward(q) {
        case nil:
            return found
        case .port(let host, let port):
            // The very port first; 80 is not a way to write 8080.
            let d = Destination(host, port)
            let same = all.filter { $0.destination == d }
            let first = same.isEmpty ? [PortRow(proposal: suggest(RemoteListener(address: host == "localhost" ? "127.0.0.1" : host, port: port)))] : same
            return first + found.filter { $0.destination != d }
        case .exact(let f):
            if let there = all.first(where: { $0.item?.forward == f }) { return [there] + found.filter { $0 != there } }
            return [PortRow(proposal: f)] + found
        }
    }

    func matches(_ q: String) -> Bool {
        var words: [String] = []
        if let l = listener { words += [String(l.port), l.process ?? "", l.address] }
        if let f = item?.forward { words += [String(f.listenPort), f.text, f.kind == .dynamic ? "socks" : "\(f.host):\(f.hostPort)"] }
        return words.contains { $0.localizedCaseInsensitiveContains(q) }
    }
}
