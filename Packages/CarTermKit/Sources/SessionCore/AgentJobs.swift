import Foundation
import SSHControl

/// Long commands that outlive the connection (technical-design.md §14.9): `run_command` with a
/// `job` name. The same script starts the job, waits for it and takes its result; a job of a
/// name is never started twice, so sending the same call again is always safe.
public enum AgentJobs {
    /// Under the user's cache folder on the host; one folder for each job.
    static let folder = "carterm/jobs"

    public static func isName(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 64 && s.first != "." && s.first != "-"
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// `b`: where the jobs are, `j`: this one; `alive`: whether its process is there (and is
    /// still the one it was: numbers are used again after a restart).
    private static func head(_ name: String) -> String {
        #"b=${XDG_CACHE_HOME:-$HOME/.cache}/\#(folder); j=$b/\#(name); "#
            + #"alive() { p=$(cat "$j/pid" 2>/dev/null) && [ -n "$p" ] && kill -0 "$p" 2>/dev/null && { [ ! -r "/proc/$p/cmdline" ] || grep -qF \#(folder)/\#(name) "/proc/$p/cmdline"; }; }; "#
    }

    /// Starts the job when `command` is given and there is none of that name, waits up to
    /// `wait` seconds for its end and reports (`parse`).
    public static func script(_ name: String, command: String?, cwd: String?, wait: Int) -> String {
        var s = head(name)
        if let command {
            // The job's own shell: `$1` its folder, `$2` the command.
            let runner = #"echo $$ > "$1/pid"; b=sh; command -v bash >/dev/null 2>&1 && b=bash; "$b" -l -c "$2" > "$1/log" 2>&1 < /dev/null; s=$?; echo "$s $(date +%s)" > "$1/status.new"; mv "$1/status.new" "$1/status""#
            s += "c=\(SSHCommandLine.shellQuote(AgentFiles.inDirectory(command.trimmingCharacters(in: .whitespacesAndNewlines), cwd: cwd))); r=\(SSHCommandLine.shellQuote(runner)); "
                // Those that ended more than 30 days ago make room.
                + #"mkdir -p "$b" || exit; find "$b" -mindepth 2 -maxdepth 2 -name status -mtime +30 2>/dev/null | while read -r f; do rm -rf "${f%/status}"; done; "#
                // Only one can make the folder: only one starts it. Not `mkdir -m`: with Git for
                // Windows that makes the folder and says that it failed.
                + #"new=0; if (umask 077; mkdir "$j") 2>/dev/null; then new=1; date +%s > "$j/started"; printf '%s\n' "$c" > "$j/command"; "#
                // A session of its own, or (macOS) a process group and a parent that is gone: what
                // stops the wait does not reach it, and what stops the job reaches all of it. Not
                // nohup: macOS's own gives up in a session that came over ssh.
                + #"if command -v setsid >/dev/null 2>&1; then setsid sh -c "$r" sh "$j" "$c" </dev/null >/dev/null 2>&1 & else ( set -m; trap '' HUP; sh -c "$r" sh "$j" "$c" </dev/null >/dev/null 2>&1 & ); fi; "#
                + #"elif [ ! -d "$j" ]; then echo "cannot create $j" >&2; exit 1; "#
                // Another call may be making it this moment.
                + #"else [ -f "$j/command" ] || sleep 1; if [ "$(cat "$j/command" 2>/dev/null)" != "$c" ]; then echo "@carterm-job other"; cat "$j/started"; echo "$j"; head -c 600 "$j/command"; exit 0; fi; fi; "#
        } else {
            s += #"new=0; [ -d "$j" ] || { echo "@carterm-job none"; exit 0; }; "#
        }
        // Gone only when it is so three times over: a job just started has no number yet.
        return s + "e=$(($(date +%s) + \(max(0, wait)))); d=0; k=0; "
            + #"while [ ! -f "$j/status" ]; do if alive; then d=0; else d=$((d + 1)); [ $d -ge 3 ] && break; fi; [ $d = 0 ] && [ "$(date +%s)" -ge $e ] && break; k=$((k + 1)); if [ $k -le 60 ]; then sleep 1; else sleep 5; fi; done; "#
            + #"st=running; n=$(date +%s); if [ -f "$j/status" ]; then read -r st n < "$j/status"; elif [ $d -ge 3 ]; then st=gone; fi; [ -f "$j/stopped" ] && st="stopped"; "#
            + #"z=$(wc -c < "$j/log" 2>/dev/null || echo 0); echo "@carterm-job $st $new $(cat "$j/pid" 2>/dev/null || echo 0) $((n - $(cat "$j/started"))) $((z))"; echo "$j"; "#
            + #"if [ $((z)) -le 65536 ]; then cat "$j/log" 2>/dev/null; else head -c 49152 "$j/log"; printf '\n… [%s bytes omitted; all of it is in %s/log] …\n' $((z - 65536)) "$j"; tail -c 16384 "$j/log"; fi"#
    }

    /// Stops the job, with everything it started; what waits for it is told.
    public static func stopScript(_ name: String) -> String {
        head(name) + #"[ -d "$j" ] && [ ! -f "$j/status" ] && alive || exit 0; touch "$j/stopped"; kill -TERM -- "-$p"; "#
            // The whole group: the job's own shell may be gone before what it started.
            + #"i=0; while kill -0 -- "-$p" 2>/dev/null && [ $i -lt 3 ]; do sleep 1; i=$((i + 1)); done; kill -KILL -- "-$p" 2>/dev/null; "#
            + #"[ -f "$j/status" ] || echo "143 $(date +%s)" > "$j/status""#
    }

    public struct Report: Equatable, Sendable {
        public enum State: Equatable, Sendable { case ended(Int32), running, gone, stopped, other(command: String), none }
        public var state: State
        /// Started by this very call.
        public var new = false
        public var pid = 0
        public var seconds = 0
        public var folder = ""
        public var output = ""
    }

    /// What `script` printed; nil when it did not get that far.
    public static func parse(_ out: String, now: Date = Date()) -> Report? {
        // A login shell may greet first.
        guard let r = out.range(of: "@carterm-job ") else { return nil }
        let lines = out[r.upperBound...].split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let f = lines[0].split(separator: " ").map(String.init)
        switch f.first {
        case "none": return Report(state: .none)
        case "other":
            guard lines.count == 3 else { return nil }
            let rest = lines[2].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return Report(state: .other(command: (rest.count > 1 ? rest[1] : "").trimmingCharacters(in: .whitespacesAndNewlines)),
                          seconds: Int(lines[1]).map { max(0, Int(now.timeIntervalSince1970) - $0) } ?? 0, folder: rest[0])
        default:
            guard f.count == 5, lines.count >= 2 else { return nil }
            let state: Report.State? = switch f[0] {
            case "running": .running
            case "gone": .gone
            case "stopped": .stopped
            default: Int32(f[0]).map { .ended($0) }
            }
            guard let state else { return nil }
            return Report(state: state, new: f[1] == "1", pid: Int(f[2]) ?? 0, seconds: max(0, Int(f[3]) ?? 0), folder: lines[1],
                          output: lines.count > 2 ? lines[2] : "")
        }
    }

    /// The answer for the program.
    public static func text(_ r: Report, name: String, host: String) -> String {
        let took = span(r.seconds), log = "\(r.folder)/log"
        var s: String
        switch r.state {
        case .ended(let code):
            s = "exit code: \(code) (job \(name), took \(took))\n"
            if !r.new { s += "(It was started earlier: a job of a name runs once. To run it again, use another name.)\n" }
        case .running:
            // The end of what there is, not all of it each time.
            let end = r.output.count > 3000 ? "…" + r.output.suffix(3000) : r.output
            return "Job \(name) is still running after \(took) and goes on without you. Call run_command again with host \(host) and job \(name) to wait for its end "
                + "(with a timeout_seconds that covers it). Its output: \(log). To stop it: kill -- -\(r.pid)\n" + (end.isEmpty ? "(No output yet.)\n" : "--- the end of its output so far ---\n" + end)
        case .gone:
            s = "Job \(name) ended without an exit code after at most \(took): it was killed, or the machine restarted. To run it again, use another name.\n"
        case .stopped:
            s = "The user stopped job \(name) in carTerm. Do not run it again unless they ask for it.\n"
        case .other(let command):
            return "Nothing was started: a job named \(name) is there already, started \(took) ago with another command:\n\(command)\n"
                + "Use another name for this one, or leave out command to wait for that one."
        case .none:
            return "There is no job \(name) on \(host). Give a command to start it."
        }
        return s + (r.output.isEmpty ? "(No output.)\n" : "--- output ---\n" + r.output)
    }

    static func span(_ s: Int) -> String {
        s < 60 ? "\(s) s" : s < 3600 ? "\(s / 60) min \(s % 60) s" : s < 172_800 ? "\(s / 3600) h \(s % 3600 / 60) min" : "\(s / 86_400) days"
    }
}
