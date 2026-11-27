import AppKit
import SessionCore

/// The inside of a tmux window's tab (technical-design.md §15.10): the panes' views, placed
/// by tmux's layout, and the lines between them. Coordinates run from the top left, like
/// tmux's cells.
@MainActor
final class TmuxPaneArea: NSView {
    override var isFlipped: Bool { true }

    /// A line was dragged a whole number of cells (positive: right or down); `pane` is the
    /// pane before the line, whose edge it is.
    var onDrag: ((_ pane: Int, _ vertical: Bool, _ cells: Int) -> Void)?
    /// Called on every layout pass: the owner places the panes.
    var onLayout: (() -> Void)?

    private var lines: [TmuxDividerView] = []
    private var paletteObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard paletteObserver == nil, window != nil else { return }
        // The lines are drawn in a theme colour.
        paletteObserver = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lines.forEach { $0.needsDisplay = true } }
        }
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    /// Shows these lines. Views are reused in order — a line being dragged must stay in the
    /// window, or the drag loses its mouse events (§13 标签页拖动排序).
    func setDividers(_ list: [TmuxLayout.Divider], cell: NSSize) {
        while lines.count > list.count { lines.removeLast().removeFromSuperview() }
        while lines.count < list.count {
            let v = TmuxDividerView()
            v.onDrag = { [weak self] pane, vertical, cells in self?.onDrag?(pane, vertical, cells) }
            addSubview(v)
            lines.append(v)
        }
        for (v, d) in zip(lines, list) {
            v.pane = d.pane
            v.vertical = d.vertical
            v.cell = d.vertical ? cell.width : cell.height
            // Wider than the line it draws, to be easy to grab.
            let f = NSRect(x: d.frame.x, y: d.frame.y, width: d.frame.width, height: d.frame.height)
            v.frame = d.vertical ? f.insetBy(dx: -TmuxDividerView.grab, dy: 0) : f.insetBy(dx: 0, dy: -TmuxDividerView.grab)
            v.needsDisplay = true
            v.window?.invalidateCursorRects(for: v)
        }
        // The panes' views are added below everything, so the lines stay on top.
    }

    #if DEBUG
    var dividerFramesForTests: [NSRect] { lines.map { $0.frame } }
    var dividersForTests: [TmuxDividerView] { lines }
    #endif
}

/// The line between two panes; dragging it asks tmux to move the border, a cell at a time.
@MainActor
final class TmuxDividerView: NSView {
    static let grab: CGFloat = 3

    var pane = 0
    var vertical = true
    /// Points per cell along the drag.
    var cell: CGFloat = 8
    var onDrag: ((_ pane: Int, _ vertical: Bool, _ cells: Int) -> Void)?
    /// Where the pointer was when the last whole cell was sent.
    private var anchor: CGFloat = 0

    override var isFlipped: Bool { true }

    /// Panes share one background, so the usual separator (a shade of that background) leaves
    /// them running into each other (the author: no telling where one pane ends). The theme's
    /// second accent — magenta in carTerm's themes — softened towards the background.
    static var color: NSColor {
        let p = Palette.current
        return p.terminalBackground.blended(withFraction: 0.7, of: p.accent2) ?? p.accent2
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.color.setFill()
        let line = vertical ? bounds.insetBy(dx: Self.grab, dy: 0) : bounds.insetBy(dx: 0, dy: Self.grab)
        line.fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        anchor = position(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard cell > 1 else { return }
        let cells = Int((position(event) - anchor) / cell)      // toward zero
        guard cells != 0 else { return }
        anchor += CGFloat(cells) * cell
        onDrag?(pane, vertical, cells)
    }

    /// Along the drag, in the window: the view itself moves as tmux answers.
    private func position(_ e: NSEvent) -> CGFloat {
        vertical ? e.locationInWindow.x : -e.locationInWindow.y
    }
}
