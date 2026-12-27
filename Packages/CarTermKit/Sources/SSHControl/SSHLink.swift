import Foundation

/// An `ssh://[user@]host[:port]` link (technical-design.md §13 与系统配合). A web page or a
/// program may have written it: a host, a user and a port are taken from it, and nothing ssh
/// could read as an option or run as a command.
public enum SSHLink {
    /// nil for anything else, also a repository's address (`ssh://git@host/path.git`).
    public static func parse(_ s: String) -> SavedHost? {
        guard let c = URLComponents(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme?.lowercased() == "ssh",
              let host = c.host, !host.isEmpty, c.path.isEmpty || c.path == "/" else { return nil }
        // The draft allows `user;fingerprint=…`. A password in it is nobody's business.
        let h = SavedHost(hostName: host, user: c.user.map { String($0.prefix { $0 != ";" }) }, port: c.port).normalized
        return (try? h.validate()) == nil ? nil : h
    }

    /// The name of the user's own connection the link means, if there is one.
    public static func known(_ h: SavedHost, saved: [SavedHost], aliases: [String]) -> String? {
        if h.user == nil, h.port == nil, saved.contains(where: { $0.name == h.hostName }) || aliases.contains(h.hostName) { return h.hostName }
        return saved.first {
            $0.hostName.caseInsensitiveCompare(h.hostName) == .orderedSame && (h.user == nil || $0.user == h.user) && ($0.port ?? 22) == (h.port ?? 22)
        }?.name
    }
}
