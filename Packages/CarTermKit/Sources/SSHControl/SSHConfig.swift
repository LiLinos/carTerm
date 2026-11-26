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
        var visited = Set<String>()
        collect(path: configPath ?? home + "/.ssh/config", depth: 0, seen: &seen, out: &out, visited: &visited)
        return out
    }

    private func collect(path: String, depth: Int, seen: inout Set<String>, out: inout [String], visited: inout Set<String>) {
        guard depth <= maxDepth, !visited.contains(path), let text = readFile(path) else { return }
        visited.insert(path)
        for line in text.split(whereSeparator: \.isNewline) {
            guard let (keyword, args) = Self.parseLine(String(line)) else { continue }
            switch keyword {
            case "host":
                for pattern in args where Self.isConcreteAlias(pattern) && !seen.contains(pattern) {
                    seen.insert(pattern)
                    out.append(pattern)
                }
            case "include":
                for arg in args {
                    for file in resolveInclude(arg) {
                        collect(path: file, depth: depth + 1, seen: &seen, out: &out, visited: &visited)
                    }
                }
            default:
                break
            }
        }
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
            default: break
            }
        }
    }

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
