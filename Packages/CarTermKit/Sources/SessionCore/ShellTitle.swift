import Foundation

/// The title many shells give an idle terminal, `user@host:~/folder` (oh-my-zsh's own does
/// on every prompt). On this Mac it says the same of every tab until the end, which a tab has
/// no room for (technical-design.md §13 界面外观收拾 ⑦).
public enum ShellTitle {
    /// The title is only that this user is on this computer, in some folder.
    public static func isOnlyPlace(_ title: String, user: String = NSUserName(), host: String = thisHost) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, t.hasPrefix(user + "@") else { return false }
        let rest = t.dropFirst(user.count + 1)
        guard let colon = rest.firstIndex(of: ":") else { return false }
        guard short(rest[..<colon]).caseInsensitiveCompare(short(host[...])) == .orderedSame else { return false }
        let path = rest[rest.index(after: colon)...].drop { $0 == " " }
        return path.isEmpty || path.hasPrefix("~") || path.hasPrefix("/")
    }

    /// Shells write the name up to its first dot, or all of it.
    private static func short(_ h: Substring) -> String { String(h.prefix { $0 != "." }) }

    public static let thisHost: String = {
        var b = [CChar](repeating: 0, count: 256)
        guard gethostname(&b, b.count - 1) == 0 else { return "" }
        return String(decoding: b.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }()
}
