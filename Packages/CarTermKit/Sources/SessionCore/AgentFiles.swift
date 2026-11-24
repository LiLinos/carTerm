import Foundation

/// Text handling for the remote file tools (technical-design.md §14.2).
public enum AgentFiles {
    public enum EditError: Error, Equatable, CustomStringConvertible {
        case emptyOld
        case unchanged
        case notFound
        case notUnique(Int)
        public var description: String {
            switch self {
            case .emptyOld: "old_string is empty"
            case .unchanged: "old_string and new_string are the same"
            case .notFound: "old_string was not found in the file (it must match exactly, including whitespace)"
            case .notUnique(let n): "old_string occurs \(n) times; give more context to make it unique, or set replace_all"
            }
        }
    }

    /// Exact replacement; returns the new text and how many places changed.
    public static func applyEdit(_ text: String, old: String, new: String, replaceAll: Bool) -> Result<(String, Int), EditError> {
        guard !old.isEmpty else { return .failure(.emptyOld) }
        guard old != new else { return .failure(.unchanged) }
        let n = text.components(separatedBy: old).count - 1
        guard n > 0 else { return .failure(.notFound) }
        guard n == 1 || replaceAll else { return .failure(.notUnique(n)) }
        return .success((text.replacingOccurrences(of: old, with: new), n))
    }

    /// `cat -n` style lines `offset ..< offset+limit` (1-based), with a note when more follow.
    public static func numbered(_ text: String, offset: Int = 1, limit: Int = 2000) -> String {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        guard !lines.isEmpty else { return "(empty file)" }
        let start = max(1, offset)
        guard start <= lines.count else { return "(the file has \(lines.count) lines)" }
        let end = min(lines.count, start + max(1, limit) - 1)
        var out = (start...end).map { String(format: "%6d\t", $0) + lines[$0 - 1] }.joined(separator: "\n")
        if end < lines.count { out += "\n… (\(lines.count - end) more lines; read again with offset \(end + 1))" }
        return out
    }

    /// Text if `data` looks like UTF-8 text, else nil (NUL bytes or invalid UTF-8).
    public static func text(_ data: Data) -> String? {
        if data.prefix(8192).contains(0) { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// At most `limit` bytes: the head and the tail, with the middle elided.
    public static func capped(_ s: String, limit: Int = 64 * 1024) -> String {
        let d = Data(s.utf8)
        guard d.count > limit else { return s }
        let head = String(decoding: d.prefix(limit * 3 / 4), as: UTF8.self)
        let tail = String(decoding: d.suffix(limit / 4), as: UTF8.self)
        return head + "\n… [\(d.count - limit) bytes omitted] …\n" + tail
    }

    /// `~/x` → home + `/x`; relative paths are taken from home too.
    public static func absolute(_ path: String, home: String?) -> String {
        let h = home ?? "/"
        if path == "~" { return h }
        if path.hasPrefix("~/") { return (h as NSString).appendingPathComponent(String(path.dropFirst(2))) }
        if path.hasPrefix("/") { return path }
        return (h as NSString).appendingPathComponent(path)
    }

    /// A few lines around the first change, for the approval prompt and the history.
    public static func snippet(old: String, new: String, maxLines: Int = 12) -> String {
        func cut(_ s: String) -> String {
            let l = s.components(separatedBy: "\n")
            return l.count <= maxLines ? s : l.prefix(maxLines).joined(separator: "\n") + "\n…"
        }
        return "- " + cut(old).replacingOccurrences(of: "\n", with: "\n- ")
            + "\n+ " + cut(new).replacingOccurrences(of: "\n", with: "\n+ ")
    }
}
