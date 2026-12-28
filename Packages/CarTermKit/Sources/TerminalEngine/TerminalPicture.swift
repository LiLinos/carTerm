import Foundation

/// What a terminal shows, for another terminal that is to show the same: the page on a phone
/// (technical-design.md §21.3).
public struct TerminalPicture: Sendable {
    public var columns: Int
    public var rows: Int
    /// For a new terminal of that size.
    public var data: Data
    /// A full-screen program is showing: the main screen under it is not in here.
    public var isFullScreen: Bool
    /// There is history above what is in here.
    public var hasMore: Bool
    /// Rows there were with the whole history (`TerminalSurface.position`); nil: not known.
    public var total: Int?
}

public enum TerminalMirrorEvent: Sendable {
    /// Bytes the terminal has just been given; whether a full-screen program shows after them.
    case output(Data, fullScreen: Bool)
    /// The picture and what came after it do not tell any more what the terminal shows: another
    /// grid, or the program went back to where it had saved the cursor before the picture.
    case outdated
}

/// Called on the thread that feeds the terminal, or libghostty's: only to note it and go on.
typealias TerminalMirror = @Sendable (TerminalMirrorEvent) -> Void

/// Takes the terminal's answers to `TerminalScreen.questions` out of what it produces: keys
/// pressed meanwhile, and answers the program is waiting for, are not ours.
final class TerminalQuestion: @unchecked Sendable {
    private let lock = NSLock()
    private let asked = Date()
    private var begun = false, ended = false, cursorSeen = false
    private var got = Data()

    var isComplete: Bool { lock.withLock { ended } }
    /// The terminal has not answered for so long that it will not.
    var isOld: Bool { Date().timeIntervalSince(asked) > 5 }
    var answers: Data { lock.withLock { got } }

    /// Returns what is not an answer to us.
    func take(_ bytes: UnsafeRawBufferPointer) -> Data {
        lock.withLock {
            var others = Data(), i = 0
            while i < bytes.count {
                let n = Self.length(bytes, from: i)
                let part = Data(bytes[i..<(i + n)])
                i += n
                if ended { others.append(part) }
                else if part == TerminalScreen.end { if begun { ended = true } else { begun = true } }
                else if begun, isAnswer(part) { got.append(part) }
                else { others.append(part) }
            }
            return others
        }
    }

    private func isAnswer(_ d: Data) -> Bool {
        let s = String(decoding: d, as: UTF8.self)
        if s.hasPrefix("\u{1B}P") { return s.hasPrefix("\u{1B}P1$r") || s.hasPrefix("\u{1B}P0$r") }
        guard s.hasPrefix("\u{1B}[") else { return false }
        if s.hasSuffix("$y") || s.hasPrefix("\u{1B}[?") && s.hasSuffix("u") { return true }
        // Once: F3 with ⇧ looks the same.
        guard s.hasSuffix("R"), !cursorSeen else { return false }
        cursorSeen = true
        return true
    }

    /// Of the sequence that begins at `i`, or of the text up to the next one.
    private static func length(_ b: UnsafeRawBufferPointer, from i: Int) -> Int {
        guard b[i] == 0x1B, i + 1 < b.count else {
            var j = i + 1
            while j < b.count, b[j] != 0x1B { j += 1 }
            return j - i
        }
        var j = i + 2
        switch b[i + 1] {
        case 0x5B:                                                      // [
            while j < b.count, !(0x40...0x7E).contains(b[j]) { j += 1 }
            return min(j + 1, b.count) - i
        case 0x50:                                                      // P, up to ESC \
            while j < b.count, !(b[j] == 0x5C && b[j - 1] == 0x1B) { j += 1 }
            return min(j + 1, b.count) - i
        default: return 2
        }
    }
}
