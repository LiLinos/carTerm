import Foundation

/// A key with modifiers (technical-design.md §16.2). `key` is one lowercase character
/// ("t", "1", "[", "=") or a name: left, right, up, down, return, tab, space, escape, delete,
/// forwarddelete, home, end, pageup, pagedown, f1…f12. An empty key means "no shortcut".
public struct KeyCombo: Codable, Hashable, Sendable {
    public var key: String
    public var command: Bool
    public var control: Bool
    public var option: Bool
    public var shift: Bool

    public init(_ key: String, command: Bool = false, control: Bool = false, option: Bool = false, shift: Bool = false) {
        self.key = key; self.command = command; self.control = control; self.option = option; self.shift = shift
    }

    /// "No shortcut". (Not called `none`: next to an optional that reads as nil.)
    public static let unset = KeyCombo("")
    public var isNone: Bool { key.isEmpty }

    static let glyphs: [String: String] = [
        "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "tab": "⇥", "space": "Space", "escape": "⎋",
        "delete": "⌫", "forwarddelete": "⌦", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
    ]

    /// As macOS writes it: ⌃⌥⇧⌘ then the key.
    public var display: String {
        guard !isNone else { return "" }
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        if let g = Self.glyphs[key] { return s + g }
        return s + key.uppercased()
    }

    /// As the settings file has it (§16.4): `ctrl+opt+shift+cmd+left`; "" for no shortcut.
    public var text: String {
        [control ? "ctrl+" : "", option ? "opt+" : "", shift ? "shift+" : "", command ? "cmd+" : "", key].joined()
    }

    /// nil: not a shortcut a command can have.
    public init?(text: String) {
        var c = KeyCombo(""), rest = Substring(text.trimmingCharacters(in: .whitespaces).lowercased())
        guard !rest.isEmpty else { self = .unset; return }
        // The key itself may be "+".
        while let plus = rest.dropFirst().firstIndex(of: "+") {
            switch rest[..<plus] {
            case "cmd", "command", "super": c.command = true
            case "ctrl", "control": c.control = true
            case "opt", "option", "alt": c.option = true
            case "shift": c.shift = true
            default: return nil
            }
            rest = rest[rest.index(after: plus)...]
        }
        c.key = String(rest)
        guard c.isUsable, c.key.count == 1 || Self.glyphs[c.key] != nil || (1...12).contains(Int(c.key.dropFirst()) ?? 0) && c.isFunctionKey else { return nil }
        self = c
    }

    public var isFunctionKey: Bool { key.count > 1 && key.hasPrefix("f") && Int(key.dropFirst()) != nil }

    /// Fit for a shortcut: with ⌘ or ⌃ (or a function key), so it cannot swallow typing.
    public var isUsable: Bool { !isNone && (command || control || isFunctionKey) }

    static let ghosttyNames: [String: String] = [
        "return": "enter", "delete": "backspace", "forwarddelete": "delete", "pageup": "page_up", "pagedown": "page_down",
        "=": "equal", "-": "minus", "+": "plus", ",": "comma", ".": "period", "/": "slash", "\\": "backslash", ";": "semicolon",
        "'": "apostrophe", "[": "bracket_left", "]": "bracket_right", "`": "grave_accent",
    ]

    /// As libghostty's `keybind` wants it: `super+ctrl+shift+left`. nil for no shortcut.
    public var ghosttyTrigger: String? {
        guard !isNone else { return nil }
        var parts: [String] = []
        if command { parts.append("super") }
        if control { parts.append("ctrl") }
        if option { parts.append("alt") }
        if shift { parts.append("shift") }
        parts.append(Self.ghosttyNames[key] ?? key)
        return parts.joined(separator: "+")
    }

    /// What an unbind must say to free this key (§16.2). A `keybind` that names a punctuation
    /// key (`super+comma`) is on the physical key, but libghostty's own bindings for those keys
    /// are on the character (`super+,`), and an unbind removes only a binding spelled the same
    /// way: both spellings, for a punctuation key. A digit has both kinds of default binding
    /// at once (`super+1` and `super+digit_1` for goto_tab): both again.
    public var ghosttyUnbindTriggers: [String] {
        guard let named = ghosttyTrigger else { return [] }
        let mods = named.split(separator: "+").dropLast().map(String.init)
        if key.count == 1, let d = key.first, d.isASCII, d.isNumber {
            return [named, (mods + ["digit_" + key]).joined(separator: "+")]
        }
        guard Self.ghosttyNames[key] != nil, key.count == 1, key != "+" else { return [named] }
        return [named, (mods + [key]).joined(separator: "+")]
    }
}

