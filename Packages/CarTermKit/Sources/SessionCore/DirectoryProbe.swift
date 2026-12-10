import Foundation
import SSHControl

/// Zero-install directory follow (author: carTerm must work without changing servers).
/// Finds this tab's remote processes by the `LC_CARTERM_SESSION` marker and reports
///   - inside tmux: the client's active pane path (tmux tracks it itself);
///   - otherwise: the cwd of the terminal's foreground process.
/// Linux only (/proc). Runs read-only through the ControlMaster. Also names the foreground
/// program (and its pid outside tmux), for 最近 (§6.4 收藏与最近).
public enum DirectoryProbe {
    public struct Result: Equatable, Sendable {
        public var path: String
        public var command: String?
        public var pid: Int32?
        /// The foreground process's command line (empty inside tmux).
        public var args: [String] = []
    }

    /// `path<TAB>command<TAB>pid<TAB>args` (args separated by 0x1F; any may be empty).
    public static func parse(_ stdout: String) -> Result? {
        let line = stdout.trimmingCharacters(in: .newlines)
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard let path = parts.first, path.hasPrefix("/") else { return nil }
        let command = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        let pid = parts.count > 2 ? Int32(parts[2]) : nil
        let args = parts.count > 3 ? parts[3].split(separator: "\u{1F}").map(String.init) : []
        return Result(path: path, command: command, pid: pid, args: args)
    }

    public static func script(marker: String) -> String {
        // The marker is a UUID; validated so it can be embedded literally.
        precondition(marker.allSatisfy { $0.isHexDigit || $0 == "-" })
        return """
        m='\(SSHCommandLine.sessionMarkerVariable)=\(marker)'
        [ -d /proc/self ] || exit 2
        pids=$(grep -lsF -- "$m" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3)
        [ -n "$pids" ] || exit 3
        for p in $pids; do
          case "$(cat /proc/$p/comm 2>/dev/null)" in
            tmux*client*)
              t=$(readlink /proc/$p/fd/0)
              tmux display-message -p -c "$t" '#{pane_current_path}	#{pane_current_command}	' 2>/dev/null && exit 0 ;;
          esac
        done
        for p in $pids; do
          case "$(readlink /proc/$p/fd/0)" in /dev/pts/*|/dev/tty*) ;; *) continue ;; esac
          # Field 8 of /proc/<pid>/stat (after the parenthesised name); no ps in slim images.
          fg=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | cut -d' ' -f6)
          if [ -n "$fg" ] && [ "$fg" -gt 0 ] 2>/dev/null && d=$(readlink "/proc/$fg/cwd"); then
            a=$(head -c 512 "/proc/$fg/cmdline" 2>/dev/null | tr '\\000\\t\\n' '\\037  ')
            printf '%s\t%s\t%s\t%s\n' "$d" "$(cat "/proc/$fg/comm" 2>/dev/null)" "$fg" "$a"; exit 0
          fi
        done
        exit 4
        """
    }

    /// What to run on the server: whatever the login shell there (§5.1).
    public static func command(marker: String, sampleDir: String? = nil) -> String {
        SSHCommandLine.shCommand(script(marker: marker, sampleDir: sampleDir))
    }

    /// The probed directory and foreground program, or nil (not found, not Linux, no connection).
    public static func probe(target: SSHTarget, controlPath: String, marker: String,
                             runner: any SSHRunner = ProcessSSHRunner()) async -> Result? {
        await probe(target: target, controlPath: controlPath, marker: marker, sampleDir: nil, runner: runner).result
    }

    /// What the server load query said when it rode along (§5.8 与目录查询合并): its exit
    /// status (3: no /proc/stat) and output, as `ServerSample.command` would have given them.
    public struct Sample: Equatable, Sendable {
        public var status: Int32
        public var output: String
    }

    static let sampleMark = "@@carterm-sample"

    /// The probe, and with `sampleDir` (shell-quoted) the server load sample in the same
    /// command: one ssh process instead of two (§7.1 按需查询). Each part in a subshell, so
    /// neither's `exit` cuts the other short; the probe's status stays the command's.
    public static func script(marker: String, sampleDir: String?) -> String {
        guard let sampleDir else { return script(marker: marker) }
        return "(\n" + script(marker: marker) + "\n); s=$?\necho '\(sampleMark)'\n("
            + ServerSample.command(dir: sampleDir) + "); echo \"\(sampleMark)-end $?\"\nexit $s"
    }

    /// Splits a combined run: the probe's result, and the sample if one was asked for.
    public static func split(status: Int32, stdout: String) -> (result: Result?, sample: Sample?) {
        guard let start = stdout.range(of: sampleMark + "\n") else { return (status == 0 ? parse(stdout) : nil, nil) }
        let probeOut = String(stdout[..<start.lowerBound])
        let rest = stdout[start.upperBound...]
        guard let end = rest.range(of: sampleMark + "-end ", options: .backwards) else { return (status == 0 ? parse(probeOut) : nil, nil) }
        let code = Int32(rest[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
        return (status == 0 ? parse(probeOut) : nil, Sample(status: code, output: String(rest[..<end.lowerBound])))
    }

    public static func probe(target: SSHTarget, controlPath: String, marker: String, sampleDir: String?,
                             runner: any SSHRunner = ProcessSSHRunner()) async -> (result: Result?, sample: Sample?) {
        let r = await runner.run(SSHCommandLine.exec(target, controlPath: controlPath, command: command(marker: marker, sampleDir: sampleDir)))
        return split(status: r.status, stdout: r.stdout)
    }
}
