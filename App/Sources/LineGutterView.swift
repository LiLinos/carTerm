import AppKit
import SessionCore
import TerminalEngine

/// The column left of a terminal (technical-design.md §4.9, after WindTerm): the time, where
/// it is another than above and at each command; the number of each line, red for a command
/// that failed; the row where the next command is typed in magenta. It takes the mouse only on the number of a command, whose output
/// a click selects; anywhere else selecting terminal text is unaffected.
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
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let s = superview else { return nil }
        return commandRow(at: convert(point, from: s)) == nil ? nil : self
    }

    // MARK: The number of a command

    /// Selects what the command on this visible row printed.
    var onCommand: ((Int) -> Void)?
    private var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            for r in [oldValue, hovered].compactMap({ $0 }) { redraw(r) }
            toolTip = hovered == nil ? nil : L("选中这条命令的输出")
        }
    }

    private func commandRow(at p: NSPoint) -> Int? {
        guard cellHeight > 0, bounds.contains(p), p.y >= top else { return nil }
        let i = Int((p.y - top) / cellHeight)
        return i < shown.count && shown[i].isCommand && shown[i].number != nil ? i : nil
    }

    override func mouseDown(with event: NSEvent) {
        if let r = commandRow(at: convert(event.locationInWindow, from: nil)) { onCommand?(r) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { point(at: event) }
    override func mouseEntered(with event: NSEvent) { point(at: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func cursorUpdate(with event: NSEvent) { point(at: event) }
    private func point(at event: NSEvent) {
        hovered = commandRow(at: convert(event.locationInWindow, from: nil))
        (hovered == nil ? NSCursor.arrow : .pointingHand).set()
    }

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
        var failed = false, isCommand = false, isCurrent = false
    }
    static func time(_ t: Date) -> String { clock.string(from: t) }
    private static func shown(_ marks: [LineStamps.Mark], current: Int?) -> [Shown] {
        var last: Int?, said = ""
        return marks.enumerated().map { i, m in
            var s = Shown(time: nil, number: m.number, failed: m.failed, isCommand: m.isCommand, isCurrent: i == current)
            guard let t = m.time, !m.goesOn else { return s }
            let second = Int(t.timeIntervalSince1970.rounded(.down))
            if second != last || m.isCommand || i == current { said = clock.string(from: t); s.time = said; last = second }
            return s
        }
    }
    private var shown: [Shown] = []

    /// Redraws only rows whose text changes. The times carry fractions of a second and the
    /// column shows whole seconds: comparing the times themselves, a program rewriting its
    /// status lines ten times a second (an agent at work) had the whole column drawn again
    /// each time, which cost more than the terminal's own redraw.
    func set(marks: [LineStamps.Mark], current: Int?, cellHeight: CGFloat, top: CGFloat) {
        let new = Self.shown(marks, current: current)
        if cellHeight != self.cellHeight || top != self.top {
            self.cellHeight = cellHeight
            self.top = top
            shown = new
            needsDisplay = true
            return
        }
        guard new != shown else { return }
        for i in 0..<max(new.count, shown.count) where i >= new.count || i >= shown.count || new[i] != shown[i] {
            redraw(i)
        }
        shown = new
        if let h = hovered, h >= new.count || !new[h].isCommand { hovered = nil }
    }

    /// A little more than the row: the text is centred on it and may be taller.
    private func redraw(_ row: Int) {
        setNeedsDisplay(NSRect(x: 0, y: top + CGFloat(row) * cellHeight - 2, width: bounds.width, height: cellHeight + 4))
    }

    static func numberColor(_ p: Palette) -> NSColor { (p.ansi[6].blended(withFraction: 0.35, of: p.secondaryText) ?? p.secondaryText).withAlphaComponent(0.65) }

    /// The colours of the terminal beside it when its profile has its own (§18.2); nil: the app's.
    var palette: Palette? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let p = palette ?? Palette.current
        p.terminalBackground.setFill()
        bounds.intersection(dirtyRect).fill()
        guard cellHeight > 0 else { return }
        // Both for looking up, not for reading along: dimmer than anything in the terminal.
        // The numbers have the terminal's cyan, quiet, to tell them from the times.
        func text(_ c: NSColor) -> [NSAttributedString.Key: Any] { [.font: Self.font, .foregroundColor: c] }
        let timeAttrs = text(p.secondaryText.withAlphaComponent(0.65)), numAttrs = text(Self.numberColor(p))
        let failedAttrs = text(p.bad), hoveredAttrs = text(p.text), currentAttrs = text(p.accent2)
        let lineH = Self.font.ascender - Self.font.descender
        for (i, m) in shown.enumerated() {
            let y = top + CGFloat(i) * cellHeight + (cellHeight - lineH) / 2
            guard y < bounds.height, y + lineH > dirtyRect.minY - 2, y < dirtyRect.maxY else { continue }
            if m.isCurrent {
                SegmentView.currentColor(p).setFill()
                // Up to where the terminal's part begins.
                NSRect(x: 0, y: top + CGFloat(i) * cellHeight, width: bounds.width + 4 + TerminalConfig.padding.left - SegmentView.textLeft, height: cellHeight).fill(using: .sourceOver)
            }
            if let t = m.time {
                (t as NSString).draw(at: NSPoint(x: 6, y: y), withAttributes: m.isCurrent ? currentAttrs : m.failed ? failedAttrs : timeAttrs)
            }
            if let n = m.number {
                let s = String(n) as NSString
                let w = s.size(withAttributes: numAttrs).width
                s.draw(at: NSPoint(x: bounds.width - 8 - w, y: y), withAttributes: m.isCurrent ? currentAttrs : m.failed ? failedAttrs : i == hovered ? hoveredAttrs : numAttrs)
            }
        }
    }
}

/// Over the first row, while the view stands in the middle of a long output: the command that
/// printed it (technical-design.md §4.9). A click goes to its line.
@MainActor
final class CommandLineBar: NSView {
    var onClick: ((Int) -> Void)?
    var palette: Palette? { didSet { needsDisplay = true } }
    /// The terminal's font family.
    var fontFamily: String? { didSet { font = nil } }
    /// Where the terminal's text begins.
    var textLeft: CGFloat = 0 { didSet { if textLeft != oldValue { needsDisplay = true } } }
    private var line: LineStamps.Line?
    private var font: NSFont?
    private var cellWidth: CGFloat = 0
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        clipsToBounds = true
        toolTip = L("回到这条命令")
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(_ line: LineStamps.Line?, cellWidth: CGFloat) {
        if cellWidth != self.cellWidth { self.cellWidth = cellWidth; font = nil }
        if line != self.line { self.line = line; needsDisplay = true }
        if isHidden != (line == nil) { isHidden = line == nil; hovered = false }
    }

    /// Letters as large as the terminal's own, also after ⌘+.
    private var terminalFont: NSFont {
        if let font { return font }
        func scaled(_ f: NSFont) -> NSFont? {
            let w = ("0" as NSString).size(withAttributes: [.font: f]).width
            return w > 0 && cellWidth > 0 ? NSFont(descriptor: f.fontDescriptor, size: f.pointSize * cellWidth / w) : f
        }
        let mono = NSFont.monospacedSystemFont(ofSize: 100, weight: .regular)
        let named = fontFamily.flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: 100) }
        let f = named.flatMap(scaled) ?? scaled(mono) ?? mono
        font = f
        return f
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line else { return }
        let p = palette ?? Palette.current
        p.terminalBackground.setFill()
        bounds.fill()
        p.text.withAlphaComponent(hovered ? 0.09 : 0.045).setFill()
        bounds.fill(using: .sourceOver)
        p.separator.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()

        // The column goes on over it: the same time and number the command's line has.
        func draw(_ s: String, _ font: NSFont, _ color: NSColor, left: CGFloat? = nil, right: CGFloat = 0, until: CGFloat = .infinity) -> CGFloat {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let t = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            let z = t.size(), x = left ?? right - z.width
            t.draw(with: NSRect(x: x, y: ((bounds.height - 1 - z.height) / 2).rounded(), width: min(ceil(z.width), until - x), height: z.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return x
        }
        let quiet = p.secondaryText.withAlphaComponent(0.65)
        if textLeft >= LineGutterView.width {
            if let t = line.time { _ = draw(LineGutterView.time(t), LineGutterView.font, quiet, left: 6) }
            if let n = line.number { _ = draw(String(n), LineGutterView.font, line.failed ? p.bad : LineGutterView.numberColor(p), right: LineGutterView.width - 8) }
        }
        var end = bounds.width - 10
        if line.failed, let c = line.code { end = draw(L("退出 \(c)"), LineGutterView.font, p.bad, right: end) - 12 }
        _ = draw(line.command, terminalFont, hovered ? p.text : p.secondaryText, left: textLeft, until: end)
    }

    override func mouseDown(with event: NSEvent) { if let line { onClick?(line.row) } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    #if DEBUG
    var textForTests: String? { isHidden ? nil : line.map { "\($0.number ?? 0) “\($0.command)” \($0.code.map(String.init) ?? "-")" } }
    #endif
}
