import Foundation

/// One address a host can be reached at (technical-design.md §5.12): a name or an IP, and a
/// port when it is not the host's own.
public struct HostAddress: Hashable, Sendable, CustomStringConvertible {
    public var host: String
    public var port: Int?

    public init(host: String, port: Int? = nil) {
        self.host = host
        self.port = port
    }

    /// `host`, `host:port`, `[v6]` or `[v6]:port`, or a bare IPv6 address. Nil when it is not
    /// something ssh could take as a host name (or the port is not one).
    public init?(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.utf8.count <= 255 else { return nil }
        var host = s
        var port: Int?
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), let p = Int(rest.dropFirst()) else { return nil }
                port = p
            }
        } else if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") {
            host = String(s[..<colon])
            guard let p = Int(s[s.index(after: colon)...]) else { return nil }
            port = p
        }
        if let port, !(1...65535).contains(port) { return nil }
        guard !host.isEmpty, !host.hasPrefix("-"),
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:%".contains($0)) }) else { return nil }
        self.host = host
        self.port = port
    }

    public var description: String {
        let h = host.contains(":") ? "[\(host)]" : host
        return port.map { "\(h):\($0)" } ?? h
    }

    /// What the user typed into the settings: the addresses, and the words that are not.
    /// Spaces, commas (also the full-width one) and new lines separate them.
    public static func parseList(_ text: String) -> (addresses: [HostAddress], invalid: [String]) {
        var ok: [HostAddress] = [], bad: [String] = []
        for word in text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\u{FF0C}" || $0.isNewline }) {
            if let a = HostAddress(String(word)) { if !ok.contains(a) { ok.append(a) } } else { bad.append(String(word)) }
        }
        return (ok, bad)
    }
}

/// How this connection reaches a host with alternate addresses (§5.12): the address chosen
/// (nil: the host's own), the name its key is known under, and a connect timeout when the
/// addresses are tried one after another.
public struct HostRoute: Equatable, Sendable {
    public var address: HostAddress?
    public var hostKeyAlias: String?
    public var connectTimeout: Int?

    public init(address: HostAddress? = nil, hostKeyAlias: String? = nil, connectTimeout: Int? = nil) {
        self.address = address
        self.hostKeyAlias = hostKeyAlias
        self.connectTimeout = connectTimeout
    }

    /// Placed before `--` in every ssh command for the host.
    public var options: [String] {
        var o: [String] = []
        if let a = address {
            o += ["-o", "HostName=\(a.host)"]
            if let p = a.port { o += ["-o", "Port=\(p)"] }
        }
        if let k = hostKeyAlias { o += ["-o", "HostKeyAlias=\(k)"] }
        if let t = connectTimeout { o += ["-o", "ConnectTimeout=\(t)"] }
        return o
    }

    /// The name known_hosts has the host's own address under: `host`, or `[host]:port` off
    /// port 22, so an alternate address is checked against the same key.
    public static func knownHostsName(host: String, port: Int?) -> String {
        guard let port, port != 22 else { return host }
        return "[\(host)]:\(port)"
    }
}

/// The route each host's connection took, for every ssh command built for it (§5.12).
public enum HostRoutes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [SSHTarget: HostRoute] = [:]

    public static func route(for target: SSHTarget) -> HostRoute? { lock.withLock { table[target] } }
    public static var all: [SSHTarget: HostRoute] { lock.withLock { table } }

    /// A new route (nil: the host's own way): the master's socket is named anew.
    public static func set(_ route: HostRoute?, for target: SSHTarget) {
        let changed = lock.withLock { () -> Bool in
            let old = table[target]
            table[target] = route
            return old != route
        }
        if changed { MasterSocket.forget(target) }
    }

    static func options(for target: SSHTarget) -> [String] {
        guard target.container == nil else { return [] }
        return lock.withLock { table[target]?.options } ?? []
    }
}
