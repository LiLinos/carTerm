import Foundation

/// Modes a program has switched, and the keys it asked for: what a new terminal has to be told
/// before the program can go on in it (technical-design.md §20.4).
struct TerminalModes: Codable, Equatable, Sendable {
    /// DEC private modes that are on, in the order they were switched on (of the mouse modes
    /// the last one counts), and those that are on in a new terminal but off here.
    var on: [Int] = []
    var off: [Int] = []
    /// ANSI modes that are on (insert, line feed).
    var ansi: [Int] = []

    /// Asked for one by one. Not here: 47, 1047 and 1049 (the other screen, `TerminalScreen.full`),
    /// 2026 (drawing held back), 3 (clears the screen), 12 (part of the cursor's style).
    static let known = [1, 5, 6, 7, 9, 25, 45, 66, 1000, 1002, 1003, 1004, 1005, 1006, 1007, 1015, 1016, 1035, 1036, 1039, 1045, 2004, 2027, 2031, 2048]
    static let knownANSI = [4, 20]
    /// Those that a new terminal of libghostty has on (`fresh` in the self-test `keep`).
    static let onAtFirst = [7, 25, 1007, 1035, 1036, 2027]

    mutating func set(_ mode: Int, _ isOn: Bool) {
        on.removeAll { $0 == mode }
        off.removeAll { $0 == mode }
        if isOn { on.append(mode) } else { off.append(mode) }
    }

    func isOn(_ mode: Int) -> Bool { on.contains(mode) || Self.onAtFirst.contains(mode) && !off.contains(mode) }

    /// Off first: switching one mouse mode off switches the others off too.
    var sequences: String {
        off.map { "\u{1B}[?\($0)l" }.joined() + on.map { "\u{1B}[?\($0)h" }.joined() + ansi.map { "\u{1B}[\($0)h" }.joined()
    }
}

/// What a terminal shows, for the carTerm that comes after this one (technical-design.md
/// §20.4): libghostty's export of the text, and what the export leaves out, asked of the
/// terminal itself.
public struct TerminalScreen: Codable, Equatable, Sendable {
    /// A terminal has two screens: the one with the history, and that of full-screen programs.
    struct Side: Codable, Equatable, Sendable {
        /// Every row, colours as escape sequences.
        var text = Data()
        /// The cursor, 1-based.
        var row = 1, column = 1
        /// The colours and weight new text gets (SGR parameters).
        var pen = ""
        /// The keyboard protocol's flags (`CSI > flags u`).
        var keys = 0
        /// The cursor's shape (`CSI n SP q`).
        var shape = 0
    }

    static let current = 1
    var version = Self.current
    var columns: Int
    var rows: Int
    var main: Side
    /// A full-screen program was showing.
    var full: Side?
    var modes = TerminalModes()
    /// The rows that scroll, `top;bottom`, unless all do.
    var region: String?
    /// The beginning of a sequence, or of a character, whose rest the program has yet to write.
    var unfinished = Data()
    /// For 拷贝上一条命令的输出 (§13).
    var marks = CommandMarks()
    var typed: [LastOutput.Typed] = []
    /// What the program said of itself (§5.9).
    public var reports: [ProgramReport] = []

    /// For `OutputHighlighter`, which did not see how it came to this.
    var state: TerminalOutput.State {
        var s = TerminalOutput.State()
        s.full = full != nil
        s.modes = modes
        s.mainKeys = main.keys > 0 ? [main.keys] : []
        s.fullKeys = full.map { $0.keys > 0 ? [$0.keys] : [] } ?? []
        return s
    }

