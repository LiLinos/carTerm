import Foundation
import Testing
@testable import TerminalEngine

/// OSC 7501, the program status protocol (technical-design.md §5.9).
@Suite struct ProgramStatusTests {
    private func scan(_ s: String, cut: Int? = nil) -> [ProgramStatusScanner.Found] {
        var scanner = ProgramStatusScanner()
        let b = Array(s.utf8)
        var out: [ProgramStatusScanner.Found] = []
        var i = 0
        while i < b.count {
            let n = min(cut ?? b.count, b.count - i)
            b[i..<(i + n)].withUnsafeBytes { out += scanner.scan($0) }
            i += n
        }
        return out
    }
    private func report(_ pairs: String) -> ProgramReport? {
        guard case .report(let r)? = scan("\u{1B}]7501;\(pairs)\u{07}").first else { return nil }
        return r
    }
    private func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    /// What Claude Code 2.1.355 sends, in reads of any size.
    @Test func foundWhereverTheReadsCut() {
        let s = "text\u{1B}[31m\u{1B}]7501;?\u{1B}\\\u{1B}[c\u{1B}]0;title\u{07}"
            + "\u{1B}]7501;state=blocked:app=claude-code:kind=permission:msg=\(b64("approve Bash: touch 文件"))\u{1B}\\"
            + "\u{1B}\u{1B}]7501;state=clear\u{07}\u{1B}c$ "
        let want: [ProgramStatusScanner.Found] = [
            .query, .report(ProgramReport(state: .blocked, kind: .permission, app: "claude-code", message: "approve Bash: touch 文件")),
            .report(ProgramReport(state: nil)), .reset,
        ]
        for cut in 1...40 { #expect(scan(s, cut: cut) == want, "\(cut)") }
        #expect(scan(s) == want)
    }

    @Test func brokenSequencesAreLeftBehind() {
        let ok = "\u{1B}]7501;state=done\u{07}"
        let done: [ProgramStatusScanner.Found] = [.report(ProgramReport(state: .done))]
        #expect(scan("\u{1B}]7501;state=working\u{1B}[m" + ok) == done)          // cut off by another sequence
        #expect(scan("\u{1B}]7501;state=working" + ok) == done)
        #expect(scan("\u{1B}]7501;state=working\u{18}\u{07}" + ok) == done)      // CAN
        #expect(scan("\u{1B}]7501;state=working:x=" + String(repeating: "a", count: 5000) + "\u{07}" + ok) == done)
        #expect(scan("\u{1B}]75010;state=done\u{07}\u{1B}]750;x\u{07}").isEmpty)
    }

    @Test func keysAreChecked() {
        #expect(report("state=working:progress=40") == ProgramReport(state: .working, progress: 40))
        #expect(report("state=working:progress=140:kind=auth:new=1:bad;=x:novalue") == ProgramReport(state: .working))
        #expect(report("state=done:progress=40") == ProgramReport(state: .done))
        #expect(report("state=blocked:kind=other") == ProgramReport(state: .blocked))
        #expect(report("state=working:state=error")?.state == .error)            // the last one counts
        #expect(report("state=error:msg=" + b64("fail").replacingOccurrences(of: "=", with: ""))?.message == "fail")
        #expect(report("state=later") == nil && report("app=x") == nil)
        #expect(report("state=idle:id=a/b")?.id == "a/b")
        #expect(report("state=clear:id=a//b") == nil)                            // must not clear everything
        #expect(report("state=clear:id=" + String(repeating: "a/", count: 8) + "a") == nil)
    }

    @Test func textIsUntrusted() {
        #expect(report("state=done:msg=" + b64("two\nlines")) == nil)
        #expect(report("state=done:msg=" + b64("a\u{1B}[31m")) == nil)
        #expect(report("state=done:msg=!!!!")?.message == nil)
        #expect(report("state=done:msg=abcde") == nil)
        #expect(report("state=done:msg=" + b64("abc\u{202E}def"))?.message == "abcdef")
        #expect(report("state=done:title=" + b64(String(repeating: "t", count: 200))) == nil)
    }

    @Test func theMostUrgentRecordShows() {
        var b = ProgramStatusBoard()
        #expect(b.top == nil)
        b.apply(ProgramReport(state: .working, app: "deploy"))
        b.apply(ProgramReport(state: .done, id: "us"))
        #expect(b.top?.state == .working)                                        // still going: not finished yet
        b.apply(ProgramReport(state: .blocked, id: "eu/prod"))
        #expect(b.top?.id == "eu/prod")
        b.apply(ProgramReport(state: nil, id: "eu"))
        #expect(b.top?.state == .working)
        b.programEnded()
        #expect(b.top?.id == "us")
        b.seen()
        #expect(b.top == nil)
        for i in 0..<400 { b.apply(ProgramReport(state: i == 0 ? .blocked : .idle, id: "t\(i)")) }
        #expect(b.top?.state == .idle)                                           // the oldest made room
        b.apply(ProgramReport(state: nil))
        #expect(b.top == nil)
    }
}
