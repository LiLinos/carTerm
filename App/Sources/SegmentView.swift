import AppKit
import SessionCore

/// Over the terminal's text: a band across each line where a command was typed, a line down
/// to the end of what it printed, and at its right end how it went (technical-design.md §4.9
/// 输出分段). Plain layers of one colour, moved and not drawn: no bitmap as large as the
/// terminal, and they go along with it while it scrolls. Takes no mouse.
@MainActor
final class SegmentView: NSView {
    /// In rows of the view.
    struct Segment: Equatable {
        /// nil: the command is further up.
        var command: Int?
        /// Rows the command takes, cut at the terminal's edge.
        var lines = 1
        var end: Int
        /// It goes on below the view.
        var isOpen = false
        var failed = false
        var note = ""
        /// Where the command's text ends, in points from the first cell.
        var textEnd: CGFloat = 0
    }

    @MainActor
    private final class Piece {
        let band = CALayer(), line = CALayer(), foot = CALayer(), note = CATextLayer()
        var all: [CALayer] { [band, line, foot, note] }
    }
    private var pieces: [Piece] = []
    private var segments: [Segment] = []
    /// The row where the next command is typed.
    private var current: Int?
    private let currentBand = CALayer()
    private var cellHeight: CGFloat = 16, top: CGFloat = 0
    /// Where the terminal's text begins.
    static let textLeft: CGFloat = 8
    /// The colours of the terminal below when its profile has its own (§18.2); nil: the app's.
    var palette: Palette? { didSet { place() } }

    static func bandColor(_ p: Palette, failed: Bool) -> NSColor {
        failed ? p.bad.withAlphaComponent(p.isDark ? 0.22 : 0.13) : p.text.withAlphaComponent(p.isDark ? 0.115 : 0.065)
    }

    static func currentColor(_ p: Palette) -> NSColor { p.accent2.withAlphaComponent(p.isDark ? 0.12 : 0.09) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(currentBand)
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: Palette.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ new: [Segment], current: Int? = nil, cellHeight: CGFloat, top: CGFloat) {
        guard new != segments || current != self.current || cellHeight != self.cellHeight || top != self.top else { return }
        (segments, self.current, self.cellHeight, self.top) = (new, current, cellHeight, top)
        place()
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        place()
    }

    @objc private func place() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while pieces.count < segments.count {
            let p = Piece()
            p.all.forEach(layer.addSublayer)
            p.note.font = LineGutterView.font
            p.note.fontSize = LineGutterView.font.pointSize
            p.note.alignmentMode = .right
            pieces.append(p)
        }
        let p = palette ?? Palette.current, w = bounds.width, h = bounds.height
        func y(_ row: Int) -> CGFloat { h - top - CGFloat(row) * cellHeight }          // the row's upper edge
        currentBand.isHidden = current == nil
        if let c = current {
            currentBand.frame = NSRect(x: 0, y: y(c) - cellHeight, width: w, height: cellHeight)
            currentBand.backgroundColor = Self.currentColor(p).cgColor
        }
        for (i, l) in pieces.enumerated() {
            guard i < segments.count else { l.all.forEach { $0.isHidden = true }; continue }
            let s = segments[i]
            let line = (s.failed ? p.bad : p.secondaryText).withAlphaComponent(s.failed ? 0.65 : 0.4).cgColor
            l.band.isHidden = s.command == nil
            if let c = s.command {
                // A hair less than the rows: commands that print nothing stay apart.
                let bh = cellHeight * CGFloat(s.lines) - 1
                l.band.frame = NSRect(x: 0, y: y(c) - bh, width: w, height: bh)
                l.band.backgroundColor = Self.bandColor(p, failed: s.failed).cgColor
            }
            let from = s.command.map { y($0 + s.lines) } ?? h
            let to = s.isOpen ? 0 : y(s.end) - (cellHeight / 2).rounded()
            let long = s.isOpen || s.end > (s.command.map { $0 + s.lines - 1 } ?? -1)
            l.line.isHidden = !long
            l.foot.isHidden = !long || s.isOpen
            if long {
                l.line.frame = NSRect(x: 0, y: to, width: 1, height: max(0, from - to))
                l.foot.frame = NSRect(x: 1, y: to, width: 4, height: 1)
                l.line.backgroundColor = line
                l.foot.backgroundColor = line
            }
            // Only where the command leaves room for it.
            let size = s.note.isEmpty ? 0 : ceil((s.note as NSString).size(withAttributes: [.font: LineGutterView.font]).width) + 2
            l.note.isHidden = s.command == nil || size == 0 || Self.textLeft + s.textEnd + 16 > w - size - 14
            if let c = s.command, !l.note.isHidden {
                let nh = ceil(LineGutterView.font.ascender - LineGutterView.font.descender) + 1
                l.note.frame = NSRect(x: w - size - 14, y: y(c) - cellHeight + ((cellHeight - nh) / 2).rounded(), width: size, height: nh)
                l.note.contentsScale = window?.backingScaleFactor ?? 2
                if l.note.string as? String != s.note { l.note.string = s.note }
                l.note.foregroundColor = (s.failed ? p.bad : p.secondaryText.withAlphaComponent(0.75)).cgColor
            }
        }
    }
}
