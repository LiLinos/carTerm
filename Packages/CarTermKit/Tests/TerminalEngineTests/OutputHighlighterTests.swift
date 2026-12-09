import Foundation
import Testing
@testable import TerminalEngine

@Suite struct OutputHighlighterTests {
    let p = HighlightPalette.dark

    func run(_ h: OutputHighlighter, _ s: String, palette: HighlightPalette? = .dark) -> String {
        let bytes = Array(s.utf8)
        let out = bytes.withUnsafeBytes { h.process($0, palette: palette) }
        return out.map { String(decoding: $0, as: UTF8.self) } ?? s
    }
    func hl(_ s: String) -> String { run(OutputHighlighter(), s) }
    func c(_ rgb: HighlightPalette.RGB, _ s: String) -> String { "\u{1B}[38;2;\(rgb.r);\(rgb.g);\(rgb.b)m\(s)\u{1B}[39m" }
    /// Removes exactly the sequences the highlighter adds.
    func strip(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[38;2;\\d+;\\d+;\\d+m", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{1B}[39m", with: "")
    }

    @Test func lsLongLine() {
        let line = "drwxr-xr-x@  9 africarlee  staff   288 Oct 14 10:54 .android\r\n"
        let out = hl(line)
        // d r w x | r - x | r - x
        #expect(out.hasPrefix(c(p.kind, "d") + c(p.info, "r") + c(p.warn, "w") + c(p.error, "x") + c(p.info, "r") + "-" + c(p.error, "x")))
        #expect(out.contains(c(p.number, "288")))
        #expect(out.contains(c(p.datetime, "Oct")))
        #expect(out.contains(c(p.datetime, "10:54")))
        #expect(strip(out) == line)
        // Directory and link names are blue; file names stay plain.
        #expect(out.contains(c(p.info, ".android")))
        #expect(hl("lrwxr-xr-x  1 a staff  25 Nov 23 07:21 projects -> /srv/x\n").contains(c(p.info, "projects -> /srv/x")))
        let file = hl("-rw-r--r--@  1 a  staff  41 Mar  4  2026 .bashrc\n")
        #expect(file.hasSuffix(" .bashrc\n"))
        #expect(strip(file) == "-rw-r--r--@  1 a  staff  41 Mar  4  2026 .bashrc\n")
    }

    @Test func keywordsAndTokens() {
        #expect(hl("Error: permission denied\n") == c(p.error, "Error") + ": " + c(p.info, "permission") + " " + c(p.error, "denied") + "\n")
        #expect(hl("warning: deprecated\n").contains(c(p.warn, "warning")))
        #expect(hl("Tests passed, all OK\n").contains(c(p.success, "passed")))
        #expect(hl("listen 192.168.1.20:22 on 2026-11-25 04:46:24\n").contains(c(p.datetime, "192.168.1.20:22")))
        #expect(hl("2026-11-25 04:46:24 started\n").hasPrefix(c(p.datetime, "2026-11-25 04:46:24")))
        #expect(hl("see https://example.com/a?b=1 now").contains(c(p.info, "https://example.com/a?b=1")))
        #expect(hl("cat /etc/hosts ~/x ./a ../b").contains(c(p.path, "/etc/hosts")))
        #expect(hl("cat /etc/hosts ~/x ./a ../b").contains(c(p.path, "~/x")))
        #expect(hl("ls -al --color=auto").contains(c(p.option, "-al")))
        #expect(hl("ls -al --color=auto").contains(c(p.option, "--color=auto")))
        #expect(hl("echo \"hi there\" 'x'").contains(c(p.string, "\"hi there\"")))
        #expect(hl("used 42% of 0x1F").contains(c(p.number, "42%")))
        #expect(hl("used 42% of 0x1F").contains(c(p.number, "0x1F")))
    }

    @Test func leavesWordsAndIdentifiersAlone() {
        // No colour inside words, file names or versions glued to letters.
        #expect(hl("errorless v2 abc123 file.txt") == "errorless v2 abc123 file.txt")
        #expect(hl("a-b well-known") == "a-b well-known")
    }

