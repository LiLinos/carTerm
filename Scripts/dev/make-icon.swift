// Draws carTerm's app icon (1024×1024) and writes it to the path given as the first argument.
// A yellow ">_" prompt on black: the dark theme's background (zinc-950) and accent
// (yellow-400), technical-design.md §4.4.
// Usage: xcrun swift Scripts/dev/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

// macOS icon grid: 824 pt tile centred in 1024, corner radius ≈ 185.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

// Drop shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45).cgColor)
color(0x09090b).setFill()
tilePath.fill()
ctx.restoreGState()

// Black body, a touch lighter at the top so it does not read as a hole in a dark Dock.
ctx.saveGState()
tilePath.addClip()
NSGradient(colors: [color(0x1c1c20), color(0x09090b)])!.draw(in: tile, angle: -90)
ctx.restoreGState()

// Hairline edge.
let edge = NSBezierPath(roundedRect: tile.insetBy(dx: 2, dy: 2), xRadius: 183, yRadius: 183)
edge.lineWidth = 4
color(0xffffff, 0.08).setStroke()
edge.stroke()

// ">_" in yellow-400, optically centred.
let yellow = color(0xfacc15)
let stroke: CGFloat = 76
let midY: CGFloat = 528, half: CGFloat = 150
let left: CGFloat = 306, tip: CGFloat = 486

let chevron = NSBezierPath()
chevron.lineWidth = stroke
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.move(to: NSPoint(x: left, y: midY + half))
chevron.line(to: NSPoint(x: tip, y: midY))
chevron.line(to: NSPoint(x: left, y: midY - half))
yellow.setStroke()
chevron.stroke()

// The cursor bar: bottom flush with the chevron's lower stroke edge.
let barBottom = midY - half - stroke / 2
yellow.setFill()
NSBezierPath(roundedRect: NSRect(x: 566, y: barBottom, width: 190, height: stroke),
             xRadius: stroke / 2, yRadius: stroke / 2).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
