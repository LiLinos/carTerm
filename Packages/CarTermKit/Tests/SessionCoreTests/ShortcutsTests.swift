import Foundation
import Testing
@testable import SessionCore

/// Custom shortcuts (technical-design.md §16.2).
@Suite struct ShortcutsTests {
    let left = KeyCombo("left", command: true, control: true)

    @Test func combosDisplayAndTranslate() {
        #expect(left.display == "⌃⌘←")
        #expect(left.ghosttyTrigger == "super+ctrl+left")
        #expect(KeyCombo("t", command: true, option: true, shift: true).display == "⌥⇧⌘T")
        #expect(KeyCombo("=", command: true, control: true).ghosttyTrigger == "super+ctrl+equal")
        #expect(KeyCombo("[", command: true).ghosttyTrigger == "super+bracket_left")
        #expect(KeyCombo("return", command: true, shift: true).display == "⇧⌘↩")
        #expect(KeyCombo("return", command: true, shift: true).ghosttyTrigger == "super+shift+enter")
        #expect(KeyCombo("f5").display == "F5")
        #expect(KeyCombo.unset.display == "" && KeyCombo.unset.ghosttyTrigger == nil)
    }

    @Test func aShortcutNeedsCommandOrControl() {
        #expect(left.isUsable)
        #expect(KeyCombo("f5").isUsable)
        #expect(KeyCombo("a", control: true).isUsable)
        #expect(!KeyCombo("a", shift: true).isUsable)
        #expect(!KeyCombo("a", option: true).isUsable)
        #expect(!KeyCombo.unset.isUsable)
    }

    @Test func onlyChangesAreKept() throws {
        var m = ShortcutMap()
        let d = KeyCombo("t", command: true)
        #expect(m.combo(for: "new", default: d) == d)
        m.set(KeyCombo("n", command: true, control: true), for: "new", default: d)
        #expect(m.combo(for: "new", default: d) == KeyCombo("n", command: true, control: true))
        m.set(nil, for: "new", default: d)                 // no shortcut at all
        #expect(m.combo(for: "new", default: d) == nil)
        #expect(m.isChanged("new"))
        m.set(d, for: "new", default: d)                   // back to the default: nothing to keep
        #expect(m.overrides.isEmpty)
        m.set(left, for: "x", default: nil)
        let again = try JSONDecoder().decode(ShortcutMap.self, from: JSONEncoder().encode(m))
        #expect(again == m)
    }

    let bindings = [
        ShortcutBinding(id: "goto.left", defaultCombo: KeyCombo("left", command: true, control: true), terminalAction: "goto_split:left",
                        builtIn: [KeyCombo("left", command: true, option: true)]),
        ShortcutBinding(id: "resize.left", defaultCombo: KeyCombo("left", command: true, control: true, shift: true),
                        terminalAction: "resize_split:left,10", builtIn: [KeyCombo("left", command: true, control: true)]),
        ShortcutBinding(id: "menu.newTab", defaultCombo: KeyCombo("t", command: true)),
        ShortcutBinding(id: "menu.tmux", defaultCombo: nil),
    ]

    @Test func defaultsConfigureOnlyTheTerminalActions() {
        #expect(ShortcutConfig.keybindLines(bindings, ShortcutMap()) == [
            "keybind = super+alt+left=unbind",
            // libghostty's own resize key is where "move" goes: not unbound again.
            "keybind = super+ctrl+left=goto_split:left",
            "keybind = super+ctrl+shift+left=resize_split:left,10",
        ])
    }

    @Test func aChangedMenuCommandGoesToTheMenu() {
        var m = ShortcutMap()
        m.set(KeyCombo("k", command: true), for: "menu.newTab", default: KeyCombo("t", command: true))
        m.set(KeyCombo("m", command: true, control: true), for: "menu.tmux", default: nil)
        let lines = ShortcutConfig.keybindLines(bindings, m)
        // The old key no longer acts through libghostty's default; the new ones are let through.
        #expect(lines.contains("keybind = super+t=unbind"))
        #expect(lines.contains("keybind = super+k=unbind"))
        #expect(lines.contains("keybind = super+ctrl+m=unbind"))
        #expect(lines.firstIndex(of: "keybind = super+k=unbind")! < lines.firstIndex(of: "keybind = super+ctrl+left=goto_split:left")!)
    }

    @Test func aClearedTerminalActionIsOnlyUnbound() {
        var m = ShortcutMap()
        m.set(nil, for: "goto.left", default: bindings[0].defaultCombo)
        let lines = ShortcutConfig.keybindLines(bindings, m)
        #expect(!lines.contains { $0.hasSuffix("=goto_split:left") })
        #expect(lines.contains("keybind = super+alt+left=unbind"))
        #expect(lines.contains("keybind = super+ctrl+left=unbind"))     // libghostty's resize default, now free
    }

    @Test func conflictsAreFound() {
        var m = ShortcutMap()
        #expect(ShortcutConfig.users(of: KeyCombo("t", command: true), except: "menu.tmux", bindings, m) == ["menu.newTab"])
        #expect(ShortcutConfig.users(of: KeyCombo("t", command: true), except: "menu.newTab", bindings, m).isEmpty)
        m.set(nil, for: "menu.newTab", default: KeyCombo("t", command: true))
        #expect(ShortcutConfig.users(of: KeyCombo("t", command: true), except: "menu.tmux", bindings, m).isEmpty)
        #expect(ShortcutConfig.users(of: .unset, except: "x", bindings, m).isEmpty)
    }
}
