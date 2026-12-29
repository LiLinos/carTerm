import Foundation
import SSHControl

/// Programs that a server keeps when the connection drops (technical-design.md §23.7):
/// `carterm-service` on the server, and what is said to it over ssh.
public enum ServerService {
    /// Status of an ssh session whose terminal another one shows now (`shell.rs`).
    public static let takenStatus: Int32 = 253

    /// A self-test's home folder on a real server: nothing of its is put into the user's own. Its
    /// `bin` comes first: a stand-in for `crontab`.
    nonisolated(unsafe) public static var homeForTests: String?
    private static func sh(_ script: String) -> String {
        SSHCommandLine.shCommand((homeForTests.map { "export HOME=\(SSHCommandLine.shellQuote($0)); PATH=\"$HOME/bin:$PATH\"; " } ?? "") + script)
    }

    static let program = #""$HOME/.carterm/bin/carterm-service""#
    /// What sshd says to whoever logs in is left out when it is given a command.
    private static let loginShell = #"[ -e "$HOME/.hushlogin" ] || cat /run/motd.dynamic /etc/motd 2>/dev/null; exec "${SHELL:-/bin/sh}" -l"#

    /// What a tab's ssh runs in place of the login shell, or of `command`. Where the program is
    /// missing or does not run: what it would have run, as if it were not there. `again`: the
    /// tab has been there before.
    public static func shell(id: String, again: Bool, command: String? = nil) -> String {
        let q = SSHCommandLine.shellQuote
        let its = program + " shell " + q(id) + (again ? " again" : "") + (command.map { " run " + q($0) } ?? "")
        // Its own process is not one of the tab's (§7.1): those it marks itself.
        return sh("if \(program) --build >/dev/null 2>&1; then unset \(SSHCommandLine.sessionMarkerVariable); exec \(its); fi; "
            + (command.map { #"exec "${SHELL:-/bin/sh}" -c "# + q($0) } ?? loginShell))
    }

    // MARK: Putting it there

    /// How things stand on a server, as `probe` says.
    public struct Found: Equatable, Sendable {
        public var system = "", machine = "", build = "", version = "", shell = ""
        /// It ends all of a user's programs when the last session is over.
        public var endsAll = false
        public var terminals: [Terminal] = []
        /// When the service that runs was started.
        public var since: Date?
        public init() {}
    }

    /// One that a server keeps.
    public struct Terminal: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var program: String
        public var directory: String
        public var started: Double
        /// A session shows it now.
        public var shown: Bool
        public var ended: Bool
    }

    public static var probe: String { sh("""
        echo "system $(uname -s)"; echo "machine $(uname -m)"; echo "shell $SHELL"
        echo "build $(\(program) --build 2>/dev/null)"; echo "version $(cat "$HOME/.carterm/bin/version" 2>/dev/null)"
        echo "ends $(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager KillUserProcesses 2>/dev/null)"
        echo "since $(stat -c %Y "$HOME/.carterm/$(cat /proc/sys/kernel/hostname)/service" 2>/dev/null)"
        echo "terminals $(\(program) list 2>/dev/null)"
        """) }

    public static func parse(_ out: String) -> Found? {
        var f = Found()
        for line in out.split(separator: "\n") {
            let (k, v) = line.firstIndex(of: " ").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) } ?? (String(line), "")
            switch k {
            case "system": f.system = v
            case "machine": f.machine = v
            case "shell": f.shell = v
            case "build": f.build = v
            case "version": f.version = v
            case "ends": f.endsAll = v == "b true"
            case "since": f.since = Double(v).map(Date.init(timeIntervalSince1970:))
            case "terminals": f.terminals = (try? JSONDecoder().decode([Terminal].self, from: Data(v.utf8))) ?? []
            default: break
            }
        }
        return f.system.isEmpty ? nil : f
    }

    public enum Plan: Equatable, Sendable {
        case ready
        /// The packed program for this kind of machine.
        case install(String)
        case unsupported(String)
    }

    /// `build`, `version`: of the one that this carTerm brings.
    public static func plan(_ f: Found, build: String, version: String) -> Plan {
        guard f.system == "Linux" else { return .unsupported(L("这台服务器是 \(f.system)，目前只支持 Linux。")) }
        // Another Mac with a newer carTerm has been here: its stays.
        if f.build == build || !f.build.isEmpty && isNewer(f.version, than: version) { return .ready }
        switch f.machine {
        case "x86_64", "amd64": return .install("carterm-service-x86_64")
        case "aarch64", "arm64": return .install("carterm-service-aarch64")
        default: return .unsupported(L("这台服务器的处理器是 \(f.machine)，目前只支持 x86-64 和 ARM64。"))
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// Reads the packed program from its input. Says why when it does not work.
    public static func install(build: String, version: String) -> String {
        sh("""
            umask 077; d="$HOME/.carterm/bin"; mkdir -p "$d" && chmod 700 "$HOME/.carterm" "$d" || exit 1
            n="$d/new"; gzip -dc > "$n" && chmod 700 "$n" || exit 1
            if [ "$("$n" --build)" != \(SSHCommandLine.shellQuote(build)) ]; then echo "it does not run here" >&2; exit 1; fi
            mv -f "$n" "$d/carterm-service" && printf '%s\\n' \(SSHCommandLine.shellQuote(version)) > "$d/version" && exec "$d/carterm-service" update
            """)
    }

    public static func end(_ ids: [String]) -> String {
        sh("exec \(program) end " + ids.map(SSHCommandLine.shellQuote).joined(separator: " "))
    }

    // MARK: The page for devices

    /// The line in the user's table of cron while devices reach the server by themselves
    /// (`with_line` in `shell.rs`).
    public static let atBoot = #"@reboot "$HOME/.carterm/bin/carterm-service" again"#
    /// Reads what it goes by (`WebKeys.told`). Says how devices get there. `lang`: for its
    /// terminals, where the server sets none.
    public static func pageOn(lang: String?) -> String {
        sh((lang.map { "export LANG=\"${LANG:-\"\(SSHCommandLine.shellQuote($0))\"}\"; " } ?? "") + "exec \(program) page on")
    }
    /// Not for the devices of this Mac any more.
    public static func pageOff(mac: String) -> String { sh("exec \(program) page off \(SSHCommandLine.shellQuote(mac))") }

    /// Ends all that it keeps, and takes away all that is there of it.
    public static var remove: String { sh("exec \(program) remove") }
}
