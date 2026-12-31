import Foundation

/// What people paste into a path bar (technical-design.md §6.4): the path inside the
/// quoting, escaping, URL or scp address it was copied with. `~`, relative paths, `.` and
/// `..` are left to `TerminalLink.resolve`, which knows the host's home and the directory.
public enum PathInput {
    /// `windows`: of such a machine, where `\` is no escape and `C:/a` no scp address.
    public static func clean(_ text: String, windows: Bool = false) -> String {
        var s = text.split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        if s.count >= 2, let q = s.first, q == "'" || q == "\"", s.last == q {
            s = String(s.dropFirst().dropLast())
        } else if s.contains("\\"), !windows {
            s = unescaped(s)
        }
        if s.lowercased().hasPrefix("file://") {
            if let u = URL(string: s), u.isFileURL, !u.path.isEmpty {
                s = u.path
            } else {
                // Unencoded spaces and the like: URL(string:) gives up.
                var rest = String(s.dropFirst("file://".count))
                if rest.lowercased().hasPrefix("localhost/") { rest.removeFirst("localhost".count) }
                s = rest.removingPercentEncoding ?? rest
            }
        }
        if windows, s.dropFirst().hasPrefix(":") { return s }
        if let p = scpPath(s) { s = p }
        return s
    }

    /// `\ ` → space, `\(` → `(`…: the shell's escaping, as zsh's completion writes it.
    static func unescaped(_ s: String) -> String {
        var out = "", escaping = false
        for c in s {
            if escaping { out.append(c); escaping = false }
            else if c == "\\" { escaping = true }
            else { out.append(c) }
        }
        if escaping { out.append("\\") }
        return out
    }

    /// The path of `[user@]host:/path` or `host:~/…`; nil for anything else. A bare
    /// `host:relative` stays as it is: it could be a file name with a colon.
    static func scpPath(_ s: String) -> String? {
        guard let i = s.firstIndex(of: ":") else { return nil }
        let prefix = s[..<i], rest = s[s.index(after: i)...]
        guard !prefix.isEmpty, !prefix.contains("/"), !prefix.contains(where: \.isWhitespace),
              rest.hasPrefix("/") || rest == "~" || rest.hasPrefix("~/") else { return nil }
        return String(rest)
    }
}
