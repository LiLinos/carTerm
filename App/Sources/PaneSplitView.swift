import AppKit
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
        guard children.count > 1 else { return nil }
        let along = vertical ? p.x : p.y
        for i in 0..<(children.count - 1) {
            let d = dividerPosition(i)
            if along >= d - Self.grab && along <= d + gap + Self.grab { return i }
        }
        return nil
    }

    override func resetCursorRects() {
        guard children.count > 1 else { return }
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

/// One tab's panes: a tree of PaneSplitViews whose leaves are sessions. `root` always
/// exists; it holds one child when the tab is not split.
@MainActor
final class PaneTab {
    let id = UUID()
    let root = PaneSplitView(vertical: true)
    private(set) var panes: [SessionViewController] = []
    var focusedID: UUID
    /// The pane the files panel follows; nil = the top-left one.
    var followedID: UUID?

    init(_ first: SessionViewController) {
        focusedID = first.id
        panes = [first]
        root.insert(first.view, at: 0)
    }

    var isSplit: Bool { panes.count > 1 }
    var focused: SessionViewController? { panes.first { $0.id == focusedID } ?? ordered.first }
    var followed: SessionViewController? { followedID.flatMap { id in panes.first { $0.id == id } } ?? ordered.first }

    /// Leaves in reading order: depth first, left/top before right/bottom. The first is the
    /// top-left pane.
    var ordered: [SessionViewController] {
        var out: [SessionViewController] = []
        func walk(_ s: PaneSplitView) {
            for c in s.children {
                if let sub = c as? PaneSplitView { walk(sub) } else if let p = panes.first(where: { $0.view === c }) { out.append(p) }
            }
        }
        walk(root)
        return out
    }

    func contains(_ id: UUID) -> Bool { panes.contains { $0.id == id } }

    /// Adds `new` next to `pane` (right/down after it, left/up before it).
    func split(_ pane: SessionViewController, adding new: SessionViewController, _ dir: SplitDirection) {
        insert(new.view, panes: [new], beside: pane, dir)
    }

    /// Puts `node` (a pane's view, or a whole split from another tab) next to `pane`, and
    /// takes over `moved` panes.
    func insert(_ node: NSView, panes moved: [SessionViewController], beside pane: SessionViewController, _ dir: SplitDirection) {
        guard let parent = pane.view.superview as? PaneSplitView else { return }
        let sideBySide = dir == .right || dir == .left
        let after = dir == .right || dir == .down
        panes.append(contentsOf: moved)
        node.removeFromSuperview()
        if parent.children.count == 1 { parent.vertical = sideBySide }
        if parent.vertical == sideBySide {
            parent.insert(node, besides: pane.view, after: after)
        } else {
            let sub = PaneSplitView(vertical: sideBySide)
            parent.replace(pane.view, with: sub)
            sub.insert(pane.view, at: 0)
            sub.insert(node, besides: pane.view, after: after)
        }
    }

    /// This tab's content as one node for another tab: its only child, or the root split.
    func detachContent() -> NSView {
        if root.children.count == 1, let only = root.children.first {
            root.remove(only)
            return only
        }
        root.removeFromSuperview()
        return root
    }

    /// Takes `pane` out; a split left with one child is replaced by that child.
    func remove(_ pane: SessionViewController) {
        guard let parent = pane.view.superview as? PaneSplitView else { panes.removeAll { $0 === pane }; return }
        panes.removeAll { $0 === pane }
        parent.remove(pane.view)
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
        if followedID == pane.id { followedID = nil }
        if focusedID == pane.id { focusedID = ordered.first?.id ?? focusedID }
    }

    /// Frame of `pane` in the tab's coordinates.
    func frame(of pane: SessionViewController) -> NSRect { pane.view.convert(pane.view.bounds, to: root) }

    /// The pane next to `from` in direction `dir`: on that side, overlapping most.
    func neighbour(of from: SessionViewController, _ dir: SplitDirection) -> SessionViewController? {
        let f = frame(of: from)
        var best: (SessionViewController, CGFloat, CGFloat)?
        for p in panes where p !== from {
            let g = frame(of: p)
            let distance: CGFloat, overlap: CGFloat
            switch dir {
            case .right: distance = g.minX - f.maxX; overlap = min(f.maxY, g.maxY) - max(f.minY, g.minY)
            case .left: distance = f.minX - g.maxX; overlap = min(f.maxY, g.maxY) - max(f.minY, g.minY)
            case .down: distance = g.minY - f.maxY; overlap = min(f.maxX, g.maxX) - max(f.minX, g.minX)
            case .up: distance = f.minY - g.maxY; overlap = min(f.maxX, g.maxX) - max(f.minX, g.minX)
            }
            guard distance > -2, overlap > 0 else { continue }
            if best == nil || distance < best!.1 - 1 || (abs(distance - best!.1) <= 1 && overlap > best!.2) {
                best = (p, distance, overlap)
            }
        }
        return best?.0
    }

    /// Moves the nearest divider on `dir`'s axis next to `pane` by `amount` points in `dir`.
    func resize(_ pane: SessionViewController, _ dir: SplitDirection, by amount: CGFloat) {
        let sideBySide = dir == .left || dir == .right
        let sign: CGFloat = dir == .right || dir == .down ? 1 : -1
        var child: NSView = pane.view
        while let s = child.superview as? PaneSplitView {
            if s.vertical == sideBySide, s.children.count > 1, let i = s.children.firstIndex(of: child) {
                // The divider after this branch if there is one, else the one before it.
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

