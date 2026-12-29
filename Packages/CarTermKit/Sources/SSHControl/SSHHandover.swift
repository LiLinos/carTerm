import Foundation

/// How another machine gets to one of the user's (technical-design.md §23.11): a part of the
/// ssh config that carTerm writes there, from what `ssh -G` says here. No key and no password.
public struct SSHHandover: Equatable, Sendable {
    public var name: String
    public var host: String
    public var port: Int
    public var user: String?
    /// The name that its key is known by, whichever address is used.
    public var keyName: String
    /// In the order they are crossed, as plain addresses.
    public var jumps: [SSHProxy.Hop]
    /// What this Mac's own ssh is told to get to each of those.
    public var through: [[String]] = []
    /// For its terminals, as this Mac sets it.
    public var lang: String?

    /// `config`: what `ssh -G` says to these arguments; `hub`: the machine that is to go there,
    /// which needs no jump to itself. nil: only this Mac gets there.
    public static func make(_ target: SSHTarget, lang: String?, hub: SSHEffectiveConfig?, config: @Sendable ([String]) async -> SSHEffectiveConfig?) async -> SSHHandover? {
        guard !target.isContainer, !target.value.contains(where: { "*?!,\" \t".contains($0) }),
              // Not the address in use just now: the host's own.
              let c = await config(target.options + ["--", target.value]), let host = c.hostname, let way = await way(c, config, 0) else { return nil }
        let jumps = way.map(\.hop)
        let own = hub.map { h in jumps.lastIndex { $0.host == h.hostname && ($0.port ?? 22) == (h.port ?? 22) && $0.user == h.user } } ?? nil
        let left = own.map { Array(jumps[($0 + 1)...]) } ?? jumps
        // This Mac itself, a virtual machine on it perhaps.
        if own == nil, left.isEmpty, isLoopback(host) { return nil }
        if own == nil, let first = left.first, isLoopback(first.host) { return nil }
        return .init(name: target.value, host: host, port: c.port ?? 22, user: c.user, keyName: c.hostKeyAlias ?? HostRoute.knownHostsName(host: host, port: c.port), jumps: left, through: way.suffix(left.count).map(\.mine), lang: lang)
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

    static func isLoopback(_ host: String) -> Bool { host == "localhost" || host == "::1" || host.hasPrefix("127.") }

    /// The names to look up in this Mac's `known_hosts`.
    public var keyNames: [String] { [keyName] + jumps.map { HostRoute.knownHostsName(host: $0.host, port: $0.port) } }

    /// The same machine at another of its addresses.
    public func at(_ a: HostAddress) -> SSHHandover {
        var h = self
        (h.host, h.port) = (a.host, a.port ?? port)
        return h
    }

    /// The whole file; `{}` stands for the folder that it is in.
    public static func config(_ all: [SSHHandover]) -> String {
        func quoted(_ s: String) -> String { s.contains(" ") ? "\"\(s)\"" : s }
        var out = "# Written by carTerm; changes here are lost.\n"
        for h in all {
            var lines = ["HostName \(h.host)", "Port \(h.port)", "HostKeyAlias \(h.keyName)"]
            if let u = h.user { lines.append("User \(quoted(u))") }
            if !h.jumps.isEmpty { lines.append("ProxyJump \(h.jumps.map(\.spec).joined(separator: ","))") }
            if let l = h.lang, !l.isEmpty { lines.append("SetEnv LANG=\(quoted(l))") }
            // Another address, another connection.
            let id = lines.joined(separator: "\n").utf8.reduce(into: UInt32(2_166_136_261)) { $0 = ($0 ^ UInt32($1)) &* 16_777_619 }
            lines.append("ControlPath \"{}/m-\(String(id, radix: 16))\"")
            out += "\nHost \(h.name)\n" + lines.map { "  \($0)\n" }.joined()
        }
        return out + """

            Host *
              IdentityFile "{}/key"
              IdentitiesOnly yes
              UserKnownHostsFile "{}/known_hosts"
              ControlMaster auto
              ControlPersist 60
              ServerAliveInterval 15
              ServerAliveCountMax 3
              SendEnv \(SSHCommandLine.sessionMarkerVariable) COLORTERM

            """
    }

    /// Lines of this Mac's `known_hosts` as `ssh-keygen -F` finds them.
    public static func known(_ found: String) -> [String] {
        found.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasPrefix("#") && $0.split(separator: " ").count >= 3 }
    }
}
