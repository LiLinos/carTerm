// Draws carTerm's app icon (1024×1024) and writes it to the path given as the first argument.
// A screen in a graphite bezel with a prompt on its first line: a ">" in the theme's accent
// (yellow-400), the only colour in the icon, and a light grey block cursor
// (technical-design.md §4.4, §13 图标).
// Usage: xcrun swift Scripts/dev/make-icon.swift out.png [small]
// `small`: the drawing for 16 and 32 px — a larger prompt, no glow, a thinner bezel — which
// stays legible once scaled down.
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let small = CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "small"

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

// The bezel: graphite, lighter at the top (zinc-600 to zinc-800), with a hairline edge.
ctx.saveGState()
tilePath.addClip()
NSGradient(colors: [color(0x52525b), color(0x27272a)])!.draw(in: tile, angle: -90)
ctx.restoreGState()
let edge = NSBezierPath(roundedRect: tile.insetBy(dx: 2, dy: 2), xRadius: 183, yRadius: 183)
edge.lineWidth = 4
color(0xffffff, 0.16).setStroke()
edge.stroke()

// The screen, set into the bezel: near black, a soft light from the top left as on glass.
let inset: CGFloat = small ? 40 : 58
let screen = tile.insetBy(dx: inset, dy: inset)
let screenPath = NSBezierPath(roundedRect: screen, xRadius: 185 - inset + 3, yRadius: 185 - inset + 3)
ctx.saveGState()
screenPath.addClip()
NSGradient(colors: [color(0x141417), color(0x050506)])!.draw(in: screen, angle: -90)
NSGradient(colors: [color(0xffffff, 0.07), color(0xffffff, 0)])!
    .draw(in: screen, relativeCenterPosition: NSPoint(x: -0.6, y: 0.7))
ctx.restoreGState()
screenPath.lineWidth = 5
color(0x000000, 0.7).setStroke()
screenPath.stroke()

// The prompt on the screen's first line: ">" in yellow-400, a block cursor in a neutral
// light grey (zinc-200), each with a faint glow. The same margin to the left and above.
let yellow = color(0xfacc15), cursorColor = color(0xe4e4e7)
let stroke: CGFloat = small ? 72 : 50
let half: CGFloat = small ? 132 : 88                // half the chevron's height
let width: CGFloat = small ? 158 : 108
let margin: CGFloat = small ? 96 : 104              // screen edge to the glyph's outer edge
let left = screen.minX + margin + stroke / 2
let midY = screen.maxY - margin - stroke / 2 - half

func glowing(_ c: NSColor, _ body: () -> Void) {
    ctx.saveGState()
    if !small { ctx.setShadow(offset: .zero, blur: 34, color: c.withAlphaComponent(0.3).cgColor) }
    body()
    ctx.restoreGState()
}

let chevron = NSBezierPath()
chevron.lineWidth = stroke
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.move(to: NSPoint(x: left, y: midY + half))
chevron.line(to: NSPoint(x: left + width, y: midY))
chevron.line(to: NSPoint(x: left, y: midY - half))
glowing(yellow) { yellow.setStroke(); chevron.stroke() }

// The cursor: as tall as the chevron with its stroke, a cell's width.
let cursorHeight = 2 * half + stroke * 0.4
let cursor = NSRect(x: left + width + stroke / 2 + (small ? 44 : 34), y: midY - cursorHeight / 2,
                    width: small ? 136 : 94, height: cursorHeight)
glowing(cursorColor) {
    cursorColor.setFill()
    NSBezierPath(roundedRect: cursor, xRadius: small ? 16 : 12, yRadius: small ? 16 : 12).fill()
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
