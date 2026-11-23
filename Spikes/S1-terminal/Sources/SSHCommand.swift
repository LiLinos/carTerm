import Foundation

/// Builds the terminal ssh command line described in technical-design.md §5.1.
enum SSHCommand {
    /// `~/.carterm/cm`, created with 0700. Falls back to `/tmp/carterm-<uid>` when the
    /// resulting socket path would exceed the macOS sun_path limit (§5.2).
    static func controlDir() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dir = home + "/.carterm/cm"
        // 40 bytes for %C (sha1 hex) + 1 for "/" + ~17 for ssh's temporary suffix.
        if dir.utf8.count + 1 + 40 + 17 >= 104 {
            dir = "/tmp/carterm-\(getuid())"
        }
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        return dir
    }

    /// POSIX single-quote escaping for embedding in a `/bin/sh -c` string.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func terminal(host: String, remoteCommand: String?) -> String {
        let cm = controlDir()
        var parts = [
            "/usr/bin/ssh",
            "-o", "ControlMaster=auto",
            "-o", shellQuote("ControlPath=\(cm)/%C"),
            "-o", "ControlPersist=600",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
            "-t", "--", shellQuote(host),
        ]
        if let remoteCommand, !remoteCommand.isEmpty {
            parts.append(shellQuote(remoteCommand))
        }
        return parts.joined(separator: " ")
    }
}
