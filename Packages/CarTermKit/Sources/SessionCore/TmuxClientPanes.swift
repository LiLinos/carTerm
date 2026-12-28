import Foundation

/// Which directory a tmux pane on this Mac is in, for ⌘-click on a relative path there
/// (technical-design.md §13 ⌘ 点击路径). One `list-clients` names every client's window with
/// its panes.
public enum TmuxClientPanes {
    static let format = "#{client_pid}\t#{window_zoomed_flag}\t#{status}\t#{status-position}"
        + "#{P:\t#{pane_active} #{pane_left} #{pane_top} #{pane_right} #{pane_bottom} #{pane_current_path}}"

    public static func arguments(client args: [String]) -> [String] { ["-u"] + socket(of: args) + ["list-clients", "-F", format] }

    /// What each client's window has in front: the process its pane was made with (§21.13).
    public static func processes(client args: [String]) -> [String] { socket(of: args) + ["list-clients", "-F", "#{client_pid} #{pane_pid}"] }
    public static func process(in output: String, client pid: Int32) -> Int32? {
        output.split(separator: "\n").first { $0.hasPrefix("\(pid) ") }.flatMap { Int32($0.split(separator: " ")[1]) }
    }

    /// Ends this client only; the session goes on (§21.11).
    public static func detach(client args: [String], tty: String) -> [String] { socket(of: args) + ["detach-client", "-t", tty] }

    /// The client's own tmux: the socket (`-L`, `-S`) of its command.
    private static func socket(of args: [String]) -> [String] {
        var socket: [String] = []
        var i = 1
        while i < args.count, args[i].hasPrefix("-") {
            let a = args[i]
            if a == "-L" || a == "-S", i + 1 < args.count { socket += [a, args[i + 1]]; i += 1 }
            else if a.hasPrefix("-L") || a.hasPrefix("-S") { socket.append(a) }
            else if ["-c", "-f", "-T"].contains(a) { i += 1 }
            i += 1
        }
        return socket
    }

    /// The directory of the pane at a cell of the client's terminal; of the active pane when
    /// the cell is in none.
    public static func directory(in output: String, client pid: Int32, row: Int, column: Int) -> String? {
        for l in output.split(separator: "\n") {
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count > 4, f[0] == String(pid) else { continue }
            // Status lines above the panes: "on" is one, else their number.
            let top = f[3] == "top" ? (f[2] == "on" ? 1 : Int(f[2]) ?? 0) : 0
            var active: String?
            for pane in f[4...] {
                let p = pane.split(separator: " ", maxSplits: 5).map(String.init)
                guard p.count == 6, let x0 = Int(p[1]), let y0 = Int(p[2]), let x1 = Int(p[3]), let y1 = Int(p[4]) else { continue }
                if p[0] == "1" { active = p[5] }
                // A zoomed window shows the active pane alone.
                if f[1] != "1", (x0...max(x0, x1)).contains(column), (y0...max(y0, y1)).contains(row - top) { return p[5] }
            }
            return active
        }
        return nil
    }
}