    @Test func programColoursArePreserved() {
        // ls --color: the coloured name stays as the program drew it; after the reset, plain
        // text is coloured again.
        let s = "\u{1B}[01;34merror_dir\u{1B}[0m error\n"
        #expect(hl(s) == "\u{1B}[01;34merror_dir\u{1B}[0m " + c(p.error, "error") + "\n")
        // 38;2 / 38;5 set the foreground too; 48 (background) alone does not.
        #expect(hl("\u{1B}[38;5;208merror\u{1B}[39m") == "\u{1B}[38;5;208merror\u{1B}[39m")
        #expect(hl("\u{1B}[48;5;1merror") == "\u{1B}[48;5;1m" + c(p.error, "error"))
        // Reverse video is left alone.
        #expect(hl("\u{1B}[7merror\u{1B}[27m") == "\u{1B}[7merror\u{1B}[27m")
    }

    func run(_ h: OutputHighlighter, _ s: String, fullScreen: Bool) -> String {
        let out = Array(s.utf8).withUnsafeBytes { h.process($0, palette: .dark, fullScreen: fullScreen) }
        return out.map { String(decoding: $0, as: UTF8.self) } ?? s
    }

    @Test func fullScreenPrograms() {
        // tmux / vim (alternate screen): coloured by default, plain when that is switched off.
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}[?1049h", fullScreen: true) == "\u{1B}[?1049h")
        #expect(run(h, "error 42\r\n", fullScreen: true) == c(p.error, "error") + " " + c(p.number, "42") + "\r\n")
        #expect(run(h, "error 42\r\n", fullScreen: false) == "error 42\r\n")
        _ = run(h, "\u{1B}[?1049l", fullScreen: false)
        #expect(run(h, "error", fullScreen: false) == c(p.error, "error"))
    }

    @Test func escapeSequencesWithIntermediates() {
        // ESC ( 0 switches to line drawing (tmux borders); its final byte is not text.
        #expect(hl("\u{1B}(0qqq\u{1B}(B error") == "\u{1B}(0qqq\u{1B}(B " + c(p.error, "error"))
        #expect(hl("\u{1B}(0") == "\u{1B}(0")
        #expect(hl("\u{1B}#8") == "\u{1B}#8")
        // Split across reads.
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}(") == "\u{1B}(")
        #expect(run(h, "0 1") == "0 " + c(p.number, "1"))
    }

    @Test func stateSurvivesChunkBoundaries() {
        // An escape sequence split across reads keeps its meaning.
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}[3") == "\u{1B}[3")
        #expect(run(h, "1merror") == "1merror")          // still red from the program
        #expect(run(h, "\u{1B}[0m error") == "\u{1B}[0m " + c(p.error, "error"))
        // An OSC title containing words is not touched, even split.
        let h2 = OutputHighlighter()
        #expect(run(h2, "\u{1B}]0;error ") == "\u{1B}]0;error ")
        #expect(run(h2, "42\u{07}ok") == "42\u{07}" + c(p.success, "ok"))
    }

    @Test func passThroughCases() {
        // Disabled, bulk output, and bytes that are not UTF-8 (a character split by the read).
        #expect(run(OutputHighlighter(), "error", palette: nil) == "error")
        let big = String(repeating: "error ", count: 3000)
        #expect(run(OutputHighlighter(), big) == big)
        let split: [UInt8] = Array("error ".utf8) + [0xE4, 0xBD]     // first two bytes of 你
        let out = split.withUnsafeBytes { OutputHighlighter().process($0, palette: .dark) }
        #expect(out == nil || out.map(Array.init) == split)
        // Text survives untouched apart from the added sequences.
        let sample = "total 1744\r\n-rw-r--r--  1 root wheel  41 Mar  4  2026 .bashrc\r\nfatal: not a git repository\r\n"
        #expect(strip(hl(sample)) == sample)
    }

    @Test func paletteContrast() {
        for c in HighlightPalette.dark.all {
            #expect(TerminalConfigTests.contrast(c.hex, "#09090b") >= 4.5, "dark \(c.hex)")
        }
        for c in HighlightPalette.light.all {
            #expect(TerminalConfigTests.contrast(c.hex, "#ffffff") >= 4.5, "light \(c.hex)")
        }
    }

    // MARK: Triggers (technical-design.md §17.3)

    typealias Tap = (highlights: [UserHighlight], lines: Bool, partial: Bool)
    func rule(_ pattern: String, fg: UInt32? = nil, bg: UInt32? = nil) -> UserHighlight {
        UserHighlight(id: UUID(), regex: try! NSRegularExpression(pattern: pattern),
                      foreground: fg.map(HighlightPalette.RGB.init), background: bg.map(HighlightPalette.RGB.init))
    }
    func run(_ h: OutputHighlighter, _ s: String, tap: Tap, palette: HighlightPalette? = .dark) -> String {
        let d = Data(s.utf8)
        return d.withUnsafeBytes { h.process($0, palette: palette, triggers: tap).map { String(decoding: $0, as: UTF8.self) } ?? s }
    }
    let fgOn = "\u{1B}[38;2;1;2;3m", bgOn = "\u{1B}[48;2;4;5;6m", fgOff = "\u{1B}[39m", bgOff = "\u{1B}[49m"

    @Test func aUserHighlightOverridesTheBuiltInColours() {
        let p = HighlightPalette.dark
        let tap: Tap = ([rule("disk .* failed", fg: 0x010203)], false, false)
        // "failed" alone is red by the built-in rules; inside the user's match it is the user's.
        #expect(run(OutputHighlighter(), "disk sda failed now\n", tap: tap) == "\(fgOn)disk sda failed\(fgOff) now\n")
        // Outside the match the built-in rules go on.
        #expect(run(OutputHighlighter(), "error: disk sda failed\n", tap: tap) == "\(c(p.error, "error")): \(fgOn)disk sda failed\(fgOff)\n")
        // With the built-in colouring switched off, the user's still applies.
        #expect(run(OutputHighlighter(), "error: disk sda failed\n", tap: tap, palette: nil) == "error: \(fgOn)disk sda failed\(fgOff)\n")
        #expect(run(OutputHighlighter(), "nothing to see\n", tap: tap, palette: nil) == "nothing to see\n")
    }

    @Test func aBackgroundAloneKeepsTheBuiltInTextColours() {
        let p = HighlightPalette.dark
        let tap: Tap = ([rule("job \\d+ failed", bg: 0x040506)], false, false)
        #expect(run(OutputHighlighter(), "job 42 failed\n", tap: tap)
            == "\(bgOn)job \(c(p.number, "42")) \(c(p.error, "failed"))\(bgOff)\n")
        let both: Tap = ([rule("job \\d+", fg: 0x010203, bg: 0x040506)], false, false)
        #expect(run(OutputHighlighter(), "job 42\n", tap: both, palette: nil) == "\(fgOn)\(bgOn)job 42\(fgOff)\(bgOff)\n")
    }

    @Test func earlierUserRulesClaimTheirTextFirst() {
        let tap: Tap = ([rule("abc", fg: 0x010203), rule("bcd|xyz", bg: 0x040506)], false, false)
        // "bcd" overlaps the first rule's "abc": the second rule only gets "xyz".
        #expect(run(OutputHighlighter(), "abcd xyz\n", tap: tap, palette: nil) == "\(fgOn)abc\(fgOff)d \(bgOn)xyz\(bgOff)\n")
    }

    @Test func userHighlightsLeaveProgramColoursAndFullScreenAlone() {
        let tap: Tap = ([rule("failed", fg: 0x010203)], false, false)
        // The program set a foreground, or a background: its text is not touched.
        #expect(run(OutputHighlighter(), "\u{1B}[32mfailed\u{1B}[0m failed\n", tap: tap, palette: nil)
            == "\u{1B}[32mfailed\u{1B}[0m \(fgOn)failed\(fgOff)\n")
        #expect(run(OutputHighlighter(), "\u{1B}[44mfailed\u{1B}[49m failed\n", tap: tap, palette: nil)
            == "\u{1B}[44mfailed\u{1B}[49m \(fgOn)failed\(fgOff)\n")
        // A full-screen program's screen is not output.
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}[?1049hfailed", tap: tap, palette: nil) == "\u{1B}[?1049hfailed")
        #expect(run(h, "\u{1B}[?1049lfailed", tap: tap, palette: nil) == "\u{1B}[?1049l\(fgOn)failed\(fgOff)")
        // Bulk output passes through.
        let big = String(repeating: "failed ", count: 3000)
        #expect(run(OutputHighlighter(), big, tap: tap, palette: nil) == big)
    }

    /// Lines as the triggers get them.
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var got: [String] = []
        func add(_ lines: [[UInt8]], _ unfinished: [UInt8]?) {
            lock.withLock {
                got += lines.map { String(decoding: $0, as: UTF8.self) }
                if let unfinished { got.append("…" + String(decoding: unfinished, as: UTF8.self)) }
            }
        }
        var all: [String] { lock.withLock { got } }
    }
    func lines(_ chunks: [String], partial: Bool = false) -> [String] {
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        for s in chunks { _ = run(h, s, tap: ([], true, partial), palette: nil) }
        return sink.all
    }

