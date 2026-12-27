import Foundation
import Testing
@testable import TerminalEngine

/// technical-design.md §20.4: what a terminal shows, for the next carTerm.
struct TerminalScreenTests {
    private func d(_ s: String) -> Data { Data(s.replacingOccurrences(of: "^", with: "\u{1B}").utf8) }
    private func s(_ d: Data) -> String { String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\u{1B}", with: "^") }

    @Test func theExportFollowsTheThemeAgain() {
        let export = d("^]10;rgb:e4/e4/e7^\\^]11;rgb:09/09/0b^\\^[0m^[38;2;34;197;94mok^[0m ^[48;2;1;2;3mx^[1m^[38;2;239;68;68mred^[58;2;34;197;94mu")
        let out = TerminalScreen.following(export, palette: [0x22C55E: 2, 0xEF4444: 1])
        #expect(s(out) == "^[0m^[38;5;2mok^[0m ^[48;2;1;2;3mx^[1m^[38;5;1mred^[58;5;2mu")
        // Text that only looks like it, and one cut off at the end.
        #expect(s(TerminalScreen.following(d("a^[38;2;34;197mb^[38;2;34;1"), palette: [0x22C55E: 2])) == "a^[38;2;34;197mb^[38;2;34;1")
        #expect(TerminalScreen.following(Data(), palette: [:]).isEmpty)
        // Cells nothing was written in: spaces, which go on in the next row, and look like nothing.
        #expect(s(TerminalScreen.following(d("43/tcp^[1C   whois^[C."), palette: [:])) == "43/tcp    whois .")
        #expect(s(TerminalScreen.following(d("^[0m^[4m^[48;2;34;197;94mon^[3Con^[0m^[2Coff"), palette: [0x22C55E: 2]))
            == "^[0m^[4m^[48;5;2mon^[0m   ^[4m^[48;5;2mon^[0m  off")
        // Once more in the middle of a long history.
        #expect(s(TerminalScreen.following(d("^]10;rgb:e5/e4/e2^\\^]11;rgb:0a/0a/09^\\one\r\n#^]10;rgb:e5/e4/e2^\\^]11;rgb:0a/0a/09^\\  two^]10;x"), palette: [:])) == "one\r\n#  two^]10;x")
        #expect(s(TerminalScreen.following(d("^]8;;https://x.dev^\\link^]8;;^\\"), palette: [:])) == "^]8;;https://x.dev^\\link^]8;;^\\")
    }

    @Test func whatTheTerminalAnswers() {
        // As libghostty answered in `less`, with the mouse on.
        let a = TerminalScreen.answers(d("^[?1;1$y^[?7;1$y^[?25;2$y^[?1000;1$y^[?1006;1$y^[?2004;2$y^[?9999;0$y^[?1049;1$y^[4;2$y^[20;1$y^[?5u^[40;75R^P1$r1 q^\\^P1$r2;39r^\\^P1$r0;1;38;5;3m^\\^[0n"),
                                       fresh: TerminalModes(on: [7, 25], off: [1, 1000, 1006, 2004]))
        #expect(a.full == 1049)
        #expect(a.modes == TerminalModes(on: [1, 1000, 1006], off: [25], ansi: [20]))
        #expect(a.side == .init(row: 40, column: 75, pen: "0;1;38;5;3", keys: 5, shape: 1))
        #expect(a.region == "2;39")
        #expect(TerminalScreen.answers(Data()) == .init())
    }

