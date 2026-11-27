import Foundation

/// One port forwarding on a host's master (technical-design.md §5.7).
public struct PortForward: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// -L: a port on this Mac reaches `host:hostPort` as seen from the server.
        case local
        /// -R: a port on the server reaches `host:hostPort` as seen from this Mac.
        case remote
        /// -D: a SOCKS proxy on this Mac that connects from the server.
        case dynamic
    }

    public var kind: Kind
    /// The listening port: on this Mac for local/dynamic, on the server for remote.
    public var listenPort: Int
    /// Destination (local/remote only).
    public var host: String
    public var hostPort: Int

    public init(kind: Kind, listenPort: Int, host: String = "localhost", hostPort: Int = 0) {
        self.kind = kind
        self.listenPort = listenPort
        self.host = host
        self.hostPort = hostPort
    }

    public static func local(_ port: Int, to host: String = "localhost", _ hostPort: Int) -> PortForward {
        PortForward(kind: .local, listenPort: port, host: host, hostPort: hostPort)
    }

    /// ssh's option letter.
    public var flag: String {
        switch kind {
        case .local: "-L"
        case .remote: "-R"
        case .dynamic: "-D"
        }
    }

    /// The option's argument. Listening sides bind to loopback only.
    public var spec: String {
        let dest = "\(Self.bracketed(host)):\(hostPort)"
        switch kind {
        case .local: return "127.0.0.1:\(listenPort):\(dest)"
        case .remote: return "\(listenPort):\(dest)"
        case .dynamic: return "127.0.0.1:\(listenPort)"
        }
    }

    /// Ports in 1…65535, a plain host name or address for local/remote.
    public var isValid: Bool {
        let portOK = (1...65535).contains(listenPort)
        if kind == .dynamic { return portOK }
        let hostOK = !host.isEmpty && host.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || ".-_:%".unicodeScalars.contains($0)
        } && host.unicodeScalars.allSatisfy(\.isASCII)
        return portOK && hostOK && (1...65535).contains(hostPort)
    }

    /// "本机 8080 → localhost:3000" style summary.
    public var summary: String {
        switch kind {
        case .local: L("本机 \(listenPort) → \(host):\(hostPort)")
        case .remote: L("服务器 \(listenPort) → 本机 \(host):\(hostPort)")
        case .dynamic: L("本机 \(listenPort) SOCKS 代理")
        }
    }

    /// IPv6 literals need brackets inside a forwarding spec.
    static func bracketed(_ h: String) -> String {
        h.contains(":") && !h.hasPrefix("[") ? "[\(h)]" : h
    }
}

extension SSHCommandLine {
    public enum ForwardOperation: String, Sendable {
        case forward, cancel
    }

    /// `ssh -S <cp> -O forward|cancel -L … -- <alias>`: adds or removes a forwarding on the
    /// running master; never opens a connection of its own.
    public static func forwardArguments(_ target: SSHTarget, controlPath: String,
                                        _ op: ForwardOperation, _ f: PortForward) -> [String] {
        controlPathOption(controlPath) + ["-O", op.rawValue, f.flag, f.spec] + target.destination
    }
}
