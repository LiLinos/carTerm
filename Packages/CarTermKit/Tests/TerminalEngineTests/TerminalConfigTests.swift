import Foundation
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

    /// WCAG 2 contrast ratio of two #rrggbb colours.
    static func contrast(_ a: String, _ b: String) -> Double {
        func lum(_ h: String) -> Double {
            let v = Int(h.dropFirst(), radix: 16)!
            func lin(_ x: Int) -> Double {
                let c = Double(x & 0xff) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let r: Double = lin(v >> 16), g: Double = lin(v >> 8), b: Double = lin(v)
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        let (x, y) = (lum(a), lum(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test func carTermThemesAreReadable() throws {
        for t in [TerminalTheme.carTermDark, .carTermLight] {
            let bg = try #require(t.background), ui = try #require(t.ui)
            #expect(Self.contrast(try #require(t.foreground), bg) >= 7, "\(t.id) foreground")
            for i in 1...6 { #expect(Self.contrast(t.palette[i], bg) >= 4.5, "\(t.id) ANSI \(i)") }
            for i in 9...14 { #expect(Self.contrast(t.palette[i], bg) >= 4.5, "\(t.id) ANSI \(i)") }
            #expect(Self.contrast(t.selectionForeground!, t.selectionBackground!) >= 7, "\(t.id) selection")
            for surface in [ui.panel, ui.chrome] {
                #expect(Self.contrast(ui.text, surface) >= 7, "\(t.id) UI text")
                #expect(Self.contrast(ui.secondaryText, surface) >= 4.5, "\(t.id) UI secondary text")
                #expect(Self.contrast(ui.accent, surface) >= 3, "\(t.id) accent (graphics)")
                #expect(Self.contrast(ui.accent2, surface) >= 3, "\(t.id) accent2 (graphics)")
            }
            #expect(Self.contrast(ui.text, ui.selection) >= 7, "\(t.id) text on selected row")
        }
        #expect(TerminalTheme.resolved("carterm", dark: true) == .carTermDark)
        #expect(TerminalTheme.resolved("carterm", dark: false) == .carTermLight)
        #expect(TerminalTheme.resolved("dracula", dark: false) == .dracula)
    }
}