    /// The sequences that show it in a new terminal of that size. In one of another size the
    /// program draws again: only the history and the modes matter then.
    func sequences(columns: Int, rows: Int) -> Data {
        let same = columns == self.columns && rows == self.rows
        var out = same ? main.text : promptIsKnown && full == nil ? textAbovePrompt : Self.withoutBlankEnd(main.text)
        func add(_ s: String) { out.append(contentsOf: s.utf8) }
        func finish(_ s: Side) {
            if s.keys > 0 { add("\u{1B}[>\(s.keys)u") }
            if s.shape > 0 { add("\u{1B}[\(s.shape) q") }
            add("\u{1B}[0m")
            if !s.pen.isEmpty { add("\u{1B}[\(s.pen)m") }
            if same { add("\u{1B}[\(s.row);\(s.column)H") }
        }
        guard let full else {
            add(modes.sequences)
            if same, let region { add("\u{1B}[\(region)r") }
            finish(main)
            guard promptIsKnown else { return out }
            if same {
                let first = max(1, main.row - marks.promptRows + 1)
                for r in first...main.row { add("\u{1B}[\(r);1H\(r == first ? Self.promptStart : Self.promptGoesOn)") }
                add("\u{1B}[\(main.row);\(main.column)H\u{1B}]133;B\u{07}")
            } else {
                add(Self.promptStart + String(repeating: "\r\n" + Self.promptGoesOn, count: marks.promptRows - 1) + "\u{1B}]133;B\u{07}")
            }
            return out
        }
        finish(main)
        // Remembers the cursor and the colours of the main screen for when the program leaves.
        add("\u{1B}[?1049h\u{1B}[0m\u{1B}[2J\u{1B}[H")
        if same { out.append(full.text) }
        add(modes.sequences)
        if same, let region { add("\u{1B}[\(region)r") }
        finish(full)
        return out
    }

    /// The shell stands at its prompt, and where that begins is known. The export does not say
    /// it, and must: at a new width the terminal clears the prompt for the shell to draw again,
    /// or its rows wrap and stay, one copy for each new width (technical-design.md §4.4).
    private var promptIsKnown: Bool { marks.known && !marks.running && marks.rowsCounted == true && marks.promptRows <= rows }
    private static let promptStart = "\u{1B}]133;A\u{07}", promptGoesOn = "\u{1B}]133;P;k=s\u{07}"

    /// Up to the prompt, which the shell draws itself in a terminal of another size: it goes to
    /// the prompt's first row, as many up as it last drew, and clears from there.
    private var textAbovePrompt: Data {
        var below = rows - main.row + marks.promptRows, end = main.text.endIndex
        while below > 0, let i = main.text[..<end].lastIndex(of: 0x0A) { end = i; below -= 1 }
        // The prompt is all there is.
        guard below == 0 else { return Data() }
        return main.text[...end]
    }

    #if DEBUG
    /// Back to the full-screen program that was left to look at the main screen.
    var fullAgain: Data {
        guard full != nil else { return Data() }
        var s = self
        s.main = Side()
        let all = s.sequences(columns: columns, rows: rows)
        return all.firstRange(of: Data("\u{1B}[?1049h".utf8)).map { all[$0.lowerBound...] } ?? Data()
    }
    #endif

    /// Without the blank rows below the last text: the cursor then stands after that.
    static func withoutBlankEnd(_ text: Data) -> Data {
        var end = text.endIndex
        while end > text.startIndex, text[end - 1] == 0x0A || text[end - 1] == 0x0D || text[end - 1] == 0x20 { end -= 1 }
        return text[text.startIndex..<end]
    }

    // MARK: The export

    /// The last `lines` lines of an export, in the colours they have there: a style that began
    /// above them goes on. `more`: something is above.
    static func tail(_ export: Data, lines: Int) -> (text: Data, more: Bool) {
        var at = export.endIndex, left = lines
        while left > 0, let i = export[..<at].lastIndex(of: 0x0A) { at = i; left -= 1 }
        guard left == 0 else { return (export, false) }
        let from = at + 1
        // Styles are said from scratch: a reset, and then all there is.
        guard let r = export.range(of: Data("\u{1B}[0m".utf8), options: .backwards, in: export.startIndex..<from) else { return (export[from...], true) }
        var i = r.upperBound
        while i + 1 < from, export[i] == 0x1B, export[i + 1] == 0x5B,
              let end = export[(i + 2)..<from].firstIndex(where: { !(0x30...0x3B).contains($0) }), export[end] == 0x6D { i = end + 1 }
        return (export[r.lowerBound..<i] + export[from...], true)
    }

