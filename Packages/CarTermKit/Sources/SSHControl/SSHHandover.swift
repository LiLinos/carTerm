import Foundation

/// How another machine gets to one of the user's (technical-design.md §23.11), from what `ssh -G`
/// says here. No key and no password.
public struct SSHHandover: Equatable, Sendable {
    public var name: String
    public var host: String
    public var port: Int
    public var user: String?
    /// The name that its key is known by here.
    public var keyName: String
    /// In the order they are crossed, as plain addresses.
    public var jumps: [SSHProxy.Hop]
    /// What this Mac's own ssh is told to get to each of those.
    public var through: [[String]] = []

    /// `config`: what `ssh -G` says to these arguments; `hub`: the machine that is to go there,
    /// which needs no jump to itself. nil: only this Mac gets there.
    public static func make(_ target: SSHTarget, hub: SSHEffectiveConfig?, config: @Sendable ([String]) async -> SSHEffectiveConfig?) async -> SSHHandover? {
        guard !target.isContainer, !target.value.contains(where: { "*?!,\" \t".contains($0) }),
              // Not the address in use just now: the host's own.
              let c = await config(target.options + ["--", target.value]), let host = c.hostname, let way = await way(c, config, 0) else { return nil }
        let jumps = way.map(\.hop)
        let own = hub.map { h in jumps.lastIndex { $0.host == h.hostname && ($0.port ?? 22) == (h.port ?? 22) && $0.user == h.user } } ?? nil
        let left = own.map { Array(jumps[($0 + 1)...]) } ?? jumps
        // This Mac itself, a virtual machine on it perhaps.
        if own == nil, left.isEmpty, isLoopback(host) { return nil }
        if own == nil, let first = left.first, isLoopback(first.host) { return nil }
        return .init(name: target.value, host: host, port: c.port ?? 22, user: c.user, keyName: c.hostKeyAlias ?? HostRoute.knownHostsName(host: host, port: c.port), jumps: left, through: way.suffix(left.count).map(\.mine))
    }

    /// The jump hosts with what the user's config says of each; nil: there is a proxy.
    private static func way(_ c: SSHEffectiveConfig, _ config: @Sendable ([String]) async -> SSHEffectiveConfig?, _ depth: Int) async -> [(hop: SSHProxy.Hop, mine: [String])]? {
        var hops: [SSHProxy.Hop] = []
        if let j = c.proxyJump {
            guard let h = SSHProxy.hops(j) else { return nil }
            hops = h
        } else if let p = c.proxyCommand {
            let r = SSHProxy.parse(p)
            guard r.proxy == nil else { return nil }
            hops = r.jumps
        }
        var out: [(hop: SSHProxy.Hop, mine: [String])] = []
        for (i, h) in hops.enumerated() {
            let mine = h.arguments + ["--", h.host]
            guard depth < 8, let its = await config(mine), let host = its.hostname else { return nil }
            // Of the first its own way counts too; ssh gives the others theirs.
            if i == 0 {
                guard let before = await way(its, config, depth + 1) else { return nil }
                out += before
            }
            out.append((.init(user: its.user, host: host, port: its.port), mine))
        }
        return out
    }

    public static func isLoopback(_ host: String) -> Bool { host == "localhost" || host == "::1" || host.hasPrefix("127.") }

    /// The names to look up in this Mac's `known_hosts`, and what each is called there.
    public var keyNames: [String: String] {
        .init([(keyName, HostRoute.knownHostsName(host: host, port: port))] + jumps.map { let n = HostRoute.knownHostsName(host: $0.host, port: $0.port); return (n, n) }, uniquingKeysWith: { a, _ in a })
    }

    /// Lines of this Mac's `known_hosts` as `ssh-keygen -F` finds them, for the name `there`.
    public static func known(_ found: String, _ name: String, as there: String) -> [String] {
        found.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.compactMap { l in
            var f = l.split(separator: " ").map(String.init)
            guard f.count >= 3 else { return nil }
            guard name != there else { return String(l) }
            f[f[0].hasPrefix("@") ? 1 : 0] = there
            return f.joined(separator: " ")
        }
    }
}
