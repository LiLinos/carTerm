import Foundation

/// What ⌘-click on terminal text points at (technical-design.md §13 ⌘ 点击路径): a URL, or a
/// file path with an optional line and column, as compilers, linters, grep -n, tracebacks
/// and ls print them. Whether the path exists is for the caller to find out, on the host.
public enum TerminalLink: Equatable, Sendable {
    case url(String)
    /// `candidates`: the path as printed, then other readings (git's `a/`, `b/` dropped).
    case path(candidates: [String], line: Int?, column: Int?)

    public var isPath: Bool { if case .path = self { true } else { false } }

    /// The link at a cell of one terminal row. `column` counts cells: wide characters take two.
    public static func at(column: Int, in row: String) -> TerminalLink? {
        let chars = Array(row)
        guard let i = index(ofCell: column, in: chars), !chars[i].isWhitespace else { return nil }
        let text = String(chars)
        // A URL around the click wins (it may contain characters a path would stop at).
        let offset = chars[..<i].reduce(0) { $0 + $1.utf16.count }
        if let r = try? NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9+.\-]*://[^\s"'<>`]+"#) {
            for m in r.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
            where m.range.location <= offset && offset < m.range.location + m.range.length {
                let s = (text as NSString).substring(with: m.range)
                return .url(trimTrailing(s, ")].,;:!?'\"") )
            }
        }
        // The word around the click, between separators.
        var lo = i, hi = i
        while lo > 0, !isSeparator(chars[lo - 1]) { lo -= 1 }
        while hi < chars.count - 1, !isSeparator(chars[hi + 1]) { hi += 1 }
        guard !isSeparator(chars[i]) else { return nil }
        let word = String(chars[lo...hi])
        let after = String(chars[(hi + 1)...])
        return parse(word, after: after)
    }

    /// What a click may mean, best first; which of them exists is for the caller to find out.
    /// Besides the word clicked: the word joined with the rows it was wrapped from or onto
    /// (programs like Claude Code wrap lines themselves), the part of it without Chinese text
    /// stuck to it, and `reported`, what libghostty saw. A URL stands alone.
    public static func readings(rows: [String], index: Int, column: Int, columns: Int, reported: String? = nil) -> [TerminalLink] {
        guard rows.indices.contains(index) else { return [] }
        let first = at(column: column, in: rows[index])
        if case .url? = first { return [first!] }
        var out: [TerminalLink] = []
        func add(_ l: TerminalLink?) { if let l, !out.contains(l) { out.append(l) } }

        let chars = Array(rows[index])
        if let i = TerminalLink.index(ofCell: column, in: chars), !isSeparator(chars[i]) {
            var lo = i, hi = i
            while lo > 0, !isSeparator(chars[lo - 1]) { lo -= 1 }
            while hi < chars.count - 1, !isSeparator(chars[hi + 1]) { hi += 1 }
            let word = String(chars[lo...hi])

            // A row that reaches the right edge was most likely cut there.
            func isFull(_ row: String) -> Bool { row.reduce(0) { $0 + cellWidth($1) } >= columns - 4 }
            var next = "", nextFull = false, after = String(chars[(hi + 1)...])
            if chars[(hi + 1)...].allSatisfy(isFrame) {
                nextFull = isFull(rows[index])
                for r in rows[(index + 1)...] {
                    let body = Array(r.drop(while: isFrame))
                    let w = body.prefix { !isSeparator($0) }
                    next += String(w)
                    after = String(body[w.endIndex...])
                    if w.isEmpty || !body[w.endIndex...].allSatisfy(isFrame) || !isFull(r) { break }
                }
            }
            var before = "", beforeFull = false
            if chars[..<lo].allSatisfy(isFrame) {
                beforeFull = index > 0 && isFull(rows[index - 1])
                for k in stride(from: index - 1, through: 0, by: -1) {
                    // Further up, only over rows that were cut.
                    if k < index - 1, !isFull(rows[k]) { break }
                    var body = Array(rows[k])
                    while let l = body.last, isFrame(l) { body.removeLast() }
                    let w = body.reversed().prefix { !isSeparator($0) }
                    before = String(w.reversed()) + before
                    if w.isEmpty || !body.dropLast(w.count).allSatisfy(isFrame) { break }
                }
            }
            func addJoined(_ b: String, _ n: String) {
                let s = b + word + n
                add(parse(s, after: n.isEmpty ? String(chars[(hi + 1)...]) : after))
                // `docs/x.md里`: the run of narrow characters around the click.
                let cs = Array(s)
                var a = b.count + i - lo, z = a
                guard cs.indices.contains(a), cellWidth(cs[a]) == 1 else { return }
                while a > 0, cellWidth(cs[a - 1]) == 1 { a -= 1 }
                while z < cs.count - 1, cellWidth(cs[z + 1]) == 1 { z += 1 }
                if z - a + 1 < cs.count { add(parse(String(cs[a...z]))) }
            }
            addJoined(beforeFull ? before : "", nextFull ? next : "")
            addJoined("", "")
            addJoined(before, next)
            addJoined("", next)
            addJoined(before, "")
        }
        if let reported { add(parse(reported)) }
        return out
    }

    /// Blank or a box's side (a bordered table or panel), between a row's edge and its text.
    static func isFrame(_ c: Character) -> Bool { c.isWhitespace || "│┃║|".contains(c) }

    /// What libghostty hands over: one a program made itself (OSC 8) may have any scheme.
    public static func reported(_ s: String) -> TerminalLink? {
        s.range(of: #"^(?!file:)[A-Za-z][A-Za-z0-9+.\-]+:(?!\d)"#, options: [.regularExpression, .caseInsensitive]) == nil ? parse(s) : .url(s)
    }

    /// The address the text of a link shows, where the link leads to another server than that:
    /// the text can say anything (technical-design.md §13 终端里的链接).
    public static func disguise(of link: String, on rows: [String], index: Int, column: Int, columns: Int) -> String? {
        guard rows.indices.contains(index), let real = server(link) else { return nil }
        let shown: String
        switch at(column: column, in: rows[index]) {
        case .url(let s)?: shown = s
        case .path(let c, _, _)? where c[0].lowercased().hasPrefix("www."): shown = c[0]
        default: return nil
        }
        guard let said = server(shown.contains("://") ? shown : "http://" + shown), said != real else { return nil }
        // Cut in the middle of the name at the right edge.
        let row = rows[index]
        if row.hasSuffix(shown), width(of: row) >= columns - 1, real.hasPrefix(said) { return nil }
        return shown
    }

    private static func server(_ url: String) -> String? {
        URLComponents(string: url)?.host.map { h in
            let h = h.lowercased()
            return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        }
    }

    /// A path as libghostty's own link detection hands it over (`/x/y`, `./z`, `file://…`),
    /// or a word: with `:line:column` and the like taken apart.
    public static func parse(_ word: String, after: String = "") -> TerminalLink? {
        if word.hasPrefix("file://"), let u = URL(string: word) {
            return u.path.isEmpty ? nil : .path(candidates: [u.path], line: nil, column: nil)
        }
        if word.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*://"#, options: .regularExpression) != nil { return .url(word) }
        var w = trimTrailing(word, ".,;:!?")
        var line: Int?, column: Int?
        // path:line[:column][:…]  (gcc, clang, rustc, go, grep -n and ripgrep with the text after)
        if let r = try? NSRegularExpression(pattern: #"^(.*?):(\d+)(?::(\d+))?(?=:|$)"#),
           let m = r.firstMatch(in: w, range: NSRange(location: 0, length: w.utf16.count)) {
            let ns = w as NSString
            line = Int(ns.substring(with: m.range(at: 2)))
            column = m.range(at: 3).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 3)))
            w = ns.substring(with: m.range(at: 1))
        }
        // path(line,column)  (tsc, MSVC)  and  "path", line N  (Python tracebacks)
        if line == nil {
            if let m = after.range(of: #"^\((\d+)(,(\d+))?\)"#, options: .regularExpression) {
                let nums = after[m].dropFirst().dropLast().split(separator: ",").compactMap { Int($0) }
                line = nums.first
                column = nums.count > 1 ? nums[1] : nil
            } else if let m = after.range(of: #"^",? *line (\d+)"#, options: .regularExpression),
                      let n = after[m].split(separator: " ").last.flatMap({ Int($0) }) {
                line = n
            }
        }
        guard looksLikePath(w) else { return nil }
        var candidates = [w]
        if w.hasPrefix("a/") || w.hasPrefix("b/") { candidates.append(String(w.dropFirst(2))) }
        return .path(candidates: candidates, line: line, column: column)
    }

    /// An absolute path on the host: `~` from its home, relative ones from `base` (the shell's
    /// directory), with `.` and `..` worked out. nil when the needed directory is unknown.
    public static func resolve(_ path: String, base: String?, home: String?) -> String? {
        let joined: String, path = isWindows(home) ? ofWindows(path) : path
        if path.hasPrefix("/") { joined = path }
        else if path == "~" || path.hasPrefix("~/") {
            guard let home else { return nil }
            joined = home + "/" + path.dropFirst(path == "~" ? 1 : 2)
        } else {
            guard let base, base.hasPrefix("/") else { return nil }
            joined = base + "/" + path
        }
        var parts: [Substring] = []
        for c in joined.split(separator: "/") {
            if c == "." { continue }
            if c == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(c)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The user's folder tells whether a machine has Windows: `/C:/Users/me`.
    public static func isWindows(_ home: String?) -> Bool {
        let b = Array((home ?? "").utf8.prefix(3))
        return b.count == 3 && b[0] == 0x2F && b[2] == 0x3A && isLetter(b[1])
    }
    private static func isLetter(_ b: UInt8) -> Bool { (0x41...0x5A).contains(b & 0xDF) }

    /// `C:\a`, `\\server\a`, and `/c/a` as Git Bash writes it, the way files of Windows are called
    /// here (§23.13). As in `links.rs`.
    public static func ofWindows(_ path: String) -> String {
        let p = path.replacingOccurrences(of: "\\", with: "/"), b = Array(p.utf8.prefix(3))
        func drive(_ d: UInt8) -> String { "/" + String(UnicodeScalar(d)).uppercased() + ":" + p.dropFirst(2) }
        if b.count >= 2, isLetter(b[0]), b[1] == 0x3A, b.count == 2 || b[2] == 0x2F { return drive(b[0]) }
        if b.count >= 2, b[0] == 0x2F, isLetter(b[1]), b.count == 2 || b[2] == 0x2F { return drive(b[1]) }
        return p
    }

    /// `/C:/Users/me` as a Linux on that Windows has it: `/mnt/c/Users/me`.
    public static func inWSL(_ path: String) -> String {
        guard isWindows(path), let d = path.dropFirst().first else { return path }
        return "/mnt/" + d.lowercased() + path.dropFirst(3)
    }

    /// Not a number, a flag or bare punctuation; `~user` forms are left out.
    static func looksLikePath(_ w: String) -> Bool {
        guard !w.isEmpty, !w.hasPrefix("-"), w.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        if w.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) { return false }   // 1.5, 12:30
        if w.hasPrefix("~"), !w.hasPrefix("~/"), w != "~" { return false }
        return true
    }

    static func isSeparator(_ c: Character) -> Bool {
        c.isWhitespace || "\"'`()[]{}<>|,;=│：，；（）【】「」《》、。“”‘’".contains(c)  // l10n: ignore (separators, not UI text)
    }

    static func trimTrailing(_ s: String, _ set: String) -> String {
        var s = s
        while let l = s.last, set.contains(l) { s.removeLast() }
        return s
    }

    /// The character covering a cell.
    static func index(ofCell column: Int, in chars: [Character]) -> Int? {
        var cell = 0
        for (i, c) in chars.enumerated() {
            let w = cellWidth(c)
            if column < cell + w { return i }
            cell += w
        }
        return nil
    }

    /// Cells of a line.
    public static func width(of s: String) -> Int { s.reduce(0) { $0 + cellWidth($1) } }

    /// Two cells for East Asian wide and fullwidth characters and most emoji, else one.
    public static func cellWidth(_ c: Character) -> Int {
        guard let v = c.unicodeScalars.first?.value else { return 1 }
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}
