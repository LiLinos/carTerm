import Foundation

/// Pure merging, deduplication and flat-list grouping for all tabs across this Mac and every
/// service of the network (technical-design.md §25.2, §25.4).
///
/// Mirrors Web's `merge()` rules:
/// - Online service (rank 2) > unknown reachability (rank 1) > offline service (rank 0)
/// - Then higher handover `times`
/// - Then lexicographically larger `serviceID`
/// - Tabs open in a Mac window fold with their keeper's watch entry so they appear once and
///   never report `shownElsewhere == true` because of this Mac's own attachment.
/// - Excludes tabs in the 10 s close-undo buffer (`closingIDs`) and offline pending-end queue (`pendingEndIDs`).
public enum AllTabsMerge {
    public enum Reach: Int, Equatable, Sendable {
        case offline = 0
        case unknown = 1
        case online = 2
    }

    public enum TabState: String, Equatable, Sendable {
        case blocked, error, done, attention, working

        public var urgency: Int {
            switch self {
            case .blocked: 0
            case .error: 1
            case .done: 2
            case .attention: 3
            case .working: 4
            }
        }
    }

    public enum Origin: Equatable, Sendable {
        /// Open in one of this Mac's windows (visible or `BackgroundWindows`).
        case macWindow
        /// Held in `DeviceTabs` on this Mac (opened from a phone/browser).
        case deviceTab
        /// Live from a joined/active service's `watch` or `probe`.
        case watched
        /// Snapshot from mesh `known` (offline joined service or unjoined mesh service).
        case known
    }

    /// One candidate tab from any of the four input sources.
    public struct Input: Equatable, Sendable {
        public var id: String
        public var title: String
        /// Machine key on this Mac (nil: on the keeper service itself if local Mac).
        public var host: String?
        /// Keeper service key in `Machines` (e.g. `Machines.mac`, a joined host alias, or `Linked.key(other:)`).
        public var serviceKey: String
        /// Stable service UUID (used for tie-breaking, matching Web's `from > had.from`).
        public var serviceID: String
        public var serviceName: String
        public var reach: Reach
        public var awaySince: Date?
        public var origin: Origin
        public var isUnjoined: Bool
        public var program: String
        public var directory: String
        public var started: Date?
        public var state: TabState?
        public var words: String?
        public var detail: String?
        public var progress: Int?
        public var waitingSince: Date?
        /// Whether another client/window shows this tab on its keeper service.
        public var shown: Bool
        /// Whether this tab is open in a window of this Mac (including `BackgroundWindows`).
        public var shownInMacWindow: Bool
        /// Whether its Mac window is currently hidden in `BackgroundWindows`.
        public var isInBackgroundWindow: Bool
        /// Whether it is currently visible on screen in a Mac window.
        public var isOnScreen: Bool
        /// Whether the Mac window stub was taken over by another client (`isTaken`).
        public var isTakenStub: Bool
        public var named: Bool
        public var readOnly: Bool
        public var hangs: LinkedNet.Hangs?
        public var times: Int
        public var entry: LinkedNet.Entry?

        public init(
            id: String,
            title: String,
            host: String? = nil,
            serviceKey: String,
            serviceID: String,
            serviceName: String,
            reach: Reach = .online,
            awaySince: Date? = nil,
            origin: Origin,
            isUnjoined: Bool = false,
            program: String = "",
            directory: String = "",
            started: Date? = nil,
            state: TabState? = nil,
            words: String? = nil,
            detail: String? = nil,
            progress: Int? = nil,
            waitingSince: Date? = nil,
            shown: Bool = false,
            shownInMacWindow: Bool = false,
            isInBackgroundWindow: Bool = false,
            isOnScreen: Bool = false,
            isTakenStub: Bool = false,
            named: Bool = false,
            readOnly: Bool = false,
            hangs: LinkedNet.Hangs? = nil,
            times: Int = 0,
            entry: LinkedNet.Entry? = nil
        ) {
            self.id = id.lowercased()
            self.title = title
            self.host = host
            self.serviceKey = serviceKey
            self.serviceID = serviceID.lowercased()
            self.serviceName = serviceName
            self.reach = reach
            self.awaySince = awaySince
            self.origin = origin
            self.isUnjoined = isUnjoined
            self.program = program
            self.directory = directory
            self.started = started
            self.state = state
            self.words = words
            self.detail = detail
            self.progress = progress
            self.waitingSince = waitingSince
            self.shown = shown
            self.shownInMacWindow = shownInMacWindow
            self.isInBackgroundWindow = isInBackgroundWindow
            self.isOnScreen = isOnScreen
            self.isTakenStub = isTakenStub
            self.named = named
            self.readOnly = readOnly
            self.hangs = hangs
            self.times = times
            self.entry = entry
        }
    }

