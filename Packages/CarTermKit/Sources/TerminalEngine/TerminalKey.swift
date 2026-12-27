import Carbon.HIToolbox

/// A key pressed for a program rather than by the user (technical-design.md §14.7):
/// "enter", "shift+tab", "ctrl+c".
public struct TerminalKey: Equatable, Sendable {
    /// The Mac's virtual key code: libghostty encodes from the physical key.
    let code: UInt32
    var control = false
    var shift = false
    var option = false
    /// ⌥ with a letter or a sign, as the meta key: ESC and then this, whatever ⌥ does on this Mac.
    var meta: Character?
    /// What the key types by itself (a letter, a space); nil for the others.
    var character: Character?

    private static let named: [String: (Int, Character?)] = [
        "enter": (kVK_Return, nil), "return": (kVK_Return, nil), "escape": (kVK_Escape, nil), "esc": (kVK_Escape, nil),
        "tab": (kVK_Tab, nil), "space": (kVK_Space, " "), "backspace": (kVK_Delete, nil), "delete": (kVK_ForwardDelete, nil),
        "up": (kVK_UpArrow, nil), "down": (kVK_DownArrow, nil), "left": (kVK_LeftArrow, nil), "right": (kVK_RightArrow, nil),
        "home": (kVK_Home, nil), "end": (kVK_End, nil), "pageup": (kVK_PageUp, nil), "pagedown": (kVK_PageDown, nil),
    ]
    private static let letters: [Character: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
        "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
        "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
    ]

    /// Only on a keyboard (§21.12).
    private static let others: [String: Int] = [
        "insert": kVK_Help, "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10,
    ]
    private static let signs: [Character: Int] = ["[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, "/": kVK_ANSI_Slash]

    /// nil for anything else: a letter alone is text, and ⌘ and ⌥ are the Mac's. `typed`: by the
    /// user on another device's keyboard (§21.12), which has more keys, each with ⌃, ⇧ and ⌥.
    public init?(_ name: String, typed: Bool = false) {
        if typed, name.hasPrefix("alt+"), name.count == 5, let c = name.last, c.isASCII, c > " " {
            (code, meta) = (0, c)
            return
        }
        let parts = name.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last else { return nil }
        var (control, shift, option) = (false, false, false)
        for m in parts.dropLast() {
            switch m {
            case "ctrl", "control": control = true
            case "shift": shift = true
            case "alt" where typed: option = true
            default: return nil
            }
        }
        if let (code, character) = Self.named[last] {
            // Plain, or the two ⇧ ones programs use; the arrows with either.
            guard typed || ["up", "down", "left", "right"].contains(last) || !control && (!shift || ["tab", "enter", "return"].contains(last)) else { return nil }
            self.code = UInt32(code)
            self.character = character
        } else if typed, let code = Self.others[last] {
            self.code = UInt32(code)
        } else if last.count == 1, let letter = last.first, let code = Self.letters[letter] ?? (typed ? Self.signs[letter] : nil), control, !shift, !option {
            self.code = UInt32(code)
            self.character = letter
        } else { return nil }
        self.control = control
        self.shift = shift
        self.option = option
    }
}
