import Foundation
import Testing
@testable import TerminalEngine

@Suite struct LastOutputTests {
    private func marks(_ stream: String...) -> CommandMarks {
        let h = OutputHighlighter()
        for s in stream { _ = Array(s.utf8).withUnsafeBytes { h.process($0, colours: false, triggers: ([], false, false)) } }
        return h.commandMarks
    }
    private func find(_ screen: String, _ typed: [String], _ m: CommandMarks = CommandMarks()) -> LastOutput.Found? {
        LastOutput.find(lines: screen.components(separatedBy: "\n"), typed: typed.map { .init($0) }, marks: m)
    }

    /// A server without carTerm's integration: only what was on the screen at Return.
    @Test func withoutMarks() {
        let screen = "me@web:~$ ls\na  b\nme@web:~$ tail -n 2 x.log\nline 1\nline 2\nme@web:~$"
        #expect(find(screen, ["me@web:~$ ls", "me@web:~$ tail -n 2 x.log"]) == .init(command: "me@web:~$ tail -n 2 x.log", text: "line 1\nline 2", rowsBelow: 0))
        // The echo lagged behind the fingers: the prompt alone, or half the command.
        #expect(find(screen, ["me@web:~$", "me@web:~$ tai"])?.text == "line 1\nline 2")
        // A command that printed nothing: the one before it.
        #expect(find("me@web:~$ make\nok\nme@web:~$ cd src\nme@web:~/src$", ["me@web:~$ make", "me@web:~$ cd src"])?.text == "ok")
        // Return on an empty prompt.
        #expect(find("me@web:~$ make\nok\n\nme@web:~$\nme@web:~$", ["me@web:~$ make", "me@web:~$"])?.text == "ok")
        // Still running: all so far, the unfinished line too.
        #expect(find("me@web:~$ make\ncc a.c\ncc b", ["me@web:~$ make"])?.text == "cc a.c\ncc b")
        #expect(find("me@web:~$ sleep 9\n", ["me@web:~$ sleep 9"]) == nil)
        // Python, a database.
        #expect(find(">>> 1/3\n0.333\n>>>", [">>> 1/3"])?.text == "0.333")
        // Cleared, or never seen.
        #expect(find("me@web:~$", ["me@web:~$ make"]) == nil)
        #expect(find("", []) == nil)
    }

    /// Lines typed in vim are nowhere in the shell's text: the command before them.
    @Test func linesTypedInAProgram() {
        #expect(find("me@web:~$ make\nok\nme@web:~$ vim x\nme@web:~$", ["me@web:~$ make", "me@web:~$ vim x", "int main() {", "}"])?.text == "ok")
    }

    /// What the shells send, with carTerm's marks.
    @Test func marksInTheStream() {
        let prompt = "\u{1B}]133;A\u{07}me@web:~$ \u{1B}]133;B\u{07}"
        let m = marks(prompt, "ls\r\n\u{1B}]133;C\u{07}a\r\nb\r\n\u{1B}]133;D;0\u{07}" + prompt)
        #expect(m.known && !m.running && m.lines == 2 && m.promptRows == 1 && m.prompt == "me@web:~$ " && !m.unfinished)
        #expect(marks(prompt, "x\r\n\u{1B}]133;C\u{07}a\r\n").running)
        // Cut anywhere, and ended with ESC \.
        #expect(marks("\u{1B}]13", "3;", "A\u{1B}", "\\$ \u{1B}]133;B\u{1B}\\").prompt == "$ ")
        // Two rows, a blank line first (starship).
        let two = marks("\u{1B}]133;A\u{07}\r\n~/shop main\r\n❯ \u{1B}]133;B\u{07}")
        #expect(two.promptRows == 3 && two.prompt == "❯ ")
        // powerlevel10k: no end, and all of it again at a new width.
        let first = "\u{1B}]133;A\u{07}\r\u{1B}[J\r\n\r\n\u{1B}[A+-- ~ --+\r\n+- ", again = "\r\r\u{1B}[A\u{1B}[A\u{1B}[J\r\n\r\n\u{1B}[A+-- ~ -+\r\n+- "
        #expect(marks(first).promptRows == 3)
        #expect(marks(first, again, again, again).promptRows == 3)
        #expect(marks(first, "\u{1B}[H\u{1B}[2J+-- ~ --+\r\n+- ").promptRows == 2)
        // …and the output before it is found, though the line of the command was drawn anew too.
        let ls = marks("\u{1B}]133;A\u{07}+- ls\r\n\u{1B}]133;C\u{07}a\r\nb\r\n\u{1B}]133;D;0\u{07}" + first, again)
        #expect(find("> ls\na\nb\n\n+-- ~ -+\n+-", ["+- ls"], ls)?.text == "a\nb")
        // Not from a full-screen program.
        #expect(!marks("\u{1B}[?1049h\u{1B}]133;A\u{07}").known)
    }

