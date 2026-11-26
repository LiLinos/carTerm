import Foundation

/// How a double-click opens files whose name ends in `suffix` (technical-design.md §6.4).
public struct OpenRule: Codable, Equatable, Sendable, Identifiable {
    public enum Action: Codable, Equatable, Sendable {
        /// The terminal editor in a new tab.
        case editor
        /// The Mac's default app (remote files: a downloaded copy).
        case defaultApp
        /// This app (a path to a `.app` bundle).
        case app(String)
    }

    public var id: UUID
    /// `md`, `tar.gz`, or a whole name such as `Makefile`; a leading dot is ignored.
    public var suffix: String
    public var action: Action
    /// With a Mac app: remote files are edited locally and uploaded on save (§6.4).
    public var syncBack: Bool

    public init(id: UUID = UUID(), suffix: String, action: Action, syncBack: Bool = false) {
        self.id = id
        self.suffix = suffix
        self.action = action
        self.syncBack = syncBack
    }

    private enum CodingKeys: String, CodingKey { case id, suffix, action, syncBack }

    // Rules saved before `syncBack` existed lack it.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        suffix = try c.decode(String.self, forKey: .suffix)
        action = try c.decode(Action.self, forKey: .action)
        syncBack = try c.decodeIfPresent(Bool.self, forKey: .syncBack) ?? false
    }

    /// The suffix as matched: trimmed, lower case, without leading dots.
    public var normalized: String {
        var s = suffix.trimmingCharacters(in: .whitespaces).lowercased()
        while s.hasPrefix(".") { s.removeFirst() }
        return s
    }

    /// The rule for `name`: its suffix after a dot, or the whole name; the longest wins.
    /// Case is ignored.
    public static func match(_ name: String, in rules: [OpenRule]) -> OpenRule? {
        let n = name.lowercased()
        return rules
            .filter { r in
                let s = r.normalized
                return !s.isEmpty && (n == s || n.hasSuffix("." + s))
            }
            .max { $0.normalized.count < $1.normalized.count }
    }
}
