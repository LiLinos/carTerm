import Foundation
import SSHControl

/// Zero-install directory follow (author: carTerm must work without changing servers).
/// Finds this tab's remote processes by the `LC_CARTERM_SESSION` marker and reports
///   - inside tmux: the client's active pane path (tmux tracks it itself);
///   - otherwise: the cwd of the terminal's foreground process.
/// Runs read-only through the ControlMaster. On a Mac the marker cannot be read: there the
/// tab's terminal device stands for it (§7.7). Also names the foreground program (and its
/// pid outside tmux), for 最近 (§6.4 收藏与最近).
public enum DirectoryProbe {
    public struct Result: Equatable, Sendable {
        public var path: String
        public var command: String?
        public var pid: Int32?
        /// The foreground process's command line (empty inside tmux).
        public var args: [String] = []
        /// The answer came from tmux.
        public var isInTmux: Bool { command != nil && pid == nil }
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

    /// What is done once this tab's terminal is found: say what is in front there; end its tmux
    /// client (§21.11); or run `then`, given the process that is in front (in tmux, the one its
    /// pane was made with, and the pane), and end with that (§21.13).
    public enum Purpose: Equatable, Sendable { case place, leaveTmux, front(then: String) }

    /// `-u`: where the login has no UTF-8, tmux would print `_` for the tabs and for Chinese.
    private static func tmux(_ client: String, _ purpose: Purpose) -> String {
        switch purpose {
        case .place: "tmux -u display-message -p -c \"\(client)\" '#{pane_current_path}\t#{pane_current_command}\t' 2>/dev/null && exit 0"
        case .leaveTmux: "tmux detach-client -t \"\(client)\" 2>/dev/null && exit 0"
        case .front(let then): "r=$(tmux display-message -p -c \"\(client)\" '#{pane_pid} #{pane_id}' 2>/dev/null) && [ -n \"$r\" ] && { \(then) $r; exit; }"
        }
    }
    /// Outside tmux: `fg` is in front.
    private static func outside(_ purpose: Purpose) -> String {
        if case .front(let then) = purpose { "\(then) \"$fg\"; exit" } else { "" }
    }

    /// `tty`: the tab's terminal on a Mac server, once known (§7.7).
    public static func script(marker: String, tty: String? = nil, purpose: Purpose = .place) -> String {
        // The marker is a UUID; validated so it can be embedded literally.
        precondition(marker.allSatisfy { $0.isHexDigit || $0 == "-" })
        return """
        m='\(SSHCommandLine.sessionMarkerVariable)=\(marker)'
        \(SSHCommandLine.findTmux)
        if [ ! -d /proc/self ]; then
        [ "$(uname)" = Darwin ] || exit 2
        \(macScript(tty: tty, purpose))
        fi
        pids=$(grep -lsF -- "$m" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3)
        [ -n "$pids" ] || exit 3
        for p in $pids; do
          case "$(cat /proc/$p/comm 2>/dev/null)" in
            tmux*client*)
              t=$(readlink /proc/$p/fd/0)
              \(tmux("$t", purpose)) ;;
          esac
        done
        for p in $pids; do
          case "$(readlink /proc/$p/fd/0)" in /dev/pts/*|/dev/tty*) ;; *) continue ;; esac
          # Field 8 of /proc/<pid>/stat (after the parenthesised name); no ps in slim images.
          fg=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | cut -d' ' -f6)
          if [ -n "$fg" ] && [ "$fg" -gt 0 ] 2>/dev/null && d=$(readlink "/proc/$fg/cwd"); then
            \(outside(purpose))
            a=$(head -c 512 "/proc/$fg/cmdline" 2>/dev/null | tr '\\000\\t\\n' '\\037  ')
            printf '%s\t%s\t%s\t%s\n' "$d" "$(cat "/proc/$fg/comm" 2>/dev/null)" "$fg" "$a"; exit 0
          fi
        done
        exit 4
        """
    }

    /// The probe's exit status when it asked the host's terminals to say which tab they are.
    public static let askedStatus: Int32 = 5
    /// … and when this connection has no terminal, or `tty` is not one of them (any more).
    public static let wrongTerminalStatus: Int32 = 4

