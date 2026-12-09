import AppKit
import SessionCore

/// The column left of a terminal: `[HH:MM:SS]` and the line number for each row
/// (technical-design.md §4.9, after WindTerm). Drawn only; it never takes the mouse, so
/// selecting and copying terminal text is unaffected.
@MainActor
final class LineGutterView: NSView {
    private var marks: [LineStamps.Mark] = []
    private var cellHeight: CGFloat = 16
    private var top: CGFloat = 4

    static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Wide enough for "[00:00:00] 99999".
    static var width: CGFloat {
        ceil(("[00:00:00] 99999" as NSString).size(withAttributes: [.font: font]).width) + 14
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Since macOS 14 views do not clip by default and the dirty rect may reach beyond the
        // view: filling it painted over the tab strip and the terminal (found on screen).
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// What a row shows: the time to the second, and the number.
    private struct Shown: Equatable {
        var second: Int?
        var number: Int?
    }
    private var shown: [Shown] = []

    /// Redraws only rows whose text changes. The times carry fractions of a second and the
    /// column shows whole seconds: comparing the times themselves, a program rewriting its
    /// status lines ten times a second (an agent at work) had the whole column drawn again
    /// each time, which cost more than the terminal's own redraw.
    func set(marks: [LineStamps.Mark], cellHeight: CGFloat, top: CGFloat) {
        let new = marks.map { Shown(second: $0.time.map { Int($0.timeIntervalSince1970.rounded(.down)) }, number: $0.number) }
        self.marks = marks
        if cellHeight != self.cellHeight || top != self.top {
            self.cellHeight = cellHeight
            self.top = top
            shown = new
            needsDisplay = true
            return
        }
        guard new != shown else { return }
        for i in 0..<max(new.count, shown.count) where i >= new.count || i >= shown.count || new[i] != shown[i] {
            // A little more than the row: the text is centred on it and may be taller.
            setNeedsDisplay(NSRect(x: 0, y: top + CGFloat(i) * cellHeight - 2, width: bounds.width, height: cellHeight + 4))
        }
        shown = new
    }

    /// The colours of the terminal beside it when its profile has its own (§18.2); nil: the app's.
    var palette: Palette? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let p = palette ?? Palette.current
        p.terminalBackground.setFill()
        bounds.intersection(dirtyRect).fill()
        guard cellHeight > 0 else { return }
        let numberColour = p.isDark ? NSColor(hex: "#3aa3c9") ?? p.accent : NSColor(hex: "#1e6e8c") ?? p.accent
        let timeAttrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: p.secondaryText.withAlphaComponent(0.85)]
        let numAttrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: numberColour]
        let lineH = Self.font.ascender - Self.font.descender
        for (i, m) in marks.enumerated() {
            let y = top + CGFloat(i) * cellHeight + (cellHeight - lineH) / 2
            guard y < bounds.height, y + lineH > dirtyRect.minY, y < dirtyRect.maxY else { continue }
            if let t = m.time {
                ("[" + Self.clock.string(from: t) + "]" as NSString).draw(at: NSPoint(x: 6, y: y), withAttributes: timeAttrs)
            }
            if let n = m.number {
                let s = String(n) as NSString
                let w = s.size(withAttributes: numAttrs).width
                s.draw(at: NSPoint(x: bounds.width - 8 - w, y: y), withAttributes: numAttrs)
            }
        }
    }
}
