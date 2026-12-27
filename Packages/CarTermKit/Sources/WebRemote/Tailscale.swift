import Foundation

/// What the `tailscale` command says (technical-design.md §21.5).
public enum Tailscale {
    /// Where the apps and Homebrew put it.
    public static let places = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]

    public struct Status: Equatable, Sendable {
        public var isConnected: Bool
        /// This Mac's name in the tailnet, without the final dot.
        public var name: String?
        public var hasCertificates: Bool
    }

    /// Of `tailscale status --json`.
    public static func status(_ json: Data) -> Status? {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let state = o["BackendState"] as? String else { return nil }
        let name = ((o["Self"] as? [String: Any])?["DNSName"] as? String).map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        return Status(isConnected: state == "Running", name: name?.isEmpty == false ? name : nil, hasCertificates: (o["CertDomains"] as? [String])?.isEmpty == false)
    }

    /// The first of our ports that nothing is served on yet, of `tailscale serve status --json`.
    public static func freePort(_ json: Data) -> Int? {
        let o = (try? JSONSerialization.jsonObject(with: json) as? [String: Any]) ?? [:]
        let all = [o] + ((o["Foreground"] as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? [])
        let used = Set(all.flatMap { ($0["TCP"] as? [String: Any])?.keys.map { $0 } ?? [] })
        return [443, 8443, 10443].first { !used.contains(String($0)) }
    }

    /// `serve` in the foreground, for as long as standard input stays open: when carTerm is
    /// gone, however it went, so is the way to it. $0: tailscale, $1: its port, $2: ours.
    public static let serve = """
    exec 3<&0
    "$0" serve --https="$1" "$2" 2>&1 & p=$!
    ( read -r _ <&3; kill $p ) 2>/dev/null & r=$!
    wait $p; s=$?
    kill $r 2>/dev/null
    exit $s
    """

    public enum Outcome: Equatable, Sendable {
        case ready
        /// The user has to allow it once, on this page of Tailscale's.
        case toAllow(URL)
    }
    /// From what `serve` has printed so far.
    public static func outcome(_ output: String) -> Outcome? {
        if output.contains("Available within your tailnet") || output.contains("|--") { return .ready }
        guard output.contains("not enabled") else { return nil }
        for word in output.split(whereSeparator: \.isWhitespace) where word.hasPrefix("https://login.tailscale.com/") { return URL(string: String(word)).map { .toAllow($0) } }
        return nil
    }
}
