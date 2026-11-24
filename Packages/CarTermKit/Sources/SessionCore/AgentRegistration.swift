import Foundation

/// How agents register `CarTerm --mcp` (technical-design.md §14.6). carTerm never edits an
/// agent's configuration on its own: it shows the command or snippet, and runs the Claude
/// Code CLI only when the user asks.
public enum AgentRegistration {
    public static let serverName = "carterm"

    // MARK: Claude Code

    public static func claudeAdd(executable: String) -> [String] {
        ["mcp", "add", "-s", "user", serverName, "--", executable, "--mcp"]
    }

    public static let claudeRemove = ["mcp", "remove", serverName, "-s", "user"]
    public static let claudeGet = ["mcp", "get", serverName]

    /// Where the Claude Code installers put `claude`, most likely first.
    public static func claudeCandidates(home: String) -> [String] {
        [home + "/.local/bin/claude", home + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    }

    public enum ClaudeStatus: Equatable, Sendable {
        case notAdded
        /// `userScope` is false for a registration that applies to one directory only.
        case added(userScope: Bool, command: String)
        case unknown(String)
    }

    /// Reads `claude mcp get carterm`.
    public static func parseClaudeGet(status: Int32, output: String) -> ClaudeStatus {
        var scope: String?, command: String?, args: String?
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Scope:") { scope = value(line) }
            else if line.hasPrefix("Command:") { command = value(line) }
            else if line.hasPrefix("Args:") { args = value(line) }
        }
        if let scope, let command {
            let full = [command, args].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            return .added(userScope: scope.lowercased().hasPrefix("user"), command: full)
        }
        if status != 0 || output.contains("No MCP server named") { return .notAdded }
        return .unknown(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func value(_ line: String) -> String {
        guard let i = line.firstIndex(of: ":") else { return "" }
        return line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
    }

    /// The command line as the registration should show it, for comparing with `added`.
    public static func expectedCommand(executable: String) -> String { executable + " --mcp" }

    // MARK: Snippets

    /// `~/.codex/config.toml`. Codex passes only the variables named in `env_vars` to
    /// stdio servers, so that line is required.
    public static func codexSnippet(executable: String) -> String {
        """
        [mcp_servers.\(serverName)]
        command = \(tomlString(executable))
        args = ["--mcp"]
        env_vars = ["\(AgentWire.socketVariable)", "\(AgentWire.tokenVariable)"]
        """
    }

    /// The `mcpServers` entry for `~/.gemini/settings.json`.
    public static func geminiSnippet(executable: String) -> String {
        """
        "mcpServers": {
          "\(serverName)": {
            "command": \(jsonString(executable)),
            "args": ["--mcp"],
            "env": {
              "\(AgentWire.socketVariable)": "$\(AgentWire.socketVariable)",
              "\(AgentWire.tokenVariable)": "$\(AgentWire.tokenVariable)"
            }
          }
        }
        """
    }

    // MARK: Quoting

    /// POSIX shell display form of an argument vector.
    public static func shellLine(_ program: String, _ args: [String]) -> String {
        ([program] + args).map(shellQuote).joined(separator: " ")
    }

    public static func shellQuote(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:@%+,")
        if !s.isEmpty, s.unicodeScalars.allSatisfy(safe.contains) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func tomlString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 || u.value == 0x7f { out += String(format: "\\u%04X", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    static func jsonString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
