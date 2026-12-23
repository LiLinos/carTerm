// window-shape.swift <picture> <window>: cuts a picture of the window's area of the screen to
// the window's own shape, so that nothing behind its round corners is in it. <window> is the
// same window captured by itself (screencapture -l), which has the shape as its alpha.
import AppKit

let args = CommandLine.arguments
func image(_ path: String) -> CGImage? { NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data())?.cgImage }
guard args.count == 3, let picture = image(args[1]), let shape = image(args[2]), picture.width == shape.width, picture.height == shape.height,
      let c = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: picture.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { print("window-shape: the two pictures do not match"); exit(1) }
let r = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
c.draw(picture, in: r)
c.setBlendMode(.destinationIn)
c.draw(shape, in: r)
let out = NSBitmapImageRep(cgImage: c.makeImage()!)
out.size = NSSize(width: picture.width / 2, height: picture.height / 2)
try out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
