import AppKit
import TerminalEngine

/// Compact in-window tab strip above the terminal. Click selects, middle-click or × closes,
/// drag reorders, "+" opens a tab for the current host (or the new-session page). Tabs that
/// do not fit are scrolled to; the selected one is always in view.
@MainActor
final class TabBarView: SolidView {
    struct Item: Equatable {
        var id: UUID
        var title: String
        var subtitle: String
        /// Connection indicator: nil = none, true = connected, false = disconnected.
        var connected: Bool?
        /// The mark of its machine (§13 主机记号); where this Mac uses the services of several, of
        /// the one that keeps the tab (§23.14).
        var mark: HostMark? = nil
        /// Its machine's name, written before the title where the mark does not say it.
        var machine: String? = nil
        /// The machine that keeps it is away: grey until it is back.
        var away = false
        /// Host colour tag: top strip and a tint.
        var color: NSColor? = nil
        /// Background bell / notification (§5.9).
        var attention = false
        var progress: TerminalProgress? = nil
        /// What the program says it is doing (OSC 7501, §5.9).
        var status: ProgramReport? = nil
        /// All of it in one line.
        var name: String { [machine ?? "", title].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onNew: (() -> Void)?
    var onMove: ((UUID, Int) -> Void)?
    /// A double click on the tab in front: its name is to be edited, with `edit`. When that is
    /// over: the name (nil: given up), and whether Return or Esc ended it.
    var onEdit: ((UUID) -> Void)?
    var onEdited: ((UUID, String?, Bool) -> Void)?
    var onMenu: ((UUID) -> NSMenu?)?
    /// The machine that the mark of the tab in front stands for.
    var onMark: ((UUID) -> NSMenu?)?
    /// A tab dragged out of this strip (window coordinates): over another group's strip or
    /// a terminal (§13 分屏与标签组); nil when it comes back into this strip.
    var onDragOutside: ((UUID, NSPoint?) -> Void)?
    /// Released outside this strip.
    var onDropOutside: ((UUID, NSPoint) -> Void)?

    private(set) var items: [Item] = []
    /// Room for the traffic lights when the strip is leftmost in the title row.
    var leadingInset: CGFloat = 0 { didSet { needsLayout = true } }
    /// Room for the panels' buttons in the window's upper right corner.
    var trailingInset: CGFloat = 0 { didSet { if trailingInset != oldValue { needsLayout = true } } }
    private(set) var selected: UUID?
    private var tabViews: [TabView] = []
    private let plus: NSButton
    /// The tabs, side by side, and the part of the strip they are seen through.
    private let row = NSView()
    private let clip = NSView()
    /// How far the row has gone to the left under the clip.
    private var scroll: CGFloat = 0
    /// Bring the selected tab into view at the next layout: smoothly when it was selected
    /// just now, at once when the strip changed its size or its tabs.
    private var reveal: (due: Bool, animated: Bool) = (true, false)
    private var laidOut: (room: CGFloat, count: Int) = (0, 0)
    /// How many tabs are out of sight at either end; a click lists them.
    private let before = TabOverflowMark(), after = TabOverflowMark()

    override init(frame: NSRect) {
        plus = PanelHeader.iconButton("plus", L("在这里的末尾新建标签页（与当前标签页同一台机器）；右键选择机器"), target: nil, action: nil)
        super.init(frame: frame)
        color = { $0.chrome }
        plus.target = self
        plus.action = #selector(newTab)
        // Right-click: the device menu, filled when it opens (§13 标签栏的“+”).
        let menu = NSMenu()
        menu.delegate = self
        plus.menu = menu

        // Tabs are laid out by frame in layout(): width constraints tied to the bar's width
        // pulled the whole centre column down to its minimum (and capped window zoom).
        // Placed by frame in layout(): the size constraints it was built with go, or they
        // contradict whatever frame the button has before the first layout.
        plus.removeConstraints(plus.constraints)
        plus.frame.size = NSSize(width: 22, height: 20)
        plus.translatesAutoresizingMaskIntoConstraints = true
        clip.wantsLayer = true
        clip.clipsToBounds = true
        clip.addSubview(row)
        addSubview(clip)
        for m in [before, after] {
            m.isHidden = true
            m.onClick = { [weak self] m in self?.listHidden(m) }
            addSubview(m)
        }
        addSubview(plus)
        let bottom = SeparatorLine(vertical: false)
        bottom.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottom)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: PanelHeader.height),
            bottom.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func update(items new: [Item], selected sel: UUID?) {
        if sel != selected {
            reveal = (true, true)
            needsLayout = true
        }
        selected = sel
        // Against the views' order: after a drop they are already in the new order.
        if new.map(\.id) != tabViews.map(\.id) {
            tabViews.forEach { $0.endEditing(keeping: false, byKey: true); $0.removeFromSuperview() }
            tabViews = new.map { item in
                let v = TabView(id: item.id)
                v.onSelect = { [weak self] id in self?.onSelect?(id) }
                v.onClose = { [weak self] id in self?.onClose?(id) }
                v.onEdit = { [weak self] id in self?.onEdit?(id) }
                v.onEdited = { [weak self] id, name, byKey in self?.onEdited?(id, name, byKey) }
                v.onMenu = { [weak self] id in self?.onMenu?(id) }
                v.onMark = { [weak self] id in self?.onMark?(id) }
                v.onDrag = { [weak self] id, dx, p in self?.drag(id, by: dx, at: p) }
                v.onDragEnded = { [weak self] id, p in self?.dragEnded(id, at: p) }
                row.addSubview(v)
                return v
            }
            needsLayout = true
        }
        items = new
        for (v, item) in zip(tabViews, new) { v.configure(item, selected: item.id == sel) }
        if !reveal.due, laidOut.count == new.count { markEnds() }
    }

