import Foundation

/// Another computer of the user's tailnet that could have carTerm's page (technical-design.md
/// §23.13).
public struct TailnetPeer: Equatable, Sendable {
    /// `desk-pc.tail1234.ts.net`.
    public let name: String
    /// `windows` or `linux`: a Mac's service only has that Mac.
    public let system: String
    public var systemName: String { system == "windows" ? "Windows" : "Linux" }

    /// Of `tailscale status --json`: those that are there now, the user's own first. Not more than
    /// can be asked in a moment: a company's tailnet has hundreds.
    public static func all(_ json: String, atMost: Int = 40) -> [TailnetPeer] {
        struct Status: Decodable {
            struct Node: Decodable { var DNSName: String?, OS: String?, Online: Bool?, UserID: Int64? }
            var `Self`: Node?, Peer: [String: Node]?
        }
        guard let s = try? JSONDecoder().decode(Status.self, from: Data(json.utf8)) else { return [] }
        let all = (s.Peer ?? [:]).values.compactMap { n -> (own: Bool, peer: TailnetPeer)? in
            guard n.Online == true, let os = n.OS?.lowercased(), ["windows", "linux"].contains(os), var name = n.DNSName?.lowercased(), !name.isEmpty else { return nil }
            if name.hasSuffix(".") { name.removeLast() }
            return (n.UserID == s.`Self`?.UserID, TailnetPeer(name: name, system: os))
        }
        return all.sorted { ($0.own ? 0 : 1, $0.peer.name) < ($1.own ? 0 : 1, $1.peer.name) }.prefix(atMost).map(\.peer)
    }
}