/// The user's changes to the default shortcuts: only what differs is kept (§16.2).
public struct ShortcutMap: Codable, Equatable, Sendable {
    /// Command id → its key; `KeyCombo.unset` means the command has no shortcut.
    public var overrides: [String: KeyCombo]

    public init(overrides: [String: KeyCombo] = [:]) { self.overrides = overrides }

    /// The key in effect; nil for none.
    public func combo(for id: String, default d: KeyCombo?) -> KeyCombo? {
        if let o = overrides[id] { return o.isNone ? nil : o }
        return d
    }

    public func isChanged(_ id: String) -> Bool { overrides[id] != nil }

    /// Sets the key (nil: no shortcut). Setting the default again forgets the change.
    public mutating func set(_ combo: KeyCombo?, for id: String, default d: KeyCombo?) {
        if combo == d { overrides[id] = nil } else { overrides[id] = combo ?? KeyCombo.unset }
    }

    public mutating func reset(_ id: String) { overrides[id] = nil }
}

/// A command with a shortcut, as the terminal's configuration needs to know it.
public struct ShortcutBinding: Equatable, Sendable {
    public var id: String
    public var defaultCombo: KeyCombo?
    /// What a terminal does for it itself (`goto_split:left`); nil for a menu command.
    public var terminalAction: String?
    /// The keys libghostty binds to that action on its own, to be taken away.
    public var builtIn: [KeyCombo]

    public init(id: String, defaultCombo: KeyCombo?, terminalAction: String? = nil, builtIn: [KeyCombo] = []) {
        self.id = id; self.defaultCombo = defaultCombo; self.terminalAction = terminalAction; self.builtIn = builtIn
    }
}

public enum ShortcutConfig {
    /// `keybind` lines for libghostty (§16.2). A terminal action loses libghostty's own keys
    /// and gets the chosen one. A menu command that was changed has its old key and its new
    /// key unbound, so neither is caught by a default binding of libghostty's and the menu
    /// decides; one that was not changed adds nothing. Unbinds come first.
    public static func keybindLines(_ bindings: [ShortcutBinding], _ map: ShortcutMap) -> [String] {
        var unbind = leftToMenu.flatMap(\.ghosttyUnbindTriggers), bind: [String] = []
        var bound: Set<String> = []
        for b in bindings {
            let current = map.combo(for: b.id, default: b.defaultCombo)
            if let action = b.terminalAction {
                for k in b.builtIn { unbind += k.ghosttyUnbindTriggers }
                if let t = current?.ghosttyTrigger { bind.append("keybind = \(t)=\(action)"); bound.insert(t) }
            } else if map.isChanged(b.id) {
                unbind += b.defaultCombo?.ghosttyUnbindTriggers ?? []
                unbind += current?.ghosttyUnbindTriggers ?? []
            }
        }
        var seen: Set<String> = []
        // A key bound to a terminal action is not unbound again by someone's old default.
        let unbinds = unbind.filter { !bound.contains($0) && seen.insert($0).inserted }.map { "keybind = \($0)=unbind" }
        return unbinds + bind
    }

    /// libghostty's own bindings on keys the menu also uses, for actions carTerm does not take
    /// from it (§16.2): ⌘, opens its config file, ⌃⌘F and ⌥⇧⌘W act on its windows, and it
    /// has ⇧⌘T and ⌘J as well. Bound, they would swallow the key while a terminal has the keyboard
    /// and nothing would happen; unbound, the key reaches 设置…, 进入全屏幕, 全部关闭,
    /// 重新打开关闭的标签页 and 快速选取.
    public static let leftToMenu = [KeyCombo(",", command: true), KeyCombo("f", command: true, control: true),
                                    KeyCombo("w", command: true, option: true, shift: true),
                                    KeyCombo("t", command: true, shift: true), KeyCombo("j", command: true)]

    /// Commands (other than `id`) that use `combo` now.
    public static func users(of combo: KeyCombo, except id: String, _ bindings: [ShortcutBinding], _ map: ShortcutMap) -> [String] {
        guard !combo.isNone else { return [] }
        return bindings.filter { $0.id != id && map.combo(for: $0.id, default: $0.defaultCombo) == combo }.map(\.id)
    }
}
