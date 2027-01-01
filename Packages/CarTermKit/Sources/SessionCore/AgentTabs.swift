import Foundation

/// carTerm's tabs for a program that asks for them (technical-design.md §14.7, §24.2): the parts
/// that need no window.
public enum AgentTabs {
    /// What a tab is called to the program and, when it asks to type there, to the user:
    /// "host · title", without the spinner a program draws in its title and without a shell's
    /// `user@host:`.
    public static func name(host: String, title: String) -> String {
        // Tabs separate the columns of list_tabs; a program on a server writes its own title.
        var t = String(title.map { $0.isNewline || $0 == "\t" ? " " : $0 })
        t.unicodeScalars.removeAll { reorders($0) || isInvisible($0) }
        t = String(t.drop { !($0.isLetter || $0.isNumber || "~/([<$#.".contains($0)) })
        if let r = t.range(of: #"^[\w.-]+@[\w.-]+:\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        t = t.trimmingCharacters(in: .whitespaces)
        if t.count > 60 { t = t.contains("/") && !t.contains(" ") ? "…" + t.suffix(59) : t.prefix(59) + "…" }
        return t.isEmpty || t == host ? host : "\(host) · \(t)"
    }

    private static func reorders(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C: true
        default: false
        }
    }

    private static func isInvisible(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x200B, 0x2060...0x2064, 0xFEFF, 0xE0000...0xE007F: true
        default: false
        }
    }

    /// The last `lines` lines (trailing blank ones off) within `bytes`, with a note about what
    /// was left out.
    public static func tail(_ text: String, lines: Int, bytes: Int = 48 * 1024) -> String {
        var all = text.split(separator: "\n", omittingEmptySubsequences: false).map { l -> Substring in
            var l = l
            while let c = l.last, c.isWhitespace { l.removeLast() }
            return l
        }
        while all.last?.isEmpty == true { all.removeLast() }
        var kept = all.suffix(max(1, lines))
        while kept.first?.isEmpty == true { kept = kept.dropFirst() }
        var out = kept.joined(separator: "\n")
        let d = Data(out.utf8)
        if d.count > bytes {
            // From a line break, so no character is cut in two.
            let end = d.suffix(bytes)
            let from = end.firstIndex(of: 0x0A).map { end.index(after: $0) } ?? end.startIndex
            out = "… [\(from - d.startIndex) bytes omitted] …\n" + String(decoding: end[from...], as: UTF8.self)
        }
        return out
    }

    /// Where `ssh …` goes: the destination of a command line, without `user@` (nil: not ssh).
    public static func sshDestination(_ args: [String]) -> String? {
        guard let first = args.first, (first as NSString).lastPathComponent == "ssh" else { return nil }
        var i = 1
        while i < args.count {
            let a = args[i]
            if a == "--" { i += 1; break }
            guard a.hasPrefix("-"), a.count > 1 else { break }
            // `-p 22` takes the next word; `-p22` and `-tt` do not. The first letter that
            // takes a value ends the cluster.
            let letters = Array(a.dropFirst())
            let at = letters.firstIndex { "BbcDEeFIiJLlmOoPpQRSWw".contains($0) }
            i += at == letters.count - 1 ? 2 : 1
        }
        guard i < args.count else { return nil }
        var d = Substring(args[i])
        let url = d.hasPrefix("ssh://")
        if url { d = d.dropFirst(6) }
        if let at = d.lastIndex(of: "@") { d = d[d.index(after: at)...] }
        if url, let end = d.firstIndex(where: { $0 == ":" || $0 == "/" }) { d = d[..<end] }
        return d.isEmpty ? nil : String(d)
    }

    /// Whether a terminal's last line is a prompt waiting for the user: a password, a
    /// passphrase, a one-time code, or ssh asking whether to trust a host key (§14: the tab
    /// an agent's connection is made in then comes forward).
    public static func waitsForInput(_ line: String) -> Bool {
        let l = line.trimmingCharacters(in: .whitespaces).lowercased()
        guard let end = l.last, ":?)]".contains(end) else { return false }
        return l.range(of: #"\b(password|passphrase|passcode|verification code|one-time|otp|pin|token|yes/no)\b"#,
                       options: .regularExpression) != nil
    }

    /// `~/x` → home + `/x`; relative paths are taken from home too. On Windows as its programs
    /// and Git's bash write them.
    public static func absolute(_ path: String, home: String?) -> String {
        let h = home ?? "/", path = TerminalLink.isWindows(home) ? TerminalLink.ofWindows(path) : path
        if path == "~" { return h }
        if path.hasPrefix("~/") { return (h as NSString).appendingPathComponent(String(path.dropFirst(2))) }
        if path.hasPrefix("/") { return path }
        return (h as NSString).appendingPathComponent(path)
    }
}
