import Foundation
import SSHControl

/// Zero-install directory follow (author: carTerm must work without changing servers).
/// Finds this tab's remote processes by the `LC_CARTERM_SESSION` marker and reports
///   - inside tmux: the client's active pane path (tmux tracks it itself);
///   - otherwise: the cwd of the terminal's foreground process.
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
              tmux display-message -p -c "$t" '#{pane_current_path}' 2>/dev/null && exit 0 ;;
          esac
        done
        for p in $pids; do
          case "$(readlink /proc/$p/fd/0)" in /dev/pts/*|/dev/tty*) ;; *) continue ;; esac
          # Field 8 of /proc/<pid>/stat (after the parenthesised name); no ps in slim images.
          fg=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | cut -d' ' -f6)
          [ -n "$fg" ] && [ "$fg" -gt 0 ] 2>/dev/null && readlink "/proc/$fg/cwd" && exit 0
        done
        exit 4
        """
    }

    /// The probed directory, or nil (not found, not Linux, no connection).
    public static func probe(target: SSHTarget, controlPath: String, marker: String,
                             runner: any SSHRunner = ProcessSSHRunner()) async -> String? {
        let r = await runner.run(SSHCommandLine.exec(target, controlPath: controlPath, command: script(marker: marker)))
        guard r.status == 0 else { return nil }
        let path = r.stdout.trimmingCharacters(in: .newlines)
        return path.hasPrefix("/") ? path : nil
    }
}
