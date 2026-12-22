import AppKit
import SessionCore
import TerminalEngine

/// A row (side by side) or column of panes with draggable 1-px dividers (technical-design.md
/// §13 标签页分屏). Not NSSplitView: its divider layers outlived hidden panes before (M4).
/// Children are session views or nested PaneSplitViews; sizes are kept as ratios.
@MainActor
final class PaneSplitView: NSView {
    /// true: children side by side (left → right); false: top → bottom.
    var vertical: Bool { didSet { needsLayout = true; window?.invalidateCursorRects(for: self) } }
    private(set) var children: [NSView] = []
    private(set) var ratios: [CGFloat] = []
    /// Smallest pane edge while dragging or resizing.
    static let minPane: CGFloat = 60
    /// Grab zone either side of a divider.
    private static let grab: CGFloat = 3
    private var dragging: (index: Int, start: CGFloat, ratios: [CGFloat])?
    /// This child alone, over the whole area (§13 只放大当前区域). The others are hidden at the
    /// size they had, so their programs notice nothing.
    fileprivate(set) var only: NSView? {
        didSet {
            guard only !== oldValue else { return }
            for c in children { c.isHidden = only != nil && c !== only }
            changed()
        }
    }

    init(vertical: Bool) {
        self.vertical = vertical
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    /// The gaps between panes show this: the separator colour.
    override func updateLayer() { layer?.backgroundColor = Palette.current.separator.cgColor }

    private var gap: CGFloat { children.count > 1 ? SeparatorLine.hairline(window) : 0 }
    private var length: CGFloat { vertical ? bounds.width : bounds.height }

    // MARK: Children

    func insert(_ v: NSView, at i: Int, ratio: CGFloat? = nil) {
        let r = ratio ?? (children.isEmpty ? 1 : 1 / CGFloat(children.count + 1))
        if !children.isEmpty {
            // Make room proportionally.
            ratios = ratios.map { $0 * (1 - r) }
        }
        children.insert(v, at: i)
        ratios.insert(children.count == 1 ? 1 : r, at: i)
        v.translatesAutoresizingMaskIntoConstraints = true
        addSubview(v)
        changed()
    }

    /// Splits child `old`'s share between it and `new` (placed after it, or before).
    func insert(_ new: NSView, besides old: NSView, after: Bool) {
        guard let i = children.firstIndex(of: old) else { return }
        let half = ratios[i] / 2
        ratios[i] = half
        let at = after ? i + 1 : i
        children.insert(new, at: at)
        ratios.insert(half, at: at)
        new.translatesAutoresizingMaskIntoConstraints = true
        addSubview(new)
        changed()
    }

    func replace(_ old: NSView, with new: NSView) {
        guard let i = children.firstIndex(of: old) else { return }
        old.removeFromSuperview()
        children[i] = new
        new.translatesAutoresizingMaskIntoConstraints = true
        addSubview(new)
        changed()
    }

    func remove(_ v: NSView) {
        guard let i = children.firstIndex(of: v) else { return }
        children.remove(at: i)
        let r = ratios.remove(at: i)
        v.removeFromSuperview()
        // The freed share goes to the neighbours in proportion.
        let rest = 1 - r
        if rest > 0 { ratios = ratios.map { $0 / rest } }
        changed()
    }

    /// Replaces all children at once (an emptied split adopting its only child's children).
    func setChildren(_ views: [NSView], ratios r: [CGFloat]) {
        for c in children { c.removeFromSuperview() }
        children = views
        let sum = r.reduce(0, +)
        ratios = r.count == views.count && sum > 0 ? r.map { $0 / sum } : Array(repeating: 1 / CGFloat(max(views.count, 1)), count: views.count)
        for v in views { v.translatesAutoresizingMaskIntoConstraints = true; addSubview(v) }
        changed()
    }

    func equalize() {
        guard !children.isEmpty else { return }
        ratios = Array(repeating: 1 / CGFloat(children.count), count: children.count)
        changed()
    }

    /// Moves divider `i` (between children i and i+1) by `delta` points.
    func moveDivider(_ i: Int, by delta: CGFloat, from base: [CGFloat]? = nil) {
        guard i >= 0, i + 1 < children.count else { return }
        let avail = length - gap * CGFloat(children.count - 1)
        guard avail > 0 else { return }
        var r = base ?? ratios
        let pair = r[i] + r[i + 1]
        let minR = min(Self.minPane / avail, pair / 2)
        let a = min(max(r[i] + delta / avail, minR), pair - minR)
        r[i] = a
        r[i + 1] = pair - a
        ratios = r
        changed()
    }

    private func changed() {
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let n = children.count
        guard n > 0 else { return }
        if let only { only.frame = bounds; return }
        let avail = max(0, length - gap * CGFloat(n - 1))
        var pos: CGFloat = 0
        for (i, c) in children.enumerated() {
            // The last child takes the remainder so rounding never leaves a seam.
            let size = i == n - 1 ? max(0, length - pos) : (avail * ratios[i]).rounded()
            c.frame = vertical
                ? NSRect(x: pos, y: 0, width: size, height: bounds.height)
                : NSRect(x: 0, y: pos, width: bounds.width, height: size)
            pos += size + gap
        }
    }

    /// Divider `i`'s position along the split axis (start of the gap).
    private func dividerPosition(_ i: Int) -> CGFloat {
        let f = children[i].frame
        return vertical ? f.maxX : f.maxY
    }

    private func divider(at p: NSPoint) -> Int? {
        guard children.count > 1, only == nil else { return nil }
        let along = vertical ? p.x : p.y
        for i in 0..<(children.count - 1) {
            let d = dividerPosition(i)
            if along >= d - Self.grab && along <= d + gap + Self.grab { return i }
        }
        return nil
    }

    override func resetCursorRects() {
        guard children.count > 1, only == nil else { return }
        for i in 0..<(children.count - 1) {
            let d = dividerPosition(i)
            let r = vertical
                ? NSRect(x: d - Self.grab, y: 0, width: gap + 2 * Self.grab, height: bounds.height)
                : NSRect(x: 0, y: d - Self.grab, width: bounds.width, height: gap + 2 * Self.grab)
            addCursorRect(r, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
        }
    }

    /// The divider zones belong to us even where they overlap the panes' edges.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if bounds.contains(p), divider(at: p) != nil { return self }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = divider(at: p) else { super.mouseDown(with: event); return }
        if event.clickCount == 2 { equalize(); return }
        dragging = (i, vertical ? p.x : p.y, ratios)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        moveDivider(d.index, by: (vertical ? p.x : p.y) - d.start, from: d.ratios)
        layoutSubtreeIfNeeded()
    }

    override func mouseUp(with event: NSEvent) { dragging = nil }
}

/// A split region with its own tab strip (technical-design.md §13 分屏与标签组): the strip on
/// top, the selected tab's terminal below.
@MainActor
final class TabGroup {
    let id = UUID()
    let view = TabGroupView()
    var bar: TabBarView { view.bar }
    private(set) var sessions: [SessionViewController] = []
    var activeID: UUID?
    /// Each tab's left and right edge constraints: a swipe moves them sideways.
    private var edges: [UUID: (NSLayoutConstraint, NSLayoutConstraint)] = [:]

