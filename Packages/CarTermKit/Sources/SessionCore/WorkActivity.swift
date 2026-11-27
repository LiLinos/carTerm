import Foundation

/// What counts as working in a directory, for 最近 (technical-design.md §6.4 收藏与最近): each
/// program started there, weighted by what kind of program it is.
public enum WorkActivity {
    /// Moving around, looking, administering the machine: not work in a folder.
    static let routine: Set<String> = [
        // shells and navigation
        "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "ash", "busybox", "nu", "xonsh",
        "ls", "ll", "la", "lsd", "exa", "eza", "tree", "pwd", "clear", "reset", "cd", "exit", "history",
        "which", "whereis", "whoami", "env", "echo", "sleep", "uptime", "free", "df", "du",
        // terminal multiplexers
        "tmux", "screen", "zellij", "byobu",
        // reading
        "less", "more", "most", "man", "cat", "head", "tail", "bat",
        // monitoring
        "top", "htop", "btop", "atop", "glances", "watch", "nvtop", "nvidia-smi", "gpustat", "iotop", "iftop",
        "nload", "bmon", "nethogs", "vmstat", "iostat", "powertop", "journalctl", "dmesg",
        // file managers
        "ranger", "nnn", "lf", "mc", "yazi", "vifm", "broot",
        // packages and services
        "apt", "apt-get", "aptitude", "dpkg", "dnf", "yum", "rpm", "zypper", "pacman", "apk", "brew", "port",
        "snap", "flatpak", "pip", "pip3", "pipx", "systemctl", "service", "launchctl",
        // network
        "curl", "wget", "dig", "nslookup", "host", "traceroute", "tracepath", "mtr", "nc", "ncat", "netcat",
        "telnet", "ftp", "whois", "ip", "ifconfig", "ss", "netstat", "iperf", "iperf3", "ping",
        // remote login and becoming someone else
        "ssh", "mosh", "mosh-client", "sudo", "su", "login", "doas",
    ]

    /// Clearly working in the folder: editors, AI assistants, building, testing, running.
    static let work: Set<String> = [
        // editors
        "vim", "vi", "nvim", "view", "nano", "pico", "emacs", "micro", "hx", "helix", "kak", "joe", "ed", "code", "code-server",
        // AI assistants
        "claude", "codex", "gemini", "aider", "cursor-agent", "opencode", "goose", "amp",
        // build, test, run
        "make", "gmake", "cmake", "ninja", "meson", "bazel", "cargo", "rustc", "go", "gcc", "g++", "cc", "c++",
        "clang", "clang++", "ld", "javac", "mvn", "gradle", "npm", "npx", "pnpm", "yarn", "bun", "deno",
        "pytest", "tox", "nox", "uv", "poetry", "conda", "jupyter", "jupyter-lab", "jupyter-noteboo", "ipython",
        "tensorboard", "irb", "rails", "bundle", "rake", "composer", "julia", "r", "rscript", "dotnet",
        "swift", "swiftc", "xcodebuild", "tsc", "vite", "webpack", "esbuild", "gdb", "lldb", "valgrind",
        "docker", "docker-compose", "podman", "kubectl", "helm", "terraform", "ansible", "ansible-playboo",
        // version control front ends
        "lazygit", "tig", "gitui",
    ]

    /// Interpreters and runtimes, often with a version in the name (`python3.11`).
    static let workPrefixes = ["python", "node", "ruby", "perl", "php", "java", "lua"]

    /// Commands that run another one: what they run is what counts.
    static let wrappers: Set<String> = ["sudo", "doas", "nohup", "time", "env", "nice", "ionice", "timeout", "stdbuf", "exec"]
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish", "ash"]
    static let scriptExtensions: Set<String> = ["sh", "bash", "zsh", "py", "rb", "pl", "js", "mjs", "ts", "lua", "php"]

    /// A run's weight: 1 working, 0 routine, 0.5 anything else.
    public static let workWeight = 1.0
    public static let otherWeight = 0.5
    /// Work in a target's home or start directory counts a quarter on top.
    public static let homeWeight = 0.25
    /// A run that keeps going gets half its weight again every 30 minutes, up to twice it.
    public static let bonusInterval: TimeInterval = 30 * 60
    public static let bonusShare = 0.5
    public static let maxTimes = 2.0

    /// `comm` as Linux shows it (`-bash`, `tmux: client`), a macOS process name, or a path.
    static func normalize(_ command: String) -> String {
        var c = command.trimmingCharacters(in: .whitespaces).lowercased()
        if c.hasPrefix("-") { c.removeFirst() }
        c = (c as NSString).lastPathComponent
        if let colon = c.firstIndex(of: ":") { c = String(c[..<colon]) }
        return c
    }

    public static func isRoutine(_ command: String) -> Bool { weight(of: command) == 0 }