    /// Lines come only when a trigger asks, or while the terminal itself asks (a login).
    @Test func linesComeWithoutATriggerOnlyWhenAskedFor() {
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        _ = run(h, "nobody asked\n", tap: ([], false, false), palette: nil)
        #expect(sink.all.isEmpty)
        h.linesAlways = true
        _ = run(h, "me@nas's password: \nWelcome\n", tap: ([], false, false), palette: nil)
        #expect(sink.all == ["me@nas's password: ", "Welcome"])
        h.linesAlways = false
        _ = run(h, "later\n", tap: ([], false, false), palette: nil)
        #expect(sink.all.count == 2)
    }

    @Test func linesAreAssembledWithoutEscapeSequences() {
        #expect(lines(["one\ntwo\r\nthree"]) == ["one", "two"])
        // Split across reads, with colours in between, and a UTF-8 character cut in two.
        #expect(lines(["build \u{1B}[31mfai", "led\u{1B}[0m in 3s\n"]) == ["build failed in 3s"])
        let cut = Array("好的\n".utf8)
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        for part in [Data(cut[0..<2]), Data(cut[2...])] { part.withUnsafeBytes { _ = h.process($0, palette: nil, triggers: ([], true, false)) } }
        #expect(sink.all == ["好的"])
        // A carriage return without a line feed: the line is written over (a progress bar).
        #expect(lines(["10%\r50%\r100% done\n"]) == ["100% done"])
        // Backspace removes what was typed.
        #expect(lines(["lss\u{08} -l\n"]) == ["ls -l"])
        // Empty lines are not reported; a long line is cut.
        #expect(lines(["\n\n"]).isEmpty)
        #expect(lines([String(repeating: "x", count: 5000) + "\n"]).first?.utf8.count == OutputHighlighter.maxLine)
        // Nothing from a full-screen program.
        #expect(lines(["\u{1B}[?1049hstatus line\nmore\n\u{1B}[?1049lback\n"]) == ["back"])
    }

