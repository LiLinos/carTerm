import Foundation

/// A connection created in carTerm instead of ~/.ssh/config (technical-design.md §5.10).
/// carTerm stores these itself; ssh gets the parameters as `-o` options before `--`. Or a machine
/// without ssh (§23.13): `hostName` is the address of its page then, and nothing else counts.
public struct SavedHost: Codable, Equatable, Sendable {
    /// What the session list shows and settings are keyed by; also ssh's destination.
    public var name: String
    public var hostName: String
    public var user: String?
    public var port: Int?
    public var identityFile: String?
    public var proxyJump: String?
    /// HTTP / SOCKS proxy or ProxyCommand; with `proxyJump`, it reaches the first jump host.
    public var proxy: SSHProxy?
    /// Which service it is that has that page, whatever its address comes to be (§23.14).
    public var service: String?

    public init(name: String = "", hostName: String, user: String? = nil, port: Int? = nil,
                identityFile: String? = nil, proxyJump: String? = nil, proxy: SSHProxy? = nil, service: String? = nil) {
        self.name = name
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFile = identityFile
        self.proxyJump = proxyJump
        self.proxy = proxy
        self.service = service
    }

    /// Without ssh.
    public var page: ServicePage? { hostName.contains("://") ? ServicePage(hostName) : nil }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case missingHost
        case badHost
        case badUser
        case badPort
        case badIdentityFile
        case badProxyJump
        case badProxy
        case badProxyCommand
        case jumpLoop
        case badName