    var active: SessionViewController? { sessions.first { $0.id == activeID } ?? sessions.first }
    func contains(_ id: UUID) -> Bool { sessions.contains { $0.id == id } }

    /// Adds `s` (its view goes into this group's content area) at `index`, or at the end.
    func insert(_ s: SessionViewController, at index: Int? = nil) {
        let i = min(index ?? sessions.count, sessions.count)
        sessions.insert(s, at: i)
        let v = s.view
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = false
        view.content.addSubview(v)
        let lead = v.leadingAnchor.constraint(equalTo: view.content.leadingAnchor)
        let trail = v.trailingAnchor.constraint(equalTo: view.content.trailingAnchor)
        edges[s.id] = (lead, trail)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: view.content.topAnchor),
            v.bottomAnchor.constraint(equalTo: view.content.bottomAnchor),
            lead, trail,
        ])
    }

    /// Moves a tab's content sideways by `x` (same width; 0 is its place).
    func setOffset(_ x: CGFloat, for s: SessionViewController) {
        guard let (l, t) = edges[s.id] else { return }
        l.constant = x
        t.constant = x
    }

    /// Takes `s` out (its view leaves the content area). The neighbour becomes active.
    func remove(_ s: SessionViewController) {
        guard let i = sessions.firstIndex(where: { $0 === s }) else { return }
        sessions.remove(at: i)
        edges[s.id] = nil
        s.view.removeFromSuperview()
        if activeID == s.id { activeID = sessions.isEmpty ? nil : sessions[min(max(i - 1, 0), sessions.count - 1)].id }
    }

    func move(_ id: UUID, to index: Int) {
        guard let from = sessions.firstIndex(where: { $0.id == id }) else { return }
        let s = sessions.remove(at: from)
        sessions.insert(s, at: min(index, sessions.count))
    }
}

