import Foundation

/// A program and its arguments: `/usr/bin/ssh …` for SSH hosts, `docker …` for containers
/// (technical-design.md §5.11). Every "run this on the target" goes through one of these.
public struct Invocation: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]

    public init(_ executable: String, _ arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }

    /// One shell-safe line, for logs and for `/bin/sh -c`.
    public var commandLine: String {
        ([executable] + arguments).map(SSHCommandLine.shellQuoteIfNeeded).joined(separator: " ")
    }
}

/// A container on this Mac, reached through the `docker` CLI (§5.11).
public struct ContainerRef: Hashable, Sendable {
    public let name: String
    /// docker context; nil = the CLI's current one.
    public let context: String?
    /// User to run as (a dev container's `remoteUser`); nil = the container's default.
    public let user: String?

    public enum ValidationError: Error, Equatable {
        case name, context, user
    }

    public init(name: String, context: String? = nil, user: String? = nil) throws {
        guard Self.isValidName(name) else { throw ValidationError.name }
        if let context, !Self.isValidName(context) { throw ValidationError.context }
        if let user, !Self.isValidUser(user) { throw ValidationError.user }
        self.name = name
        self.context = context
        self.user = user
    }

    /// docker's rule: `[a-zA-Z0-9][a-zA-Z0-9_.-]*`.
    static func isValidName(_ s: String) -> Bool {
        guard let f = s.first, f.isASCII, f.isLetter || f.isNumber, s.utf8.count <= 128 else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
    }

    static func isValidUser(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 64 && !s.hasPrefix("-")
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
    }

    /// Session-list name: `docker:<name>`.
    public static let namePrefix = "docker:"
    public var sessionName: String { Self.namePrefix + name }
}

extension SSHTarget {
    /// A container target; `value` is its session-list name.
    public init(container: ContainerRef) {
        self.init(uncheckedValue: container.sessionName, container: container)
    }

    public var isContainer: Bool { container != nil }
}

