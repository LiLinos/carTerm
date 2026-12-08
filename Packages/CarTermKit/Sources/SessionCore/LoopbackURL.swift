import Foundation

/// A URL on the server's own loopback, as a dev server prints it (technical-design.md §5.7
/// ⌘ 点击服务器上的本机网址): opened through a forward to this Mac.
public enum LoopbackURL {
    static let schemes: Set<String> = ["http", "https", "ws", "wss"]

    /// The server port `s` points at when its host is the server itself; nil otherwise.
    public static func remotePort(_ s: String) -> Int? {
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), schemes.contains(scheme),
              let raw = c.host?.lowercased() else { return nil }
        let host = raw.hasPrefix("[") && raw.hasSuffix("]") ? String(raw.dropFirst().dropLast()) : raw
        guard host == "localhost" || host.hasPrefix("127.") || host == "0.0.0.0" || host == "::1" || host == "::" else { return nil }
        if let p = c.port { return (1...65535).contains(p) ? p : nil }
        return scheme == "https" || scheme == "wss" ? 443 : 80
    }

    /// The same URL through this Mac's `localPort`: path, query and fragment unchanged.
    public static func throughLocal(_ s: String, port localPort: Int) -> URL? {
        guard var c = URLComponents(string: s) else { return nil }
        c.host = "localhost"
        c.port = localPort
        return c.url
    }
}
