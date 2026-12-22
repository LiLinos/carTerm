import Foundation

/// The windows and tabs open at quit, for the next launch (technical-design.md §13 恢复窗口
/// 和标签). Commands are not saved: a tab comes back as a shell (or an editor on its file)
/// in the directory it was in.
public struct SavedWorkspace: Codable, Equatable, Sendable {
    public var windows: [SavedWindow]
    public init(windows: [SavedWindow]) { self.windows = windows }
}

/// Which panels a window showed when the app quit (§13 退出时的面板布局).
public struct SavedPanels: Codable, Equatable, Sendable {
    public var filesHidden: Bool
    public var sessionsHidden: Bool
    public var dockHidden: Bool
    /// "terminal", "dock" or "files" while that one is maximised (the three flags are then what
    /// un-maximising goes back to); nil otherwise.
    public var zoom: String?

    public init(filesHidden: Bool, sessionsHidden: Bool, dockHidden: Bool, zoom: String? = nil) {
        self.filesHidden = filesHidden; self.sessionsHidden = sessionsHidden; self.dockHidden = dockHidden; self.zoom = zoom
    }
}

public struct SavedWindow: Codable, Equatable, Sendable {
    /// `NSStringFromRect` of the window frame.
    public var frame: String?
    /// The tab groups in reading order (GroupTree.ordered), and how they are split.
    public var groups: [SavedGroup]
    public var layout: PaneLayout
    /// Index of the focused group.
    public var focused: Int
    /// The window's panels; nil in files saved before this was kept.
    public var panels: SavedPanels?
    /// The window filled a screen of its own.
    public var fullScreen: Bool?
    /// The dock's local shell, for the next run only (§20).
    public var dock: SavedProgram?

    public init(frame: String?, groups: [SavedGroup], layout: PaneLayout, focused: Int, panels: SavedPanels? = nil) {
        self.frame = frame; self.groups = groups; self.layout = layout; self.focused = focused; self.panels = panels
    }

    /// Groups without tabs dropped, the layout and focus renumbered; nil when none is left.
    public func compacted() -> SavedWindow? {
        let keep = groups.indices.filter { !groups[$0].tabs.isEmpty }
        guard !keep.isEmpty else { return nil }
        var map: [Int: Int] = [:]
        for (new, old) in keep.enumerated() { map[old] = new }
        let l = layout.renumbered(map) ?? .group(0)
        var w = self
        w.groups = keep.map { groups[$0] }
        // Something off: one group per former group, side by side.
        w.layout = l.isValid(groupCount: keep.count) ? l
            : keep.count == 1 ? .group(0) : .split(vertical: true, children: keep.indices.map { .group($0) }, ratios: [])
        w.focused = map[focused] ?? 0
        return w
    }
}

public struct SavedGroup: Codable, Equatable, Sendable {
    public var tabs: [SavedTab]
    /// Index of the tab shown.
    public var active: Int
    public init(tabs: [SavedTab], active: Int) { self.tabs = tabs; self.active = active }
}

public struct SavedTab: Codable, Equatable, Sendable {
    /// Target name (`AppContext.target(for:)`); nil = a local shell.
    public var host: String?
    public var directory: String?
    /// An editor tab's file (reopened in the editor).
    public var editing: String?
    /// A tmux session attached through integration (§15.11): reopened by attaching again; the
    /// session's windows become tabs from here.
    public var tmux: String?
    /// The program in it, for the next run only (§20).
    public var program: SavedProgram?
    public init(host: String?, directory: String? = nil, editing: String? = nil, tmux: String? = nil) {
        self.host = host; self.directory = directory; self.editing = editing; self.tmux = tmux
    }
}

/// Nested splits whose leaves are group indices.
public indirect enum PaneLayout: Codable, Equatable, Sendable {
    case group(Int)
    /// `vertical`: side by side. `ratios`: shares of the children (empty: equal).
    case split(vertical: Bool, children: [PaneLayout], ratios: [Double])

    /// Group indices in reading order.
    public var leaves: [Int] {
        switch self {
        case .group(let i): return [i]
        case .split(_, let c, _): return c.flatMap(\.leaves)
        }
    }

    /// Every group exactly once, in reading order (as GroupTree numbers them), and no empty split.
    public func isValid(groupCount: Int) -> Bool {
        func noEmpty(_ l: PaneLayout) -> Bool {
            if case .split(_, let c, _) = l { return !c.isEmpty && c.allSatisfy(noEmpty) }
            return true
        }
        return groupCount > 0 && leaves == Array(0..<groupCount) && noEmpty(self)
    }

    /// Leaves mapped to new indices; leaves missing from `map` and splits left empty go.
    func renumbered(_ map: [Int: Int]) -> PaneLayout? {
        switch self {
        case .group(let i): return map[i].map(PaneLayout.group)
        case .split(let v, let c, let r):
            var kids: [PaneLayout] = [], shares: [Double] = []
            for (k, child) in c.enumerated() {
                guard let n = child.renumbered(map) else { continue }
                kids.append(n)
                if k < r.count { shares.append(r[k]) }
            }
            if kids.isEmpty { return nil }
            if kids.count == 1 { return kids[0] }
            return .split(vertical: v, children: kids, ratios: shares.count == kids.count ? shares : [])
        }
    }
}