    /// The tab's name is typed in its place.
    func edit(_ id: UUID, _ name: String) {
        layoutSubtreeIfNeeded()
        tabViews.first { $0.id == id }?.edit(name)
    }

    /// A tab being dragged: it follows the mouse, the others make room (§13 标签页). `offset`
    /// is the mouse's way, `scroll` where the row was when the drag began.
    private var dragging: (id: UUID, offset: CGFloat, scroll: CGFloat)?

    /// The status line, at the right end (§13 窗口顶上一行).
    var status: StatusBarView? {
        didSet {
            guard status !== oldValue else { return }
            if let oldValue, oldValue.superview === self { oldValue.removeFromSuperview() }
            reserved = 0
            if let status {
                status.translatesAutoresizingMaskIntoConstraints = true
                addSubview(status)
                status.onContentChange = { [weak self] in self?.needsLayout = true }
            }
            needsLayout = true
        }
    }
    /// What the tabs leave to it: in steps, so that they do not move with every digit.
    private var reserved: CGFloat = 0
    private static let step: CGFloat = 48
    /// Tabs make room for it down to this width, and to the second for what is going on now
    /// (a transfer, work in the background), no further.
    private static let comfortableTab: CGFloat = 150, tightTab: CGFloat = 110

    /// The workspace's name, at the left end (§13 工作区).
    var workspace: WorkspaceButton? {
        didSet {
            guard workspace !== oldValue else { return }
            if let oldValue, oldValue.superview === self { oldValue.removeFromSuperview() }
            if let workspace {
                addSubview(workspace)
                workspace.onWidthChange = { [weak self] in self?.needsLayout = true }
            }
            needsLayout = true
        }
    }
    /// Where the tabs begin: after the window's corner and the name.
    private var start: CGFloat { workspace == nil ? leadingInset : workspaceFrame.maxX + 6 }
    private var workspaceFrame: NSRect {
        let x = leadingInset + (leadingInset == 0 ? 4 : 0), most = max(60, (bounds.width - leadingInset - trailingInset) * 0.3)
        return NSRect(x: x, y: ((bounds.height - WorkspaceButton.height) / 2).rounded(), width: min(workspace?.wantedWidth ?? 0, most), height: WorkspaceButton.height)
    }

    private func placeStatus(y: CGFloat, height: CGFloat) {
        guard let status else { return }
        let all = max(0, bounds.width - start - trailingInset - 30), n = CGFloat(tabViews.count)
        let easy = max(0, all - n * Self.comfortableTab), tight = max(0, all - n * Self.tightTab)
        let width = status.fit(easy, tight: tight)
        // A notice lies over the tabs for its moment; they stay where they are.
        if !status.hasNotice {
            if width > reserved || reserved - width > 2 * Self.step { reserved = (width / Self.step).rounded(.up) * Self.step }
            reserved = max(width, min(reserved, width > easy ? tight : easy))
        }
        let w = min(width, all)
        status.frame = NSRect(x: bounds.width - trailingInset - w, y: y, width: w, height: height)
    }

    /// Room for tabs: all but the window's corners, the "+" button and the status line.
    private var room: CGFloat { max(0, bounds.width - start - trailingInset - 30 - reserved) }

    /// Below this a title is a few letters: more tabs than that make the row longer.
    private static let minTab: CGFloat = 100

    private var tabWidth: CGFloat {
        floor(min(220, max(Self.minTab, room / CGFloat(max(tabViews.count, 1)))))
    }

    private var rowWidth: CGFloat { CGFloat(tabViews.count) * tabWidth }