    public struct Tab: Equatable, Sendable {
        public var id: String
        public var title: String
        public var host: String?
        public var serviceKey: String
        public var serviceID: String
        public var serviceName: String
        public var reach: Reach
        public var awaySince: Date?
        public var origin: Origin
        public var isUnjoined: Bool
        public var program: String
        public var directory: String
        public var started: Date?
        public var state: TabState?
        public var words: String?
        public var detail: String?
        public var progress: Int?
        public var waitingSince: Date?
        /// True when the tab is open in a visible window of this Mac (not `BackgroundWindows`).
        public var isOpenInVisibleWindow: Bool
        /// True when the tab is open in a window of this Mac (visible or `BackgroundWindows`).
        public var shownInMacWindow: Bool
        public var isInBackgroundWindow: Bool
        public var isOnScreen: Bool
        /// True when the tab is shown by another Mac/screen (NOT this Mac).
        public var shownElsewhere: Bool
        public var named: Bool
        public var readOnly: Bool
        public var hangs: LinkedNet.Hangs?
        public var times: Int
        public var entry: LinkedNet.Entry?
    }

    public struct OfflineGroup: Equatable, Sendable {
        public var serviceKey: String
        public var serviceID: String
        public var serviceName: String
        public var awaySince: Date?
        public var isUnjoined: Bool
        public var tabs: [Tab]
    }

    public struct Result: Equatable, Sendable {
        public var all: [Tab]
        /// Online tabs with `state == .blocked`, earliest `waitingSince` first.
        public var waiting: [Tab]
        /// Online tabs not in `waiting`: unshown in visible Mac windows first, then open in visible Mac windows.
        public var online: [Tab]
        /// Offline services grouped at the bottom.
        public var offline: [OfflineGroup]

        public init(all: [Tab] = [], waiting: [Tab] = [], online: [Tab] = [], offline: [OfflineGroup] = []) {
            self.all = all; self.waiting = waiting; self.online = online; self.offline = offline
        }
    }

