import AppKit
import Testing
@testable import TerminalEngine

/// §6.4 本机文件、截图进服务器的终端: what a drop or paste hands to the upload.
@MainActor @Suite struct TerminalUploadTests {
    func board(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
        let pb = NSPasteboard(name: .init("carterm-test-\(UUID().uuidString)"))
        pb.clearContents()
        fill(pb)
        return pb
    }

    var tiff: Data {
        let img = NSImage(size: NSSize(width: 4, height: 4))
        img.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); img.unlockFocus()
        return img.tiffRepresentation!
    }

    @Test func filesThenImages() {
        let f = URL(fileURLWithPath: "/tmp/a b.txt")
        let files = board { $0.writeObjects([f as NSURL]) }
        #expect(TerminalUpload.from(files) == .files([f]))
        #expect(TerminalUpload.from(files, pasting: true) == .files([f]))   // Finder's copy has the name as text too
        let png = board { $0.setData(Data([0x89, 0x50, 0x4e, 0x47]), forType: .png) }
        #expect(TerminalUpload.from(png) == .image(png: Data([0x89, 0x50, 0x4e, 0x47])))
        let fromTiff = board { $0.setData(tiff, forType: .tiff) }
        guard case .image(let d)? = TerminalUpload.from(fromTiff) else { Issue.record("no image"); return }
        #expect(d.prefix(4) == Data([0x89, 0x50, 0x4e, 0x47]))
    }

    @Test func textWinsWhenPasting() {
        let both = board { $0.setString("hello", forType: .string); $0.setData(tiff, forType: .tiff) }
        #expect(TerminalUpload.from(both, pasting: true) == nil)
        if case .image? = TerminalUpload.from(both) {} else { Issue.record("a drag takes the image") }
        #expect(TerminalUpload.from(board { $0.setString("hello", forType: .string) }) == nil)
    }

    @Test func pathsFromTheFilesPanelStayPaths() {
        let row = board { $0.setString("/srv/app/x", forType: DroppedPaths.pasteboardType) }
        #expect(TerminalUpload.from(row) == nil)
    }
}