    /// libghostty's export, made to follow the theme again and to wrap as it did. It
    /// - fixes the default colours (OSC 10, 11) at the beginning, and now and then once more
    ///   inside a long history: left out;
    /// - says the colours of the table (`palette`: colour to index) directly;
    /// - steps over cells nothing was written in (`CSI n C`). A line that goes on in the next
    ///   row with such cells would lose its last character: the step stops at the edge, and
    ///   what follows is written over it. Spaces go on in the next row.
    static func following(_ export: Data, palette: [UInt32: Int]) -> Data {
        let b = [UInt8](export)
        var out = Data(capacity: b.count + b.count / 8)
        // What the text has now, as it was said: a reset, then all there is.
        var style = Data()
        var from = 0, i = 0
        while let esc = b[i...].firstIndex(of: 0x1B), esc + 1 < b.count {
            i = esc + 2
            if b[esc + 1] == 0x5D {
                guard i + 2 < b.count, b[i] == 0x31, (0x30...0x39).contains(b[i + 1]), b[i + 2] == 0x3B,
                      let end = b[i...].firstIndex(where: { $0 == 0x07 || $0 == 0x1B }) else { continue }
                out.append(contentsOf: b[from..<esc])
                i = min(b[end] == 0x07 ? end + 1 : end + 2, b.count)
                from = i
            } else if b[esc + 1] == 0x5B {
                guard let end = b[i...].firstIndex(where: { !(0x30...0x3F).contains($0) }) else { break }
                let said = b[i..<end]
                if b[end] == 0x6D {
                    var new = Data("\u{1B}[".utf8)
                    if let known = tableColour(said, palette) { new.append(contentsOf: known.utf8) } else { new.append(contentsOf: said) }
                    new.append(0x6D)
                    if said.elementsEqual([0x30]) || said.isEmpty { style = Data() } else { style.append(new) }
                    out.append(contentsOf: b[from..<esc])
                    out.append(new)
                } else if b[end] == 0x43 {
                    out.append(contentsOf: b[from..<esc])
                    // Nothing was written there: no background, no underline.
                    if !style.isEmpty { out.append(contentsOf: "\u{1B}[0m".utf8) }
                    out.append(contentsOf: repeatElement(0x20, count: min(Int(String(decoding: said, as: UTF8.self)) ?? 1, 2000)))
                    out.append(style)
                } else { i = end + 1; continue }
                i = end + 1
                from = i
            }
        }
        out.append(contentsOf: b[from...])
        return out
    }

    /// `38;2;r;g;b` of a colour of the table: `38;5;n`      (48: background, 58: underline)
    private static func tableColour(_ said: ArraySlice<UInt8>, _ palette: [UInt32: Int]) -> String? {
        guard said.count >= 10, said.dropFirst().starts(with: "8;2;".utf8), let kind = said.first, (0x33...0x35).contains(kind) else { return nil }
        let rgb = said.dropFirst(5).split(separator: 0x3B, omittingEmptySubsequences: false).map { UInt32(String(decoding: $0, as: UTF8.self)) ?? 256 }
        guard rgb.count == 3, rgb.allSatisfy({ $0 < 256 }), let index = palette[rgb[0] << 16 | rgb[1] << 8 | rgb[2]] else { return nil }
        return "\(UnicodeScalar(kind))8;5;\(index)"
    }

    // MARK: What the terminal answers

    /// Asks for everything the export leaves out; the first and the last answer are `end`: what
    /// comes before the first was on its way to the program already.
    static let questions: Data = {
        var q = "\u{1B}[5n"
        for m in TerminalModes.known + [47, 1047, 1049] { q += "\u{1B}[?\(m)$p" }
        for m in TerminalModes.knownANSI { q += "\u{1B}[\(m)$p" }
        q += "\u{1B}[?u\u{1B}[6n"
        for s in [" q", "r", "m"] { q += "\u{1B}P$q\(s)\u{1B}\\" }
        return Data((q + "\u{1B}[5n").utf8)
    }()
    static let end = Data("\u{1B}[0n".utf8)

