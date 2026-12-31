import Foundation

/// A host argument for ssh: an alias from `~/.ssh/config` or a validated `user@host`.
public struct SSHTarget: Hashable, Sendable, CustomStringConvertible {
    public let value: String
    /// Connection parameters for hosts created in carTerm (`-o HostName=…` etc.), placed
    /// before `--` in every ssh invocation so all of them reach the same master (§5.10).
    /// Empty for ~/.ssh/config aliases and plain `user@host`.
    public let options: [String]
    /// Set for a local container (§5.11); `value` is then `docker:<name>`.
    public let container: ContainerRef?
    /// Set for a machine that is reached by the address of its page (§23.13).
    public let page: ServicePage?
    /// ssh gets there: neither of these.
    public var isSSH: Bool { container == nil && page == nil }

    public enum ValidationError: Error, Equatable {
        case empty
        case tooLong
        case leadingDash
        case invalidCharacter(Character)
    }

    /// Rejects anything ssh could read as an option or that has no business in a host name.
    /// Shell safety is handled separately by quoting.
    public init(_ raw: String, options: [String] = []) throws {
        guard !raw.isEmpty else { throw ValidationError.empty }
        guard raw.utf8.count <= 255 else { throw ValidationError.tooLong }
        guard !raw.hasPrefix("-") else { throw ValidationError.leadingDash }
        for ch in raw {
            let ok = ch.isLetter || ch.isNumber || "._-@:%+[]".contains(ch)
            if !ok { throw ValidationError.invalidCharacter(ch) }
        }
        value = raw
        self.options = options
        (container, page) = (nil, nil)
    }

    public init(_ name: String, page: ServicePage) throws {
        self.init(uncheckedValue: try SSHTarget(name).value, page: page)
    }

    init(uncheckedValue: String, container: ContainerRef? = nil, page: ServicePage? = nil) {
        value = uncheckedValue
        options = []
        (self.container, self.page) = (container, page)
    }

    public var description: String { value }

    /// `options -- value`: the part of every ssh command line that names the host. The route
    /// this connection took to one of the host's addresses (§5.12) comes first: ssh takes the
    /// first `HostName` it is given, and one made in carTerm brings its own.
    public var destination: [String] { HostRoutes.options(for: self) + options + ["--", value] }
}

/// Command lines from technical-design.md §5.1.
public enum SSHCommandLine {
    public static let sshPath = "/usr/bin/ssh"

    public struct TerminalOptions: Sendable, Equatable {
        public var controlPersistSeconds = 600
        public var serverAliveInterval = 15
        public var serverAliveCountMax = 3
        /// A server whose PAM sets LANG (Debian /etc/default/locale) wins.
        public var remoteLang: String? = "C.UTF-8"
        /// Optional remote command, e.g. `tmux new -A -s main`.
        public var remoteCommand: String?
        /// Marks this connection's remote processes (`LC_CARTERM_SESSION`, accepted by the
        /// usual `AcceptEnv LANG LC_*`) so carTerm can find them without installing anything.
        public var sessionMarker: String?
        /// Seconds; nil: as long as the system tries.
        public var connectTimeout: Int?

        public init(remoteLang: String? = "C.UTF-8", remoteCommand: String? = nil, sessionMarker: String? = nil) {
            self.remoteLang = remoteLang
            self.remoteCommand = remoteCommand
            self.sessionMarker = sessionMarker
        }
    }

    public static let sessionMarkerVariable = "LC_CARTERM_SESSION"

    public static func controlPathOption(_ controlPath: String) -> [String] {
        ["-o", "ControlPath=\(controlPath)"]
    }