    /// The part for a Mac (§7.7). This shell and the host's tabs are children of the same
    /// sshd: its children on a terminal are the tabs. Not knowing which is ours, it sends
    /// each a mark the tab hears (`TerminalMark`).
    private static func macScript(tty: String?, _ purpose: Purpose) -> String {
        precondition(tty.map(TerminalMark.isValid) ?? true)
        return """
        t='\(tty ?? "")'
        r=$(ps -axo pid=,ppid=,pgid=,tpgid=,tty=,comm= | awk -v me=$$ -v want="$t" '
          { p=$1; pp[p]=$2; pg[p]=$3; tp[p]=$4; tt[p]=$5; $1=$2=$3=$4=$5=""; sub(/^ +/,""); c[p]=$0 }
          END {
            p=me; while (p>1 && c[p] !~ /^([^ ]*\\/)?sshd/) p=pp[p]
            if (p<=1) exit
            for (q in pp) {
              if (pp[q]!=p || tt[q] !~ /^ttys/) continue
              if (want=="") { print tt[q]; continue }
              if (tt[q]!=want) continue
              f=tp[q]
              if (!(f in pp)) { f=q; for (o in pp) if (tt[o]==want && pg[o]==tp[q]) f=o }
              print f, q, c[f]
            }
          }')
        [ -n "$r" ] || exit \(wrongTerminalStatus)
        if [ -z "$t" ]; then
          for x in $r; do (printf '\(TerminalMark.prefixForPrintf)%s\\007' "$x" >"/dev/$x") </dev/null >/dev/null 2>&1 & done
          exit \(askedStatus)
        fi
        set -- $r
        fg=$1; sh=$2; shift 2; c="$*"; c=${c##*/}; c=${c#-}
        case $c in
          tmux*) \(tmux("/dev/$t", purpose)) ;;
        esac
        \(outside(purpose))
        d=
        for p in $fg $sh; do
          d=$(lsof -w -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
          [ -n "$d" ] && break
        done
        [ -n "$d" ] || exit 6
        a=$(ps -ww -o args= -p "$fg" 2>/dev/null | head -c 512 | tr -d '\\n' | tr ' \\t' '\\037\\037')
        printf '%s\t%s\t%s\t%s\n' "$d" "$c" "$fg" "$a"; exit 0
        """
    }

    /// What to run on the server: whatever the login shell there (§5.1).
    public static func command(marker: String, tty: String? = nil, sampleDir: String? = nil) -> String {
        SSHCommandLine.shCommand(script(marker: marker, tty: tty, sampleDir: sampleDir))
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
    public static func script(marker: String, tty: String? = nil, sampleDir: String?) -> String {
        guard let sampleDir else { return script(marker: marker, tty: tty) }
        return "(\n" + script(marker: marker, tty: tty) + "\n); s=$?\necho '\(sampleMark)'\n("
            + ServerSample.script(dir: sampleDir) + "); echo \"\(sampleMark)-end $?\"\nexit $s"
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

    /// What one run of the probe brought back.
    public struct Answer: Sendable {
        /// The directory and foreground program, or nil (not found, no connection, a system
        /// that is neither Linux nor macOS).
        public var result: Result?
        public var sample: Sample?
        /// A Mac that did not know this tab's terminal yet: it was asked, and `TerminalMark`
        /// arrives in the tab's output.
        public var asked = false
        /// `tty` was not one of the connection's terminals.
        public var wrongTerminal = false

        init(result: Result?, sample: Sample?, asked: Bool, wrongTerminal: Bool) { (self.result, self.sample, self.asked, self.wrongTerminal) = (result, sample, asked, wrongTerminal) }
        /// Known without a probe: a machine without ssh says it by itself (§23.13).
        public init(_ result: Result?) { self.init(result: result, sample: nil, asked: false, wrongTerminal: false) }
    }

    public static func probe(target: SSHTarget, controlPath: String, marker: String, tty: String? = nil, sampleDir: String? = nil,
                             runner: any SSHRunner = ProcessSSHRunner()) async -> Answer {
        let r = await runner.run(SSHCommandLine.exec(target, controlPath: controlPath, command: command(marker: marker, tty: tty, sampleDir: sampleDir)))
        let parts = split(status: r.status, stdout: r.stdout)
        return Answer(result: parts.result, sample: parts.sample, asked: r.status == askedStatus,
                      wrongTerminal: tty != nil && r.status == wrongTerminalStatus)
    }
}

/// How a tab on a Mac server learns its terminal's name (§7.7): the probe writes this to the
/// terminal, and it comes back in the output of the tab that shows it.
public enum TerminalMark {
    static let prefix = Data("\u{1B}]6973;carterm-tty=".utf8)
    static let prefixForPrintf = #"\033]6973;carterm-tty="#
    private static let longestName = 16

    /// It ends up in a shell script: nothing but letters and digits.
    public static func isValid(_ name: String) -> Bool {
        name.hasPrefix("tty") && name.count <= longestName && name.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) }
    }

    /// The name in a chunk of output, and the chunk without the mark; nil when there is none
    /// (the usual case: nothing is copied). One cut in two by a read is missed; the probe
    /// asks again.
    public static func take(_ bytes: UnsafeRawBufferPointer) -> (name: String, rest: Data)? {
        guard let base = bytes.baseAddress, bytes.count > prefix.count,
              let hit = prefix.withUnsafeBytes({ memmem(base, bytes.count, $0.baseAddress!, $0.count) }) else { return nil }
        let start = UnsafeRawPointer(hit) - base
        let nameAt = start + prefix.count
        guard let end = bytes[nameAt..<min(nameAt + longestName + 1, bytes.count)].firstIndex(of: 0x07) else { return nil }
        let name = String(decoding: bytes[nameAt..<end], as: UTF8.self)
        guard isValid(name) else { return nil }
        var rest = Data(bytes[..<start])
        rest.append(contentsOf: bytes[(end + 1)...])
        return (name, rest)
    }
}
