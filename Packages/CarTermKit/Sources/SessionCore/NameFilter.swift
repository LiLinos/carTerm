import Foundation

/// The files panel's name filter (technical-design.md §13 面板查找): case-insensitive
/// substring, or a whole-name wildcard match when the query has `*` or `?`.
public struct NameFilter: Sendable {
    private let query: String
    private let wildcard: Bool

    /// nil for an empty (whitespace-only) query.
    public init?(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return nil }
        self.query = q
        wildcard = q.contains("*") || q.contains("?")
    }

    public func matches(_ name: String) -> Bool {
        wildcard ? NSPredicate(format: "SELF LIKE[c] %@", query).evaluate(with: name)
                 : name.localizedCaseInsensitiveContains(query)
    }
}
