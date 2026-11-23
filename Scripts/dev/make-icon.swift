// Draws carTerm's app icon (1024×1024) and writes it to the path given as the first argument.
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

// macOS icon grid: 824 pt tile centred in 1024, continuous-corner radius ≈ 185.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

// Drop shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45).cgColor)
color(0x1e2127).setFill()
tilePath.fill()
ctx.restoreGState()

// Body gradient (terminal background family).
ctx.saveGState()
tilePath.addClip()
NSGradient(colors: [color(0x2f3440), color(0x1b1e24)])!.draw(in: tile, angle: -90)

// Title strip with three dots.
let strip = NSRect(x: tile.minX, y: tile.maxY - 120, width: tile.width, height: 120)
color(0x15171c, 0.85).setFill()
strip.fill()
for (i, c) in [0xe06c75, 0xe5c07b, 0x98c379].enumerated() {
    color(UInt32(c)).setFill()
    NSBezierPath(ovalIn: NSRect(x: tile.minX + 70 + CGFloat(i) * 62, y: strip.midY - 20, width: 40, height: 40)).fill()
}

// Left "files" column hint.
let column = NSRect(x: tile.minX, y: tile.minY, width: 150, height: tile.height - 120)
color(0x15171c, 0.55).setFill()
column.fill()
for i in 0..<5 {
    let w: CGFloat = [86, 62, 74, 54, 80][i]
    color(0x61afef, i == 1 ? 0.9 : 0.35).setFill()
    NSBezierPath(roundedRect: NSRect(x: column.minX + 36, y: column.maxY - 90 - CGFloat(i) * 62, width: w, height: 18),
                 xRadius: 9, yRadius: 9).fill()
}
ctx.restoreGState()

// Prompt ">_" in the terminal area.
let chevron = NSBezierPath()
chevron.lineWidth = 64
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.move(to: NSPoint(x: 330, y: 640))
chevron.line(to: NSPoint(x: 470, y: 520))
chevron.line(to: NSPoint(x: 330, y: 400))
color(0x98c379).setStroke()
chevron.stroke()
color(0xdcdfe4).setFill()
NSBezierPath(roundedRect: NSRect(x: 520, y: 368, width: 210, height: 64), xRadius: 32, yRadius: 32).fill()

// Transfer badge: up/down arrows in an accent circle, bottom right.
let badge = NSRect(x: 676, y: 136, width: 214, height: 214)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: color(0x000000, 0.5).cgColor)
color(0x61afef).setFill()
NSBezierPath(ovalIn: badge).fill()
ctx.restoreGState()
func arrow(x: CGFloat, up: Bool) {
    let p = NSBezierPath()
    p.lineWidth = 26
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    let top = badge.midY + 58, bottom = badge.midY - 58
    p.move(to: NSPoint(x: x, y: up ? bottom : top))
    p.line(to: NSPoint(x: x, y: up ? top : bottom))
    let tip = up ? top : bottom, dir: CGFloat = up ? -1 : 1
    p.move(to: NSPoint(x: x - 34, y: tip + 34 * dir))
    p.line(to: NSPoint(x: x, y: tip))
    p.line(to: NSPoint(x: x + 34, y: tip + 34 * dir))
    color(0x1b1e24).setStroke()
    p.stroke()
}
arrow(x: badge.midX - 37, up: true)
arrow(x: badge.midX + 37, up: false)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
