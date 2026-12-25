import Foundation

/// Text shown where there is room for one line (technical-design.md §14.3 多行命令).
public enum DisplayText {
    /// The first line that says something, with " ⏎…" when more follow; cut to `limit`
    /// characters (with "…") when given. Tabs and runs of spaces become one space.
    public static func oneLine(_ text: String, limit: Int? = nil) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ") }
            .filter { !$0.isEmpty }
        guard var line = lines.first else { return "" }
        let more = lines.count > 1
        if let limit, line.count + (more ? 2 : 0) > limit {
            line = String(line.prefix(max(1, limit - 1))) + "…"
            return line
        }
        return more ? line + " ⏎…" : line
    }

    /// `oneLine` of a shell command, from what it runs: `cd <somewhere>` and `set -e` at its
    /// start say little and take the room (§14.3).
    public static func command(_ text: String, limit: Int? = nil) -> String {
        var rest = Substring(text)
        while let r = rest.range(of: #"^\s*(cd\s+(--\s+)?("[^"\n]*"|'[^'\n]*'|(\\.|[^\s;&|\\'"])+)+|set\s+-[^\n;&|]*)[ \t]*(\|\|\s*(exit|return)(\s+\d+)?[ \t]*)?(&&|;|\n)\s*"#, options: .regularExpression) {
            rest = rest[r.upperBound...]
        }
        let line = oneLine(String(rest), limit: limit)
        return line.isEmpty ? oneLine(text, limit: limit) : line
    }
}
