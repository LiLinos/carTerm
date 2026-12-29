import Foundation
import Testing
@testable import SessionCore

@Suite struct HandoffTests {
    @Test func saysWhereItComesFrom() {
        let h = Handoff(place: "debian_NAS", directory: "~/proj", command: "make test", code: 2, seconds: 14.2, text: "\nerror: no rule   \n\n")
        let lines = h.prompt.components(separatedBy: "\n")
        #expect(lines[0].hasPrefix("debian_NAS:~/proj `make test`"))
        #expect(lines[0].contains("2") && lines[0].contains("14"))
        #expect(Array(lines[1...]) == ["```", "error: no rule", "```", ""])
        // Nothing known but the place.
        #expect(Handoff(place: "nas", text: "x").prompt == "nas\n```\nx\n```\n")
    }

    @Test func aWordWithItAndSeveralAtOnce() {
        var a = Handoff(place: "nas", directory: "~/shop", command: "git diff", text: "+    return round(total, 2)")
        (a.file, a.line, a.comment) = ("src/cart.py", 88, " 这里要四舍六入\u{1B}\n")
        #expect(a.spot == "src/cart.py:88" && a.lineCount == 1)
        #expect(a.prompt == "nas:~/shop src/cart.py:88 `git diff`\n```\n+    return round(total, 2)\n```\n 这里要四舍六入")
        let b = Handoff(place: "本机", text: "x")
        #expect(Handoff.prompt([b]) == b.prompt)
        #expect(Handoff.prompt([a, b, b]) == a.prompt + "\n\n" + b.prompt + "\n" + b.prompt)
        #expect(Handoff.prompt([]) == "")
    }

    @Test func findsTheLineOfADiff() {
        let diff = ["demo % git diff", "diff --git a/src/cart.py b/src/cart.py", "index 1..2 100644", "--- a/src/cart.py", "+++ b/src/cart.py",
                    "@@ -80,6 +84,8 @@ def total(items):", "     s = 0", "", "-    return s", "+    s = s * rate", "+    return s", "\\ No newline at end of file"]
        func at(_ n: Int, _ from: Int = 0) -> String? { DiffPlace.find(Array(diff[from...n])).map { "\($0.file ?? "?"):\($0.line)" } }
        #expect(at(5) == "src/cart.py:84" && at(6) == "src/cart.py:84" && at(7) == "src/cart.py:85")
        // A line that is gone stood before the one that is there now.
        #expect(at(8) == "src/cart.py:86" && at(9) == "src/cart.py:86" && at(10) == "src/cart.py:87")
        // The file's name has scrolled away; then the hunk's head as well.
        #expect(at(10, 5) == "?:87" && at(10, 6) == nil)
        // Not in a hunk.
        #expect(at(4) == nil && at(0) == nil && DiffPlace.find([]) == nil)
        #expect(DiffPlace.find(diff + ["demo % ls"]) == nil)
        #expect(DiffPlace.find(["+++ w/a b.txt\t", "@@ -0,0 +1 @@", "+x"])?.file == "a b.txt")
        #expect(DiffPlace.find(["--- a/x", "+++ /dev/null", "@@ -1 +0,0 @@", "-x"])?.file == nil)
    }

    @Test func fenceOutlastsTheText() {
        #expect(Handoff(place: "a", command: "echo `date`", text: "```swift\nlet x\n```").prompt == "a `` echo `date` ``\n````\n```swift\nlet x\n```\n````\n")
    }

    @Test func nothingThatActsOnTheTerminal() {
        let p = Handoff(place: "a\u{1B}[31m", command: "ls\u{202E}\nrm", text: "one\u{1B}[201~\u{07}\r\ntwo\t3\u{202E}4 👨‍👩‍👧").prompt
        #expect(p == "a[31m `ls ⏎…`\n```\none[201~\ntwo\t34 👨‍👩‍👧\n```\n")
    }

    @Test func longTextKeepsBothEnds() {
        let all = (1...5000).map { "line \($0)" }.joined(separator: "\n")
        let p = Handoff(place: "a", text: all, tab: "A7CDD16B").prompt
        #expect(p.utf8.count < Handoff.limit + 300)
        #expect(p.contains("\nline 1\n") && p.contains("\nline 5000\n") && !p.contains("\nline 2000\n"))
        #expect(p.contains("A7CDD16B"))
        // Every line is there or counted.
        let kept = p.components(separatedBy: "\n").filter { $0.hasPrefix("line ") }.count
        #expect(p.contains(" \(5000 - kept) "))
        // One endless line.
        let one = Handoff(place: "a", text: String(repeating: "字", count: 40_000)).prompt
        #expect(one.utf8.count < Handoff.limit + 300 && one.contains(" … "))
        // Just over: nothing is said twice.
        let few = (1...3).map { _ in String(repeating: "x", count: 6000) }.joined(separator: "\n")
        #expect(Handoff.cut(few, limit: 16_384, tab: nil).utf8.count < 16_384 + 100)
    }

    @Test func promptsComeOff() {
        #expect(Handoff.withoutPrompt("me@host:~/a b$ make test") == "make test")
        #expect(Handoff.withoutPrompt("root@h:/# grep '# x' f") == "grep '# x' f")
        #expect(Handoff.withoutPrompt("(base) me@mac proj % ls") == "ls")
        #expect(Handoff.withoutPrompt("make test") == "make test")
    }

    @Test func knowsAgents() {
        #expect(AgentPrograms.isOne("claude", args: ["claude", "--continue"]))
        #expect(AgentPrograms.isOne("2.1.358", args: ["claude"]))
        #expect(AgentPrograms.isOne("claude-code"))
        // Whose long lines may be folded on a phone.
        for c in ["claude", "less", "man", "git", "/usr/bin/less", "ssh"] { #expect(RunningText.isWritten(by: c)) }
        #expect(RunningText.isWritten(by: "sudo", args: ["sudo", "journalctl", "-f"]))
        for c in ["vim", "htop", "agent-deck", "lazygit", "top"] { #expect(!RunningText.isWritten(by: c)) }
        #expect(AgentPrograms.isOne("node", args: ["node", "/opt/homebrew/bin/codex", "resume"]))
        #expect(AgentPrograms.isOne("node", args: ["node", "--no-warnings", "/usr/lib/node_modules/@google/gemini-cli/dist/index.js"]))
        #expect(AgentPrograms.isOne("bash", args: ["bash", "-c", "claude --resume x"]))
        for (c, a) in [("zsh", ["-zsh"]), ("node", ["node", "server.js"]), ("vim", ["vim", "claude.md"]), ("tail", ["tail", "-f", "codex"]), ("agent-deck", ["agent-deck"]),
                       ("node", ["node", "/Users/me/claude/server.js"])] {
            #expect(!AgentPrograms.isOne(c, args: a), "\(a)")
        }
    }
}
