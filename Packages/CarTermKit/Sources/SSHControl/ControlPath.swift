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
    /// Also the agent variables (§14.1) of a carTerm whose terminal started this one: its
    /// socket and token are that carTerm's, and this one's own tabs must not hand them on
    /// (a self-test once reached the author's running carTerm this way). `--mcp` keeps them:
    /// it exits before the app scrubs anything.
    public static func variablesToRemove(from env: [String: String]) -> [String] {
        env.keys.filter { $0.hasPrefix("LC_") || ["CARTERM_AGENT_SOCKET", "CARTERM_AGENT_TOKEN", "CARTERM_TAB_ID"].contains($0) }.sorted()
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

/// The master's socket as ssh itself names it for a target (technical-design.md §5.1 跳板机与
/// `%C`). Background commands carry `ProxyCommand=/usr/bin/false` so they never connect on
/// their own; ssh then ignores the target's ProxyJump, and `%C` (which hashes the jump host
/// too) names another socket than the terminal's master. They use this literal path instead.
public enum MasterSocket {
    /// `ssh -G` with the terminal's ControlPath and destination: resolves, never connects.
    public static func resolveArguments(_ target: SSHTarget, pattern: String) -> [String] {
        ["-G"] + SSHCommandLine.controlPathOption(pattern) + target.destination
    }

    /// The `controlpath` line of `ssh -G`.
    public static func parse(_ output: String) -> String? {
        for line in output.split(separator: "\n") where line.hasPrefix("controlpath ") {
            let v = line.dropFirst("controlpath ".count).trimmingCharacters(in: .whitespaces)
            return v.isEmpty || v == "none" ? nil : v
        }
        return nil
    }

    private struct Key: Hashable { let target: SSHTarget; let pattern: String }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: String] = [:]

    /// The literal socket path for background commands; `pattern` itself for a container,
    /// a pattern without tokens, or when ssh cannot say (within 2 s).
    public static func path(for target: SSHTarget, pattern: String) -> String {
        guard target.container == nil, pattern.contains("%") else { return pattern }
        let key = Key(target: target, pattern: pattern)
        if let p = lock.withLock({ cache[key] }) { return p }
        let p = resolve(target, pattern: pattern) ?? pattern
        lock.withLock { cache[key] = p }
        return p
    }

    /// The host's route changed (§5.12): its socket is named again on next use.
    public static func forget(_ target: SSHTarget) {
        lock.withLock { cache = cache.filter { $0.key.target != target } }
    }

    /// Resolves again: the master was (re)started and may have been made with another config.
    public static func refresh(_ target: SSHTarget, pattern: String) async {
        guard target.container == nil, pattern.contains("%") else { return }
        let p = await Task.detached { resolve(target, pattern: pattern) ?? pattern }.value
        lock.withLock { cache[Key(target: target, pattern: pattern)] = p }
    }

    static func resolve(_ target: SSHTarget, pattern: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: SSHCommandLine.sshPath)
        p.arguments = resolveArguments(target, pattern: pattern)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        // `Match exec` in a config runs a program: do not wait for it forever.
        if done.wait(timeout: .now() + 2) == .timedOut { p.terminate(); return nil }
        guard p.terminationStatus == 0 else { return nil }
        return parse(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }
}
