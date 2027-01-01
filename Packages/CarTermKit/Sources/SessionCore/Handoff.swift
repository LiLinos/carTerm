import Foundation

/// What a terminal shows, put into words for an agent's prompt (technical-design.md §14.8):
/// where it comes from on the first line, then the text itself, fenced.
public struct Handoff: Equatable, Sendable {
    /// As `list_hosts` calls it, or a word for this Mac.
    public var place: String
    public var directory: String?
    /// The command that printed it, without its prompt.
    public var command: String?
    public var code: Int?
    public var seconds: Double?
    public var text: String
    /// The tab's id as `list_tabs` gives it: where the rest is when the text is cut.
    public var tab: String?
    /// The text is of a diff: the file, and the line of it that the text begins with.
    public var file: String?
    public var line: Int?
    /// What the user says to it.
    public var comment = ""

    public init(place: String, directory: String? = nil, command: String? = nil, code: Int? = nil, seconds: Double? = nil, text: String, tab: String? = nil) {
        self.place = place; self.directory = directory; self.command = command
        self.code = code; self.seconds = seconds; self.text = text; self.tab = tab
    }

    public static let limit = 16_384

    /// A line as it stands on the screen, from its command on: `me@host:~$ make` → `make`.
    /// Only where the shell does not mark its prompt; a line without a sign stays whole.
    public static func withoutPrompt(_ line: String) -> String {
        guard let r = line.range(of: #"^[^$#%❯➜»λ]*[$#%❯➜»λ]\s+(?=\S)"#, options: .regularExpression) else { return line }
        return String(line[r.upperBound...])
    }

    /// `src/cart.py:88`, for what is of a diff.
    public var spot: String? { file.map { $0 + (line.map { ":\($0)" } ?? "") } }
    public var lineCount: Int { Self.trimmed(Self.clean(text)).split(separator: "\n", omittingEmptySubsequences: false).count }

    /// Several for one prompt, a blank line between them.
    public static func prompt(_ all: [Handoff]) -> String {
        all.map(\.prompt).reduce("") { $0.isEmpty ? $1 : $0 + ($0.hasSuffix("\n") ? "\n" : "\n\n") + $1 }
    }

    /// Ends with the comment, or a new line: what the user types stands below it.
    public var prompt: String {
        var head = place + (directory.map { ":" + $0 } ?? "") + (spot.map { " " + $0 } ?? "")
        if let c = command.map({ DisplayText.oneLine(Self.clean($0), limit: 200) }), !c.isEmpty { head += " " + Self.quoted(c) }
        let facts = [code.map { L("退出码 \($0)") }, seconds.flatMap { $0 < 1 ? nil : Self.duration($0) }].compactMap { $0 }
        if !facts.isEmpty { head += L("（\(facts.joined(separator: L("，")))）") }
        let body = Self.cut(Self.trimmed(Self.clean(text)), limit: Self.limit, tab: tab)
        // Longer than any run of them in the text, which would end it.
        let fence = String(repeating: "`", count: max(3, Self.longestRun(body) + 1))
        return Self.clean(head) + "\n" + fence + "\n" + body + "\n" + fence + "\n" + Self.trimmed(Self.clean(comment))
    }

    /// Inline code, whatever backquotes the command has.
    private static func quoted(_ s: String) -> String {
        let run = longestRun(s)
        guard run > 0 else { return "`\(s)`" }
        let q = String(repeating: "`", count: run + 1)
        return "\(q) \(s) \(q)"
    }

    private static func longestRun(_ s: String) -> Int {
        var most = 0, n = 0
        for c in s.utf8 { n = c == 0x60 ? n + 1 : 0; most = max(most, n) }
        return most
    }

    /// No control characters but line ends and tabs, and none that change the direction of
    /// what follows: it goes into another program's input.
    static func clean(_ s: String) -> String {
        let lines = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return String(String.UnicodeScalarView(lines.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control: $0 == "\n" || $0 == "\t"
            // The joiners within emoji and Indic or Persian words stay.
            case .format: $0.value == 0x200C || $0.value == 0x200D
            default: true
            }
        }))
    }

    /// Without blank lines around it and blanks at the lines' ends (a selection of whole rows
    /// has them).
    static func trimmed(_ s: String) -> String {
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false).map { l -> Substring in
            var l = l
            while let c = l.last, c == " " || c == "\t" { l.removeLast() }
            return l
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        if let first = lines.firstIndex(where: { !$0.isEmpty }) { lines.removeFirst(first) }
        return lines.joined(separator: "\n")
    }

    /// The beginning and the end, in whole lines, when it is longer than `limit` bytes.
    static func cut(_ s: String, limit: Int, tab: String?) -> String {
        guard s.utf8.count > limit else { return s }
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        func take(_ from: some Sequence<Substring>, _ room: Int) -> Int {
            var used = 0, n = 0
            for l in from { used += l.utf8.count + 1; if used > room { break }; n += 1 }
            return n
        }
        // How it ended says more than how it began.
        let head = take(lines, limit / 4), tail = min(lines.count - head, take(lines.reversed(), limit * 3 / 4))
        let left = lines.count - head - tail
        guard left > 0, head + tail > 0 else {
            // One line longer than all the room.
            let half = limit / 8
            return String(s.prefix(half)) + " … " + String(s.suffix(half))
        }
        let note = tab.map { L("…（省略 \(left) 行，全文在 carTerm 标签页 \($0)）") } ?? L("…（省略 \(left) 行）")
        return (lines.prefix(head).map(String.init) + [note] + lines.suffix(tail).map(String.init)).joined(separator: "\n")
    }

    static func duration(_ s: Double) -> String {
        s < 60 ? String(format: L("%.0f 秒"), s) : String(format: L("%d 分 %02d 秒"), Int(s) / 60, Int(s) % 60)
    }
}

