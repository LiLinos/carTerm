import Foundation

/// What `tmux` knows about a pane's terminal state, for a client that attaches later
/// (technical-design.md §15.6). [S4: every field exists on 3.3a; bracketed paste does not.]
public struct TmuxPaneState: Equatable, Sendable {
    public var cursorX = 0, cursorY = 0
    public var alternate = false
    public var savedX = 0, savedY = 0
    public var cursorVisible = true
    public var insert = false
    public var applicationCursorKeys = false
    public var applicationKeypad = false
    public var wrap = true
    public var origin = false
    public var mouseStandard = false, mouseButton = false, mouseAll = false, mouseSGR = false, mouseUTF8 = false
    public var scrollTop = 0, scrollBottom = 0
    public var width = 80, height = 24
    public var historySize = 0

    public init() {}

    static let fields = ["cursor_x", "cursor_y", "alternate_on", "alternate_saved_x", "alternate_saved_y", "cursor_flag",
                         "insert_flag", "keypad_cursor_flag", "keypad_flag", "wrap_flag", "origin_flag", "mouse_standard_flag",
                         "mouse_button_flag", "mouse_all_flag", "mouse_sgr_flag", "mouse_utf8_flag", "scroll_region_upper",
                         "scroll_region_lower", "pane_width", "pane_height", "history_size"]

    /// For `display-message -p -t %<pane>`: the fields, space separated.
    public static let format = fields.map { "#{\($0)}" }.joined(separator: " ")

    public static func parse(_ line: String) -> TmuxPaneState? {
        let v = line.split(separator: " ", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        guard v.count == fields.count else { return nil }
        var s = TmuxPaneState()
        s.cursorX = v[0]; s.cursorY = v[1]; s.alternate = v[2] == 1; s.savedX = v[3]; s.savedY = v[4]
        s.cursorVisible = v[5] == 1; s.insert = v[6] == 1; s.applicationCursorKeys = v[7] == 1; s.applicationKeypad = v[8] == 1
        s.wrap = v[9] == 1; s.origin = v[10] == 1
        s.mouseStandard = v[11] == 1; s.mouseButton = v[12] == 1; s.mouseAll = v[13] == 1; s.mouseSGR = v[14] == 1; s.mouseUTF8 = v[15] == 1
        s.scrollTop = v[16]; s.scrollBottom = v[17]; s.width = v[18]; s.height = v[19]; s.historySize = v[20]
        guard s.width > 0, s.height > 0 else { return nil }
        return s
    }
}

/// Rebuilds a pane in a fresh terminal from what tmux holds (§15.6): asks once, then turns
/// the answers into bytes for the terminal.
public enum TmuxRestore {
    /// One command line; tmux runs its parts in one go, so the answers describe one moment
    /// [S4: each part is answered with its own block, in order; a failing part ends the list].
    /// Blocks: state; history (lines above the screen, wrapped lines joined); the visible
    /// screen, row by row; the normal screen kept aside while the alternate one is shown; what
    /// the program in it last said it is doing (OSC 7501), which tmux keeps from 3.9 on.
    public static func commands(pane: Int, history: Int) -> [String] {
        ["display-message -p -t %\(pane) '\(TmuxPaneState.format)'",
         "capture-pane -p -e -q -J -t %\(pane) -S -\(max(1, history)) -E -1",
         "capture-pane -p -e -q -t %\(pane) -S 0",
         "capture-pane -p -e -q -a -t %\(pane) -S 0",
         "display-message -p -t %\(pane) '#{pane_program_state} #{pane_program_kind} #{pane_program_name} #{pane_program_message}'"]
    }

    /// The report again, from tmux's words for it; empty when there is none, or an older tmux.
    static func report(_ line: String) -> String {
        let v = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard v.count == 4, !v[0].isEmpty, v[0...2].joined().range(of: "[^A-Za-z0-9_.+-]", options: .regularExpression) == nil else { return "" }
        var out = "\u{1B}]7501;state=\(v[0])"
        if !v[1].isEmpty { out += ":kind=\(v[1])" }
        if !v[2].isEmpty { out += ":app=\(v[2])" }
        if !v[3].isEmpty { out += ":msg=" + Data(v[3].utf8.prefix(2000)).base64EncodedString() }
        return out + "\u{1B}\\"
    }

    /// The bytes that bring a terminal to the pane's state: a full reset, the history, the
    /// screen, then modes and the cursor.
    public static func bytes(state s: TmuxPaneState, history: [String], screen: [String], saved: [String], program: String = "") -> Data {
        var out = "\u{1B}c"
        // tmux prints the first screen row for "history" when there is none [measured, 3.3a].
        if s.historySize > 0 {
            for l in history { out += l; out += "\u{1B}[0m\r\n" }
        }
        func rows(_ lines: [String]) -> String {
            // Exactly the pane's rows: trailing blank ones included, nothing past the last.
            let r = Array(lines.prefix(s.height))
            return r.joined(separator: "\r\n") + "\u{1B}[0m"
        }
        if s.alternate {
            out += rows(saved)
            out += "\u{1B}[\(s.savedY + 1);\(s.savedX + 1)H"
            out += "\u{1B}[?1049h"
            for (i, l) in screen.prefix(s.height).enumerated() where !l.isEmpty { out += "\u{1B}[\(i + 1);1H" + l }
            out += "\u{1B}[0m"
        } else {
            out += rows(screen)
        }
        if s.scrollBottom > s.scrollTop, s.scrollTop > 0 || s.scrollBottom < s.height - 1 { out += "\u{1B}[\(s.scrollTop + 1);\(s.scrollBottom + 1)r" }
        if s.applicationCursorKeys { out += "\u{1B}[?1h" }
        if s.applicationKeypad { out += "\u{1B}=" }
        if s.insert { out += "\u{1B}[4h" }
        if !s.wrap { out += "\u{1B}[?7l" }
        if s.mouseStandard { out += "\u{1B}[?1000h" }
        if s.mouseButton { out += "\u{1B}[?1002h" }
        if s.mouseAll { out += "\u{1B}[?1003h" }
        if s.mouseUTF8 { out += "\u{1B}[?1005h" }
        if s.mouseSGR { out += "\u{1B}[?1006h" }
        if s.origin {
            out += "\u{1B}[?6h\u{1B}[\(max(0, s.cursorY - s.scrollTop) + 1);\(s.cursorX + 1)H"
        } else {
            out += "\u{1B}[\(s.cursorY + 1);\(s.cursorX + 1)H"
        }
        if !s.cursorVisible { out += "\u{1B}[?25l" }
        out += report(program)
        return Data(out.utf8)
    }
}
