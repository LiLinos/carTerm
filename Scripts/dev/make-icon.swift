// Draws carTerm's app icon (1024×1024) and writes it to the path given as the first argument.
// A dark tile with a ">_" prompt on its first line: the ">" in the theme's accent
// (yellow-400), the only colour in the icon, the underscore in grey
// (technical-design.md §4.4, §13 图标).
// Usage: xcrun swift Scripts/dev/make-icon.swift out.png [small]
// `small`: the drawing for 16 and 32 px — a larger, heavier prompt with a lighter underscore
// and no glow — which stays legible once scaled down.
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

// The body: near black, lighter at the top so it does not read as a hole in a dark Dock,
// with a soft light from the top left as on glass, and a hairline edge.
ctx.saveGState()
tilePath.addClip()
NSGradient(colors: [color(0x2a2a2f), color(0x0e0e10)])!.draw(in: tile, angle: -90)
NSGradient(colors: [color(0xffffff, 0.06), color(0xffffff, 0)])!
    .draw(in: tile, relativeCenterPosition: NSPoint(x: -0.6, y: 0.7))
ctx.restoreGState()
let edge = NSBezierPath(roundedRect: tile.insetBy(dx: 2, dy: 2), xRadius: 183, yRadius: 183)
edge.lineWidth = 4
color(0xffffff, 0.12).setStroke()
edge.stroke()

// The prompt on the first line, ">_": the same margin to the left and above.
let yellow = color(0xfacc15)
let grey = color(small ? 0x8b8b93 : 0x6b6b73)       // the underscore stays behind the ">"
let stroke: CGFloat = small ? 66 : 44
let half: CGFloat = small ? 150 : 112               // half the chevron's height
let width: CGFloat = small ? 176 : 130
let margin: CGFloat = small ? 128 : 146             // tile edge to the glyph's outer edge
let left = tile.minX + margin + stroke / 2
let midY = tile.maxY - margin - stroke / 2 - half

let chevron = NSBezierPath()
chevron.lineWidth = stroke
chevron.lineCapStyle = .round
chevron.lineJoinStyle = .round
chevron.move(to: NSPoint(x: left, y: midY + half))
chevron.line(to: NSPoint(x: left + width, y: midY))
chevron.line(to: NSPoint(x: left, y: midY - half))
ctx.saveGState()
if !small { ctx.setShadow(offset: .zero, blur: 30, color: yellow.withAlphaComponent(0.2).cgColor) }
yellow.setStroke()
chevron.stroke()
ctx.restoreGState()

// The underscore: thinner than the ">" and wide, half below its baseline, as in a
// monospaced font.
let underHeight: CGFloat = small ? 56 : 34
let underscore = NSRect(x: left + width + stroke / 2 + (small ? 48 : 40),
                        y: midY - half - stroke / 2 - underHeight / 2,
                        width: small ? 236 : 196, height: underHeight)
grey.setFill()
NSBezierPath(roundedRect: underscore, xRadius: underHeight / 2, yRadius: underHeight / 2).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
