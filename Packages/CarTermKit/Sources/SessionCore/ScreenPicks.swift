import Foundation

/// Something on the terminal's screen that can be picked without the mouse
/// (technical-design.md §13 快速选取), with the cells it covers.
public struct ScreenPick: Equatable, Sendable {
    /// `id`: a commit, a container, a UUID, a pod — a name with a long hexadecimal part.
    public enum Kind: Sendable { case url, path, id, address }

    /// Cells of one row; wide characters take two.
    public struct Span: Equatable, Sendable {
        public var row: Int, column: Int, length: Int
        public init(row: Int, column: Int, length: Int) { self.row = row; self.column = column; self.length = length }
    }

    public var kind: Kind
    /// What is copied: a path without the `:12:5` after it.
    public var text: String
    public var line: Int?, column: Int?
    /// In reading order, one for each row it covers.
    public var spans: [Span]
}

public enum ScreenPicks {
    /// Everything that can be picked in `rows` (a screen, top first), in reading order.
    /// `wraps[i]`: the terminal cut a line at the end of row i, it goes on in the next.
    public static func find(rows: [String], wraps: [Bool], columns: Int) -> [ScreenPick] {
        let lines = Line.join(rows, wraps)
        var found: [[Match]] = lines.map(matches)
        for i in lines.indices.reversed() { extend(&found, at: i, lines, columns) }
        return zip(lines, found).flatMap { line, ms in
            ms.sorted { $0.range.lowerBound < $1.range.lowerBound }.map {
                ScreenPick(kind: $0.kind, text: $0.text, line: $0.line, column: $0.column, spans: line.spans($0.range) + $0.more)
            }
        }
    }

    // MARK: Labels

    /// Under the fingers first.
    static let alphabet = Array("asdfghjklqweruiopzxcvbnmty")

    /// A label for each of `n` things, the first ones the easiest: one letter while they last,
    /// else two. No label is the beginning of another.
    public static func labels(_ n: Int) -> [String] {
        let k = alphabet.count
        guard n > k else { return alphabet.prefix(max(0, n)).map { String($0) } }
        let prefixes = min(k, (n - k + k - 2) / (k - 1))
        let singles = alphabet.dropLast(prefixes).map { String($0) }
        let doubles = alphabet.suffix(prefixes).flatMap { p in alphabet.map { String([p, $0]) } }
        return Array((singles + doubles).prefix(n))
    }

    // MARK: Lines

    /// One line of the program's output: the rows the terminal cut it into, joined.
    struct Line {
        var chars: [Character] = []
        /// Where each character stands.
        var cells: [(row: Int, column: Int)] = []
        var text: String { String(chars) }

        static func join(_ rows: [String], _ wraps: [Bool]) -> [Line] {
            var out: [Line] = [], goesOn = false
            for (r, row) in rows.enumerated() {
                if !goesOn { out.append(Line()) }
                var column = 0
                for c in row {
                    out[out.count - 1].chars.append(c)
                    out[out.count - 1].cells.append((r, column))
                    column += TerminalLink.cellWidth(c)
                }
                goesOn = r < wraps.count && wraps[r]
            }
            return out
        }

        func spans(_ r: Range<Int>) -> [ScreenPick.Span] {
            var out: [ScreenPick.Span] = []
            for i in r {
                let (row, column) = cells[i], w = TerminalLink.cellWidth(chars[i])
                if let l = out.last, l.row == row { out[out.count - 1].length = column + w - l.column } else { out.append(.init(row: row, column: column, length: w)) }
            }
            return out
        }
    }

    struct Match {
        var kind: ScreenPick.Kind
        var range: Range<Int>
        var text: String
        var line: Int?, column: Int?
        /// Its cells in the lines after this one.
        var more: [ScreenPick.Span] = []
    }

