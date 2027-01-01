import AppKit
import SessionCore

/// What tells a host without reading, the same on its tabs and in the list of sessions
/// (technical-design.md §13 主机记号): a shape and a colour that follow from its name, or the
/// colour the user gave it. The colours that mean something elsewhere are left out: red
/// (failed, or the user's), yellow (selected), magenta (typed now), orange (waits for you).
struct HostMark: Equatable {
    enum Shape: CaseIterable { case circle, square, diamond, triangle }
    var shape: Shape
    var color: NSColor
    /// A small dot: a machine without a service, where the shapes stand for those that have
    /// one (§23.14).
    var isPlain = false

    @MainActor
    init(_ name: String, tag: HostColor?, palette p: Palette) {
        // Not Hasher: that one differs at each start.
        let h = name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        shape = Shape.allCases[Int(h >> 8) % Shape.allCases.count]
        let colors = Self.colors(p)
        color = tag?.nsColor ?? colors[Int(h >> 16) % colors.count]
        // This Mac: what most tabs are on, so the plainest of them.
        if name == Machines.mac { (shape, color) = (.circle, tag?.nsColor ?? colors[3]) }
    }

    /// A service of the network that has no machine here (§23.14): the shape that it says of
    /// itself, in the colour that goes with what it calls itself.
    @MainActor
    init(other m: LinkedNet.Member) {
        self.init(m.name, tag: nil, palette: Palette.current)
        if let s = Linked.shape(m) { shape = s }
    }

    static func colors(_ p: Palette) -> [NSColor] { [p.ansi[6], p.ansi[4], p.ansi[2], p.secondaryText.blended(withFraction: 0.5, of: p.text) ?? p.text] }

    /// Its colour if the user gave it one, else grey.
    @MainActor
    static func plain(tag: HostColor?, palette p: Palette) -> HostMark {
        var m = HostMark("", tag: tag, palette: p)
        (m.shape, m.isPlain) = (.circle, true)
        if tag == nil { m.color = p.secondaryText }
        return m
    }

    /// In a line of text.
    var glyph: String { if isPlain { "•" } else { switch shape { case .circle: "●"; case .square: "■"; case .diamond: "◆"; case .triangle: "▲" } } }

    /// Each about as heavy as the others in the same square.
    func path(in r: NSRect) -> NSBezierPath {
        if isPlain { return NSBezierPath(ovalIn: r.insetBy(dx: r.width * 0.22, dy: r.height * 0.22)) }
        switch shape {
        case .circle: return NSBezierPath(ovalIn: r)
        case .square: return NSBezierPath(roundedRect: r.insetBy(dx: r.width * 0.06, dy: r.height * 0.06), xRadius: 1, yRadius: 1)
        case .diamond, .triangle:
            let o = r.insetBy(dx: -r.width * 0.09, dy: -r.height * 0.09), b = NSBezierPath()
            let points = shape == .diamond ? [NSPoint(x: o.midX, y: o.minY), NSPoint(x: o.maxX, y: o.midY), NSPoint(x: o.midX, y: o.maxY), NSPoint(x: o.minX, y: o.midY)]
                : [NSPoint(x: o.minX, y: o.minY + o.height * 0.08), NSPoint(x: o.maxX, y: o.minY + o.height * 0.08), NSPoint(x: o.midX, y: o.maxY)]
            b.move(to: points[0])
            points.dropFirst().forEach(b.line)
            b.close()
            return b
        }
    }

    func image(_ side: CGFloat, in size: NSSize) -> NSImage {
        let mark = self
        return NSImage(size: size, flipped: false) { r in
            mark.color.setFill()
            mark.path(in: NSRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)).fill()
            return true
        }
    }
}

/// The mark on a tab. Hollow and in the colour of a warning: not connected. Hollow and grey:
/// the machine whose service keeps it is away (§23.14).
/// `isButton`: a click there opens its machine's menu (`TabView`).
@MainActor
final class HostMarkView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    var mark: HostMark? { didSet { if mark != oldValue { needsDisplay = true } } }
    var isHollow = false { didSet { if isHollow != oldValue { needsDisplay = true } } }
    var isAway = false { didSet { if isAway != oldValue { needsDisplay = true } } }
    var isButton = false { didSet { if isButton != oldValue { toolTip = isButton ? L("这台机器：新标签页、文件、设置") : nil; updateTrackingAreas() } } }
    private var isHovered = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        if isButton { addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)) } else { isHovered = false }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let mark else { return }
        if isHovered {
            Palette.current.selection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        let path = mark.path(in: NSRect(x: bounds.midX - 4, y: bounds.midY - 4, width: 8, height: 8))
        if isHollow || isAway {
            (isAway ? Palette.current.secondaryText : Palette.current.warn).setStroke()
            path.lineWidth = 1.2
            path.stroke()
        } else {
            mark.color.setFill()
            path.fill()
        }
    }
}
