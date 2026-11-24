import Foundation
import SSHControl

/// Zero-install directory follow (author: carTerm must work without changing servers).
/// Finds this tab's remote processes by the `LC_CARTERM_SESSION` marker and reports
///   - inside tmux: the client's active pane path (tmux tracks it itself), then "tmux";
///   - otherwise: the cwd of the terminal's foreground process, then that process's name
///     and argv[0] (for the timestamp column, technical-design.md §4.9).
/// Linux only (/proc). Runs read-only through the ControlMaster.
public enum DirectoryProbe {
    public static func script(marker: String) -> String {
        // The marker is a UUID; validated so it can be embedded literally.
        precondition(marker.allSatisfy { $0.isHexDigit || $0 == "-" })
        return """
        m='\(SSHCommandLine.sessionMarkerVariable)=\(marker)'
        [ -d /proc/self ] || exit 2
        pids=$(grep -lzx "$m" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3)
        [ -n "$pids" ] || exit 3
        for p in $pids; do
          case "$(cat /proc/$p/comm 2>/dev/null)" in
            tmux*client*)
              t=$(readlink /proc/$p/fd/0)
              tmux display-message -p -c "$t" '#{pane_current_path}' 2>/dev/null && echo tmux && exit 0 ;;
          esac
        done
        for p in $pids; do
          case "$(readlink /proc/$p/fd/0)" in /dev/pts/*|/dev/tty*) ;; *) continue ;; esac
          fg=$(ps -o tpgid= -p "$p" 2>/dev/null | tr -d ' ')
          if [ -n "$fg" ] && [ "$fg" -gt 0 ] 2>/dev/null && readlink "/proc/$fg/cwd"; then
            a0=$(tr '\\000' '\\n' < "/proc/$fg/cmdline" 2>/dev/null | head -n 1)
            echo "$(cat "/proc/$fg/comm" 2>/dev/null) ${a0##*/}"
            exit 0
          fi
        done
        exit 4
        """
    }

    public struct Result: Equatable, Sendable {
        public var path: String
        /// The foreground program's names ("tmux", or its comm and argv[0]).
        public var foreground: [String]
    }

    /// The probed directory and foreground program, or nil (not found, not Linux, no
    /// connection).
    public static func probe(target: SSHTarget, controlPath: String, marker: String,
                             runner: any SSHRunner = ProcessSSHRunner()) async -> Result? {
        let r = await runner.run(SSHCommandLine.execArguments(target, controlPath: controlPath, command: script(marker: marker)))
        guard r.status == 0 else { return nil }
        return parse(r.stdout)
    }

    static func parse(_ out: String) -> Result? {
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let path = lines.first, path.hasPrefix("/") else { return nil }
        let fg = lines.count > 1 ? lines[1].split(separator: " ").map(String.init) : []
        return Result(path: path, foreground: fg)
    }
}
