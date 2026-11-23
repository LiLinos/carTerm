import AppKit

/// Paths dropped on a terminal become shell words typed at the prompt, like Terminal.app:
/// quoted when needed, separated by spaces, with a trailing space. No Return.
public enum DroppedPaths {
    /// Carries a path from carTerm's files panel. Remote rows are file promises with no
    /// local file URL, so the path travels in its own type.
    public static let pasteboardType = NSPasteboard.PasteboardType("dev.carterm.path")

    /// Types a terminal accepts in a drop.
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [pasteboardType, .fileURL]

    public static func text(for paths: [String]) -> String {
        let words = paths.filter { !$0.isEmpty }.map(quote)
        return words.isEmpty ? "" : words.joined(separator: " ") + " "
    }

    /// Plain words stay bare; anything else is single-quoted (POSIX, `'` as `'\''`).
    public static func quote(_ s: String) -> String {
        let safe = s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-+,:@%=".contains($0)) }
        return safe ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Paths on a drag pasteboard, one per item: our path type first, else a file URL.
    static func paths(on pb: NSPasteboard) -> [String] {
        (pb.pasteboardItems ?? []).compactMap { item in
            if let p = item.string(forType: pasteboardType) { return p }
            if let s = item.string(forType: .fileURL), let u = URL(string: s), u.isFileURL { return u.path }
            return nil
        }
    }
}
