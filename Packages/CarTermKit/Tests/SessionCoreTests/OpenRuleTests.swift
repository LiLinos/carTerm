import Foundation
import Testing
@testable import SessionCore

@Suite struct OpenRuleTests {
    let rules = [
        OpenRule(suffix: "md", action: .defaultApp),
        OpenRule(suffix: ".GZ", action: .editor),
        OpenRule(suffix: "tar.gz", action: .app("/Applications/Archive Utility.app")),
        OpenRule(suffix: "Makefile", action: .editor),
        OpenRule(suffix: "  ", action: .defaultApp),
    ]

    @Test func matchesBySuffixIgnoringCase() {
        #expect(OpenRule.match("README.md", in: rules)?.action == .defaultApp)
        #expect(OpenRule.match("NOTES.MD", in: rules)?.action == .defaultApp)
        #expect(OpenRule.match("x.gz", in: rules)?.action == .editor)          // ".GZ" normalised
        #expect(OpenRule.match("Makefile", in: rules)?.action == .editor)      // a whole name
    }

    @Test func longestSuffixWins() {
        #expect(OpenRule.match("src.tar.gz", in: rules)?.action == .app("/Applications/Archive Utility.app"))
    }

    @Test func noPartialWordsAndNoEmptyRules() {
        #expect(OpenRule.match("readme", in: rules) == nil)      // "md" must follow a dot
        #expect(OpenRule.match("cmd", in: rules) == nil)
        #expect(OpenRule.match("a.txt", in: rules) == nil)       // the blank rule matches nothing
        #expect(OpenRule.match("my.Makefile.bak", in: rules) == nil)
    }

    /// A ⌘-click in a terminal goes by the same rules (§13 ⌘ 点击路径).
    @Test func whatAClickOpens() {
        func of(_ name: String, folder: Bool = false, binary: Bool = false) -> ClickOpens { .of(name, isDirectory: folder, isBinary: binary, rules: rules) }
        #expect(of("README.md") == .app(rules[0]))
        #expect(of("log.gz", binary: true) == .editor)              // the rule, whatever is in it
        #expect(of("src.tar.gz", binary: true) == .app(rules[2]))
        #expect(of("main.c") == .editor)
        #expect(of("shot.PNG", binary: true) == .app(nil) && of("paper.pdf", binary: true) == .app(nil))
        // Without a rule nothing is unpacked or run by a click.
        #expect(of("a.out", binary: true) == .panel && of("x.zip", binary: true) == .panel && of("setup.dmg", binary: true) == .panel)
        #expect(of("notes.md", folder: true) == .panel)
    }

    @Test func rulesWithoutSyncBackDecode() throws {
        let old = #"[{"id":"0A1B2C3D-0000-4000-8000-123456789ABC","suffix":"md","action":{"defaultApp":{}}}]"#
        let r = try JSONDecoder().decode([OpenRule].self, from: Data(old.utf8))
        #expect(r.first?.syncBack == false && r.first?.action == .defaultApp)
        let new = OpenRule(suffix: "md", action: .app("/x.app"), syncBack: true)
        #expect(try JSONDecoder().decode(OpenRule.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func preferencesKeepRulesAndOlderOnesDecode() throws {
        var p = AppPreferences()
        p.openRules = rules
        p.downloadDirectory = "/Volumes/X/dl"
        let back = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(p))
        #expect(back.openRules == rules && back.downloadDirectory == "/Volumes/X/dl")
        let old = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"fontSize":14}"#.utf8))
        #expect(old.openRules.isEmpty && old.downloadDirectory == nil && old.fontSize == 14)
    }
}
