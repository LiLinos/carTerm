import Foundation

/// Any JSON value (MCP messages and the agent socket; technical-design.md §14).
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            // Integers stay integers on the wire (ids, line numbers, exit codes).
            if n == n.rounded(), abs(n) < 9e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public subscript(_ key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var int: Int? {
        if case .number(let n) = self, n == n.rounded(), abs(n) < 9e15 { return Int(n) }
        return nil
    }

    public static func parse(_ line: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
    }

    /// One line of compact JSON (no newlines inside: strings escape them).
    public var line: String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: e.encode(self), as: UTF8.self)) ?? "null"
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral v: String) { self = .string(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(arrayLiteral v: JSONValue...) { self = .array(v) }
    public init(dictionaryLiteral v: (String, JSONValue)...) { self = .object(Dictionary(uniqueKeysWithValues: v)) }
}

/// The socket between `CarTerm --mcp` and the running app: one JSON line each way.
public enum AgentWire {
    public static let socketVariable = "CARTERM_AGENT_SOCKET"
    public static let tokenVariable = "CARTERM_AGENT_TOKEN"
    /// Which carTerm terminal the program runs in: a tab's UUID, or `dock` (§14.2 where_am_i).
    public static let tabVariable = "CARTERM_TAB_ID"
    /// Added to every call's arguments by `--mcp` (§14.7): the program ("name/version") and the
    /// terminal it runs in.
    public static let clientArgument = "_client"
    public static let ownTabArgument = "_own_tab"
    /// Which `--mcp` process asks, a random word of its own: what one program has read says
    /// nothing about another (§14.5b).
    public static let programArgument = "_program"
    /// The ssh config file that lends carTerm's connections to the programs' own ssh (§14.9).
    /// A Debug build has its own: it runs next to the installed app.
    public static let sshConfigPath: String = {
        #if DEBUG
        let name = "ssh_config-dev"
        #else
        let name = "ssh_config"
        #endif
        return (NSHomeDirectory() as NSString).appendingPathComponent(".carterm/" + name)
    }()
    /// The longest a call may ask to wait, in seconds.
    public static let longestWait = 86_400

    public static func request(token: String, tool: String, args: JSONValue) -> JSONValue {
        ["token": .string(token), "tool": .string(tool), "args": args]
    }

    public struct Reply: Equatable, Sendable {
        public var ok: Bool
        public var text: String
        public init(ok: Bool, text: String) { self.ok = ok; self.text = text }

        public var json: JSONValue { ["ok": .bool(ok), "text": .string(text)] }
        public init?(_ v: JSONValue) {
            guard let ok = v["ok"]?.bool, let text = v["text"]?.string else { return nil }
            self.ok = ok; self.text = text
        }
        public static func error(_ text: String) -> Reply { Reply(ok: false, text: text) }
    }
}
