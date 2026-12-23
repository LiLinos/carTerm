import AppKit

/// A panel looked at in focus mode (technical-design.md §13 聚焦模式里的面板): it lies over the
/// terminal, which keeps every column and row, at the side where the panel stands otherwise.
/// Below the title row, so the tab strip and the traffic lights stay where they are.
@MainActor
final class PeekPanel: NSView {
    enum Side { case left, right, bottom }
    private(set) var side = Side.left
    private(set) var content: NSView?
    /// The edge towards the terminal was dragged by so many points (positive: larger).
    var onDrag: ((CGFloat) -> Void)?

    private let line = SolidView()
    private let shade = EdgeShade()
    private let grip = PeekGrip()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        line.color = { $0.separator }
        for v in [shade, line, grip] as [NSView] { addSubview(v) }
        grip.onDrag = { [weak self] d in self?.onDrag?(d) }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(_ v: NSView, side: Side) {
        self.side = side
        content = v
        v.translatesAutoresizingMaskIntoConstraints = true
        v.isHidden = false
        addSubview(v, positioned: .below, relativeTo: shade)
        shade.side = side
        grip.side = side
        isHidden = false
        needsLayout = true
    }

    /// The panel's view, taken out to go back to its place.
    func clear() -> NSView? {
        isLeaving = false
        layer?.removeAnimation(forKey: "slide")
        let v = content
        content = nil
        isHidden = true
        v?.isHidden = true
        v?.removeFromSuperview()
        return v
    }

    // MARK: In from its side and out again

    /// On its way out: a picture, the mouse goes through.
    private(set) var isLeaving = false
    private var leavings = 0
    private var path: String { side == .bottom ? "transform.translation.y" : "transform.translation.x" }
    /// Out of the window with its shade.
    private var away: CGFloat {
        let more = EdgeShade.depth + 1
        return switch side {
        case .left: -bounds.width - more
        case .right: bounds.width + more
        case .bottom: -bounds.height - more
        }
    }
    /// How far from its place it is seen now.
    var offset: CGFloat { layer?.animation(forKey: "slide") == nil ? 0 : layer?.presentation()?.value(forKeyPath: path) as? CGFloat ?? 0 }

    /// `from`: where it was when it turned round on its way out.
    func slideIn(from: CGFloat?) {
        guard !Motion.isReduced, let layer else { return }
        let a = CABasicAnimation(keyPath: path)
        (a.fromValue, a.toValue, a.duration, a.timingFunction) = (from ?? away, 0, Motion.slide, Motion.arriving)
        layer.add(a, forKey: "slide")
    }

    /// `done`: it is out, unless something else has happened to it meanwhile.
    func slideOut(then done: @escaping @MainActor () -> Void) {
        guard !Motion.isReduced, let layer, window != nil else { done(); return }
        let a = CABasicAnimation(keyPath: path)
        (a.fromValue, a.toValue, a.duration) = (offset, away, Motion.leave)
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        (a.fillMode, a.isRemovedOnCompletion) = (.forwards, false)
        isLeaving = true
        leavings += 1
        let n = leavings
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { if let self, self.isLeaving, self.leavings == n { done() } }
        }
        layer.add(a, forKey: "slide")
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, d = SeparatorLine.hairline(window), s = EdgeShade.depth
        content?.frame = bounds
        // The line, and the shade it casts on the terminal, are outside: the panel keeps its size.
        switch side {
        case .left:
            line.frame = NSRect(x: w, y: 0, width: d, height: h)
            shade.frame = NSRect(x: w + d, y: 0, width: s, height: h)
            grip.frame = NSRect(x: w - 3, y: 0, width: 6 + d, height: h)
        case .right:
            line.frame = NSRect(x: -d, y: 0, width: d, height: h)
            shade.frame = NSRect(x: -d - s, y: 0, width: s, height: h)
            grip.frame = NSRect(x: -d - 3, y: 0, width: 6 + d, height: h)
        case .bottom:
            line.frame = NSRect(x: 0, y: h, width: w, height: d)
            shade.frame = NSRect(x: 0, y: h + d, width: w, height: s)
            grip.frame = NSRect(x: 0, y: h - 3, width: w, height: 6 + d)
        }
    }

    /// The grip reaches over the edge; the rest outside belongs to the terminal.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !isLeaving else { return nil }
        let p = convert(point, from: superview)
        if grip.frame.contains(p) { return grip }
        return bounds.contains(p) ? super.hitTest(point) : nil
    }
}

/// Darkens the terminal next to the panel's edge: that lies above it.
@MainActor
private final class EdgeShade: NSView {
    static let depth: CGFloat = 14
    var side = PeekPanel.Side.left { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CAGradientLayer()
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let g = layer as? CAGradientLayer else { return }
        g.colors = [NSColor.black.withAlphaComponent(Palette.current.isDark ? 0.5 : 0.14).cgColor, NSColor.clear.cgColor]
        (g.startPoint, g.endPoint) = switch side {
        case .left: (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        case .right: (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5))
        case .bottom: (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class PeekGrip: NSView {
    var side = PeekPanel.Side.left { didSet { window?.invalidateCursorRects(for: self) } }
    var onDrag: ((CGFloat) -> Void)?
    private var last: CGFloat = 0

    private func position(_ e: NSEvent) -> CGFloat {
        switch side {
        case .left: e.locationInWindow.x
        case .right: -e.locationInWindow.x
        case .bottom: e.locationInWindow.y
        }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: side == .bottom ? .resizeUpDown : .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { last = position(event) }
    override func mouseDragged(with event: NSEvent) {
        let p = position(event)
        onDrag?(p - last)
        last = p
    }
}