/// Tab strip above a content area.
@MainActor
final class TabGroupView: NSView {
    let bar = TabBarView()
    let content = SolidView()

    init() {
        super.init(frame: .zero)
        content.color = { $0.terminalBackground }
        // A swipe slides tabs past the edges (§13 双指左右滑动切换标签).
        content.clipsToBounds = true
        for v in [bar, content] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor).yielding(),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor).yielding(),
            content.bottomAnchor.constraint(equalTo: bottomAnchor).yielding(),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }
}

/// The groups of the centre column: a tree of PaneSplitViews whose leaves are group views.
@MainActor
final class GroupTree {
    let root = PaneSplitView(vertical: true)
    private(set) var groups: [TabGroup] = []

    init(_ first: TabGroup) {
        groups = [first]
        root.insert(first.view, at: 0)
    }

    var isSplit: Bool { groups.count > 1 }

    /// The group shown alone, over all the others.
    private(set) var enlarged: TabGroup?

    func enlarge(_ g: TabGroup?) {
        func reset(_ s: PaneSplitView) {
            s.only = nil
            for c in s.children { if let sub = c as? PaneSplitView { reset(sub) } }
        }
        reset(root)
        enlarged = nil
        guard let g, isSplit else { return }
        enlarged = g
        var child: NSView = g.view
        while let s = child.superview as? PaneSplitView {
            s.only = child
            if s === root { return }
            child = s
        }
    }

    /// Groups in reading order: depth first, left/top before right/bottom. The first is the
    /// top-left one.
    var ordered: [TabGroup] {
        var out: [TabGroup] = []
        func walk(_ s: PaneSplitView) {
            for c in s.children {
                if let sub = c as? PaneSplitView { walk(sub) } else if let g = groups.first(where: { $0.view === c }) { out.append(g) }
            }
        }
        walk(root)
        return out
    }

    /// The splits, with groups numbered as in `ordered` (§13 恢复窗口和标签).
    var layout: PaneLayout {
        let order = ordered
        func node(_ s: PaneSplitView) -> PaneLayout {
            .split(vertical: s.vertical, children: s.children.compactMap { c in
                if let sub = c as? PaneSplitView { return node(sub) }
                return order.firstIndex { $0.view === c }.map(PaneLayout.group)
            }, ratios: s.ratios.map(Double.init))
        }
        let l = node(root)
        if case .split(_, let kids, _) = l, kids.count == 1 { return kids[0] }
        return l
    }

    /// Replaces the panes: `groups` (in reading order) placed as `layout` says. The layout
    /// must be valid for them (PaneLayout.isValid).
    func rebuild(_ layout: PaneLayout, with groups: [TabGroup]) {
        enlarge(nil)
        self.groups = groups
        func view(_ l: PaneLayout) -> NSView {
            switch l {
            case .group(let i): return groups[i].view
            case .split(let v, let kids, let r):
                let s = PaneSplitView(vertical: v)
                s.setChildren(kids.map(view), ratios: r.map { CGFloat($0) })
                return s
            }
        }
        switch layout {
        case .group(let i): root.setChildren([groups[i].view], ratios: [1])
        case .split(let v, let kids, let r):
            root.vertical = v
            root.setChildren(kids.map(view), ratios: r.map { CGFloat($0) })
        }
    }