        public var description: String {
            switch self {
            case .missingHost: L("请填写地址。")
            case .badHost: L("地址只能包含字母、数字和 . - : [ ] %。")
            case .badUser: L("用户名不能包含空白、引号或 @ 以外的特殊符号。")
            case .badPort: L("端口应为 1–65535。")
            case .badIdentityFile: L("私钥路径不能包含换行或双引号。")
            case .badProxyJump: L("跳板机格式应为 [user@]host[:port]，多个用逗号分隔。")
            case .badProxy: L("代理地址格式应为 host:port，例如 127.0.0.1:7890。")
            case .badProxyCommand: L("代理命令不能为空，也不能包含换行。")
            case .jumpLoop: L("跳板机里不能出现这个连接本身，也不能互相引用成环。")
            case .badName: L("名称只能包含字母、数字和 . _ - @ : % +，且不能以 - 开头。")
            }
        }
    }

    /// Empty optional fields become nil; whitespace is trimmed.
    public var normalized: SavedHost {
        func clean(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        var h = self
        h.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        h.hostName = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        h.user = clean(user)
        h.identityFile = clean(identityFile)
        h.proxyJump = clean(proxyJump)
        if let p = proxy {
            let v = p.value.trimmingCharacters(in: .whitespacesAndNewlines)
            h.proxy = v.isEmpty ? nil : SSHProxy(p.kind, v)
        }
        if let page = h.page { h = SavedHost(name: h.name, hostName: page.address, service: service) }
        if h.name.isEmpty { h.name = h.defaultName }
        return h
    }

    /// `user@host`, with `:port` when it is not 22.
    public var defaultName: String {
        if let page { return page.name }
        var s = user.map { "\($0)@" } ?? ""
        s += hostName.contains(":") && !hostName.hasPrefix("[") ? "[\(hostName)]" : hostName
        if let port, port != 22 { s += ":\(port)" }
        return s
    }

    /// `validate()`, plus jump hosts that name other saved connections (§5.10).
    public func validate(savedHosts: [SavedHost]) throws(Problem) {
        try validate()
        _ = try route(in: Self.byName(savedHosts, with: self), visited: [name])
    }

    public func validate() throws(Problem) {
        guard !hostName.isEmpty else { throw .missingHost }
        guard page != nil || Self.matches(hostName, extra: ".-:[]%_") else { throw .badHost }
        if let user, !Self.matches(user, extra: ".-_$") { throw .badUser }
        if let port, !(1...65535).contains(port) { throw .badPort }
        if let identityFile, identityFile.contains(where: { $0 == "\"" || $0.isNewline }) { throw .badIdentityFile }
        if let proxyJump, !Self.matches(proxyJump, extra: ".-_:[]%@,+") { throw .badProxyJump }
        if let proxyJump, SSHProxy.hops(proxyJump) == nil { throw .badProxyJump }
        do { try proxy?.validate() } catch { throw error == .badAddress ? .badProxy : .badProxyCommand }
        guard (try? SSHTarget(name)) != nil else { throw .badName }
    }

    private static func matches(_ s: String, extra: String) -> Bool {
        !s.isEmpty && s.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || extra.contains($0) }
    }

    /// `IdentityFile` value: quoted when it has spaces.
    static func quotedPath(_ path: String) -> String {
        path.contains(" ") ? "\"\(path)\"" : path
    }

    /// `-o` options carrying the connection parameters, with jump hosts that name other
    /// connections in `savedHosts` resolved. Assumes `validate(savedHosts:)` passed.
    public func sshOptions(savedHosts: [SavedHost] = []) -> [String] {
        var o = ["-o", "HostName=\(hostName.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))"]
        if let user { o += ["-o", "User=\(user)"] }
        if let port { o += ["-o", "Port=\(port)"] }
        if let identityFile { o += ["-o", "IdentityFile=\(Self.quotedPath(identityFile))", "-o", "IdentitiesOnly=yes"] }
        // ProxyCommand and ProxyJump exclude each other in ssh, and ProxyJump's own ssh would
        // get neither this -o nor carTerm's connections: with a proxy or such a jump host,
        // carTerm builds the whole route as one ProxyCommand (§5.10).
        let r = try? route(in: Self.byName(savedHosts, with: self), visited: [name])
        if let r, r.proxy != nil || r.viaSaved, let cmd = SSHProxy.chain(proxy: r.proxy, jumps: r.hops) {
            o += ["-o", "ProxyCommand=\(cmd)"]
        } else if let proxy {
            o += ["-o", "ProxyCommand=\(proxy.proxyCommand(jumps: proxyJump.flatMap(SSHProxy.hops) ?? []))"]
        } else if let proxyJump {
            o += ["-o", "ProxyJump=\(proxyJump)"]
        }
        return o
    }

    public func target(savedHosts: [SavedHost] = []) throws -> SSHTarget {
        try validate(savedHosts: savedHosts)
        if let page { return try SSHTarget(name, page: page) }
        return try SSHTarget(name, options: sshOptions(savedHosts: savedHosts))
    }

    // MARK: Jump hosts that are connections saved in carTerm (§5.10)

    /// Saved connections by name, this one (possibly edited) included.
    static func byName(_ hosts: [SavedHost], with me: SavedHost) -> [String: SavedHost] {
        var d: [String: SavedHost] = [:]
        for h in hosts where d[h.name] == nil && h.page == nil { d[h.name] = h }
        d[me.name] = me
        return d
    }

    /// This connection as a jump host.
    var asHop: SSHProxy.Hop {
        SSHProxy.Hop(user: user, host: hostName.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
                     port: port, identityFile: identityFile)
    }

    /// One entry of the jump list: a saved connection by its whole name, or by its host part
    /// (`user@` / `:port` written there win), else the plain jump host.
    static func resolveHop(_ entry: String, in saved: [String: SavedHost]) -> (hop: SSHProxy.Hop, saved: SavedHost?)? {
        if let s = saved[entry] { return (s.asHop, s) }
        guard let parsed = SSHProxy.hops(entry), parsed.count == 1 else { return nil }
        let h = parsed[0]
        guard let s = saved[h.host] else { return (h, nil) }
        var hop = s.asHop
        if let u = h.user { hop.user = u }
        if let p = h.port { hop.port = p }
        return (hop, s)
    }

    /// The proxy and the jump hosts in the order they are crossed. A first jump host that is a
    /// saved connection lends its own route when this one has no proxy.
    func route(in saved: [String: SavedHost], visited: Set<String>) throws(Problem)
        -> (proxy: SSHProxy?, hops: [SSHProxy.Hop], viaSaved: Bool) {
        guard let proxyJump else { return (proxy, [], false) }
        var hops: [SSHProxy.Hop] = [], viaSaved = false, first: SavedHost?
        for (i, entry) in proxyJump.split(separator: ",", omittingEmptySubsequences: false).enumerated() {
            guard let r = Self.resolveHop(String(entry), in: saved) else { throw .badProxyJump }
            if let s = r.saved {
                if visited.contains(s.name) { throw .jumpLoop }
                viaSaved = true
                if i == 0 { first = s }
            }
            hops.append(r.hop)
        }
        if proxy == nil, let first, first.proxy != nil || first.proxyJump != nil {
            let lent = try first.route(in: saved, visited: visited.union([first.name]))
            return (lent.proxy, lent.hops + hops, true)
        }
        return (proxy, hops, viaSaved)
    }

    /// The jump list with references to `old` renamed to `new` (whole-name entries only).
    public func renamingJump(from old: String, to new: String) -> SavedHost {
        guard let proxyJump, old != new else { return self }
        var h = self
        h.proxyJump = proxyJump.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0 == old ? new : String($0) }.joined(separator: ",")
        return h
    }
}

