import AppKit
import Foundation
import Testing
@testable import TerminalEngine

@Suite struct DroppedPathsTests {
    @Test func plainPathsStayBare() {
        #expect(DroppedPaths.text(for: ["/home/linos/test"]) == "/home/linos/test ")
        #expect(DroppedPaths.text(for: ["/a/b.txt", "/c"]) == "/a/b.txt /c ")
        #expect(DroppedPaths.text(for: []) == "")
    }

    @Test func awkwardPathsAreQuoted() {
        #expect(DroppedPaths.quote("/tmp/a b") == "'/tmp/a b'")
        #expect(DroppedPaths.quote("/tmp/it's") == #"'/tmp/it'\''s'"#)
        #expect(DroppedPaths.quote("/tmp/中文") == "'/tmp/中文'")
        #expect(DroppedPaths.quote("/tmp/$HOME;rm") == "'/tmp/$HOME;rm'")
    }

    /// The typed text, read back by a real shell, gives exactly the original paths.
    @Test func shellReadsBackTheSamePaths() throws {
        let paths = ["/srv/storage/dev/projects", "/tmp/a b", "/tmp/it's a $file", "/tmp/中文 目录", "/tmp/x*y?[z]", "/tmp/~tilde", "/tmp/back\\slash"]
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "printf '%s\\n' " + DroppedPaths.text(for: paths)]
        let out = Pipe(); p.standardOutput = out
        try p.run(); p.waitUntilExit()
        let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(lines == paths)
    }

    @Test @MainActor func readsOurTypeAndFileURLs() {
        let pb = NSPasteboard(name: .init("carterm-test-\(UUID().uuidString)"))
        pb.clearContents()
        let remote = NSPasteboardItem()
        remote.setString("/home/linos/test", forType: DroppedPaths.pasteboardType)
        let local = NSPasteboardItem()
        local.setString(URL(fileURLWithPath: "/Users/me/a b.txt").absoluteString, forType: .fileURL)
        let text = NSPasteboardItem()
        text.setString("not a path", forType: .string)
        pb.writeObjects([remote, local, text])
        #expect(DroppedPaths.paths(on: pb) == ["/home/linos/test", "/Users/me/a b.txt"])
        pb.releaseGlobally()
    }
}