    /// The weight of running `command` (a program name or a script's file name).
    public static func weight(of command: String) -> Double {
        let c = normalize(command)
        if c.isEmpty || routine.contains(c) { return 0 }
        if work.contains(c) || workPrefixes.contains(where: { c.hasPrefix($0) }) { return workWeight }
        if scriptExtensions.contains((c as NSString).pathExtension) { return workWeight }
        return otherWeight
    }

    /// What is really running: a wrapper's inner command (`sudo -u root vim` → vim), a shell's
    /// script (`bash build.sh` → build.sh) or `-c` command (`bash -c "make test"` → make).
    /// `args` is the whole command line, `args[0]` the program; without it, `command` stands.
    public static func effective(command: String, args: [String]) -> String {
        var words = args
        var name = normalize(command)
        for _ in 0..<4 {
            guard !words.isEmpty else { return name }
            let head = normalize(words[0])
            if wrappers.contains(head) || wrappers.contains(name) {
                guard let inner = innerCommand(of: head, words) else { return name }
                words = inner
                name = normalize(inner[0])
                continue
            }
            if shells.contains(head) || shells.contains(name) {
                return shellTarget(words) ?? name
            }
            return name
        }
        return name
    }

    /// The command line a wrapper runs (from its program name on), or nil.
    static func innerCommand(of wrapper: String, _ words: [String]) -> [String]? {
        // Options that take a value, per wrapper.
        let valued: [String: Set<String>] = [
            "sudo": ["-u", "-g", "-p", "-C", "-D", "-r", "-t", "-U", "-T", "-h"],
            "doas": ["-u", "-C"], "env": ["-u", "-C", "-S"], "nice": ["-n"], "ionice": ["-c", "-n", "-p"],
            "timeout": ["-s", "-k"], "stdbuf": ["-i", "-o", "-e"], "time": ["-f", "-o"],
        ]
        var i = 1
        var durationLeft = wrapper == "timeout"
        while i < words.count {
            let w = words[i]
            if w == "--" { i += 1; break }
            if w.hasPrefix("-") && w.count > 1 {
                i += valued[wrapper]?.contains(w) == true ? 2 : 1
                continue
            }
            if wrapper == "env", w.contains("=") { i += 1; continue }   // VAR=value
            if durationLeft { durationLeft = false; i += 1; continue }  // timeout DURATION cmd
            break
        }
        return i < words.count ? Array(words[i...]) : nil
    }

    /// A shell's script file name, or the first word of its `-c` command.
    static func shellTarget(_ words: [String]) -> String? {
        var i = 1
        while i < words.count {
            let w = words[i]
            if w == "-c" {
                guard i + 1 < words.count else { return nil }
                let first = words[i + 1].split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ";" }).first.map(String.init)
                return first.map(normalize)
            }
            if w == "--" { i += 1; continue }
            if w.hasPrefix("-") || w.hasPrefix("+") { i += 1; continue }
            return (w as NSString).lastPathComponent
        }
        return nil
    }
}

/// One piece of work to count for 最近.
public struct WorkEvent: Equatable, Sendable {
    public var directory: String
    public var weight: Double
}

/// Successive samples of one tab's foreground program → the work to count. A run counts once
/// when it starts (by pid; without one, as tmux reports, by a change of program) and again,
/// a little, for every 30 minutes it keeps going.
public struct WorkTracker: Sendable {
    private struct Run: Sendable {
        var pid: Int32?
        var command: String
        var directory: String
        var weight: Double
        var started: Date
        var bonuses = 0
    }

    private var run: Run?
    private var lastPID: Int32?
    private var lastCommand: String?

    public init() {}

    /// What this sample adds. `args`: the foreground process's command line, if known.
    public mutating func sample(command: String?, args: [String] = [], pid: Int32?, directory: String?,
                                now: Date = Date()) -> [WorkEvent] {
        // A failed probe changes nothing (a blip must not count a long run twice).
        guard let command, let directory else { return [] }
        defer { lastPID = pid; lastCommand = command }
        let name = WorkActivity.effective(command: command, args: args)
        let sameRun = pid.map { $0 == lastPID } ?? (command == lastCommand)
        if sameRun, var r = run {
            // Still going: the bonus for each full half hour since it started.
            let due = min(Int(now.timeIntervalSince(r.started) / WorkActivity.bonusInterval),
                          Int((WorkActivity.maxTimes - 1) / WorkActivity.bonusShare))
            guard due > r.bonuses else { return [] }
            let extra = Double(due - r.bonuses) * WorkActivity.bonusShare * r.weight
            r.bonuses = due
            run = r
            return [WorkEvent(directory: r.directory, weight: extra)]
        }
        if sameRun { return [] }                    // same routine program, still running
        let w = WorkActivity.weight(of: name)
        guard w > 0 else { run = nil; return [] }
        run = Run(pid: pid, command: name, directory: directory, weight: w, started: now)
        return [WorkEvent(directory: directory, weight: w)]
    }
}