    @Test func anUnfinishedLineIsOfferedWhenAskedFor() {
        #expect(lines(["Password:"]).isEmpty)
        #expect(lines(["Password:"], partial: true) == ["…Password:"])
        #expect(lines(["a\nPass", "word:"], partial: true) == ["a", "…Pass", "…Password:"])
        // After a bare carriage return nothing stands there yet.
        #expect(lines(["50%\r"], partial: true) == ["…50%"] || lines(["50%\r"], partial: true).isEmpty)
        // Without a sink asked for, lines are not built at all.
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        _ = run(h, "one\n", tap: ([], false, false), palette: nil)
        #expect(sink.all.isEmpty)
    }

    @Test func bulkByRate() {
        final class Clock: @unchecked Sendable { var now: UInt64 = 5_000_000_000_000 }
        let t = Clock()
        let h = OutputHighlighter()
        h.clock = { t.now }
        let line = "error: build 42 failed at /src/main.c\n"          // 38 bytes, coloured
        let ms: UInt64 = 1_000_000
        // A flood, all within one window: coloured until 25.6 KB, then passed through.
        var outs: [String] = []
        for _ in 0..<1000 { outs.append(run(h, line)); t.now += 10_000 }     // 38 KB in 10 ms
        #expect(outs[0] != line && outs[100] != line)
        #expect(outs[700] == line && outs[999] == line)
        // Still fast in the next window: stays plain from its first read on.
        t.now += 100 * ms
        #expect(run(h, line) == line)
        // A pause: the next output is coloured again.
        t.now += 500 * ms
        #expect(run(h, line) != line)
        // Steady but readable output (1 KB every 50 ms, 20 KB/s) is never held back.
        var plain = 0
        for _ in 0..<80 {
            for _ in 0..<27 { if run(h, line) == line { plain += 1 } }
            t.now += 50 * ms
        }
        #expect(plain == 0)
        // The trigger highlights pause with it.
        let tap = (highlights: [UserHighlight(id: UUID(), regex: try! NSRegularExpression(pattern: "failed"), foreground: p.error, background: nil)],
                   lines: false, partial: false)
        func runTap(_ s: String) -> String {
            let out = Array(s.utf8).withUnsafeBytes { h.process($0, palette: nil, triggers: tap) }
            return out.map { String(decoding: $0, as: UTF8.self) } ?? s
        }
        t.now += 500 * ms
        #expect(runTap(line) != line)
        for _ in 0..<800 { _ = runTap(line) }
        #expect(runTap(line) == line)
    }
}
