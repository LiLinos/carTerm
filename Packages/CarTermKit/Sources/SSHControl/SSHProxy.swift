import Foundation

/// How a connection created in carTerm reaches a host it cannot connect to directly
/// (technical-design.md §5.10): an HTTP or SOCKS proxy through macOS's own `nc`, or a
/// ProxyCommand of the user's. With jump hosts, the proxy carries the connection to the
/// first one.
public struct SSHProxy: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case http, socks5, socks4, command
    }

    public var kind: Kind
    /// `host[:port]` of the proxy; for `.command`, the command itself (`%h` / `%p` are the
    /// host and port it must connect to).
    public var value: String

    public init(_ kind: Kind, _ value: String) {
        self.kind = kind
        self.value = value
    }

    public static let ncPath = "/usr/bin/nc"

    /// nc's `-X` argument.
    private var ncProtocol: String? {
        switch kind {
        case .http: "connect"
        case .socks5: "5"
        case .socks4: "4"
        case .command: nil
        }
    }

    /// For the session list: `SOCKS5 代理 127.0.0.1:7890`.
    public var summary: String {
        switch kind {
        case .http: L("HTTP 代理 \(value)")
        case .socks5: L("SOCKS5 代理 \(value)")
        case .socks4: L("SOCKS4 代理 \(value)")
        case .command: L("代理命令")
        }
    }

    public enum Problem: Error, Equatable {
        case badAddress, badCommand
    }

    public func validate() throws(Problem) {
        switch kind {
        case .command:
            let t = value.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || value.contains(where: \.isNewline) { throw .badCommand }
        default:
            guard Self.address(value) != nil else { throw .badAddress }
        }
    }

    /// `host`, `host:port`, `[v6]` or `[v6]:port`; host is letters, digits and `.-_`.
    static func address(_ s: String) -> (host: String, port: Int?)? {
        var host = Substring(s), port: Int?
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            host = s[s.index(after: s.startIndex)..<close]
            let after = s[s.index(after: close)...]
            guard host.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }), host.contains(":") else { return nil }
            if !after.isEmpty {
                guard after.hasPrefix(":"), let p = Int(after.dropFirst()) else { return nil }
                port = p
            }
        } else {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            host = parts[0]
            if parts.count == 2 { guard let p = Int(parts[1]) else { return nil }; port = p }
            guard host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }) else { return nil }
        }
        if host.isEmpty { return nil }
        if let port, !(1...65535).contains(port) { return nil }
        return (String(host), port)
    }

    /// The command that connects its stdin/stdout to `%h:%p`.
    public var command: String {
        guard let p = ncProtocol else { return value }
        return [Self.ncPath, "-X", p, "-x", value, "%h", "%p"].map(Self.word).joined(separator: " ")
    }

    // MARK: With jump hosts

    /// One jump host of a ProxyJump list; `identityFile` comes from a connection saved in
    /// carTerm (§5.10).
    public struct Hop: Equatable, Sendable {
        public var user: String?
        public var host: String
        public var port: Int?
        public var identityFile: String?

        public init(user: String? = nil, host: String, port: Int? = nil, identityFile: String? = nil) {
            self.user = user; self.host = host; self.port = port; self.identityFile = identityFile
        }

        /// ssh options for this hop, before `-W`.
        public var arguments: [String] {
            var a: [String] = []
            if let user { a += ["-l", user] }
            if let port { a += ["-p", String(port)] }
            if let identityFile { a += ["-o", "IdentityFile=\(SavedHost.quotedPath(identityFile))", "-o", "IdentitiesOnly=yes"] }
            return a
        }

        /// Back in ProxyJump syntax.
        public var spec: String {
            var s = user.map { "\($0)@" } ?? ""
            s += host.contains(":") ? "[\(host)]" : host
            if let port { s += ":\(port)" }
            return s
        }
    }

    /// `[user@]host[:port][,…]`; nil when an entry cannot be read.
    public static func hops(_ proxyJump: String) -> [Hop]? {
        var out: [Hop] = []
        for entry in proxyJump.split(separator: ",", omittingEmptySubsequences: false) {
            var rest = Substring(entry), user: String?
            if let at = rest.lastIndex(of: "@") {
                user = String(rest[..<at])
                rest = rest[rest.index(after: at)...]
            }
            var port: Int?, host: String
            if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                host = String(rest[rest.index(after: rest.startIndex)..<close])
                let after = rest[rest.index(after: close)...]
                if !after.isEmpty { guard after.hasPrefix(":"), let p = Int(after.dropFirst()) else { return nil }; port = p }
            } else {
                let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count <= 2 else { return nil }
                host = String(parts[0])
                if parts.count == 2 { guard let p = Int(parts[1]) else { return nil }; port = p }
            }
            if host.isEmpty || user == "" { return nil }
            out.append(Hop(user: user, host: host, port: port))
        }
        return out.isEmpty ? nil : out
    }

    /// The ProxyCommand for a connection that goes through this proxy to the first of
    /// `jumps`, then from jump host to jump host. ssh expands `%` tokens in a ProxyCommand
    /// before handing it to `$SHELL -c "exec …"`, so each level doubles the `%` of the one
    /// inside it and single-quotes it (technical-design.md §5.10).
    public func proxyCommand(jumps: [Hop], ssh: String = SSHCommandLine.sshPath) -> String {
        Self.chain(proxy: self, jumps: jumps, ssh: ssh) ?? command
    }

    /// The ProxyCommand for `proxy` (if any) followed by `jumps`; nil when both are empty.
    /// Without a proxy, the first jump host is reached directly.
    public static func chain(proxy: SSHProxy?, jumps: [Hop], ssh: String = SSHCommandLine.sshPath) -> String? {
        var cmd = proxy?.command
        for hop in jumps {
            var words = [ssh]
            if let inner = cmd { words += ["-o", "ProxyCommand=" + inner.replacingOccurrences(of: "%", with: "%%")] }
            words += hop.arguments + ["-W", "[%h]:%p", hop.host]
            cmd = words.map(Self.word).joined(separator: " ")
        }
        return cmd
    }

    /// Reads a ProxyCommand back: carTerm's own (nc and / or jump hosts) gives the proxy and
    /// the jumps; anything else is a `.command`.
    public static func parse(_ proxyCommand: String) -> (proxy: SSHProxy?, jumps: [Hop]) {
        let w = QuickConnect.split(proxyCommand)
        // ssh [-o ProxyCommand=<inner>] [-l user] [-p port] [-o IdentityFile=… -o IdentitiesOnly=yes] -W [%h]:%p host
        if w.count >= 4, (w[0] as NSString).lastPathComponent == "ssh",
           w[w.count - 3] == "-W", w[w.count - 2] == "[%h]:%p" {
            var hop = Hop(host: w[w.count - 1]), inner: String?, ok = true
            var i = 1
            let end = w.count - 3
            while i < end, ok {
                guard i + 1 < end else { ok = false; break }
                let (flag, value) = (w[i], w[i + 1])
                switch flag {
                case "-l": hop.user = value
                case "-p": if let p = Int(value) { hop.port = p } else { ok = false }
                case "-o" where value.hasPrefix("ProxyCommand=") && i == 1:
                    inner = String(value.dropFirst("ProxyCommand=".count)).replacingOccurrences(of: "%%", with: "%")
                case "-o" where value.hasPrefix("IdentityFile="):
                    var path = String(value.dropFirst("IdentityFile=".count))
                    if path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") { path = String(path.dropFirst().dropLast()) }
                    hop.identityFile = path
                case "-o" where value == "IdentitiesOnly=yes": break
                default: ok = false
                }
                i += 2
            }
            if ok {
                var r: (proxy: SSHProxy?, jumps: [Hop]) = inner.map(parse) ?? (nil, [])
                r.jumps.append(hop)
                return r
            }
        }
        // nc -X <protocol> -x <address> %h %p (either option order; no -X means SOCKS5)
        if let first = w.first, (first as NSString).lastPathComponent == "nc", w.suffix(2) == ["%h", "%p"] {
            var proto = "5", address: String?, ok = true
            var i = 1
            while i < w.count - 2 {
                if w[i] == "-X", i + 1 < w.count - 2 { proto = w[i + 1]; i += 2 }
                else if w[i] == "-x", i + 1 < w.count - 2 { address = w[i + 1]; i += 2 }
                else { ok = false; break }
            }
            let kind: Kind? = switch proto.lowercased() {
            case "connect": .http
            case "5": .socks5
            case "4": .socks4
            default: nil
            }
            if ok, let kind, let address, Self.address(address) != nil {
                return (SSHProxy(kind, address), [])
            }
        }
        return (SSHProxy(.command, proxyCommand), [])
    }

    /// The program a `.command` runs, when it is a bare name (looked up in PATH by the shell).
    public var bareCommandName: String? {
        guard kind == .command, let first = QuickConnect.split(value).first, !first.contains("/") else { return nil }
        return first
    }

    /// Shell word; `%` is plain for the shell, so tokens stay readable.
    static func word(_ s: String) -> String {
        let safe = !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-=:,+@%".contains($0)) }
        return safe ? s : SSHCommandLine.shellQuote(s)
    }
}