    private static func matches(_ line: Line) -> [Match] {
        guard line.chars.contains(where: { !$0.isWhitespace }) else { return [] }
        var out: [Match] = []
        let text = line.text
        // Offsets of the regular expressions (UTF-16) to characters.
        var index: [Int] = []
        for (i, c) in line.chars.enumerated() { index += Array(repeating: i, count: c.utf16.count) }
        index.append(line.chars.count)
        func each(_ r: NSRegularExpression, _ body: (Range<Int>, NSTextCheckingResult) -> Void) {
            for m in r.matches(in: text, range: NSRange(location: 0, length: index.count - 1)) {
                body(index[m.range.location]..<index[m.range.location + m.range.length], m)
            }
        }
        func isFree(_ r: Range<Int>) -> Bool { !r.isEmpty && !out.contains { $0.range.overlaps(r) } }

        each(url) { r, _ in
            let end = urlEnd(line.chars, r)
            let u = r.lowerBound..<end
            guard let scheme = String(line.chars[u]).range(of: "://"), end > r.lowerBound + 3, scheme.upperBound < String(line.chars[u]).endIndex else { return }
            out.append(Match(kind: .url, range: u, text: String(line.chars[u])))
        }
        // The name at the end of a line of `ls -l`, whatever it looks like.
        each(listing) { _, m in
            let name = m.range(at: 1)
            let r = index[name.location]..<index[name.location + name.length]
            if isFree(r) { out.append(Match(kind: .path, range: r, text: String(line.chars[r]))) }
        }
        let isDiffHeader = ["diff --git ", "--- ", "+++ "].contains { text.hasPrefix($0) }
        for word in words(line.chars) where isFree(word) {
            for var m in paths(line.chars, word) where isFree(m.range) {
                if isDiffHeader, m.text.hasPrefix("a/") || m.text.hasPrefix("b/") {
                    m.text.removeFirst(2)
                    m.range = m.range.lowerBound + 2..<m.range.upperBound
                }
                out.append(m)
            }
        }
        each(address) { r, m in
            let a = String(line.chars[r])
            let numbers = a.split(whereSeparator: { ".:/".contains($0) }).prefix(4).compactMap { Int($0) }
            if isFree(r), a.hasPrefix("localhost") || numbers.allSatisfy({ $0 < 256 }) { out.append(Match(kind: .address, range: r, text: a)) }
        }
        each(token) { r, _ in
            guard isFree(r) else { return }
            let t = String(line.chars[r])
            guard t.split(separator: "-").contains(where: isHash) else { return }
            out.append(Match(kind: .id, range: r, text: t))
        }
        return out
    }

    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    /// Up to Chinese text stuck to it.
    private static let url = regex(#"(?<![A-Za-z0-9])[A-Za-z][A-Za-z0-9+.\-]*://[^\s"'<>`│“”‘’\u2E80-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF\uFF00-\uFF60]+"#)
    private static let address = regex(#"(?<![\w.\-])(?:(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5}|/\d{1,2})?|localhost:\d{1,5})(?!\w|[.\-]\w)"#)
    private static let token = regex(#"(?<![0-9A-Za-z_\-])[0-9A-Za-z_]+(?:-[0-9A-Za-z_]+)*(?![0-9A-Za-z_\-])"#)
    private static let listing = regex(#"^\s*[-dlbcps](?:[r-][w-][xsStT-]){3}[@+.]?\s+\d+\s+\S+\s+\S+\s+\d[\d.,]*(?:\s+\d+)?[BKMGT]?\s+"#
        // The date: `Dec 20 09:12`, `20 Dec 2025`, `12 23 00:42`, `2026-12-20 09:12:01.0 +0800`.
        + #"(?:[A-Za-z]{3}\.?\s+\d{1,2}|\d{1,2}\s+[A-Za-z]{3}|\d{1,2}\s+\d{1,2}|(?:\d{4}-)?\d{2}-\d{2})\s+(?:\d{1,2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:\s[+-]\d{4})?|\d{4})"#
        + #"\s+(\S.*?)(?: -> .*)?\s*$"#)

    /// At least seven hexadecimal digits, not a word and not a plain number.
    static func isHash(_ s: Substring) -> Bool {
        s.count >= 7 && s.count <= 64 && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
            && s.contains { $0.isNumber } && s.contains { $0.isLetter }
    }

    /// Without the punctuation of the sentence it stands in.
    private static func urlEnd(_ chars: [Character], _ r: Range<Int>) -> Int {
        var end = r.upperBound
        trim: while end > r.lowerBound {
            switch chars[end - 1] {
            case ".", ",", ";", ":", "!", "?", "'", "\"", "*", "|": end -= 1
            case ")", "]", "}":
                // Part of the address only with its other half in it: …/Foo_(bar)
                let close = chars[end - 1], open: Character = close == ")" ? "(" : close == "]" ? "[" : "{"
                let inside = chars[r.lowerBound..<end]
                if inside.count(where: { $0 == close }) > inside.count(where: { $0 == open }) { end -= 1 } else { break trim }
            default: break trim
            }
        }
        return end
    }

    // MARK: Paths

    private static func words(_ chars: [Character]) -> [Range<Int>] {
        var out: [Range<Int>] = [], start: Int?
        for i in 0...chars.count {
            if i < chars.count, !TerminalLink.isSeparator(chars[i]) { start = start ?? i; continue }
            if let s = start { out.append(s..<i); start = nil }
        }
        return out
    }

    /// The paths in one word: itself, or what of it stands between Chinese text without spaces.
    private static func paths(_ chars: [Character], _ word: Range<Int>) -> [Match] {
        guard !isPrompt(chars, word) else { return [] }
        func match(_ r: Range<Int>) -> Match? {
            var end = r.upperBound
            while end > r.lowerBound, ".,;:!?*".contains(chars[end - 1]) { end -= 1 }
            var start = r.lowerBound
            while start < end, chars[start] == "*" { start += 1 }
            guard start < end else { return nil }
            // `</div>` is not a path.
            if chars[start] == "/", start > 0, chars[start - 1] == "<" { return nil }
            guard case .path(let c, let line, let column)? = TerminalLink.parse(String(chars[start..<end]), after: String(chars[end...].prefix(40))),
                  let p = c.first, isPath(p) else { return nil }
            return Match(kind: .path, range: start..<start + p.count, text: p, line: line, column: column)
        }
        let isWide = { (i: Int) in TerminalLink.cellWidth(chars[i]) == 2 }
        guard word.contains(where: isWide) else { return match(word).map { [$0] } ?? [] }
        var runs: [Match] = [], i = word.lowerBound
        while i < word.upperBound {
            guard !isWide(i) else { i += 1; continue }
            var j = i
            while j < word.upperBound, !isWide(j) { j += 1 }
            // A name that is Chinese in part (说明.md, docs/说明) goes on beyond the run.
            let run = String(chars[i..<j])
            let begins = i == word.lowerBound || !(run.hasPrefix(".") || (run.hasPrefix("/") && !roots.contains { run.hasPrefix($0) }))
            let ends = j == word.upperBound || !(run.hasSuffix("/") || run.hasSuffix("-") || run.hasSuffix("_"))
            if begins, ends, let m = match(i..<j) { runs.append(m) }
            i = j
        }
        return runs.isEmpty ? match(word).map { [$0] } ?? [] : runs
    }

    private static let roots = ["/etc", "/usr", "/var", "/home", "/tmp", "/opt", "/srv", "/root", "/mnt", "/data", "/dev", "/proc", "/sys", "/bin",
                                "/sbin", "/lib", "/run", "/boot", "/Users", "/Applications", "/Library", "/System", "/Volumes", "/private"]

    /// The directory in a shell's prompt: on every other line, and nobody picks it.
    /// `me@host:/srv/shop$`, `me@host ~/proj %`.
    private static func isPrompt(_ chars: [Character], _ word: Range<Int>) -> Bool {
        let signs = "$#%❯➜»"
        if let l = chars[word].last, signs.contains(l) { return true }
        let after = chars[word.upperBound...].prefix(3)
        guard after.count >= 2, after[after.startIndex] == " ", signs.contains(after[after.startIndex + 1]) else { return false }
        return after.count == 2 || after[after.startIndex + 2] == " "
    }

    /// With a slash, or a file's name by its ending. Not `1/2`, `5432/tcp`, `HTTP/1.1`, `I/O`.
    static func isPath(_ s: String) -> Bool {
        guard s.contains(where: { $0.isLetter || $0.isNumber }), !s.hasPrefix("-"), !s.hasPrefix("//") else { return false }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > 1 else { return isFileName(s) }
        if ["/", "~/", "./", "../"].contains(where: { s.hasPrefix($0) }) { return true }
        let a = parts[0], b = parts[1]
        guard a.contains(where: { $0.isLetter }) else { return false }
        guard parts.count == 2 else { return true }
        if b.isEmpty { return a.count > 1 }
        if b.first!.isNumber, b.allSatisfy({ $0.isNumber || $0 == "." }) { return ["release", "releases", "hotfix", "tags"].contains(a) }
        return max(a.count, b.count) > 2
    }

    private static func isFileName(_ s: String) -> Bool {
        if names.contains(s) { return true }
        guard let dot = s.lastIndex(of: ".") else { return false }
        if s.lastIndex(of: ".") == s.startIndex || s.first == "." {
            return s.range(of: #"^\.(?:\w*rc|\w+ignore|env(?:\.\w+)?|\w*_?profile|\w+_history|\w*config|DS_Store)$"#, options: .regularExpression) != nil
        }
        let ext = s[s.index(after: dot)...], stem = s[..<dot]
        guard stem.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        return endings.contains(String(ext)) || endings.contains(ext.lowercased())
    }

    private static let names: Set<String> = ["Makefile", "Dockerfile", "README", "LICENSE", "NOTICE", "CHANGELOG", "Gemfile", "Podfile", "Procfile",
                                             "Jenkinsfile", "Vagrantfile", "Rakefile", "Brewfile", "Caddyfile", "CMakeLists.txt"]
    private static let endings: Set<String> = FileKind.archives.union(FileKind.images).union(FileKind.videos).union(FileKind.audios).union([
        "txt", "md", "markdown", "rst", "adoc", "tex", "bib", "log", "out", "err", "csv", "tsv", "json", "jsonl", "yaml", "yml", "toml", "ini",
        "conf", "cfg", "cnf", "env", "lock", "properties", "plist", "xml", "html", "htm", "css", "scss", "sass", "less", "vue", "svelte", "astro",
        "js", "jsx", "mjs", "cjs", "tsx", "py", "pyi", "pyc", "ipynb", "go", "mod", "sum", "rs", "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm",
        "swift", "java", "kt", "kts", "scala", "gradle", "rb", "php", "pl", "pm", "lua", "r", "jl", "dart", "ex", "exs", "erl", "hs", "ml", "clj",
        "zig", "nim", "v", "sv", "vhd", "asm", "s", "cu", "cuh", "f90", "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd", "sql", "db", "sqlite",
        "sqlite3", "proto", "graphql", "tf", "tfvars", "hcl", "cmake", "mk", "ninja", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages",
        "ttf", "otf", "woff", "woff2", "whl", "egg", "img", "bin", "exe", "dll", "so", "dylib", "a", "o", "pkg", "app", "pem", "crt", "cer", "csr",
        "pub", "key", "service", "socket", "timer", "target", "diff", "patch", "bak", "old", "orig", "tmp", "swp", "pid", "sock", "pt", "pth", "ckpt",
        "safetensors", "gguf", "onnx", "npy", "npz", "h5", "parquet", "feather", "pkl", "rdb", "dump", "pcap", "xcodeproj", "xcworkspace",
        "xcstrings", "storyboard", "xib", "entitlements", "strings", "tmpl", "tpl", "j2", "example", "sample", "template",
    ])

    // MARK: Cut by the program

    /// A long path or URL that the program itself cut at the edge (Claude Code's text, tmux in
    /// a terminal) goes on at the start of the next line: joined where the cut shows.
    private static func extend(_ found: inout [[Match]], at i: Int, _ lines: [Line], _ columns: Int) {
        guard i + 1 < lines.count, let k = found[i].indices.max(by: { found[i][$0].range.upperBound < found[i][$1].range.upperBound }) else { return }
        let m = found[i][k], line = lines[i]
        guard m.kind == .url || m.kind == .path, line.chars[m.range.upperBound...].allSatisfy(TerminalLink.isFrame),
              // A line the terminal cut was not cut by the program.
              let last = line.cells.last, last.row == line.cells[0].row, let r = m.range.last.map({ line.cells[$0] }) else { return }
        // The row's text: without a box's sides and the blanks next to them.
        let rowWidth = last.column + TerminalLink.cellWidth(line.chars[line.chars.count - 1])
        let textEnd = r.column + 1
        let next = lines[i + 1]
        guard let start = next.chars.firstIndex(where: { !TerminalLink.isFrame($0) }), !TerminalLink.isSeparator(next.chars[start]) else { return }
        var end = start
        while end < next.chars.count, !TerminalLink.isSeparator(next.chars[end]), TerminalLink.cellWidth(next.chars[end]) == 1 { end += 1 }
        while end > start, ".,;:!?".contains(next.chars[end - 1]) { end -= 1 }
        guard end > start else { return }
        // tmux fills the row to its last cell and goes on in the first one. Programs that wrap
        // words cut only one that is longer than their whole width.
        let indent = line.chars.firstIndex { !TerminalLink.isFrame($0) } ?? 0
        let filled = rowWidth == columns && textEnd == columns && start == 0
        let tooLong = rowWidth >= columns - 4 && m.range.count + (end - start) > textEnd - indent
        guard filled || tooLong else { return }
        // What it goes on with may itself have been cut.
        let j = found[i + 1].firstIndex { $0.range.lowerBound <= start && start < $0.range.upperBound }
        var tail = next.spans(start..<end), rest = String(next.chars[start..<end])
        if let j, !found[i + 1][j].more.isEmpty, found[i + 1][j].range == start..<end {
            tail += found[i + 1][j].more
            rest = found[i + 1][j].text
        }
        if let j { found[i + 1].remove(at: j) }
        found[i][k].text += rest
        found[i][k].more = tail
        // `…/x.swift:12` on the second row.
        if m.kind == .path, case .path(let c, let line, let column)? = TerminalLink.parse(found[i][k].text), let p = c.first, line != nil {
            let cut = found[i][k].text.count - p.count
            found[i][k].text = p
            (found[i][k].line, found[i][k].column) = (line, column)
            if let l = found[i][k].more.indices.last { found[i][k].more[l].length = max(0, found[i][k].more[l].length - cut) }
        }
    }
}