    /// At a prompt: marked again, for the terminal to clear at a new width.
    @Test func thePromptIsMarkedAgain() {
        func shown(_ t: TerminalScreen, _ columns: Int) -> String { s(t.sequences(columns: columns, rows: 5)).replacingOccurrences(of: "\u{07}", with: "!") }
        var t = TerminalScreen(columns: 80, rows: 5, main: .init(text: d("old\r\nout\r\n+--\r\n+- $\r\n"), row: 4, column: 5, pen: "", keys: 0, shape: 0))
        let plain = "old\r\nout\r\n+--\r\n+- $\r\n^[0m^[4;5H"
        #expect(shown(t, 80) == plain)
        (t.marks.known, t.marks.promptRows) = (true, 2)
        // From 0.9.2: how many rows is not certain.
        #expect(shown(t, 80) == plain)
        t.marks.rowsCounted = true
        #expect(shown(t, 80) == plain + "^[3;1H^]133;A!^[4;1H^]133;P;k=s!^[4;5H^]133;B!")
        // Another size: the shell draws it.
        #expect(shown(t, 60) == "old\r\nout\r\n^[0m^]133;A!\r\n^]133;P;k=s!^]133;B!")
        t.marks.promptRows = 4
        #expect(!shown(t, 60).contains("old"))
        t.marks.running = true
        #expect(shown(t, 80) == plain)
    }

    @Test func putBackInOrder() {
        var t = TerminalScreen(columns: 80, rows: 3, main: .init(text: d("one\r\ntwo\r\n"), row: 2, column: 4, pen: "0", keys: 0, shape: 0))
        #expect(s(t.sequences(columns: 80, rows: 3)) == "one\r\ntwo\r\n^[0m^[0m^[2;4H")
        // Another size: the blank rows go, the cursor stays behind the text.
        #expect(s(t.sequences(columns: 60, rows: 3)) == "one\r\ntwo^[0m^[0m")
        t.full = .init(text: d("^[7mbar^[0m"), row: 3, column: 1, pen: "0;7", keys: 1, shape: 2)
        t.modes = TerminalModes(on: [1000, 1006], off: [25], ansi: [4])
        t.region = "1;2"
        #expect(s(t.sequences(columns: 80, rows: 3)) == "one\r\ntwo\r\n^[0m^[0m^[2;4H^[?1049h^[0m^[2J^[H^[7mbar^[0m^[?25l^[?1000h^[?1006h^[4h^[1;2r^[>1u^[2 q^[0m^[0;7m^[3;1H")
        #expect(s(t.sequences(columns: 60, rows: 3)) == "one\r\ntwo^[0m^[0m^[?1049h^[0m^[2J^[H^[?25l^[?1000h^[?1006h^[4h^[>1u^[2 q^[0m^[0;7m")
    }

    @Test func survivesBeingSaved() throws {
        var t = TerminalScreen(columns: 80, rows: 24, main: .init(text: Data([0xFF, 0, 0x1B])))
        t.unfinished = d("^[38;2")
        t.marks.known = true
        t.typed = [.init("$ ls", before: "x")]
        t.reports = [ProgramReport(state: .blocked, kind: .permission, app: "claude")]
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        #expect(try PropertyListDecoder().decode(TerminalScreen.self, from: e.encode(t)) == t)
    }

    @Test(arguments: [
        ("plain text\n", 0), ("", 0), ("a^[31mb", 0), ("a^[38;2;1", 8), ("a^", 1), ("a^[", 2), ("^]0;title\u{7}", 0), ("^]0;title", 9),
        ("^]8;;https://x.dev^\\link", 0), ("^]8;;https://x.dev^", 19), ("^(B", 0), ("^(", 2), ("^P$qm^\\", 0), ("x^[?2004h^[?1", 4), ("^]0;a^[31", 4),
    ]) func theEndOfARead(_ text: String, _ rest: Int) {
        #expect(d(text).withUnsafeBytes { TerminalScreen.unfinished($0) } == rest)
    }

    @Test func aCharacterCutInTwo() {
        let all = Array("中😀".utf8)
        for n in 0...all.count {
            let rest = [0, 1, 2, 0, 1, 2, 3, 0][n]
            #expect(Array(all[..<n]).withUnsafeBytes { TerminalScreen.unfinished($0) } == rest)
        }
    }
}