    /// How far the dragged tab is from its place in the row.
    private var dragOffset: CGFloat { dragging.map { $0.offset + scroll - $0.scroll } ?? 0 }

    /// Where a dragged tab would land: the slot under its centre.
    private func dropIndex(for id: UUID) -> Int? {
        guard let from = tabViews.firstIndex(where: { $0.id == id }) else { return nil }
        let w = tabWidth
        let centre = CGFloat(from) * w + dragOffset + w / 2
        return max(0, min(tabViews.count - 1, Int(floor(centre / w))))
    }

    /// The slot for a tab let go here, coming from another strip: the seam next to the mouse.
    func slot(at windowPoint: NSPoint) -> Int {
        max(0, min(tabViews.count, Int((row.convert(windowPoint, from: nil).x / tabWidth).rounded())))
    }

    /// Equal-width tabs (100…220 pt) like a browser strip, then the "+" button. While a tab
    /// is dragged it sits under the mouse and the others take the remaining slots.
    override func layout() {
        super.layout()
        // A drag whose mouse-up never arrived (the system took the drag) must not leave a
        // tab offset over its neighbours.
        var held = NSEvent.pressedMouseButtons & 1 != 0
        #if DEBUG
        held = held || Self.buttonHeldForTests
        #endif
        if dragging != nil, !held {
            endDrag()
            outside = false
            tabViews.forEach { $0.alphaValue = 1; $0.layer?.zPosition = 0 }
        }
        let line = SeparatorLine.hairline(window)   // the bottom separator
        let h = bounds.height - line
        workspace?.frame = workspaceFrame
        placeStatus(y: line, height: h)
        let w = tabWidth
        clip.frame = NSRect(x: start, y: line, width: min(room, rowWidth), height: h)
        row.setFrameSize(NSSize(width: rowWidth, height: h))
        var order = tabViews
        if let d = dragging, let from = order.firstIndex(where: { $0.id == d.id }), let to = dropIndex(for: d.id) {
            let v = order.remove(at: from)
            order.insert(v, at: to)
        }
        for (i, v) in order.enumerated() {
            if let d = dragging, v.id == d.id {
                let from = CGFloat(tabViews.firstIndex { $0.id == d.id } ?? i)
                v.frame = NSRect(x: min(max(from * w + dragOffset, 0), rowWidth - w), y: 0, width: w, height: h)
                continue
            }
            let target = NSRect(x: CGFloat(i) * w, y: 0, width: w, height: h)
            if dragging != nil, v.frame != target {
                NSAnimationContext.runAnimationGroup { c in c.duration = 0.12; v.animator().frame = target }
            } else {
                v.frame = target
            }
        }
        if laidOut != (room, tabViews.count) {
            laidOut = (room, tabViews.count)
            reveal = (true, false)
        }
        var x = scroll
        if reveal.due, dragging == nil, let i = tabViews.firstIndex(where: { $0.id == selected }) {
            // Clear of the marks at the ends.
            let peek = max(0, min(TabOverflowMark.width + Self.fade, (clip.frame.width - w) / 2)), left = CGFloat(i) * w
            x = min(max(x, left + w + peek - clip.frame.width), left - peek)
        }
        setScroll(x, animated: reveal.due && reveal.animated)
        reveal = (false, false)
        before.frame = NSRect(x: clip.frame.minX, y: line, width: TabOverflowMark.width, height: h)
        after.frame = NSRect(x: clip.frame.maxX - TabOverflowMark.width, y: line, width: TabOverflowMark.width, height: h)
        plus.frame = NSRect(x: clip.frame.maxX + 4, y: (bounds.height - 20) / 2, width: 22, height: 20)
    }

    // MARK: Scrolling

