import Foundation
import Testing
@testable import TerminalEngine

/// technical-design.md §21.3: a terminal's picture for a phone, and what comes after it.
@Suite struct TerminalPictureTests {
    private func d(_ s: String) -> Data { Data(s.replacingOccurrences(of: "^", with: "\u{1B}").utf8) }
    private func s(_ d: Data) -> String { String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\u{1B}", with: "^") }
    private func take(_ q: TerminalQuestion, _ x: String) -> String { s(d(x).withUnsafeBytes { q.take($0) }) }

    /// Keys pressed while the terminal is asked, and answers the program waits for, reach it.
    @Test func onlyTheAnswersAreTaken() {
        let q = TerminalQuestion()
        // On its way to the program before the question.
        #expect(take(q, "^[7;3R") == "^[7;3R")
        #expect(take(q, "^[0n") == "")
        #expect(take(q, "l") == "l")
        #expect(take(q, "^[?25;1$y^[A^[?1049;2$ys^[4;2$y") == "^[As")
        #expect(take(q, "^[?5u") == "")
        #expect(take(q, "^[97;5u") == "^[97;5u")
        #expect(take(q, "^[40;75R^[1;2R") == "^[1;2R")
        #expect(take(q, "^P1$r2;39r^\\^P1$r0;1m^\\^OA") == "^OA")
        #expect(take(q, "^") == "^")
        #expect(take(q, "中文") == "中文")
        #expect(!q.isComplete)
        #expect(take(q, "^[0nx") == "x")
        #expect(q.isComplete)
        let a = TerminalScreen.answers(q.answers)
        #expect(a.modes.on == [25] && a.full == nil && a.region == "2;39")
        #expect(a.side == .init(row: 40, column: 75, pen: "0;1", keys: 5))
        // Whatever comes later is not ours.
        #expect(take(q, "^[?25;1$y") == "^[?25;1$y")
    }

    @Test func theLastLinesKeepTheirColours() {
        func tail(_ x: String, _ n: Int) -> String { let t = TerminalScreen.tail(d(x), lines: n); return s(t.text) + (t.more ? " +" : "") }
        let x = "one\r\n^[0m^[1m^[38;5;2mtwo\r\nthree^[0m\r\nfour"
        #expect(tail(x, 4) == x)
        #expect(tail(x, 3) == "^[0m^[1m^[38;5;2mtwo\r\nthree^[0m\r\nfour +")
        // `three` is bold and green because of what stands before `two`.
        #expect(tail(x, 2) == "^[0m^[1m^[38;5;2mthree^[0m\r\nfour +")
        #expect(tail(x, 1) == "^[0mfour +")
        #expect(tail("a\r\nb\r\nc", 1) == "c +")
        #expect(tail("", 3) == "")
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var got: [String] = []
        func add(_ e: TerminalMirrorEvent) {
            lock.withLock {
                switch e {
                case .output(let d, let full): got.append(String(decoding: d, as: UTF8.self) + (full ? "*" : ""))
                case .outdated: got.append("outdated")
                }
            }
        }
        var all: [String] { lock.withLock { got } }
    }

    @Test func aMirrorGetsWhatTheTerminalGets() {
        let bridge = HostIOBridge(), seen = Seen()
        let dummy = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
        defer { dummy.deallocate() }
        bridge.attach(surface: dummy)
        bridge.transform = { b in b.contains(0x61) ? Data("A".utf8) : nil }
        func out(_ x: String) { Array(x.utf8).withUnsafeBytes { bridge.output($0) { _, _ in } } }
        out("before")
        bridge.setMirror(1) { seen.add($0) }
        out("a")
        out("more 中")
        #expect(!bridge.endsMidway)
        out("\u{4E2D}")
        bridge.resized(cols: 100, rows: 30, pxWidth: 800, pxHeight: 600)
        bridge.resized(cols: 100, rows: 30, pxWidth: 801, pxHeight: 600)        // the same grid
        bridge.setMirror(1, nil)
        out("after")
        #expect(seen.all == ["A", "more 中", "中", "outdated"])
        // Two of the three bytes of 中.
        [UInt8(0x20), 0xE4, 0xB8].withUnsafeBytes { bridge.output($0) { _, _ in } }
        #expect(bridge.endsMidway)
    }

    /// Powerlevel10k saves the cursor, draws a first prompt, and a second later goes back to draw
    /// the real one: a picture taken in between does not know where to.
    @Test func backToASavedCursor() {
        let bridge = HostIOBridge(), seen = Seen(), highlighter = OutputHighlighter()
        let dummy = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
        defer { dummy.deallocate() }
        bridge.attach(surface: dummy)
        bridge.transform = { highlighter.process($0, colours: false) }
        bridge.savedCursors = { highlighter.savedCursors }
        func out(_ x: String) { Array(d(x)).withUnsafeBytes { bridge.output($0) { _, _ in } } }
        func outdated() -> Int { seen.all.count { $0 == "outdated" } }
        bridge.setMirror(1) { seen.add($0) }
        out("^8never saved")
        out("^7first^8")
        #expect(outdated() == 0)
        out("^7")
        bridge.setMirror(1) { seen.add($0) }
        out("other text ^[31m")
        #expect(outdated() == 0)
        out("^8^[Jprompt")
        #expect(outdated() == 1)
        // Saved since: known.
        bridge.setMirror(1) { seen.add($0) }
        out("^[sbar^[u^[?5u^[>1u")
        #expect(outdated() == 1)
        out("^7a^8b^8")
        #expect(outdated() == 1)
        // Saved once, gone back to again and again.
        bridge.setMirror(1) { seen.add($0) }
        out("50%^8")
        #expect(outdated() == 2)
    }

    /// The picture taken while something is picked on the screen (§13 快速选取) does not end the pick.
    @Test func eachHoldsForItself() {
        let bridge = HostIOBridge()
        let dummy = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
        bridge.attach(surface: dummy)
        #expect(bridge.hold() && bridge.hold(.picture))
        let wrote = DispatchSemaphore(value: 0)
        Thread { [UInt8(0x41)].withUnsafeBytes { bridge.output($0) { _, _ in } }; wrote.signal() }.start()
        bridge.resume(.picture)
        #expect(wrote.wait(timeout: .now() + 0.1) == .timedOut)
        bridge.resume()
        #expect(wrote.wait(timeout: .now() + 2) == .success)
        dummy.deallocate()
    }
}
