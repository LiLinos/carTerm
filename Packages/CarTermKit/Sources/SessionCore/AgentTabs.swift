import Foundation

/// Reading carTerm's tabs and typing into them for a program in a local terminal
/// (technical-design.md §14.7): the parts that need no window.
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

    /// Why this text cannot be typed (nil: it can). What the user confirms must be what is
    /// typed: one line, nothing that hides or reorders what is seen.
    public static func problem(text: String) -> String? {
        if text.count > 2000 { return "text is longer than 2000 characters" }
        for u in text.unicodeScalars {
            switch u.value {
            case 0x0A, 0x0D, 0x2028, 0x2029, 0x85: return "text must be one line; press Return with keys: [\"enter\"]"
            case 0..<0x20, 0x7F..<0xA0: return "text has control characters; use keys for special keys"
            default:
                if reorders(u) { return "text has characters that change the order it is shown in" }
                if isInvisible(u) { return "text has invisible characters" }
            }
        }
        return nil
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

    /// "4 s", "12 min", "3 h", "2 d".
    public static func span(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h" }
        return "\(s / 86400) d"
    }

    /// A program whose MCP client asks the user before every call of a tool marked
    /// `anthropic/requiresUserInteraction` (`client`: "name/version" from its initialize).
    /// Everyone else is asked about in carTerm's window.
    public static func asksUser(client: String?) -> Bool {
        guard let client, client.hasPrefix("claude-code/") else { return false }
        // The oldest version checked to know the mark.
        let v = client.dropFirst("claude-code/".count).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for (have, need) in zip(v + [0, 0, 0], [2, 1, 339]) where have != need { return have > need }
        return true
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
}
