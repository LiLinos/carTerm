import Foundation

/// ControlPath directory selection (technical-design.md §5.2).
public enum ControlPath {
    /// macOS `sun_path` is 104 bytes including the terminating NUL.
    public static let socketPathLimit = 103
    /// `%C` expands to 40 hex chars; ssh appends a temporary suffix of up to 17 bytes while
    /// creating the socket.
    public static let reservedBytes = 1 + 40 + 17

    /// `~/.carterm/cm`, or `/tmp/carterm-<uid>` when the home path is too long.
    public static func directory(home: String, uid: uid_t) -> String {
        let preferred = (home as NSString).appendingPathComponent(".carterm/cm")
        if preferred.utf8.count + reservedBytes <= socketPathLimit { return preferred }
        return "/tmp/carterm-\(uid)"
    }

    public static func pattern(inDirectory dir: String) -> String {
        dir + "/%C"
    }

    /// Creates the directory (and parents) with mode 0700 and tightens an existing one.
    public static func ensureDirectory(_ dir: String) throws {
        try FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if chmod(dir, 0o700) != 0 {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: dir])
        }
    }

    /// The default pattern for this user, with the directory created.
    public static func prepareDefault() throws -> String {
        let dir = directory(home: NSHomeDirectory(), uid: getuid())
        try ensureDirectory(dir)
        return pattern(inDirectory: dir)
    }
}

/// Environment handling for child ssh processes (technical-design.md §5.1 子进程环境).
public enum ChildEnvironment {
    /// Variables to remove from the app's own environment at startup: libghostty passes the
    /// process environment to children and ssh forwards `LC_*` (SendEnv), which the server
    /// does not override (S1/M1 findings: `LC_TERMINAL=iTerm2`, `LC_CTYPE=UTF-8`).
    public static func variablesToRemove(from env: [String: String]) -> [String] {
        env.keys.filter { $0.hasPrefix("LC_") }.sorted()
    }

    public static func scrubProcessEnvironment() {
        for name in variablesToRemove(from: ProcessInfo.processInfo.environment) {
            unsetenv(name)
        }
    }

    /// Extra variables for a terminal child. LANG matches the `SetEnv` value so a
    /// `SendEnv LANG` in ssh_config sends the same thing.
    public static func terminalVariables(remoteLang: String?) -> [String: String] {
        guard let lang = remoteLang, !lang.isEmpty else { return [:] }
        return ["LANG": lang]
    }
}
