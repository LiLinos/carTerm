import Foundation

/// Which tab ⌘U goes to next (technical-design.md §13 跳到在等你的标签): the most urgent one,
/// then the one that has waited longest; pressed again, on to those not looked at yet in this
/// round. One that starts to wait meanwhile is new, whatever the round.
public struct WaitingRound<ID: Hashable> {
    public struct Tab {
        public var id: ID
        /// Lower is more urgent.
        public var rank: Int
        public var since: Date
        public init(id: ID, rank: Int, since: Date) { self.id = id; self.rank = rank; self.since = since }
    }

    private struct Visit: Hashable { var id: ID; var since: Date }
    private var visited: Set<Visit> = []

    public init() {}

    public static func sorted(_ tabs: [Tab]) -> [Tab] { tabs.sorted { ($0.rank, $0.since) < ($1.rank, $1.since) } }

    /// `tabs`: those that wait, without the one in front. nil when there is none.
    public mutating func next(_ tabs: [Tab]) -> ID? {
        let order = Self.sorted(tabs)
        guard let first = order.first else { visited = []; return nil }
        var to = order.first { !visited.contains(Visit(id: $0.id, since: $0.since)) }
        if to == nil { visited = []; to = first }
        guard let to else { return nil }
        visited.insert(Visit(id: to.id, since: to.since))
        return to.id
    }
}