    struct Answers: Equatable {
        var modes = TerminalModes()
        /// 47, 1047 or 1049: which way the program went to the other screen.
        var full: Int?
        var region: String?
        var side = Side()
    }

    /// `fresh`: what a new terminal answers: modes that are as they are there need no mention.
    static func answers(_ data: Data, fresh: TerminalModes? = nil) -> Answers {
        var a = Answers()
        let text = String(decoding: data, as: UTF8.self)
        for part in text.components(separatedBy: "\u{1B}") where part.count > 1 {
            let body = part.dropFirst()
            if part.hasPrefix("["), part.hasSuffix("$y") {
                let isPrivate = body.hasPrefix("?")
                let f = body.dropFirst(isPrivate ? 1 : 0).dropLast(2).split(separator: ";").compactMap { Int($0) }
                guard f.count == 2, f[1] == 1 || f[1] == 2 else { continue }        // 0: unknown; 3, 4: for good
                if [47, 1047, 1049].contains(f[0]) { if f[1] == 1 { a.full = f[0] } }
                else if isPrivate { a.modes.set(f[0], f[1] == 1) }
                else if f[1] == 1 { a.modes.ansi.append(f[0]) }
            } else if part.hasPrefix("[?"), part.hasSuffix("u") {
                a.side.keys = Int(body.dropFirst().dropLast()) ?? 0
            } else if part.hasPrefix("["), part.hasSuffix("R") {
                let f = body.dropLast().split(separator: ";").compactMap { Int($0) }
                if f.count == 2 { (a.side.row, a.side.column) = (f[0], f[1]) }
            } else if part.hasPrefix("P1$r") {
                let value = part.dropFirst(4)
                if value.hasSuffix(" q") { a.side.shape = Int(value.dropLast(2)) ?? 0 }
                else if value.hasSuffix("r") { a.region = String(value.dropLast()) }
                else if value.hasSuffix("m") { a.side.pen = String(value.dropLast()) }
            }
        }
        if let fresh {
            a.modes.on.removeAll { fresh.on.contains($0) }
            a.modes.off.removeAll { fresh.off.contains($0) }
        }
        return a
    }

    // MARK: The end of a read

    /// How many bytes at the end begin something whose rest has not come: an escape sequence,
    /// or a character.
    static func unfinished(_ b: UnsafeRawBufferPointer) -> Int {
        enum S { case text, esc, csi, string, stringEsc }
        var s = S.text, start = 0
        for i in 0..<b.count {
            let c = b[i]
            switch s {
            case .text: if c == 0x1B { s = .esc; start = i }
            case .esc:
                switch c {
                case 0x5B: s = .csi                                     // [
                case 0x5D, 0x50, 0x58, 0x5E, 0x5F: s = .string          // ] P X ^ _
                case 0x20...0x2F: break                                 // ESC ( B
                case 0x1B: start = i
                default: s = .text
                }
            case .csi:
                switch c {
                case 0x40...0x7E, 0x18, 0x1A: s = .text
                case 0x1B: s = .esc; start = i
                default: break
                }
            case .string:
                if c == 0x07 || c == 0x18 || c == 0x1A { s = .text } else if c == 0x1B { s = .stringEsc }
            case .stringEsc:
                if c == 0x5C { s = .text } else { s = .esc; start = i - 1; if c == 0x5B { s = .csi } }
            }
        }
        if s != .text { return b.count - start }
        // A character of up to four bytes.
        for back in 1...3 where back <= b.count {
            let c = b[b.count - back]
            if c & 0xC0 == 0x80 { continue }
            let length = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : c >= 0xC0 ? 2 : 1
            return length > back ? back : 0
        }
        return 0
    }
}
