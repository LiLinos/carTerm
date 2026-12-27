import Foundation

/// What the output stream says about the commands of a shell (technical-design.md §13
/// 拷贝上一条命令的输出), read by `OutputHighlighter` on its way to the terminal.
public struct CommandMarks: Codable, Equatable, Sendable {
    /// The shell marks its prompts and commands (OSC 133).
    public var known = false
    /// A command started and has not ended.
    public var running = false
    /// Rows of the prompt, and the text of its last one.
    public var promptRows = 1
    /// `promptRows` counts rows drawn again once. nil from carTerm up to 0.9.2, which did not
    /// (and did not tell of the rows of a prompt whose end is not marked).
    var rowsCounted: Bool?
    public var prompt = ""
    /// The last output did not end its line: zsh put its `%` there, bash its prompt.
    public var unfinished = false
    /// Lines the last command printed.
    public var lines = 0
    /// How the shell at this prompt lets a click move its cursor (§13 点击移动光标), as its
    /// integration says in the prompt's mark: it moves the cursor itself, or takes arrow keys.
    enum Click: String, Codable, Sendable { case click, keys }
    var click: Click?

    public init() {}
}

/// Finds the output of the last command in a terminal's text. The start is the line the
/// command was typed on, remembered when Return was pressed: up to the cursor, as what
/// follows it (a suggestion, a clock at the right) goes away. The end is the prompt.
public enum LastOutput {
    public struct Found: Equatable, Sendable {
        /// The prompt and command as they stand on the screen.
        public var command: String
        public var text: String
        /// Rows between the output and the cursor's line (the rest of the prompt).
        public var rowsBelow: Int
        /// The beginning is no longer in the terminal's history.
        public var isCut = false
    }

    /// A line at the moment Return was pressed on it.
    public struct Typed: Codable, Equatable, Sendable {
        /// Up to the cursor.
        public var text: String
        /// The end of the output before it, which stands on the same line.
        public var before: String?
        public init(_ text: String, before: String? = nil) { self.text = text; self.before = before }
    }

    /// `lines`: the text down to the cursor's line, that one last and only up to the cursor;
    /// lines the terminal wrapped are whole. `typed`: the remembered lines, the newest last.
    public static func find(lines: [String], typed: [Typed], marks: CommandMarks) -> Found? {
        guard let current = lines.last else { return nil }
        // The shell that marks its prompts waits; another one (ssh typed by hand, python) may.
        let own = marks.known && !marks.running
        let promptRows = own ? max(1, marks.promptRows) : 1
        var end = lines.count, tail: String?
        if own || isPrompt(current, like: typed.last?.text) {
            end = max(0, lines.count - promptRows)
            tail = unfinished(in: lines[end], marks)
        }
        var first = true
        func output(_ from: Int, _ command: String) -> Found? {
            var body = Array(lines[min(from, end)..<end])
            if let t = tail { body.append(t) }
            while let l = body.last, l.allSatisfy(\.isWhitespace) { body.removeLast() }
            guard !body.isEmpty else { return nil }
            return Found(command: command, text: body.joined(separator: "\n"), rowsBelow: max(0, lines.count - 1 - end))
        }
        for t in typed.reversed() {
            guard let i = lines[..<end].lastIndex(where: { $0.hasPrefix(t.text) }) else { continue }
            if let f = output(i + 1, lines[i]) { return f }
            // It printed nothing (`cd`): the one before it.
            end = max(0, i + 1 - promptRows)
            tail = t.before
            first = false
        }
        // Not typed here, or the prompt was drawn anew: as many lines as it printed.
        guard first, marks.known, marks.lines > 0 else { return nil }
        var f = output(max(0, end - marks.lines), "")
        f?.isCut = end < marks.lines
        return f
    }

    /// What an output that did not end its line left on the prompt's:
    /// `{"ok":true}me@host:~$ ` (bash), `{"ok":true}%         ~ % ` (zsh: its mark, blanks to
    /// the row's end, and the terminal takes the next row for the same line).
    static func unfinished(in line: String, _ marks: CommandMarks) -> String? {
        guard marks.unfinished else { return nil }
        let blanks = line.ranges(of: /[%#]\ {2,}/).max { line.distance(from: $0.lowerBound, to: $0.upperBound) < line.distance(from: $1.lowerBound, to: $1.upperBound) }
        if let b = blanks { return String(line[..<b.lowerBound]) }
        var prompt = Substring(marks.prompt)
        while let l = prompt.last, l.isWhitespace { prompt.removeLast() }
        guard !prompt.isEmpty, let r = line.range(of: prompt), r.lowerBound > line.startIndex else { return nil }
        return String(line[..<r.lowerBound])
    }

    /// Without the shell's word for it: the cursor stands after what looks like a prompt.
    static func isPrompt(_ line: String, like typed: String?) -> Bool {
        guard let last = line.last(where: { !$0.isWhitespace }) else { return false }
        if "$#%>❯➜»λ".contains(last) { return true }
        guard let typed else { return false }
        return zip(line, typed).prefix { $0 == $1 }.count > 2
    }
}