    private func setScroll(_ wanted: CGFloat, animated: Bool = false) {
        let x = min(max(wanted.rounded(), 0), max(0, rowWidth - clip.frame.width))
        let from = scroll
        scroll = x
        let goal = NSPoint(x: -x, y: 0)
        // Only what is seen on the way is shown: a tab takes its area out of the title bar's
        // drag region, also where it is cut off, which may be over another panel's header.
        let width = clip.frame.width
        func show(_ range: ClosedRange<CGFloat>) {
            for v in tabViews { v.isHidden = v.frame.maxX <= range.lowerBound || v.frame.minX >= range.upperBound }
        }
        markEnds()
        guard animated, x != from, window?.isVisible == true else {
            if row.frame.origin != goal { row.setFrameOrigin(goal) }
            show(x...x + width)
            return
        }
        show(min(from, x)...max(from, x) + width)
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.15
            row.animator().setFrameOrigin(goal)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.scroll == x else { return }
                self.setScroll(x)
            }
        })
    }

    /// Where the row goes on beyond an end, its tabs fade out over this much, next to the mark.
    private static let fade: CGFloat = 16

    /// The tabs mostly under or beyond the mark at one end.
    private func hiddenTabs(_ mark: TabOverflowMark) -> [Item] {
        let w = tabWidth, from = scroll + TabOverflowMark.width, to = scroll + clip.frame.width - TabOverflowMark.width
        return items.enumerated().filter { i, _ in
            let mid = (CGFloat(i) + 0.5) * w
            return mark === before ? mid < from : mid > to
        }.map(\.element)
    }

    private func markEnds() {
        let more = rowWidth - clip.frame.width
        let left = scroll > 0, right = scroll < more
        for (m, shown) in [(before, left), (after, right)] {
            m.isHidden = !shown
            if shown { m.set(hiddenTabs(m), leading: m === before) }
        }
        guard left || right else { clip.layer?.mask = nil; return }
        let mask = clip.layer?.mask as? CAGradientLayer ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        let solid = NSColor.black.cgColor, none = NSColor.clear.cgColor
        mask.colors = [left ? none : solid, left ? none : solid, solid, solid, right ? none : solid, right ? none : solid]
        let gone = min(TabOverflowMark.width / clip.frame.width, 0.45), edge = min((TabOverflowMark.width + Self.fade) / clip.frame.width, 0.5)
        mask.locations = [0, gone, edge, 1 - edge, 1 - gone, 1].map { NSNumber(value: Double($0)) }
        mask.frame = clip.bounds
        clip.layer?.mask = mask
        CATransaction.commit()
    }

    private func listHidden(_ mark: TabOverflowMark) {
        let menu = NSMenu()
        for item in hiddenTabs(mark) {
            let i = NSMenuItem(title: item.name, action: #selector(pickHidden(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = item.id
            i.toolTip = item.status?.line ?? item.subtitle
            i.state = item.id == selected ? .on : .off
            menu.addItem(i)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: mark.frame.minX, y: 0), in: self)
    }

    @objc private func pickHidden(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { onSelect?(id) }
    }

    /// The wheel, or two fingers up and down, goes along a strip that does not fit. (Two
    /// fingers to the side change the tab, §13, which brings it into view.)
    override func scrollWheel(with event: NSEvent) {
        guard rowWidth > clip.frame.width, dragging == nil else { super.scrollWheel(with: event); return }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        setScroll(scroll - (abs(dy) > abs(dx) ? dy : dx) * (event.hasPreciseScrollingDeltas ? 1 : 12))
    }

    /// A tab held at an edge the row goes on beyond: the row moves on under it.
    private var edgeTimer: Timer?

    private func scrollAtEdge(_ windowPoint: NSPoint) {
        let x = clip.convert(windowPoint, from: nil).x
        // The nearer to the end, the faster.
        let zone = TabOverflowMark.width, left = zone - x, right = x - (clip.bounds.width - zone)
        let step: CGFloat = outside ? 0 : left > 0 ? -min(12, 2 + left / 3) : right > 0 ? min(12, 2 + right / 3) : 0
        edgeTimer?.invalidate()
        edgeTimer = nil
        guard step != 0, rowWidth > clip.frame.width else { return }
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dragging != nil else { return }
                self.setScroll(self.scroll + step)
                self.needsLayout = true
            }
        }
        RunLoop.main.add(t, forMode: .common)
        edgeTimer = t
    }

    private func endDrag() {
        dragging = nil
        edgeTimer?.invalidate()
        edgeTimer = nil
    }

    override func paletteChanged() {
        super.paletteChanged()
        plus.contentTintColor = Palette.current.secondaryText
        for (v, item) in zip(tabViews, items) { v.configure(item, selected: item.id == selected) }
        markEnds()
    }

    /// The window came to the front or left it.
    func frontChanged() { for v in tabViews { v.refresh() } }

    @objc private func newTab() { onNew?() }

    /// Fills the "+" button's right-click menu (hosts to open a new tab on).
    var onNewMenu: ((NSMenu) -> Void)?

    #if DEBUG
    var tabWidthForTests: CGFloat { tabWidth }
    var tooltipsForTests: [String] { tabViews.map { $0.toolTip ?? "" } }
    /// The field a tab's name is being typed in.
    var editorForTests: NSTextField? { tabViews.lazy.compactMap(\.editorForTests).first }
    func menuForTests(_ index: Int) -> NSMenu? { onMenu?(tabViews[index].id) }
    var overflowForTests: String { [before, after].filter { !$0.isHidden }.map(\.text).joined(separator: " … ") }
    /// A press, drags and a release inside the strip, through the window as the mouse's would go.
    static var buttonHeldForTests = false
    /// Tab `index` and the part of the strip tabs are seen in, in the strip's coordinates.
    func tabFrameForTests(_ index: Int) -> (tab: NSRect, seen: NSRect, hidden: Bool)? {
        guard tabViews.indices.contains(index) else { return nil }
        return (row.convert(tabViews[index].frame, to: self), clip.frame, tabViews[index].isHidden)
    }
    /// Views inside tabs that would still count as draggable title bar (must be none).
    var movableInsideTabsForTests: [String] {
        var out: [String] = []
        func walk(_ v: NSView) {
            if v.mouseDownCanMoveWindow { out.append(String(describing: type(of: v))) }
            v.subviews.forEach(walk)
        }
        tabViews.forEach(walk)
        return out
    }
    /// Window point at the centre of tab `index`.
    static var menuForTests: NSMenu?
    func markCentreForTests(_ index: Int) -> NSPoint? {
        guard tabViews.indices.contains(index) else { return nil }
        return tabViews[index].markCentreForTests
    }
    func tabCentreForTests(_ index: Int) -> NSPoint? {
        guard tabViews.indices.contains(index) else { return nil }
        let v = tabViews[index]
        return v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
    }
    #endif

    /// The strip's empty area is title bar: drag the window, double-click to zoom.
    override func mouseDown(with event: NSEvent) { TitleBarBehavior.mouseDown(event, in: window) }

    /// Beyond this strip by more than this (above/below; any distance sideways): the tab is
    /// over another group's strip or a terminal, not being reordered.
    private static let outsideMargin: CGFloat = 10
    private var outside = false

    private func isOutside(_ windowPoint: NSPoint) -> Bool {
        let p = convert(windowPoint, from: nil)
        return p.y < -Self.outsideMargin || p.y > bounds.height + Self.outsideMargin || p.x < 0 || p.x > bounds.width
    }

    private func drag(_ id: UUID, by dx: CGFloat, at windowPoint: NSPoint) {
        if dragging == nil, let v = tabViews.first(where: { $0.id == id }) {
            // Draw the dragged tab above its neighbours. Not by re-adding the view: a view
            // taken out of the window mid-drag gets no further mouse events (real-mouse test,
            // 2026-11-25: one drag event, then nothing, not even the mouse-up).
            v.layer?.zPosition = 1
        }
        let out = isOutside(windowPoint)
        if out || outside { onDragOutside?(id, out ? windowPoint : nil) }
        outside = out
        tabViews.first { $0.id == id }?.alphaValue = out ? 0.45 : 1
        dragging = (id, out ? (dragging?.offset ?? 0) : dx, dragging?.scroll ?? scroll)
        scrollAtEdge(windowPoint)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func dragEnded(_ id: UUID, at windowPoint: NSPoint) {
        guard let d = dragging, d.id == id else { return }
        tabViews.first { $0.id == id }?.alphaValue = 1
        tabViews.first { $0.id == id }?.layer?.zPosition = 0
        if outside {
            outside = false
            endDrag()
            needsLayout = true
            onDropOutside?(id, windowPoint)
            return
        }
        let to = dropIndex(for: id)
        endDrag()
        if let from = tabViews.firstIndex(where: { $0.id == id }), let to, to != from {
            // Reorder the views now so the next layout keeps them where they were dropped.
            let v = tabViews.remove(at: from)
            tabViews.insert(v, at: to)
            onMove?(id, to)
        }
        reveal = (true, true)
        needsLayout = true
    }
}