    /// Arguments for the terminal ssh (the first one becomes the ControlPersist master).
    public static func terminalArguments(_ target: SSHTarget, controlPath: String, options: TerminalOptions) -> [String] {
        var args = ["-o", "ControlMaster=auto"]
        args += controlPathOption(controlPath)
        args += [
            "-o", "ControlPersist=\(options.controlPersistSeconds)",
            "-o", "ServerAliveInterval=\(options.serverAliveInterval)",
            "-o", "ServerAliveCountMax=\(options.serverAliveCountMax)",
        ]
        if let s = options.connectTimeout { args += ["-o", "ConnectTimeout=\(s)"] }
        // From this ssh's own environment, where the caller puts them (TerminalLaunch.environment).
        // Not SetEnv: sessions multiplexed over a master all get the master's (technical-design.md
        // §7.6), and ssh takes only the first one there is, so ours would hide the user's own.
        if let lang = options.remoteLang, !lang.isEmpty { args += ["-o", "SendEnv=LANG"] }
        if let m = options.sessionMarker, !m.isEmpty { args += ["-o", "SendEnv=\(sessionMarkerVariable)"] }
        // 24-bit colours, where the server takes it (Debian 13 does as installed).
        args += ["-o", "SendEnv=COLORTERM"]
        let cmd = options.remoteCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // carTerm's own command wins over a RemoteCommand in the user's config, which ssh would
        // refuse to combine with it (§5.1); without one, the user's RemoteCommand stays.
        if !cmd.isEmpty { args += ["-o", "RemoteCommand=none"] }
        args += ["-t"] + target.destination
        if !cmd.isEmpty { args.append(cmd) }
        return args
    }

    /// The string handed to libghostty's surface `command`. On macOS libghostty runs it as
    /// `login … bash -c "exec -l <command>"`, so it must be a single simple command and must
    /// not start with `exec` (S1 finding).
    public static func terminalCommand(_ target: SSHTarget, controlPath: String, options: TerminalOptions) -> String {
        ([sshPath] + terminalArguments(target, controlPath: controlPath, options: options))
            .map(shellQuoteIfNeeded)
            .joined(separator: " ")
    }

    /// Only the connection, which stays for what else goes over it: files, load, forwardings
    /// (§23.11). A command line.
    public static func login(_ target: SSHTarget, controlPath: String, options: TerminalOptions) -> String {
        ([sshPath] + loginArguments(target, controlPath: controlPath, options: options)).map(shellQuoteIfNeeded).joined(separator: " ")
    }
    private static func loginArguments(_ target: SSHTarget, controlPath: String, options: TerminalOptions) -> [String] {
        ["-n", "-T", "-o", "ControlMaster=auto"] + controlPathOption(controlPath) + [
            "-o", "ControlPersist=\(options.controlPersistSeconds)", "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=\(options.serverAliveInterval)", "-o", "ServerAliveCountMax=\(options.serverAliveCountMax)",
        ] + backgroundOptions + target.destination + ["true"]
    }
    /// The same where nobody is there to be asked: only where a key opens it.
    public static func quietLogin(_ target: SSHTarget, controlPath: String) -> Invocation {
        Invocation(sshPath, ["-o", "BatchMode=yes"] + loginArguments(target, controlPath: controlPath, options: TerminalOptions()))
    }

    /// What carTerm's own background commands must not take from the user's ssh config
    /// (§5.1): a RemoteCommand (ssh refuses a command or subsystem next to it), a terminal
    /// (it would mangle SFTP's bytes), a LocalCommand (its output would join SFTP's).
    public static let backgroundOptions = ["-o", "RemoteCommand=none", "-o", "RequestTTY=no", "-o", "PermitLocalCommand=no"]

    /// `ssh -s … sftp` joining the master only. `ProxyCommand=/usr/bin/false` makes the
    /// no-master case fail fast instead of silently opening a second connection (S2 finding).
    /// `direct`: the server's `sftp-server` run as a command instead of sshd's subsystem
    /// (§6.5 第 1 层).
    public static func sftpArguments(_ target: SSHTarget, controlPath: String, direct: Bool = false) -> [String] {
        ["-o", "ControlMaster=no"] + controlPathOption(controlPath) + [
            "-o", "BatchMode=yes", "-o", "ForwardX11=no", "-o", "ForwardAgent=no",
            "-o", "ClearAllForwardings=yes", "-o", "ProxyCommand=/usr/bin/false",
        ] + backgroundOptions + [direct ? "-T" : "-s"] + target.destination + [direct ? sftpServerCommand : "sftp"]
    }

