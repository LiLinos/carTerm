import AppKit
import SessionCore

/// The column left of a terminal (technical-design.md §4.9, after WindTerm): the time, where
/// it is another than above; the number of each line, red for a command that failed; a short
/// line above each command. Drawn only; it never takes the mouse, so
/// selecting and copying terminal text is unaffected.
@MainActor
final class LineGutterView: NSView {
    private var cellHeight: CGFloat = 16
    private var top: CGFloat = 4

    static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Wide enough for "00:00:00 99999".
    static var width: CGFloat {
        ceil(("00:00:00  99999" as NSString).size(withAttributes: [.font: font]).width) + 14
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
        var time: String?
        var number: Int?
        var starts = false, failed = false
    }
    private static func shown(_ marks: [LineStamps.Mark]) -> [Shown] {
        var last: Int?, said = ""
        return marks.enumerated().map { i, m in
            var s = Shown(time: nil, number: m.number, starts: m.isCommand && i > 0, failed: m.failed)
            guard let t = m.time, !m.goesOn else { return s }
            let second = Int(t.timeIntervalSince1970.rounded(.down))
            if second != last { said = clock.string(from: t); s.time = said; last = second }
            return s
        }
    }
    private var shown: [Shown] = []

    /// Redraws only rows whose text changes. The times carry fractions of a second and the
    /// column shows whole seconds: comparing the times themselves, a program rewriting its
    /// status lines ten times a second (an agent at work) had the whole column drawn again
    /// each time, which cost more than the terminal's own redraw.
    func set(marks: [LineStamps.Mark], cellHeight: CGFloat, top: CGFloat) {
        let new = Self.shown(marks)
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
        // Both for looking up, not for reading along: dimmer than anything in the terminal.
        let timeAttrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: p.secondaryText.withAlphaComponent(0.65)]
        let numAttrs = timeAttrs
        var failedAttrs = timeAttrs
        failedAttrs[.foregroundColor] = p.bad
        let lineH = Self.font.ascender - Self.font.descender
        for (i, m) in shown.enumerated() {
            let y = top + CGFloat(i) * cellHeight + (cellHeight - lineH) / 2
            guard y < bounds.height, y + lineH > dirtyRect.minY - 2, y < dirtyRect.maxY else { continue }
            if m.starts {
                p.secondaryText.withAlphaComponent(0.35).setFill()
                NSRect(x: 6, y: (top + CGFloat(i) * cellHeight).rounded(), width: bounds.width - 14, height: 0.5).fill()
            }
            if let t = m.time {
                (t as NSString).draw(at: NSPoint(x: 6, y: y), withAttributes: timeAttrs)
            }
            if let n = m.number {
                let s = String(n) as NSString
                let w = s.size(withAttributes: numAttrs).width
                s.draw(at: NSPoint(x: bounds.width - 8 - w, y: y), withAttributes: m.failed ? failedAttrs : numAttrs)
            }
        }
    }
}