/// One tab: status dot, title, close button (shown on hover or when selected).
@MainActor
/// An NSControl, not a plain NSView: in the title row the window's drag region leaves out
/// only controls (AppKit's `_opaqueRectForWindowMoveWhenInTitlebar` is the bounds for an
/// NSControl and empty for an NSView, whatever `mouseDownCanMoveWindow` says). As a plain
/// view the tab let the system move the window on any drag (author, reproduced 2026-11-25
/// with real mouse events: the window moved 329 pt, the tab order stayed).
private final class TabView: NSControl {
    let id: UUID
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onEdit: ((UUID) -> Void)?
    var onEdited: ((UUID, String?, Bool) -> Void)?
    var onMenu: ((UUID) -> NSMenu?)?
    /// The machine that the mark of the tab in front stands for.
    var onMark: ((UUID) -> NSMenu?)?
    /// Horizontal distance from where the drag started, and the mouse (window coordinates).
    var onDrag: ((UUID, CGFloat, NSPoint) -> Void)?
    var onDragEnded: ((UUID, NSPoint) -> Void)?
    private var dragged = false

    private let mark = HostMarkView()
    private let badge = TabBadge()
    /// Drawn by hand, not NSTextField / NSButton: AppKit's controls carry internal subviews
    /// (NSTextFieldSimpleLabel, NSButtonImageView) that count as draggable title bar.
    private let title = TabTitleView()
    private let close = TabCloseMark()
    private let underline = NonMovingView()
    private var isSelected = false
    private var isHovered = false
    private var isAway = false
    private var tagColor: NSColor?
    private var tracking: NSTrackingArea?
    private var dragStart: NSPoint?

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        close.toolTip = L("关闭标签页")
        close.onClick = { [weak self] in self?.closeTapped() }
        underline.wantsLayer = true
        for v in [mark, title, badge, close, underline] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// The title gets the room the marks leave. In a background tab the × takes the badge's
    /// place under the mouse; the tooltip says what the badge does.
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, mid = (h / 2).rounded()
        mark.frame = NSRect(x: 7, y: mid - 9, width: 18, height: 18)
        underline.frame = NSRect(x: 0, y: h - 2, width: w, height: 2)
        close.frame = NSRect(x: w - 24, y: mid - 10, width: 20, height: 20)
        badge.frame = NSRect(x: isSelected ? w - 36 : w - 19, y: mid - 5, width: 10, height: 10)
        var end = close.isHidden ? w - 8 : w - 26
        if badge.isShown { end = min(end, badge.frame.minX - 4) }
        let start: CGFloat = mark.isHidden ? 12 : 27
        title.frame = NSRect(x: start, y: 0, width: max(0, end - start), height: h)
        if let editor {
            let line = editor.intrinsicContentSize.height
            editor.frame = NSRect(x: start - 4, y: ((h - line) / 2).rounded(), width: max(0, w - start - 2), height: line)
        }
    }

    // MARK: Its name (§13 标签改名)

    private var editor: NSTextField?
    #if DEBUG
    var editorForTests: NSTextField? { editor }
    #endif

    func edit(_ name: String) {
        guard editor == nil else { return }
        let f = NSTextField(string: name)
        f.font = Fonts.ui
        f.isBordered = false
        f.focusRingType = .none
        f.backgroundColor = Palette.current.terminalBackground
        f.textColor = Palette.current.text
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.delegate = self
        addSubview(f)
        editor = f
        refresh()
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(f)
    }

    func endEditing(keeping: Bool, byKey: Bool) {
        guard let f = editor else { return }
        editor = nil
        let name = f.stringValue
        f.delegate = nil
        f.removeFromSuperview()
        refresh()
        onEdited?(id, keeping ? name : nil, byKey)
    }

    func configure(_ item: TabBarView.Item, selected: Bool) {
        isSelected = selected
        tagColor = item.color
        badge.set(attention: item.attention, progress: item.progress, status: item.status)
        (title.machine, title.text) = (item.machine, item.title)
        toolTip = [item.name, item.subtitle, item.status?.line ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        mark.mark = item.mark
        mark.isHidden = item.mark == nil
        mark.isHollow = item.connected == false
        (mark.isAway, isAway) = (item.away, item.away)
        mark.isButton = selected
        needsLayout = true
        refresh()
    }

    func refresh() {
        let p = Palette.current
        var bg = isSelected ? p.terminalBackground : isHovered ? p.hover : p.chrome
        if let tagColor { bg = bg.blended(withFraction: isSelected ? 0.16 : 0.10, of: tagColor) ?? bg }
        layer?.backgroundColor = (tagColor == nil && !isSelected && !isHovered ? .clear : bg).cgColor
        title.color = isSelected ? p.text : isAway ? p.secondaryText.withAlphaComponent(0.55) : p.secondaryText
        let strip: NSColor = tagColor.map { isSelected ? $0 : $0.withAlphaComponent(0.6) } ?? (isSelected ? p.accent(in: window) : .clear)
        underline.layer?.backgroundColor = strip.cgColor
        close.needsDisplay = true
        close.isHidden = !(isSelected || isHovered) || editor != nil
        badge.isHidden = !badge.isShown || (isHovered && !isSelected) || editor != nil
        title.isHidden = editor != nil
        needsLayout = true
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; refresh() }
    override func mouseExited(with event: NSEvent) { isHovered = false; refresh() }

    /// Tabs sit in the title row: a drag on a tab moves the tab, not the window. The
    /// window asks the view under the mouse, so the tab claims its whole area (title, dot,
    /// badge) except the close button: a label there counted as draggable title bar.
    override var mouseDownCanMoveWindow: Bool { false }
    /// A tab of a background window can be clicked and dragged straight away (the first
    /// click would otherwise only bring the window forward).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard bounds.contains(p) else { return nil }
        if !close.isHidden, close.frame.contains(p) { return close }
        if let editor, editor.frame.contains(p) { return editor.hitTest(p) }
        return self
    }

    override func menu(for event: NSEvent) -> NSMenu? { onMenu?(id) }

    /// It was in front before the first of two clicks: they are not on the way to it.
    private var wasSelected = false

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 { wasSelected = isSelected }
        dragStart = event.locationInWindow
        dragged = false
        onSelect?(id)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let dx = event.locationInWindow.x - s.x
        let dy = event.locationInWindow.y - s.y
        if !dragged && hypot(dx, dy) < 4 { return }
        dragged = true
        onDrag?(id, dx, event.locationInWindow)
    }

    #if DEBUG
    var markCentreForTests: NSPoint { mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY), to: nil) }
    #endif
    override func mouseUp(with event: NSEvent) {
        if dragged { onDragEnded?(id, event.locationInWindow) }
        // Of the tab in front only: in another a click there means that tab.
        else if wasSelected, !mark.isHidden, mark.frame.contains(convert(event.locationInWindow, from: nil)) {
            let menu = onMark?(id)
            #if DEBUG
            TabBarView.menuForTests = menu
            defer { TabBarView.menuForTests = nil }
            #endif
            menu?.popUp(positioning: nil, at: NSPoint(x: 4, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
        } else if event.clickCount == 2, wasSelected { onEdit?(id) }
        dragStart = nil
        dragged = false
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { onClose?(id) }
    }

    private func closeTapped() { onClose?(id) }
}

extension TabView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): endEditing(keeping: true, byKey: true)
        case #selector(NSResponder.cancelOperation(_:)): endEditing(keeping: false, byKey: true)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ obj: Notification) { endEditing(keeping: true, byKey: false) }
}

