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

    @MainActor
    init(_ name: String, tag: HostColor?, palette p: Palette) {
        // Not Hasher: that one differs at each start.
        let h = name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        shape = Shape.allCases[Int(h >> 8) % Shape.allCases.count]
        let colors = [p.ansi[6], p.ansi[4], p.ansi[2], p.secondaryText.blended(withFraction: 0.5, of: p.text) ?? p.text]
        color = tag?.nsColor ?? colors[Int(h >> 16) % colors.count]
    }

    /// Each about as heavy as the others in the same square.
    func path(in r: NSRect) -> NSBezierPath {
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

/// The mark on a tab. Hollow and in the colour of a warning: not connected.
@MainActor
final class HostMarkView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    var mark: HostMark? { didSet { if mark != oldValue { needsDisplay = true } } }
    var isHollow = false { didSet { if isHollow != oldValue { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        guard let mark else { return }
        let path = mark.path(in: bounds.insetBy(dx: 2, dy: 2))
        if isHollow {
            Palette.current.warn.setStroke()
            path.lineWidth = 1.2
            path.stroke()
        } else {
            mark.color.setFill()
            path.fill()
        }
    }
}