/// The docker CLI (§5.11).
public enum Docker {
    /// An app started from Finder has no shell PATH: look in the usual places.
    public static func candidates(home: String = NSHomeDirectory()) -> [String] {
        ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", home + "/.orbstack/bin/docker",
         "/Applications/Docker.app/Contents/Resources/bin/docker"]
    }

    public static let path: String? = candidates().first { FileManager.default.isExecutableFile(atPath: $0) }

    static var executable: String { path ?? "/usr/local/bin/docker" }

    static func global(_ c: ContainerRef?) -> [String] {
        c?.context.map { ["--context", $0] } ?? []
    }

    static func userOption(_ c: ContainerRef) -> [String] {
        c.user.map { ["-u", $0] } ?? []
    }

    /// A non-interactive command in the container (`sh -c`, stdin attached).
    public static func exec(_ c: ContainerRef, command: String) -> Invocation {
        Invocation(executable, global(c) + ["exec", "-i"] + userOption(c) + [c.name, "sh", "-c", command])
    }

    /// A script with positional arguments (`sh -c script sh args…`): paths travel as
    /// arguments, never inside the script text.
    public static func exec(_ c: ContainerRef, script: String, arguments: [String]) -> Invocation {
        Invocation(executable, global(c) + ["exec", "-i"] + userOption(c) + [c.name, "sh", "-c", script, "sh"] + arguments)
    }

    /// Prints `true` while the container runs.
    public static func running(_ c: ContainerRef) -> Invocation {
        Invocation(executable, global(c) + ["container", "inspect", "-f", "{{.State.Running}}", c.name])
    }

    public static func start(_ c: ContainerRef) -> Invocation {
        Invocation(executable, global(c) + ["start", c.name])
    }

    public static func stop(_ c: ContainerRef) -> Invocation {
        Invocation(executable, global(c) + ["stop", c.name])
    }

    /// The SFTP channel when the container has an `sftp-server` (§5.11 A); exit 127 if not.
    public static func sftp(_ c: ContainerRef) -> Invocation {
        exec(c, command: sftpServerScript)
    }

    static let sftpServerScript = """
        for p in /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/lib/ssh/sftp-server \
        /usr/libexec/sftp-server /usr/lib/sftp-server /usr/lib/misc/sftp-server; do
          [ -x "$p" ] && exec "$p" -e
        done
        exit 127
        """

    /// The user's login shell from /etc/passwd, else bash, else sh, started as a login shell.
    public static let shellScript = """
        s=$(awk -F: -v u="$(id -un 2>/dev/null)" '$1 == u { print $7 }' /etc/passwd 2>/dev/null)
        case "$s" in */nologin|*/false|"") s= ;; esac
        [ -n "$s" ] && [ -x "$s" ] && exec "$s" -l
        command -v bash >/dev/null 2>&1 && exec bash -l
        exec sh -l
        """

    /// The terminal: start the container if needed, then an interactive login shell in it,
    /// or `command` (the host setting "远程命令", e.g. tmux) through `sh -c`.
    public static func terminalScript(_ c: ContainerRef, environment: [(String, String)], command: String? = nil) -> String {
        let start = Invocation(executable, global(c) + ["start", c.name]).commandLine
        var args = global(c) + ["exec", "-it"]
        for (k, v) in environment { args += ["-e", "\(k)=\(v)"] }
        args += userOption(c) + [c.name, "sh", "-c", command ?? shellScript]
        let exec = Invocation(executable, args).commandLine
        return "\(start) >/dev/null && \(exec)"
    }

    /// `docker ps -a` for the session list: name, state, image, dev container metadata.
    public static func listInvocation(context: String?) -> Invocation {
        Invocation(executable, (context.map { ["--context", $0] } ?? []) + [
            "ps", "-a", "--format",
            #"{{.Names}}\t{{.State}}\t{{.Image}}\t{{.Label "devcontainer.local_folder"}}\t{{.Label "devcontainer.metadata"}}"#,
        ])
    }

    /// Container lifecycle events, one line each, until stopped. Filtered by docker to the
    /// events that change the list: carTerm's own `docker exec` calls produce exec events,
    /// which would otherwise arrive all the time.
    public static func eventsInvocation(context: String?) -> Invocation {
        var args = (context.map { ["--context", $0] } ?? []) + ["events", "--filter", "type=container"]
        for e in listEvents { args += ["--filter", "event=\(e)"] }
        return Invocation(executable, args + ["--format", "{{.Action}} {{.Actor.Attributes.name}}"])
    }

    static let listEvents = ["create", "start", "die", "stop", "destroy", "rename", "pause", "unpause"]

    public static func currentContextInvocation() -> Invocation {
        Invocation(executable, ["context", "show"])
    }

    public struct Listed: Equatable, Sendable {
        public var ref: ContainerRef
        public var running: Bool
        public var image: String
        /// A dev container's project folder on this Mac (`devcontainer.local_folder`).
        public var projectFolder: String?

        /// What the session list and status bar show besides the name.
        public var summary: String {
            if let f = projectFolder { return L("开发容器 ") + (f as NSString).lastPathComponent }
            return image
        }
    }

    /// Parses `listInvocation` output; skips names docker would not accept.
    public static func parseList(_ out: String, context: String?) -> [Listed] {
        out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3 else { return nil }
            // `docker ps` lists one name per container (links aside: take the first).
            let name = f[0].split(separator: ",").first.map(String.init) ?? f[0]
            let user = f.count > 4 ? remoteUser(fromMetadata: f[4]) : nil
            guard let ref = try? ContainerRef(name: name, context: context, user: user) else { return nil }
            let folder = f.count > 3 && !f[3].isEmpty ? f[3] : nil
            return Listed(ref: ref, running: f[1] == "running", image: f[2], projectFolder: folder)
        }
        .sorted { $0.ref.name.localizedStandardCompare($1.ref.name) == .orderedAscending }
    }

    /// `remoteUser` (else `containerUser`) from a dev container's `devcontainer.metadata`
    /// label: a JSON array of objects, later entries win.
    public static func remoteUser(fromMetadata json: String) -> String? {
        guard !json.isEmpty, let data = json.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let items = (any as? [[String: Any]]) ?? ((any as? [String: Any]).map { [$0] } ?? [])
        var user: String?
        for i in items {
            if let u = i["remoteUser"] as? String { user = u } else if user == nil, let u = i["containerUser"] as? String { user = u }
        }
        return user.flatMap { ContainerRef.isValidUser($0) ? $0 : nil }
    }
}
