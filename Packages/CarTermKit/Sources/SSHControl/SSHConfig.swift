import Foundation

/// Lists host aliases from `~/.ssh/config` and its `Include`s (technical-design.md §5.5).
/// Only the `Host` lines are read; matching semantics are left to `ssh -G`.
public struct SSHConfigHostLister {
    public var readFile: (String) -> String?
    public var glob: (String) -> [String]
    public var home: String
    public var maxDepth = 16

    public init(
        home: String = NSHomeDirectory(),
        readFile: @escaping (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) },
        glob: @escaping (String) -> [String] = SSHConfigHostLister.systemGlob
    ) {
        self.home = home
        self.readFile = readFile
        self.glob = glob
    }

    public func hosts(configPath: String? = nil) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        walk(configPath) { _, _, aliases in
            for a in aliases where !seen.contains(a) { seen.insert(a); out.append(a) }
            return false
        }
        return out
    }

    /// Where `alias` is declared: the file and line (from 1) of the first `Host` line that
    /// names it, in the order ssh reads the files (Includes where they appear).
    public func location(of alias: String, configPath: String? = nil) -> (path: String, line: Int)? {
        var found: (String, Int)?
        walk(configPath) { path, line, aliases in
            guard aliases.contains(alias) else { return false }
            found = (path, line)
            return true
        }
        return found
    }

    /// The config file and the files it includes that could be read, in reading order.
    public func files(configPath: String? = nil) -> [String] {
        var out: [String] = []
        walk(configPath, visitFile: { out.append($0) }) { _, _, _ in false }
        return out
    }

    /// Calls `host` for each `Host` line with its concrete aliases, following Includes;
    /// stops when it returns true.
    private func walk(_ configPath: String?, visitFile: (String) -> Void = { _ in },
                      host: (_ path: String, _ line: Int, _ aliases: [String]) -> Bool) {
        var visited = Set<String>()
        var stop = false
        func collect(_ path: String, _ depth: Int) {
            guard !stop, depth <= maxDepth, !visited.contains(path), let text = readFile(path) else { return }
            visited.insert(path)
            visitFile(path)
            // Empty lines kept, so the index is the line number; `\r\n` counts as one break.
            for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                guard !stop, let (keyword, args) = Self.parseLine(String(line)) else { continue }
                switch keyword {
                case "host":
                    if host(path, i + 1, args.filter(Self.isConcreteAlias)) { stop = true }
                case "include":
                    for arg in args { for file in resolveInclude(arg) { collect(file, depth + 1) } }
                default:
                    break
                }
            }
        }
        collect(configPath ?? home + "/.ssh/config", 0)
    }

    /// Relative Include paths are relative to `~/.ssh` for the user config (ssh_config(5)).
    private func resolveInclude(_ arg: String) -> [String] {
        var p = arg
        if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
        if !p.hasPrefix("/") { p = home + "/.ssh/" + p }
        if p.contains(where: { "*?[".contains($0) }) { return glob(p).sorted() }
        return [p]
    }

    /// Splits `Keyword args…`, `Keyword=args…` or `Keyword = args…`, honouring double quotes
    /// and `#` comments (ssh_config(5)).
    static func parseLine(_ line: String) -> (String, [String])? {
        var rest = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
        guard let first = rest.first, first != "#" else { return nil }
        let keyword = rest.prefix(while: { $0 != " " && $0 != "\t" && $0 != "=" })
        rest = rest.dropFirst(keyword.count).drop(while: { $0 == " " || $0 == "\t" })
        if rest.first == "=" { rest = rest.dropFirst().drop(while: { $0 == " " || $0 == "\t" }) }

        var args: [String] = []
        var cur = ""
        var inQuotes = false
        var hasToken = false
        for ch in rest {
            if inQuotes {
                if ch == "\"" { inQuotes = false } else { cur.append(ch) }
            } else if ch == "\"" {
                inQuotes = true; hasToken = true
            } else if ch == "#" && !hasToken {
                break
            } else if ch == " " || ch == "\t" {
                if hasToken { args.append(cur); cur = ""; hasToken = false }
            } else {
                cur.append(ch); hasToken = true
            }
        }
        if hasToken { args.append(cur) }
        return (keyword.lowercased(), args)
    }

    /// Patterns with wildcards or negation are not connectable aliases.
    static func isConcreteAlias(_ p: String) -> Bool {
        !p.isEmpty && !p.contains(where: { "*?!".contains($0) })
    }

    public static func systemGlob(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }
}

/// The few fields of `ssh -G <alias>` shown in the UI.
public struct SSHEffectiveConfig: Equatable, Sendable {
    public var hostname: String?
    public var user: String?
    public var port: Int?
    public var proxyJump: String?
    public var proxyCommand: String?
    public var hostKeyAlias: String?
    /// How ssh names this login when it asks for the password.
    public var account: String? { user.flatMap { u in (hostKeyAlias ?? hostname).map { "\(u)@\($0)" } } }
    /// The keys ssh tries, in order (`identityfile`), as ssh prints them (`~` unexpanded).
    public var identityFiles: [String] = []
    /// Where the keys of hosts are that the user knows.
    public var knownHostsFiles: [String] = []

    public init(hostname: String? = nil, user: String? = nil, port: Int? = nil, proxyJump: String? = nil,
                proxyCommand: String? = nil) {
        self.hostname = hostname; self.user = user; self.port = port; self.proxyJump = proxyJump
        self.proxyCommand = proxyCommand
    }

    public init(sshGOutput text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "hostname": hostname = parts[1]
            case "user": user = parts[1]
            case "port": port = Int(parts[1])
            case "proxyjump": proxyJump = parts[1] == "none" ? nil : parts[1]
            case "proxycommand": proxyCommand = parts[1] == "none" ? nil : parts[1]
            case "identityfile": identityFiles.append(parts[1])
            case "hostkeyalias": hostKeyAlias = parts[1]
            case "userknownhostsfile": knownHostsFiles = parts[1].split(separator: " ").map(String.init)
            default: break
            }
        }
    }

    /// The jump hosts on the way, in the order they are crossed.
    var jumps: [SSHProxy.Hop] { proxyJump.flatMap(SSHProxy.hops) ?? proxyCommand.map { SSHProxy.parse($0).jumps } ?? [] }

    /// `user@hostname:port`, with the default port omitted, then jump hosts and proxy.
    public var summary: String {
        var s = ""
        if let user { s += user + "@" }
        s += hostname ?? "?"
        if let port, port != 22 { s += ":\(port)" }
        if let proxyJump { s += " via \(proxyJump)" }
        if let proxyCommand {
            let r = SSHProxy.parse(proxyCommand)
            if proxyJump == nil, !r.jumps.isEmpty { s += " via " + r.jumps.map(\.spec).joined(separator: ",") }
            if let p = r.proxy { s += " · " + p.summary }
        }
        return s
    }
}