/// "‹ 5" or "5 ›": that many tabs lie beyond this end of the strip. In the colour of the most
/// urgent thing one of them has to say. A control, like the tabs: the title row's drag region
/// leaves it out.
@MainActor
private final class TabOverflowMark: NSControl {
    static let width: CGFloat = 34
    var onClick: ((TabOverflowMark) -> Void)?
    private(set) var text = ""
    private var tint = NSColor.secondaryLabelColor
    private var hovered = false
    private var tracking: NSTrackingArea?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func set(_ hidden: [TabBarView.Item], leading: Bool) {
        let p = Palette.current
        text = leading ? "‹ \(hidden.count)" : "\(hidden.count) ›"
        let states = hidden.compactMap { $0.status?.state }
        tint = states.contains(.blocked) ? p.warn : states.contains(.error) ? p.bad
            : hidden.contains { $0.attention } ? p.accent2 : p.secondaryText
        toolTip = hidden.map(\.name).joined(separator: "\n")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.current
        let attrs: [NSAttributedString.Key: Any] = [.font: Fonts.monoDigits, .foregroundColor: hovered && tint == p.secondaryText ? p.text : tint]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) { onClick?(self) }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }
}

/// A tab's title, drawn (truncated at the tail, vertically centred). `machine`: the name of its
/// machine first, and the rest fainter (§23.14).
@MainActor
private final class TabTitleView: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    var machine: String? { didSet { if machine != oldValue { needsDisplay = true } } }
    var color: NSColor = .labelColor { didSet { needsDisplay = true } }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: Fonts.ui, .foregroundColor: color, .paragraphStyle: para]
        let h = ceil(Fonts.ui.ascender - Fonts.ui.descender + Fonts.ui.leading)
        let r = NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        guard let machine, !machine.isEmpty else {
            (text as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
            return
        }
        let s = NSMutableAttributedString(string: machine, attributes: attrs)
        if !text.isEmpty {
            var rest = attrs
            rest[.foregroundColor] = color.withAlphaComponent(color.alphaComponent * 0.62)
            s.append(NSAttributedString(string: "  " + text, attributes: rest))
        }
        s.draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The × on a tab, drawn; a click (press and release inside) closes the tab.
@MainActor
private final class TabCloseMark: NSView {
    var onClick: (() -> Void)?
    private var pressed = false
    private var hovered = false
    private var tracking: NSTrackingArea?
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.current
        if hovered || pressed {
            p.hover.blended(withFraction: pressed ? 0.25 : 0.1, of: p.text)?.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4).fill()
        }
        guard let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("关闭"))?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) else { return }
        let tinted = NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r)
            (self.hovered ? p.text : p.secondaryText).set()
            r.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: (bounds.width - img.size.width) / 2, y: (bounds.height - img.size.height) / 2,
                               width: img.size.width, height: img.size.height))
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { pressed = true; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside != pressed { pressed = inside; needsDisplay = true }
    }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        needsDisplay = true
        if inside { onClick?() }
    }
}

