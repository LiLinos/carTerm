import AppKit

/// Where a terminal's view is in its history, and a way to go elsewhere (technical-design.md
/// §13 滚动条). It lies over the space beside the text, while the view moves or the mouse
/// rests there; always, where the system is set to show scroll bars always.
@MainActor
final class TerminalScrollBar: NSView {
    /// The strip the mouse finds it in.
    static let width: CGFloat = 12
    private static let thin: CGFloat = 5, thick: CGFloat = 8, shortest: CGFloat = 28, end: CGFloat = 3

    /// The row to show first.
    var onScroll: ((Int) -> Void)?
    /// The terminal's own colours, where it has some (§18.2).
    var palette: Palette? { didSet { place() } }

    private var at = (total: 0, offset: 0, length: 0)
    private let knob = CALayer()
    private(set) var isShown = false
    private var isHovered = false
    /// Where the knob is held, from its top.
    private var grabbed: CGFloat?
    private var pending: DispatchWorkItem?
    private var styleObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
        layer?.addSublayer(knob)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        styleObserver = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideSoon() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func layout() { super.layout(); place() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); place() }
    override func viewDidHide() {
        super.viewDidHide()
        isHovered = false
        if !isAlways { show(false, now: true) }
    }

    /// Over the right edge of `terminal`, a view beside it in `view`.
    func install(in view: NSView, over terminal: NSView) {
        view.addSubview(self, positioned: .above, relativeTo: terminal)
        NSLayoutConstraint.activate([
            trailingAnchor.constraint(equalTo: terminal.trailingAnchor),
            topAnchor.constraint(equalTo: terminal.topAnchor),
            bottomAnchor.constraint(equalTo: terminal.bottomAnchor),
        ])
    }

    private var hasHistory: Bool { at.length > 0 && at.total > at.length }
    private var isAlways: Bool { NSScroller.preferredScrollerStyle == .legacy }

    /// The rows there are, the first one shown and how many are.
    func update(total: Int, offset: Int, length: Int) {
        let old = at
        at = (total, offset, length)
        guard hasHistory else { show(false, now: true); return }
        // Output that goes on at the end is no scrolling.
        let atEnd = offset + length >= total, wasAtEnd = old.offset + old.length >= old.total
        if isAlways { show(true) } else if offset != old.offset, !(atEnd && wasAtEnd) { show(true); hideSoon() }
        if isShown, grabbed == nil { place() }
    }

    // MARK: Coming and going

    private func show(_ on: Bool, now: Bool = false) {
        guard on != isShown else { return }
        isShown = on
        if !on { pending?.cancel() }
        place()
        let alpha: CGFloat = on ? 1 : 0
        if now || Motion.isReduced { alphaValue = alpha; return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = on ? 0.08 : 0.25
            animator().alphaValue = alpha
        }
    }

    private func later(_ seconds: Double, _ what: @escaping (TerminalScrollBar) -> Void) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self { what(self) } } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func hideSoon() {
        if isAlways { show(hasHistory); return }
        later(1) { me in if !me.isHovered, me.grabbed == nil { me.show(false) } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        guard hasHistory else { return }
        // On its way to somewhere else it brings nothing up.
        if isShown { place(); pending?.cancel() } else { later(0.15) { me in if me.isHovered { me.show(true) } } }
        NSCursor.arrow.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        place()
        hideSoon()
    }

    /// Not there, the terminal has the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { isShown && hasHistory ? super.hitTest(point) : nil }

    // MARK: The knob

    /// Where the knob goes from and to: not into the window's round corner.
    private var track: CGFloat {
        var foot = Self.end
        if let w = window, !w.styleMask.contains(.fullScreen), let content = w.contentView {
            let r = convert(bounds, to: content), below = content.isFlipped ? content.bounds.maxY - r.maxY : r.minY
            if below < 16, content.bounds.maxX - r.maxX < 16 { foot = 16 - below }
        }
        return max(0, bounds.height - Self.end - max(foot, Self.end))
    }

    private var knobFrame: NSRect {
        let track = track, wide = isHovered || grabbed != nil ? Self.thick : Self.thin
        let h = min(track, max(Self.shortest, track * CGFloat(at.length) / CGFloat(max(at.total, 1))))
        let y = Self.end + (track - h) * CGFloat(at.offset) / CGFloat(max(1, at.total - at.length))
        return NSRect(x: bounds.width - wide - 2, y: y, width: wide, height: h)
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hasHistory {
            knob.frame = knobFrame
            knob.cornerRadius = knob.frame.width / 2
        }
        knob.backgroundColor = (palette ?? Palette.current).text.withAlphaComponent(isHovered || grabbed != nil ? 0.5 : 0.35).cgColor
        CATransaction.commit()
    }

    /// Beside the knob: it comes to the mouse.
    override func mouseDown(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y, k = knobFrame
        grabbed = k.minY <= y && y <= k.maxY ? y - k.minY : k.height / 2
        mouseDragged(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grabbed, hasHistory else { return }
        let way = track - knobFrame.height
        let part = way > 0 ? (convert(event.locationInWindow, from: nil).y - grabbed - Self.end) / way : 0
        let row = Int((min(max(part, 0), 1) * CGFloat(at.total - at.length)).rounded())
        guard row != at.offset else { return }
        at.offset = row
        place()
        onScroll?(row)
    }

    override func mouseUp(with event: NSEvent) {
        grabbed = nil
        place()
        hideSoon()
    }

    #if DEBUG
    var knobForTests: NSRect { convert(knobFrame, to: nil) }
    #endif
}
