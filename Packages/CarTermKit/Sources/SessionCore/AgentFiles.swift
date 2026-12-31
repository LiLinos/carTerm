import Foundation
import SSHControl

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

    /// Whether a terminal's last line is a prompt waiting for the user: a password, a
    /// passphrase, a one-time code, or ssh asking whether to trust a host key (§14: the tab
    /// an agent's connection is made in then comes forward).
    public static func waitsForInput(_ line: String) -> Bool {
        let l = line.trimmingCharacters(in: .whitespaces).lowercased()
        guard let end = l.last, ":?)]".contains(end) else { return false }
        return l.range(of: #"\b(password|passphrase|passcode|verification code|one-time|otp|pin|token|yes/no)\b"#,
                       options: .regularExpression) != nil
    }

    /// `run_command`'s remote command (§14.5a): in `cwd` when given, through a login bash (sh
    /// without bash) so ~/.profile and /etc/profile set PATH as in the user's terminal; the
    /// outer `/bin/sh -c` makes any login shell (fish, csh) run it with sh's syntax.
    public static func remoteCommand(_ command: String, cwd: String?) -> String {
        "exec /bin/sh -c " + SSHCommandLine.portableQuote(loginScript) + " sh " + SSHCommandLine.portableQuote(inDirectory(command, cwd: cwd))
    }

    /// `command` in `cwd`, and not at all where that cannot be entered. Not `cd … && command`:
    /// then only its first part depends on the cd, and with `&` at the end of its first line
    /// the cd itself goes to the background and the rest runs in the home directory (§14.9).
    static func inDirectory(_ command: String, cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return command }
        let dir = cwd == "~" ? "~" : cwd.hasPrefix("~/") ? "~/" + SSHCommandLine.shellQuote(String(cwd.dropFirst(2))) : SSHCommandLine.shellQuote(cwd)
        return "cd -- \(dir) || exit; \(command)"
    }

    /// Runs `$1` in a login bash (or sh), in a process group of its own where `setsid` exists,
    /// its input /dev/null; meanwhile reads this script's own input — the pipe carTerm holds —
    /// and stops the group when that ends: closing it is how a cancelled or timed-out command
    /// is stopped on the host. Killing the local ssh does not do that: with a ControlMaster the
    /// master holds the session's descriptors and the command runs on (seen on the test server).
    /// Without setsid (macOS) the shell is stopped, then the children it had (stopping them
    /// first would let it run its next command).
    /// `wait` is quiet, or sh tells of the stopped command with a line of this script in it.
    /// fd 3 because a background list's input is /dev/null in a non-interactive shell.
    static let loginScript = #"exec 3<&0; if command -v bash >/dev/null 2>&1; then b=bash; else b=sh; fi; if command -v setsid >/dev/null 2>&1; then setsid "$b" -l -c "$1" </dev/null 3<&- & else "$b" -l -c "$1" </dev/null 3<&- & fi; p=$!; { cat <&3 >/dev/null 2>&1; kill -TERM -"$p" 2>/dev/null || { c=$(pgrep -P "$p" 2>/dev/null); kill -TERM "$p" 2>/dev/null; [ -n "$c" ] && kill -TERM $c 2>/dev/null; }; } & w=$!; exec 3<&-; wait "$p" 2>/dev/null; s=$?; kill "$w" 2>/dev/null; exit $s"#

    /// At most `limit` bytes: the head and the tail, with the middle elided.
    public static func capped(_ s: String, limit: Int = 64 * 1024) -> String {
        let d = Data(s.utf8)
        guard d.count > limit else { return s }
        let head = String(decoding: d.prefix(limit * 3 / 4), as: UTF8.self)
        let tail = String(decoding: d.suffix(limit / 4), as: UTF8.self)
        return head + "\n… [\(d.count - limit) bytes omitted] …\n" + tail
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