    /// How a click may move the shell's cursor (§13 点击移动光标).
    @Test func clicks() {
        #expect(marks("\u{1B}]133;A;carterm=click\u{07}% ").click == .click)
        #expect(marks("\u{1B}]133;A;aid=7;carterm=keys;redraw=0\u{1B}\\$ ").click == .keys)
        #expect(marks("\u{1B}]133;A;carterm=click\u{07}% \u{1B}]133;C\u{07}\u{1B}]133;D;0\u{07}\u{1B}]133;A\u{07}$ ").click == nil)
        #expect(marks("\u{1B}]133;A;carterm=later\u{07}% ").click == nil)
    }

    /// Output that does not end its line: `curl` of some JSON.
    @Test func unfinishedLines() {
        let bash = marks("\u{1B}]133;C\u{07}{\"ok\":true}\u{1B}]133;D;0\u{07}\u{1B}]133;A\u{07}me@web:~$ \u{1B}]133;B\u{07}")
        #expect(bash.unfinished)
        #expect(find("me@web:~$ curl x\n{\"ok\":true}me@web:~$", ["me@web:~$ curl x"], bash)?.text == "{\"ok\":true}")
        #expect(find("me@web:~$ curl x\n{\"ok\":true}me@web:~$ ", ["me@web:~$ curl x"], bash)?.text == "{\"ok\":true}")
        // zsh marks the end itself, with or without carTerm's marks; the blanks after its mark
        // reach the next row, which the terminal takes for the same line.
        let end = "\u{1B}[1m\u{1B}[7m%\u{1B}[27m\u{1B}[1m\u{1B}[0m          \r \r"
        let zsh = marks("{\"ok\":true}" + end + "me@mac % ")
        #expect(zsh.unfinished)
        #expect(!marks("done\r\n" + end + "me@mac % ").unfinished)
        let blanks = String(repeating: " ", count: 30)
        #expect(find("me@mac % curl x\n{\"ok\":true}%\(blanks)me@mac %", ["me@mac % curl x"], zsh)?.text == "{\"ok\":true}")
        #expect(find("me@mac % df\n 71%\nme@mac %", ["me@mac % df"], marks("71%\r\n" + end))?.text == " 71%")
        // Then a command that prints nothing: still the one before.
        let line = "{\"ok\":true}%\(blanks)me@mac % cd x"
        let typed = [LastOutput.Typed("me@mac % curl x"), .init(line, before: LastOutput.unfinished(in: line, zsh))]
        #expect(LastOutput.find(lines: ["me@mac % curl x", line, "me@mac x %"], typed: typed, marks: marks(end))?.text == "{\"ok\":true}")
        // A theme with a prompt of two rows.
        let two = marks("\u{1B}]133;C\u{07}{}" + end + "\u{1B}]133;D;0\u{07}\u{1B}]133;A\u{07}~/shop\r\n❯ \u{1B}]133;B\u{07}")
        #expect(find("❯ curl x\n{}%\(blanks)~/shop\n❯", ["❯ curl x"], two)?.text == "{}")
    }