    /// Where `sftp-server` lives on the systems we know of (§6.5, §5.11 A).
    public static let sftpServerPaths = [
        "/usr/lib/openssh/sftp-server", "/usr/libexec/openssh/sftp-server", "/usr/lib/ssh/sftp-server",
        "/usr/libexec/ssh/sftp-server", "/usr/libexec/sftp-server", "/usr/lib/sftp-server",
        "/usr/lib/misc/sftp-server", "/usr/sbin/sftp-server", "/opt/libexec/sftp-server",
        "/usr/local/libexec/sftp-server",
    ]

    /// What the script says on stderr when it finds no `sftp-server` (it exits 127 as well).
    public static let noSFTPServerMarker = "carterm: no sftp-server"

    /// Runs the first `sftp-server` found, else says so and exits 127. One line: csh does not
    /// allow a newline inside quotes.
    public static func sftpServerScript(paths: [String] = sftpServerPaths) -> String {
        "for p in \(paths.map(shellQuoteIfNeeded).joined(separator: " ")); do [ -x \"$p\" ] && exec \"$p\" -e; done; "
            + "p=$(command -v sftp-server 2>/dev/null) && [ -x \"$p\" ] && exec \"$p\" -e; "
            + "echo '\(noSFTPServerMarker)' >&2; exit 127"
    }

    /// The script as a remote command: through `/bin/sh` whatever the login shell is (fish
    /// and csh read the command line too).
    public static var sftpServerCommand: String { shCommand(sftpServerScript()) }

    /// A POSIX sh script as a remote command, whatever the login shell (§5.1, §6.5).
    public static func shCommand(_ script: String) -> String { "exec /bin/sh -c " + portableQuote(script) }

    /// Before a script's own tmux: where it may be when it is not on the PATH. sshd runs
    /// commands without a login shell, and on a Mac that PATH has no Homebrew (§7.7).
    public static let findTmux = "command -v tmux >/dev/null 2>&1 || PATH=$PATH:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin"