    /// Puts `new` next to `group` (right/down after it, left/up before it).
    func insert(_ new: TabGroup, beside group: TabGroup, _ dir: SplitDirection) {
        enlarge(nil)
        guard let parent = group.view.superview as? PaneSplitView else { return }
        let sideBySide = dir == .right || dir == .left
        let after = dir == .right || dir == .down
        groups.append(new)
        if parent.children.count == 1 { parent.vertical = sideBySide }
        if parent.vertical == sideBySide {
            parent.insert(new.view, besides: group.view, after: after)
        } else {
            let sub = PaneSplitView(vertical: sideBySide)
            parent.replace(group.view, with: sub)
            sub.insert(group.view, at: 0)
            sub.insert(new.view, besides: group.view, after: after)
        }
    }

    /// Takes `group` out; a split left with one child is replaced by that child.
    func remove(_ group: TabGroup) {
        enlarge(nil)
        guard groups.count > 1, let parent = group.view.superview as? PaneSplitView else { return }
        groups.removeAll { $0 === group }
        parent.remove(group.view)
        if parent !== root, parent.children.count == 1, let only = parent.children.first,
           let grand = parent.superview as? PaneSplitView {
            parent.remove(only)
            grand.replace(parent, with: only)
        }
        // A root holding a single split adopts that split's children.
        if root.children.count == 1, let sub = root.children.first as? PaneSplitView {
            let kids = sub.children, ratios = sub.ratios
            root.remove(sub)
            for k in kids { k.removeFromSuperview() }
            root.vertical = sub.vertical
            root.setChildren(kids, ratios: ratios)
        }
    }

    /// Frame of `group` in the tree's (flipped) coordinates.
    func frame(of group: TabGroup) -> NSRect { group.view.convert(group.view.bounds, to: root) }

    /// The group next to `from` in direction `dir`: on that side, overlapping most.
    func neighbour(of from: TabGroup, _ dir: SplitDirection) -> TabGroup? {
        let f = frame(of: from)
        var best: (TabGroup, CGFloat, CGFloat)?
        for g in groups where g !== from {
            let r = frame(of: g)
            let distance: CGFloat, overlap: CGFloat
            switch dir {
            case .right: distance = r.minX - f.maxX; overlap = min(f.maxY, r.maxY) - max(f.minY, r.minY)
            case .left: distance = f.minX - r.maxX; overlap = min(f.maxY, r.maxY) - max(f.minY, r.minY)
            case .down: distance = r.minY - f.maxY; overlap = min(f.maxX, r.maxX) - max(f.minX, r.minX)
            case .up: distance = f.minY - r.maxY; overlap = min(f.maxX, r.maxX) - max(f.minX, r.minX)
            }
            guard distance > -2, overlap > 0 else { continue }
            if best == nil || distance < best!.1 - 1 || (abs(distance - best!.1) <= 1 && overlap > best!.2) {
                best = (g, distance, overlap)
            }
        }
        return best?.0
    }

    /// Moves the nearest divider on `dir`'s axis next to `group` by `amount` points in `dir`.
    func resize(_ group: TabGroup, _ dir: SplitDirection, by amount: CGFloat) {
        let sideBySide = dir == .left || dir == .right
        let sign: CGFloat = dir == .right || dir == .down ? 1 : -1
        var child: NSView = group.view
        while let s = child.superview as? PaneSplitView {
            if s.vertical == sideBySide, s.children.count > 1, let i = s.children.firstIndex(of: child) {
                let d = i < s.children.count - 1 ? i : i - 1
                s.moveDivider(d, by: sign * amount)
                return
            }
            if s === root { return }
            child = s
        }
    }

    func equalize() {
        func walk(_ s: PaneSplitView) {
            s.equalize()
            for c in s.children { if let sub = c as? PaneSplitView { walk(sub) } }
        }
        walk(root)
    }
}
