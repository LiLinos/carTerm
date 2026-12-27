import Testing
@testable import TerminalEngine

/// Keys pressed for a program (technical-design.md §14.7).
@Suite struct TerminalKeyTests {
    @Test func namesOfKeys() {
        #expect(TerminalKey("enter")?.code == 0x24 && TerminalKey("Return") == TerminalKey("enter"))
        #expect(TerminalKey("ctrl+c").map { $0.code == 8 && $0.control && $0.character == "c" } == true)
        #expect(TerminalKey("shift+tab").map { $0.shift && $0.code == 0x30 } == true)
        #expect(TerminalKey("up") != nil && TerminalKey("pagedown") != nil && TerminalKey("space")?.character == " ")
        #expect(TerminalKey("ctrl+left").map { $0.control && $0.code == 0x7B } == true && TerminalKey("shift+up")?.shift == true)
        for bad in ["", "c", "cmd+c", "alt+x", "ctrl+", "ctrl+1", "ctrl+enter", "ctrl+escape", "shift+c", "ctrl+shift+c", "f13", "+"] {
            #expect(TerminalKey(bad) == nil, "\(bad)")
        }
    }
}
