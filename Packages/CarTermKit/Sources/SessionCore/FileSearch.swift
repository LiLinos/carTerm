import Foundation

/// "在此文件夹中搜索" and the names "拷贝/粘贴" gives copies (technical-design.md §6.4).
public enum FileSearch {
    /// At most this many results are shown.
    public static let limit = 500

    /// The `-iname` pattern: the query itself when it has wildcards, else "contains".
    public static func pattern(_ query: String) -> String {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.contains("*") || q.contains("?") ? q : "*\(q)*"
    }

    /// Args: directory, pattern, "1" to include hidden items. One path per line, at most
    /// `limit + 1` (one more tells that there were more).
    public static let script = """
        dir=$1; pat=$2; hidden=$3
        if [ "$hidden" = 1 ]; then
          find "$dir" -mindepth 1 -iname "$pat" -print 2>/dev/null | head -n \(limit + 1)
        else
          find "$dir" -mindepth 1 -name '.*' -prune -o -iname "$pat" -print 2>/dev/null | head -n \(limit + 1)
        fi
        """

    /// Paths from the script's output, and whether there were more than `limit`.
    public static func parse(_ out: String) -> (paths: [String], more: Bool) {
        let all = out.split(separator: "\n").map(path).filter { $0.hasPrefix("/") }
        return (Array(all.prefix(limit)), all.count > limit)
    }
    /// One that a command there has written: `C:/a` on Windows, called `/C:/a` here (§23.13).
    static func path(_ said: Substring) -> String { said.hasPrefix("/") ? String(said) : TerminalLink.ofWindows(String(said)) }

    /// Args: pairs of source and destination. Copies each with `cp -Rp`; stops at the first
    /// failure.
    public static let copyScript = """
        while [ $# -ge 2 ]; do
          cp -Rp -- "$1" "$2" || exit 1
          shift 2
        done
        """

    /// "name 副本.ext", then "name 副本 2.ext"… — the first not in `taken` (Finder's style).
    public static func copyName(_ name: String, isDirectory: Bool, taken: Set<String>) -> String {
        let ns = name as NSString
        let ext = isDirectory || name.hasPrefix(".") && !name.dropFirst().contains(".") ? "" : ns.pathExtension
        let base = ext.isEmpty ? name : ns.deletingPathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        var n = 1
        while true {
            let candidate = base + (n == 1 ? L(" 副本") : L(" 副本 \(n)")) + suffix
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }
}
