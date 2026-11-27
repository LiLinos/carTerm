import Foundation

/// What counts as working in a directory, for 最近 (technical-design.md §6.4 收藏与最近): a
/// program started there that is not one of the everyday ones (shells, listing, tmux, …).
public enum WorkActivity {
    /// Programs that are moving around or looking, not working.
    static let routine: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "ash", "busybox", "nu", "xonsh",
        "ls", "ll", "la", "lsd", "exa", "eza", "tree", "pwd", "clear", "reset", "cd", "exit", "history",
        "tmux", "screen", "zellij", "byobu",
        "top", "htop", "btop", "atop", "glances", "watch",
        "less", "more", "most", "man", "tail", "cat", "head",
        "ssh", "mosh", "mosh-client", "sudo", "su", "login", "ping",
        "uptime", "free", "df", "du", "which", "whereis", "whoami", "env", "echo", "sleep",
    ]

    /// Work in a target's home (start) directory counts a quarter.
    public static let homeWeight = 0.25

    /// `comm` as Linux shows it (`-bash` for a login shell, `tmux: client`), or a macOS
    /// process name.
    public static func isRoutine(_ command: String) -> Bool {
        var c = command.trimmingCharacters(in: .whitespaces).lowercased()
        if c.hasPrefix("-") { c.removeFirst() }
        c = (c as NSString).lastPathComponent
        if let colon = c.firstIndex(of: ":") { c = String(c[..<colon]) }   // "tmux: client"
        return c.isEmpty || routine.contains(c)
    }
}

/// Successive samples of one tab's foreground program → the moments a new piece of work
/// starts. A process counts once; without a process id (tmux reports only the name) a change
/// of program counts.
public struct WorkTracker: Sendable {
    private var lastPID: Int32?
    private var lastCommand: String?

    public init() {}

    /// The directory to count, if this sample starts something new and not routine.
    public mutating func sample(command: String?, pid: Int32?, directory: String?) -> String? {
        defer { lastPID = pid; lastCommand = command }
        guard let command, let directory, !WorkActivity.isRoutine(command) else { return nil }
        if let pid { return pid != lastPID ? directory : nil }
        return command != lastCommand ? directory : nil
    }
}