extension ProgramReport {
    /// The state in a word or two.
    var words: String? {
        switch state {
        case .blocked?:
            switch kind {
            case .permission?: L("等你确认")
            case .question?: L("等你回答")
            case .auth?: L("等你登录验证")
            case nil: L("在等你")
            }
        case .error?: L("出错了")
        case .done?: L("已完成")
        case .working?: L("正在工作")
        case .idle?, nil: nil
        }
    }

    /// What it wants the user to see.
    @MainActor var color: NSColor? {
        switch state {
        case .blocked?: Palette.current.warn
        case .error?: Palette.current.bad
        case .done?: Palette.current.good
        default: nil
        }
    }

    /// For the tab's tooltip: the state, and the program's own words.
    var line: String? {
        guard let what = words else { return nil }
        guard let own = message ?? title else { return what }
        return L("\(what)：\(own.count > 200 ? own.prefix(200) + "…" : own)")
    }
}

/// Activity badge on a tab (§5.9). From the program's own reports: an orange dot while it
/// waits for the user, a red one after an error, a green one when it finished out of sight.
/// Else a progress ring for OSC 9;4 (a spinning arc when indeterminate, red on error), or a
/// dot for a background bell or notification.
@MainActor
private final class TabBadge: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()
    private let dot = CALayer()
    /// It has something to say (it may be hidden all the same, while the × is in its place).
    private(set) var isShown = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [track, ring] {
            l.fillColor = nil
            l.lineWidth = 1.6
            l.lineCap = .round
            layer?.addSublayer(l)
        }
        dot.cornerRadius = 3.5
        layer?.addSublayer(dot)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(ellipseIn: r, transform: nil)
        // Start at 12 o'clock, clockwise.
        var t = CGAffineTransform(translationX: bounds.midX, y: bounds.midY).rotated(by: .pi / 2).scaledBy(x: 1, y: -1)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        let rotated = path.copy(using: &t) ?? path
        for l in [track, ring] { l.frame = bounds; l.path = rotated }
        dot.frame = NSRect(x: bounds.midX - 3.5, y: bounds.midY - 3.5, width: 7, height: 7)
    }

    func set(attention: Bool, progress reported: TerminalProgress?, status: ProgramReport?) {
        let p = Palette.current
        ring.removeAnimation(forKey: "spin")
        var progress = reported == .remove ? nil : reported
        var dotColor: NSColor?
        switch status?.state {
        case .blocked?, .error?: dotColor = status?.color; progress = nil
        case .working?: progress = status?.progress.map { .value($0) } ?? progress ?? .indeterminate
        case .done? where progress == nil: dotColor = status?.color
        default: if attention, progress == nil { dotColor = p.accent2 }
        }
        dot.isHidden = dotColor == nil
        dot.backgroundColor = dotColor?.cgColor
        track.strokeColor = p.secondaryText.withAlphaComponent(0.3).cgColor
        var fraction: CGFloat = 0
        var color = p.accent
        switch progress {
        case nil:
            track.isHidden = true; ring.isHidden = true
        case .value(let v)?:
            fraction = CGFloat(v) / 100
        case .paused(let v)?:
            fraction = CGFloat(v ?? 0) / 100; color = p.secondaryText
        case .error(let v)?:
            fraction = CGFloat(v ?? 100) / 100; color = p.bad
        case .indeterminate?:
            fraction = 0.25
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0; spin.toValue = -2 * CGFloat.pi
            spin.duration = 1; spin.repeatCount = .infinity
            ring.add(spin, forKey: "spin")
        case .remove?:
            track.isHidden = true; ring.isHidden = true
        }
        if progress != nil {
            track.isHidden = false; ring.isHidden = false
            ring.strokeColor = color.cgColor
            ring.strokeEnd = max(0.02, min(1, fraction))
        }
        ring.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        isShown = dotColor != nil || progress != nil
        isHidden = !isShown
        toolTip = status?.line ?? (progress != nil ? L("程序报告了进度") : attention ? L("后台有铃声或通知") : nil)
    }
}


/// Views inside a tab: none may count as draggable title bar. macOS builds the window's drag
/// region from every view's `mouseDownCanMoveWindow` before the click reaches the app, and
/// plain views and labels default to true — so the tab's title text moved the window even
/// though the tab itself said no (author, 2026-11-25).
final class NonMovingView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
}

extension TabBarView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        onNewMenu?(menu)
    }
}

#if DEBUG
extension TabBarView {
    var plusMenuForTests: NSMenu? { plus.menu }
    var plusFrameForTests: NSRect { plus.frame }
}
#endif