    @Test func promptsOfSeveralRows() {
        let m = marks("\u{1B}]133;C\u{07}one\r\n\u{1B}]133;D;0\u{07}\u{1B}]133;A\u{07}\r\n~/shop main\r\n❯ \u{1B}]133;B\u{07}")
        let f = find("\n~/shop main\n❯ make\none\n\n~/shop main\n❯", ["❯ make"], m)
        #expect(f == .init(command: "❯ make", text: "one", rowsBelow: 2))
        // The theme draws the finished prompt anew, shorter: by the number of lines.
        #expect(find("$ make\none\n\n~/shop main\n❯", ["❯ make"], m)?.text == "one")
        // More than the history holds: what is left, and that it is not all.
        let long = marks("\u{1B}]133;C\u{07}1\r\n2\r\n3\r\n4\r\n\u{1B}]133;D;0\u{07}\u{1B}]133;A\u{07}$ \u{1B}]133;B\u{07}")
        let cut = find("3\n4\n$", ["$ seq 4"], long)
        #expect(cut?.text == "3\n4" && cut?.isCut == true)
    }

    /// A prompt drawn again for another size, by a theme that never says where it ends (§4.4).
    @Test func promptEndMissing() {
        let end = "\u{1B}]133;B\u{07}", go = "\u{1B}]133;P;k=s\u{07}"
        func missing(_ before: String, _ redraw: String) -> String? {
            let h = OutputHighlighter()
            func feed(_ s: String) { _ = Array(s.utf8).withUnsafeBytes { h.process($0, colours: false, triggers: ([], false, false)) } }
            feed(before)
            h.promptBegins()
            feed(redraw)
            return h.promptEnd.map { String(decoding: $0, as: UTF8.self) }
        }
        let a = "\u{1B}]133;A\u{07}"
        #expect(missing(a + "~/shop\r\n❯ ", "\r\u{1B}[A\u{1B}[J~/shop\r\n❯ ") == end + go)
        #expect(missing(a + "% ", "\r\u{1B}[J% ") == end)
        // Said by the shell itself, a command running, a program that has the screen, the
        // middle of a sequence, a shell without marks: nothing to add.
        #expect(missing(a + "% " + end, "\r\u{1B}[J" + a + "% " + end) == nil)
        #expect(missing(a + "% " + end + "make\r\n\u{1B}]133;C\u{07}one", "two") == nil)
        #expect(missing(a + "% \u{1B}[?1049h", "text") == nil)
        #expect(missing(a + "% ", "\r\u{1B}[") == nil)
        #expect(missing("$ ", "\r$ ") == nil)
    }

    /// `ssh` typed in a local tab: the shell over there has its own prompt.
    @Test func aShellInAShell() {
        let running = marks("\u{1B}]133;A\u{07}me@mac % \u{1B}]133;B\u{07}ssh web\r\n\u{1B}]133;C\u{07}me@web:~$ ls\r\na\r\nme@web:~$ ")
        #expect(find("me@mac % ssh web\nme@web:~$ ls\na\nme@web:~$", ["me@mac % ssh web", "me@web:~$ ls"], running)?.text == "a")
    }

    @Test func aHeldTerminalWaits() async throws {
        let bridge = HostIOBridge()
        final class Seen: @unchecked Sendable { let lock = NSLock(); var n = 0; func add() { lock.withLock { n += 1 } }; var count: Int { lock.withLock { n } } }
        let seen = Seen()
        bridge.attach(surface: UnsafeMutableRawPointer(bitPattern: 1)!)
        #expect(bridge.hold())
        let t = Thread { for _ in 0..<3 { Array("x".utf8).withUnsafeBytes { bridge.output($0) { _, _ in seen.add() } } } }
        t.start()
        try await Task.sleep(for: .milliseconds(80))
        #expect(seen.count == 0)
        bridge.resume()
        for _ in 0..<100 where seen.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(seen.count == 3)
        // Closed while held: the reader does not wait for good.
        #expect(bridge.hold())
        _ = bridge.detach()
        Array("x".utf8).withUnsafeBytes { bridge.output($0) { _, _ in seen.add() } }
        #expect(seen.count == 3)
    }
}