/// Where in a file a piece of a diff on the screen is (technical-design.md §14.8).
public enum DiffPlace {
    /// `lines`: the screen's down to the first one of the piece. Nil when that is in no hunk
    /// whose head is there; the file may be nil when only the hunk's head is.
    public static func find(_ lines: [String]) -> (file: String?, line: Int)? {
        // Lines of the new file between the hunk's head and the piece.
        var n = 0, i = lines.count - 1
        while i >= 0, start(of: lines[i]) == nil {
            // An empty context line has lost its blank on the screen.
            let c = lines[i].first ?? " "
            guard " +-\\".contains(c) else { return nil }
            if i < lines.count - 1, c == " " || c == "+" { n += 1 }
            i -= 1
        }
        guard i >= 0, let first = start(of: lines[i]) else { return nil }
        let file = lines[..<i].last { $0.hasPrefix("+++ ") }.flatMap { l -> String? in
            let path = l.dropFirst(4).split(separator: "\t").first.map(String.init) ?? ""
            guard !path.isEmpty, path != "/dev/null" else { return nil }
            // a/ and b/, or git's i/, w/, c/ and o/.
            return path.range(of: "^[abciow]/", options: .regularExpression).map { String(path[$0.upperBound...]) } ?? path
        }
        return (file, first + n)
    }

    private static func start(of line: String) -> Int? {
        guard line.hasPrefix("@@ -"), let plus = line.range(of: #"^@@ -\d+(,\d+)? \+\d+"#, options: .regularExpression) else { return nil }
        return line[plus].split(separator: "+").last.flatMap { Int($0) }
    }
}

/// Full-screen programs that show running text and do not set it by columns: their long lines
/// may be folded on a narrower screen (technical-design.md §21.4).
public enum RunningText {
    /// What an `ssh` of a local tab shows is not known: taken for text as well.
    static let others: Set<String> = ["ssh", "mosh", "mosh-client", "less", "more", "most", "man", "git", "bat", "delta", "journalctl", "systemctl"]
    public static func isWritten(by command: String, args: [String] = []) -> Bool {
        AgentPrograms.isOne(command, args: args) || others.contains(WorkActivity.normalize(WorkActivity.effective(command: command, args: args)))
    }
}

/// Programs that take a task in words (technical-design.md §14.8).
public enum AgentPrograms {
    static let names: Set<String> = [
        "claude", "codex", "gemini", "opencode", "aider", "goose", "amp", "crush", "droid", "auggie", "copilot",
        "cursor-agent", "qwen", "kimi", "kiro-cli", "grok", "agy", "openhands", "pi", "pi-coding-agent",
    ]

    /// `args`: its command line, which tells `node /opt/homebrew/bin/codex` from other scripts,
    /// and `claude` from a process named by its version.
    public static func isOne(_ command: String, args: [String] = []) -> Bool {
        let n = WorkActivity.effective(command: command, args: args)
        if isName(n) || args.first.map(isName) == true { return true }
        guard ["node", "bun", "deno", "python", "npx", "uv"].contains(where: { WorkActivity.normalize(n).hasPrefix($0) }) else { return false }
        // The script it runs: its name, or the package it is in (…/@google/gemini-cli/dist/index.js).
        guard let script = args.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return false }
        return isName(script) || script.split(separator: "/").dropLast().contains { isName(String($0)) } && script.contains("node_modules/")
    }

    /// It names itself so, and hides what it was started with.
    public static func isPi(_ args: [String]) -> Bool {
        args.first.map(WorkActivity.normalize) == "pi" || args.contains { $0.contains("/pi-coding-agent/") }
    }

    /// `claude-code` and `gemini-cli` are what some call themselves.
    private static func isName(_ s: String) -> Bool {
        var n = WorkActivity.normalize(s)
        for end in [".js", ".mjs", ".py", "-code", "-cli"] where n.hasSuffix(end) && !names.contains(n) { n = String(n.dropLast(end.count)) }
        return names.contains(n)
    }
}