/// Reads what people paste: `user@host`, `user@host:port`, `ssh://user@host:port`, or a
/// whole `ssh …` command line (only -p, -l, -i, -J, -o ProxyCommand and the destination matter).
public enum QuickConnect {
    public static func parse(_ input: String) -> SavedHost? {
        var words = split(input.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !words.isEmpty else { return nil }
        // The address of a page (§23.13), whatever follows it.
        if words[0].contains("://"), let p = ServicePage(words[0]) { return SavedHost(hostName: p.address) }
        if (words[0] as NSString).lastPathComponent == "ssh" { words.removeFirst() }

        var port: Int?, user: String?, identity: String?, jump: String?, proxy: SSHProxy?
        var destination: String?
        // ssh options that take an argument; the others are flags.
        let withArgument = Set("BbcDEeFIiJLlmOoPpQRSWw")
        var i = 0
        while i < words.count, destination == nil {
            let w = words[i]
            if w == "--" { i += 1; if i < words.count { destination = words[i] }; break }
            if w.hasPrefix("-"), w.count >= 2 {
                let flag = w[w.index(after: w.startIndex)]
                if withArgument.contains(flag) {
                    let attached = String(w.dropFirst(2))
                    let value: String
                    if !attached.isEmpty { value = attached } else if i + 1 < words.count { i += 1; value = words[i] } else { return nil }
                    switch flag {
                    case "p": guard let p = Int(value) else { return nil }; port = p
                    case "l": user = value
                    case "i": identity = value
                    case "J": jump = value
                    case "o": applyOption(value, port: &port, user: &user, identity: &identity, jump: &jump, proxy: &proxy)
                    default: break
                    }
                }
                i += 1
                continue
            }
            destination = w
        }
        guard let destination, var host = parseDestination(destination, port: &port, user: &user) else { return nil }
        if host.isEmpty { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return SavedHost(hostName: host, user: user, port: port, identityFile: identity, proxyJump: jump, proxy: proxy)
    }

    /// `-o Key=Value` / `-o "Key Value"` for the few keys the dialog has fields for.
    private static func applyOption(_ o: String, port: inout Int?, user: inout String?,
                                    identity: inout String?, jump: inout String?, proxy: inout SSHProxy?) {
        let parts = o.split(maxSplits: 1, whereSeparator: { $0 == "=" || $0 == " " }).map(String.init)
        guard parts.count == 2 else { return }
        switch parts[0].lowercased() {
        case "port": port = Int(parts[1]) ?? port
        case "user": user = parts[1]
        case "identityfile": identity = parts[1]
        case "proxyjump": jump = parts[1]
        case "proxycommand":
            let v = parts[1].trimmingCharacters(in: .whitespaces)
            guard v.lowercased() != "none", !v.isEmpty else { break }
            let r = SSHProxy.parse(v)
            if let p = r.proxy { proxy = p }
            if !r.jumps.isEmpty { jump = r.jumps.map(\.spec).joined(separator: ",") }
        default: break
        }
    }

    /// Host part of `[user@]host[:port]` or `ssh://[user@]host[:port]`; fills user and port.
    private static func parseDestination(_ d: String, port: inout Int?, user: inout String?) -> String? {
        var rest = Substring(d)
        let isURI = rest.hasPrefix("ssh://")
        if isURI { rest = rest.dropFirst(6); if rest.hasSuffix("/") { rest = rest.dropLast() } }
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        // [v6]:port, host:port; a bare IPv6 address (several colons) has no port.
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            let after = rest[rest.index(after: close)...]
            if after.hasPrefix(":") { guard let p = Int(after.dropFirst()) else { return nil }; port = p }
            else if !after.isEmpty { return nil }
            return String(rest[...close])
        }
        if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            guard let p = Int(rest[rest.index(after: colon)...]) else { return nil }
            port = p
            return String(rest[..<colon])
        }
        return String(rest)
    }

    /// Shell-style words: whitespace separates, single and double quotes group.
    static func split(_ s: String) -> [String] {
        var words: [String] = [], cur = "", quote: Character?, inWord = false
        var it = s.makeIterator()
        while let c = it.next() {
            if let q = quote {
                if c == q { quote = nil } else if c == "\\", q == "\"", let n = it.next() { cur.append(n) } else { cur.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c; inWord = true
            } else if c == "\\" {
                if let n = it.next() { cur.append(n); inWord = true }
            } else if c.isWhitespace {
                if inWord { words.append(cur); cur = ""; inWord = false }
            } else {
                cur.append(c); inWord = true
            }
        }
        if inWord { words.append(cur) }
        return words
    }
}
