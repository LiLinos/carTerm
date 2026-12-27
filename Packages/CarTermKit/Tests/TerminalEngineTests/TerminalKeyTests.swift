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

    /// On the keyboard of another device (§21.12).
    @Test func typedKeys() {
        func key(_ s: String) -> TerminalKey? { TerminalKey(s, typed: true) }
        #expect(key("alt+B").map { $0.meta == "B" } == true && key("alt+.")?.meta == "." && key("alt+b") != key("alt+B"))
        #expect(key("ctrl+[").map { $0.control && $0.code == 0x21 } == true && key("ctrl+\\")?.code == 0x2A && key("ctrl+space")?.control == true)
        #expect(key("f5")?.code == 0x60 && key("insert")?.code == 0x72 && key("shift+home")?.shift == true)
        #expect(key("ctrl+alt+shift+left").map { $0.control && $0.option && $0.shift && $0.code == 0x7B } == true && key("alt+backspace")?.option == true)
        for bad in ["", "c", "cmd+c", "alt+", "alt+é", "ctrl+", "ctrl+1", "shift+c", "ctrl+shift+c", "f11", "+", "alt+ab"] { #expect(key(bad) == nil, "\(bad)") }
    }
}