    /// Quoted so that every login shell reads it back the same: sh, bash, zsh, fish and csh.
    /// sshd hands a remote command to the user's login shell, and inside single quotes fish
    /// still takes `\\` and `\'` as escapes; so quotes and backslashes go outside them,
    /// escaped, which all of these read as the plain character (§5.1).
    public static func portableQuote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        var out = "", run = ""
        for ch in s {
            if ch == "'" || ch == "\\" {
                if !run.isEmpty { out += "'" + run + "'"; run = "" }
                out += "\\" + String(ch)
            } else {
                run.append(ch)
            }
        }
        if !run.isEmpty { out += "'" + run + "'" }
        return out
    }

    /// The transfer connection's ControlPath: same directory, `x-` prefix.
    public static func transferControlPath(from controlPath: String) -> String {
        let dir = (controlPath as NSString).deletingLastPathComponent
        return dir + "/x-%C"
    }

    /// SFTP over a connection of its own (opt-in): its own ControlMaster so later transfers
    /// reuse it, BatchMode because nobody can type a password for it (key/agent only).
    public static func separateSFTPArguments(_ target: SSHTarget, controlPath: String, direct: Bool = false) -> [String] {
        ["-o", "ControlMaster=auto"] + controlPathOption(transferControlPath(from: controlPath)) + [
            "-o", "ControlPersist=120", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
            "-o", "ForwardX11=no", "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes",
        ] + backgroundOptions + [direct ? "-T" : "-s"] + target.destination + [direct ? sftpServerCommand : "sftp"]
    }

    /// rsync's remote shell (§6.3 rsync): ssh up to and including the destination; rsync's
    /// own words follow. The same connection as the SFTP transfer channel.
    public static func rsyncShellArguments(_ target: SSHTarget, controlPath: String, separate: Bool) -> [String] {
        if separate {
            return ["-o", "ControlMaster=auto"] + controlPathOption(transferControlPath(from: controlPath)) + [
                "-o", "ControlPersist=120", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                "-o", "ForwardX11=no", "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes",
            ] + backgroundOptions + ["-T"] + target.destination
        }
        return ["-o", "ControlMaster=no"] + controlPathOption(controlPath) + [
            "-o", "BatchMode=yes", "-o", "ProxyCommand=/usr/bin/false", "-o", "ClearAllForwardings=yes",
        ] + backgroundOptions + ["-T"] + target.destination
    }

    /// Runs a non-interactive remote command through the master only (same guards as SFTP).
    /// `terminal`: it is given one, for a program that somebody looks at.
    public static func execArguments(_ target: SSHTarget, controlPath: String, command: String, terminal: Bool = false) -> [String] {
        ["-o", "ControlMaster=no"] + controlPathOption(controlPath) + [
            "-o", "BatchMode=yes", "-o", "ProxyCommand=/usr/bin/false",
            // The config's RemoteForward is the master's already: asked again, it only warns.
            "-o", "ClearAllForwardings=yes",
        ] + (terminal ? ["-o", "RemoteCommand=none", "-o", "PermitLocalCommand=no", "-tt"] : backgroundOptions + ["-T"]) + target.destination + [command]
    }

    // MARK: Per-target invocations (SSH, a container of §5.11, a page of §23.13)

    /// A command on the target, non-interactive but for `terminal`: the id of the one that shows it.
    public static func exec(_ target: SSHTarget, controlPath: String, command: String, terminal: String? = nil) -> Invocation {
        if let c = target.container { return Docker.exec(c, command: command, terminal: terminal != nil) }
        if let p = target.page { return p.at(terminal.map { ["shell", $0, "run", command] } ?? ["exec", command]) }
        // The master's own socket, not one re-derived without its jump host (§5.1).
        return Invocation(sshPath, execArguments(target, controlPath: MasterSocket.path(for: target, pattern: controlPath), command: command, terminal: terminal != nil))
    }

    /// Is the connection up: `-O check`, or the container running (stdout `true`).
    public static func check(_ target: SSHTarget, controlPath: String) -> Invocation {
        if let c = target.container { return Docker.running(c) }
        if let p = target.page { return p.at(["list"]) }
        return Invocation(sshPath, controlArguments(target, controlPath: controlPath, .check))
    }

    public static func checkSucceeded(_ target: SSHTarget, _ r: SSHRunResult) -> Bool {
        guard r.status == 0 else { return false }
        return target.container == nil || r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// `-O exit`; nil where there is no master.
    public static func closeMaster(_ target: SSHTarget, controlPath: String) -> Invocation? {
        !target.isSSH ? nil : Invocation(sshPath, controlArguments(target, controlPath: controlPath, .exit))
    }

    /// The SFTP channel.
    /// `direct`: run `sftp-server` instead of asking for the subsystem (§6.5); a container
    /// always runs it.
    public static func sftp(_ target: SSHTarget, controlPath: String, separate: Bool = false, direct: Bool = false) -> Invocation {
        if let c = target.container { return Docker.sftp(c) }
        if let p = target.page { return p.at(["files"]) }
        // The master's own socket, not one re-derived without its jump host (§5.1). The
        // separate connection makes its own master, beside it.
        return Invocation(sshPath, separate ? separateSFTPArguments(target, controlPath: controlPath, direct: direct)
                                            : sftpArguments(target, controlPath: MasterSocket.path(for: target, pattern: controlPath), direct: direct))
    }

    public enum ControlOperation: String, Sendable {
        case check, exit
    }

    public static func controlArguments(_ target: SSHTarget, controlPath: String, _ op: ControlOperation) -> [String] {
        controlPathOption(controlPath) + ["-O", op.rawValue] + target.destination
    }

    /// POSIX single-quote escaping.
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Leaves plainly safe words unquoted so command lines stay readable in logs.
    public static func shellQuoteIfNeeded(_ s: String) -> String {
        let safe = !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-=:,+@".contains($0)) }
        return safe ? s : shellQuote(s)
    }
}
