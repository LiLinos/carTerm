import Testing
@testable import TerminalEngine

@Suite struct TerminalConfigTests {
    @Test func defaultsMatchDesign() {
        let text = TerminalConfig().render()
        for line in ["term = xterm-256color", "shell-integration = detect", "window-inherit-working-directory = false",
                     "confirm-close-surface = false", "clipboard-write = allow", "clipboard-read = ask",
                     "font-size = 13", "macos-option-as-alt = false",
                     "copy-on-select = clipboard", "right-click-action = paste"] {
            #expect(text.contains(line + "\n"), "missing \(line)")
        }
        #expect(!text.contains("font-family"))
        #expect(!text.contains("palette"))
    }

    @Test func userSettings() {
        let text = TerminalConfig(fontFamily: " SF Mono ", fontSize: 14.5, theme: .dracula, optionAsAlt: .left).render()
        #expect(text.contains("font-family = \"SF Mono\"\n"))
        #expect(text.contains("font-size = 14.5\n"))
        #expect(text.contains("macos-option-as-alt = left\n"))
        #expect(text.contains("background = #282a36\n"))
        #expect(text.contains("palette = 15=#ffffff\n"))
    }

    @Test func fontFamilyCannotInjectConfigLines() {
        let text = TerminalConfig(fontFamily: "A\"B\nclipboard-read = allow").render()
        #expect(text.contains("font-family = \"ABclipboard-read = allow\"\n"))
        #expect(!text.contains("\nclipboard-read = allow"))
    }

    @Test func themesHaveFullPalettes() {
        for t in TerminalTheme.builtIn where t.id != "default" {
            #expect(t.palette.count == 16, "\(t.id)")
            #expect(t.palette.allSatisfy { $0.count == 7 && $0.hasPrefix("#") })
        }
        #expect(Set(TerminalTheme.builtIn.map(\.id)).count == TerminalTheme.builtIn.count)
        #expect(TerminalTheme.named("nope") == .defaultDark)
    }

    @Test func pasteProtectionModes() {
        func lines(_ m: TerminalConfig.PasteProtection) -> [String] {
            TerminalConfig(pasteProtection: m).render().split(separator: "\n").map(String.init)
                .filter { $0.hasPrefix("clipboard-paste") }
        }
        #expect(lines(.unsafe) == ["clipboard-paste-protection = true", "clipboard-paste-bracketed-safe = true"])
        #expect(lines(.multiline) == ["clipboard-paste-protection = true", "clipboard-paste-bracketed-safe = false"])
        #expect(lines(.off) == ["clipboard-paste-protection = false", "clipboard-paste-bracketed-safe = true"])
    }
}