    public static func merge(
        _ inputs: [Input],
        closingIDs: Set<String> = [],
        pendingEndIDs: Set<String> = []
    ) -> Result {
        let excluded = Set(closingIDs.map { $0.lowercased() }).union(pendingEndIDs.map { $0.lowercased() })

        // Separate live Mac window tabs so we can fold them cleanly with their keeper's watch entry.
        var macWindows: [String: Input] = [:]
        var candidates: [Input] = []
        candidates.reserveCapacity(inputs.count)

        for item in inputs {
            let id = item.id.lowercased()
            if excluded.contains(id) { continue }
            if item.origin == .macWindow {
                if item.isTakenStub { continue }
                macWindows[id] = item
                candidates.append(item)
            } else {
                candidates.append(item)
            }
        }

        // Deduplicate by id using Web's `merge()` precedence:
        // 1. reach rank (online 2 > unknown 1 > offline 0)
        // 2. origin freshness when same serviceID & same reach (macWindow/deviceTab/watched > known)
        // 3. handover `times`
        // 4. lexicographically larger `serviceID`
        var best: [String: Input] = [:]
        for c in candidates {
            if let had = best[c.id] {
                if beats(c, over: had) {
                    best[c.id] = c
                }
            } else {
                best[c.id] = c
            }
        }

        var merged: [Tab] = []
        merged.reserveCapacity(best.count)
        for (id, win) in best {
            let mac = macWindows[id]
            // Fold Mac window presentation if this Mac is currently displaying the same keeper's tab.
            let folded = mac.flatMap { m in
                (m.serviceID == win.serviceID || m.serviceKey == win.serviceKey) ? m : nil
            }
            let shownInMac = folded != nil || win.origin == .macWindow
            let inBgWindow = folded?.isInBackgroundWindow ?? win.isInBackgroundWindow
            let isVisible = shownInMac && !inBgWindow
            let isOnScreen = folded?.isOnScreen ?? win.isOnScreen
            // A tab open on this Mac is shown by us, not elsewhere.
            let shownElsewhere = !shownInMac && win.shown

            let title: String
            if let f = folded, !f.title.isEmpty {
                title = f.title
            } else if !win.title.isEmpty {
                title = win.title
            } else if !win.program.isEmpty {
                title = win.program
            } else {
                title = win.host ?? win.serviceName
            }

            let state = folded?.state ?? win.state
            let words = folded?.words ?? win.words
            let detail = folded?.detail ?? win.detail
            let progress = folded?.progress ?? win.progress
            let waitingSince = folded?.waitingSince ?? win.waitingSince
            let readOnly = (folded?.readOnly == true) || win.readOnly
            let named = (folded?.named == true) || win.named
            let directory = (folded?.directory.isEmpty == false ? folded?.directory : nil) ?? win.directory
            let program = (folded?.program.isEmpty == false ? folded?.program : nil) ?? win.program
            let hangs = win.hangs ?? folded?.hangs
            let entry = win.entry ?? folded?.entry

            merged.append(Tab(
                id: id,
                title: title,
                host: win.host ?? folded?.host,
                serviceKey: win.serviceKey,
                serviceID: win.serviceID,
                serviceName: win.serviceName,
                reach: win.reach,
                awaySince: win.awaySince,
                origin: folded != nil ? .macWindow : win.origin,
                isUnjoined: win.isUnjoined,
                program: program,
                directory: directory,
                started: win.started ?? folded?.started,
                state: state,
                words: words,
                detail: detail,
                progress: progress,
                waitingSince: waitingSince,
                isOpenInVisibleWindow: isVisible,
                shownInMacWindow: shownInMac,
                isInBackgroundWindow: inBgWindow,
                isOnScreen: isOnScreen,
                shownElsewhere: shownElsewhere,
                named: named,
                readOnly: readOnly,
                hangs: hangs,
                times: max(win.times, folded?.times ?? 0),
                entry: entry
            ))
        }

        let onlineTabs = merged.filter { $0.reach != .offline }
        let offlineTabs = merged.filter { $0.reach == .offline }

        let waiting = onlineTabs
            .filter { $0.state == .blocked }
            .sorted { a, b in
                let da = a.waitingSince ?? a.started ?? .distantFuture
                let db = b.waitingSince ?? b.started ?? .distantFuture
                if da != db { return da < db }
                return a.id < b.id
            }
        let waitingIDs = Set(waiting.map(\.id))

        let restOnline = onlineTabs
            .filter { !waitingIDs.contains($0.id) }
            .sorted { a, b in
                // Unshown in visible Mac window first, then open in visible Mac window (§25.4).
                if a.isOpenInVisibleWindow != b.isOpenInVisibleWindow {
                    return !a.isOpenInVisibleWindow
                }
                let ua = a.state?.urgency ?? 99, ub = b.state?.urgency ?? 99
                if ua != ub { return ua < ub }
                let sa = a.started ?? .distantPast, sb = b.started ?? .distantPast
                if sa != sb { return sa < sb }
                return a.id < b.id
            }

        // Group offline tabs by service.
        var byService: [String: [Tab]] = [:]
        for t in offlineTabs { byService[t.serviceKey, default: []].append(t) }
        let offlineGroups: [OfflineGroup] = byService.values.compactMap { list in
            guard let first = list.first else { return nil }
            let sorted = list.sorted { a, b in
                let sa = a.started ?? .distantPast, sb = b.started ?? .distantPast
                if sa != sb { return sa < sb }
                return a.id < b.id
            }
            return OfflineGroup(
                serviceKey: first.serviceKey,
                serviceID: first.serviceID,
                serviceName: first.serviceName,
                awaySince: first.awaySince,
                isUnjoined: first.isUnjoined,
                tabs: sorted
            )
        }.sorted { a, b in
            if a.serviceName != b.serviceName { return a.serviceName.localizedStandardCompare(b.serviceName) == .orderedAscending }
            return a.serviceID < b.serviceID
        }

        let all = waiting + restOnline + offlineGroups.flatMap(\.tabs)
        return Result(all: all, waiting: waiting, online: restOnline, offline: offlineGroups)
    }

    private static func originFreshness(_ o: Origin) -> Int {
        switch o {
        case .macWindow, .deviceTab, .watched: 1
        case .known: 0
        }
    }

    private static func beats(_ candidate: Input, over existing: Input) -> Bool {
        if candidate.reach != existing.reach {
            return candidate.reach.rawValue > existing.reach.rawValue
        }
        // Same service: prefer live watch / Mac window over stale mesh snapshot.
        if candidate.serviceID == existing.serviceID {
            let cf = originFreshness(candidate.origin), ef = originFreshness(existing.origin)
            if cf != ef { return cf > ef }
            // Prefer watched over macWindow as base so remote metadata (hangs, entry, times) wins,
            // while Mac window fields still fold in afterwards.
            if candidate.origin == .watched && existing.origin == .macWindow { return true }
            if existing.origin == .watched && candidate.origin == .macWindow { return false }
        }
        if candidate.times != existing.times {
            return candidate.times > existing.times
        }
        return candidate.serviceID > existing.serviceID
    }
}
