import Foundation

/// Colours for highlighted output (technical-design.md §4.8). They live in the terminal's
/// 256-colour table (`Role.index`): the output only names an entry, so text already printed
/// changes with the theme.
public struct HighlightPalette: Sendable, Equatable {
    public struct RGB: Sendable, Equatable {
        public let r: UInt8, g: UInt8, b: UInt8
        public init(_ hex: UInt32) { r = UInt8(hex >> 16 & 0xff); g = UInt8(hex >> 8 & 0xff); b = UInt8(hex & 0xff) }
        public init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }
        /// "#rrggbb"; nil for anything else.
        public init?(hex: String) {
            guard hex.hasPrefix("#"), hex.count == 7, let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
            self.init(v)
        }
        public var hex: String { String(format: "#%02x%02x%02x", r, g, b) }

        private var linear: [Double] {
            [r, g, b].map { let x = Double($0) / 255; return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        }
        /// WCAG contrast ratio with another colour.
        public func contrast(with other: RGB) -> Double {
            func luminance(_ c: RGB) -> Double { let l = c.linear; return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2] }
            let a = luminance(self), b = luminance(other)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        /// This colour, or as little lighter (on a dark background; darker on a light one) as
        /// it takes to reach `minimum` contrast.
        public func fitted(on background: RGB, dark: Bool, minimum: Double) -> RGB {
            guard contrast(with: background) < minimum else { return self }
            let base = linear, goal = dark ? 1.0 : 0.0
            func mixed(_ m: Double) -> RGB {
                let v = base.map { x -> UInt8 in
                    let l = x + (goal - x) * m
                    let s = l <= 0.0031308 ? 12.92 * l : 1.055 * pow(l, 1 / 2.4) - 0.055
                    return UInt8(max(0, min(255, (s * 255).rounded())))
                }
                return RGB(r: v[0], g: v[1], b: v[2])
            }
            var lo = 0.0, hi = 1.0
            for _ in 0..<20 {
                let m = (lo + hi) / 2
                if mixed(m).contrast(with: background) >= minimum { hi = m } else { lo = m }
            }
            return mixed(hi)
        }
    }

    /// What a colour says. An error is the strongest thing on the screen (bold besides);
    /// what only helps to read — paths, dates, numbers — stays quieter than it.
    public enum Role: Int, CaseIterable, Sendable {
        case error, warn, success, info, kind, number, datetime, option, path, string
        /// Its entry in the 256-colour table: ten shades of the colour cube that programs
        /// hardly use. Where one does, the highlighter says that colour in full instead.
        public var index: Int { HighlightPalette.firstIndex + rawValue }
    }
    static let firstIndex = 54
    static func isReserved(_ index: Int) -> Bool { index >= firstIndex && index < firstIndex + Role.allCases.count }
    /// The colour xterm's table has at a cube entry (16–231).
    static func cube(_ index: Int) -> RGB {
        let n = index - 16
        func level(_ v: Int) -> UInt8 { v == 0 ? 0 : UInt8(55 + 40 * v) }
        return RGB(r: level(n / 36), g: level(n / 6 % 6), b: level(n % 6))
    }

    private var colours: [RGB]
    public subscript(role: Role) -> RGB { colours[role.rawValue] }

    private init(error: UInt32, warn: UInt32, success: UInt32, info: UInt32, kind: UInt32, number: UInt32,
                 datetime: UInt32, option: UInt32, path: UInt32, string: UInt32) {
        colours = [error, warn, success, info, kind, number, datetime, option, path, string].map { RGB($0) }
    }

    /// The hues of WindTerm's dige-black (Monokai family), weighted for carTerm's dark background.
    static let dark = HighlightPalette(
        error: 0xff7070, warn: 0xe0a43a, success: 0x52b95a, info: 0x6d94dc, kind: 0xb083e6, number: 0xa585e0,
        datetime: 0x8a9f4e, option: 0xc98a50, path: 0xa39b60, string: 0xa39b60)
    /// Their counterparts on white.
    static let light = HighlightPalette(
        error: 0xb91c1c, warn: 0xa15c07, success: 0x15803d, info: 0x2f62cf, kind: 0x8b3fd1, number: 0x7a4fd0,
        datetime: 0x5b7a1f, option: 0xb0561c, path: 0x83672a, string: 0x83672a)

    /// Readable on `background`: every colour at 4.6:1 or more, errors at 5.6:1 or more.
    public static func on(background: String, dark: Bool) -> HighlightPalette {
        var p = dark ? Self.dark : Self.light
        guard let bg = RGB(hex: background) else { return p }
        p.colours = zip(Role.allCases, p.colours).map { $1.fitted(on: bg, dark: dark, minimum: $0 == .error ? 5.6 : 4.6) }
        return p
    }

    /// `palette = n=#rrggbb` lines for the terminal's configuration.
    var configLines: [String] { Role.allCases.map { "palette = \($0.index)=\(self[$0].hex)" } }
}

/// Process-wide switches, read by every terminal's reader thread.
public enum HighlightSettings {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var enabled = true
    nonisolated(unsafe) private static var inFullScreen = true

    /// `fullScreen`: also in the alternate screen (tmux, vim, …).
    public static func set(enabled e: Bool, fullScreen f: Bool = true) {
        lock.withLock { enabled = e; inFullScreen = f }
    }

    public static var isEnabled: Bool { lock.withLock { enabled } }
    public static var fullScreen: Bool { lock.withLock { inFullScreen } }
}

/// A user's highlight (triggers, technical-design.md §17.3): colours for what `regex` matches.
public struct UserHighlight: @unchecked Sendable {
    public let id: UUID
    public let regex: NSRegularExpression
    public let foreground: HighlightPalette.RGB?
    public let background: HighlightPalette.RGB?
    public init(id: UUID, regex: NSRegularExpression, foreground: HighlightPalette.RGB?, background: HighlightPalette.RGB?) {
        self.id = id; self.regex = regex; self.foreground = foreground; self.background = background
    }
}

/// What one terminal's triggers need of its output, when that differs from the app's (a
/// profile, technical-design.md §18.2).
public struct OutputStyle: Sendable {
    public var highlights: [UserHighlight]
    public var lines: Bool
    public var partial: Bool
    public init(highlights: [UserHighlight], lines: Bool, partial: Bool) {
        self.highlights = highlights; self.lines = lines; self.partial = partial
    }
}

/// Read by the terminal's reader thread, set from the main thread.
final class OutputStyleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: OutputStyle?
    var value: OutputStyle? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// What triggers ask of every terminal's output stream, read by the reader threads (§17.3).
public enum TriggerTap {
    /// A highlight that takes longer than this on one run of text is dropped.
    public static let slow: TimeInterval = 0.02

    private static let lock = NSLock()
    nonisolated(unsafe) private static var highlights: [UserHighlight] = []
    nonisolated(unsafe) private static var lines = false
    nonisolated(unsafe) private static var partial = false
    nonisolated(unsafe) private static var slowHandler: (@Sendable (UUID) -> Void)?
    /// Highlights dropped for being slow, whichever terminal's list they are in.
    nonisolated(unsafe) private static var slowIDs: Set<UUID> = []

    /// `lines`: some rule acts on whole lines; `partial`: some rule also on unfinished ones.
    /// The rules changed: what was dropped as slow gets another chance.
    public static func set(highlights h: [UserHighlight], lines l: Bool, partial p: Bool) {
        lock.withLock { highlights = h; lines = l; partial = p; slowIDs = [] }
    }

    static func isSlow(_ id: UUID) -> Bool { lock.withLock { slowIDs.contains(id) } }

    /// Called (on a reader thread) when a highlight was dropped for being slow.
    public static func onSlowHighlight(_ f: (@Sendable (UUID) -> Void)?) { lock.withLock { slowHandler = f } }

    static var current: (highlights: [UserHighlight], lines: Bool, partial: Bool) { lock.withLock { (highlights, lines, partial) } }

    static func dropSlow(_ id: UUID) {
        let f: (@Sendable (UUID) -> Void)? = lock.withLock {
            guard slowIDs.insert(id).inserted else { return nil }
            highlights.removeAll { $0.id == id }
            return slowHandler
        }
        f?(id)
    }
}

/// Colours plain program output the way WindTerm does (technical-design.md §4.8). Fed every
/// chunk a terminal's child writes; returns the chunk with colour sequences added around
/// matches, or nil when nothing changed. Only text in the default foreground colour on the
/// primary screen is touched; escape sequences and anything a program coloured itself pass
/// through byte for byte. One instance per terminal, used from its reader thread only.
public final class OutputHighlighter: @unchecked Sendable {
    /// Larger reads are bulk output: passed through (state still tracked).
    public static let maxChunk = 16 * 1024
    /// Bulk output by rate (§4.8): this many bytes within one window pause colouring at once;
    /// a later window whose average rate, pauses included, is below it resumes it. A pty
    /// hands over a few bytes per read (a median of 8 during `seq`), so size alone never tells.
    static let bulkWindow: UInt64 = 100_000_000          // ns
    static let bulkBytes = 25_600                         // per window: 256 KB/s
    private var windowStart: UInt64 = 0
    private var windowBytes = 0
    private var bulk = false
    /// Uptime in nanoseconds; tests set their own.
    var clock: @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }

    private enum State { case ground, esc, escIntermediate, csi, osc, oscEsc, string, stringEsc }
    private var state = State.ground
    private var csiParams: [UInt8] = []
    /// A program set a foreground colour (or reverse video): leave its text alone.
    private var fgSet = false
    /// A program set a background colour: a user highlight would not know what to restore.
    private var bgSet = false
    private var inverse = false
    /// A program set bold or faint: an error's own bold would end it.
    private var weightSet = false
    /// An escape sequence the last read ended in the middle of, kept until it is whole: it may
    /// name a colour that has to be said differently (`HighlightPalette.Role.index`).
    private var held: [UInt8] = []
    /// The word the text just before the cursor ends with, across reads and colour changes:
    /// the "1" typed after "web" belongs to a name.
    private var word: [UInt8] = []
    /// The colour that word was given so far, when it got one: its rest gets it too.
    private var wordRule: Rule?
    static let maxWord = 128
    /// The current line's text without escape sequences, for triggers (§17.3).
    private var line: [UInt8] = []
    /// A carriage return came: text after it (not a line feed) overwrites the line.
    private var pendingCR = false
    private var sink: (@Sendable (_ lines: [[UInt8]], _ unfinished: [UInt8]?) -> Void)?
    /// Longest line kept for matching; the rest is cut off.
    public static let maxLine = 4096
    private var altScreen = false {
        didSet { if altScreen != oldValue { flagLock.withLock { altFlag = altScreen } } }
    }
    private var altMode = "1049"
    private let flagLock = NSLock()
    private var altFlag = false
    /// `CSI 3 J` came, and no text since.
    private var historyErased = false

    /// The last chunk ended inside a sequence. Reader thread.
    var isMidway: Bool { state != .ground }

    /// The modes in force, for a carTerm that has to go on after a crash (§20.5). Reader thread.
    private(set) var outputState = TerminalOutput.State()

    /// How often the program has saved the cursor, and the oldest of these places the last chunk
    /// went back to (nil: none). Reader thread.
    private(set) var savedCursors: (saved: Int, back: Int?) = (0, nil)
    private func cursorSaved() { savedCursors.saved += 1 }
    private func cursorBack() { if savedCursors.saved > 0 { savedCursors.back = min(savedCursors.back ?? .max, savedCursors.saved) } }

    /// A private mode, or the keyboard protocol, as the program asks for it.
    private func noteMode(_ text: String, _ final: UInt8) {
        switch final {
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            let on = final == UInt8(ascii: "h")
            if text.hasPrefix("?") {
                for m in text.dropFirst().split(separator: ";").compactMap({ Int($0) }) where TerminalModes.known.contains(m) { outputState.modes.set(m, on) }
            } else {
                for m in text.split(separator: ";").compactMap({ Int($0) }) where TerminalModes.knownANSI.contains(m) {
                    outputState.modes.ansi.removeAll { $0 == m }
                    if on { outputState.modes.ansi.append(m) }
                }
            }
        case UInt8(ascii: "u"):
            let n = Int(text.dropFirst().split(separator: ";", omittingEmptySubsequences: false).first ?? "") ?? 0
            switch text.first {
            case ">"?: outputState.keys = (outputState.keys + [n]).suffix(8)
            case "<"?: outputState.keys = outputState.keys.dropLast(max(1, n))
            case "="?:
                let how = Int(text.split(separator: ";").dropFirst().first ?? "") ?? 1
                let was = outputState.keys.last ?? 0
                outputState.keys = outputState.keys.dropLast() + [how == 2 ? was | n : how == 3 ? was & ~n : n]
            default: break
            }
        default: break
        }
    }

    /// Goes on where another run stopped: what the terminal shows was put there without
    /// passing through here.
    func resume(_ state: TerminalOutput.State, pen: String = "", marks: CommandMarks = CommandMarks()) {
        outputState = state
        altScreen = state.full
        if !pen.isEmpty { applySGR(pen) }
        self.marks = marks
        flagLock.withLock { shownMarks = marks }
    }

    /// For other threads (the timestamp column, §4.9).
    public var isAlternateScreen: Bool { flagLock.withLock { altFlag } }

    /// Where the lines of plain output go (triggers): called on the reader thread once per
    /// read, with the lines that ended in it and, when asked for, what stands unfinished at
    /// its end. Bytes as they came (UTF-8 or not): decoding is the receiver's, off this thread.
    public var onLines: (@Sendable (_ lines: [[UInt8]], _ unfinished: [UInt8]?) -> Void)? {
        get { flagLock.withLock { sink } }
        set { flagLock.withLock { sink = newValue } }
    }

    /// Lines go to `onLines` whether or not a trigger asks for them (the app reads what a
    /// login printed, §5.4, §5.12): on for that stretch only, since putting lines together
    /// is work on every byte of output.
    public var linesAlways: Bool {
        get { flagLock.withLock { sinkAlways } }
        set { flagLock.withLock { sinkAlways = newValue } }
    }
    private var sinkAlways = false

    // MARK: Where commands begin and end (§13 拷贝上一条命令的输出)

    /// The first bytes of the OSC being read: enough for `133;A;carterm=click`.
    private var oscHead: [UInt8] = []
    /// Something was printed on this line.
    private var lineHasText = false
    private var inPrompt = false
    /// zsh has already said whether the output ended its line.
    private var lineEndTold = false
    private var marks = CommandMarks()
    private var shownMarks = CommandMarks()
    /// For other threads.
    public var commandMarks: CommandMarks { flagLock.withLock { shownMarks } }

    private func finishOSC() {
        guard oscHead.count >= 5, oscHead.starts(with: [0x31, 0x33, 0x33, 0x3B]) else { return }
        // A full-screen program may show a shell of its own (mc): only when the shell itself
        // is in front has the program gone without taking its screen along.
        guard !altScreen || (oscHead[4] == UInt8(ascii: "D") && shellInFront?() == true) else { return }
        switch oscHead[4] {
        case UInt8(ascii: "A"):
            inPrompt = true
            (marks.known, marks.running, marks.promptRows, marks.prompt, marks.rowsCounted) = (true, false, 1, "", true)
            marks.click = String(decoding: oscHead, as: UTF8.self).split(separator: ";").lazy
                .first { $0.hasPrefix("carterm=") }.flatMap { .init(rawValue: String($0.dropFirst(8))) }
        case UInt8(ascii: "B"):
            inPrompt = false
            promptEnded = true
        case UInt8(ascii: "C"):
            inPrompt = false
            (marks.known, marks.running, marks.unfinished, marks.lines) = (true, true, false, 0)
            (lineHasText, lineEndTold) = (false, false)
            atStart = outputState
        case UInt8(ascii: "D"):
            if !lineEndTold { marks.unfinished = lineHasText }
            marks.running = false
            following += putBack()
        default: return
        }
        flagLock.withLock { shownMarks = marks }
    }

    // MARK: What a program left behind (technical-design.md §4.7 程序没收拾就走了)

    /// For the terminal right after the sequence being read.
    private var following = ""
    /// The modes as the command began.
    private var atStart = TerminalOutput.State()
    /// Whether the program in front of a pseudo-terminal is a shell. Reader thread.
    var shellInFront: (@Sendable () -> Bool)?
    /// Changes what keys and the mouse send, hides the cursor or cuts long lines. A program
    /// that was killed, or whose connection went away, leaves such a mode on, and every move of
    /// the mouse types `35;11;5M` into the shell.
    static let programModes = [1, 7, 9, 25, 66, 1000, 1002, 1003, 1004, 1005, 1006, 1015, 1016, 2004, 2031, 2048]

    /// The command is over: what it changed and did not change back. What was on before it is
    /// the shell's (fish asks for light/dark reports once and for all) and stays.
    private func putBack() -> String {
        var s = ""
        if altScreen {
            s = "\u{1B}[?\(altMode)l"
            (altScreen, outputState.full, outputState.fullKeys) = (false, false, [])
        }
        for m in Self.programModes {
            let on = atStart.modes.isOn(m)
            guard outputState.modes.isOn(m) != on else { continue }
            s += "\u{1B}[?\(m)\(on ? "h" : "l")"
            outputState.modes.set(m, on)
        }
        let keys = outputState.keys.count - atStart.keys.count
        if keys > 0 {
            s += "\u{1B}[<\(keys)u"
            outputState.keys = outputState.keys.dropLast(keys)
        }
        return s
    }

    /// The shell draws its prompt again for another size (technical-design.md §4.4). Reader thread.
    func promptBegins() { promptEnded = false }
    private var promptEnded = true
    /// What the shell left out at the end of its prompt: that this is the end, and then that
    /// the cursor's row is the prompt's as before, so that all of it goes at the next size.
    /// With one row nobody can tell whether the cursor still is on the row it began on.
    var promptEnd: Data? {
        guard !promptEnded, marks.known, !marks.running, !altScreen, state == .ground else { return nil }
        return Data("\u{1B}]133;B\u{07}\(marks.promptRows > 1 ? "\u{1B}]133;P;k=s\u{07}" : "")".utf8)
    }

    /// Text and line ends as they come, for the marks.
    private func noteText(_ run: UnsafeRawBufferPointer) {
        // zsh ends a line the output left unfinished with a `%` in reverse video; it prints one
        // after every command, and over it when there was nothing to end.
        if inverse, weightSet, run.count == 1, run[0] == 0x25 || run[0] == 0x23 {
            marks.unfinished = lineHasText
            lineEndTold = true
            flagLock.withLock { shownMarks = marks }
        }
        lineHasText = true
        if inPrompt, marks.prompt.utf8.count < 512 { marks.prompt += String(decoding: run, as: UTF8.self) }
    }
    private func noteLineFeed() {
        lineHasText = false
        if inPrompt { movePrompt(by: 1); marks.prompt = "" } else if marks.running { marks.lines += 1 }
    }
    /// The shell draws its prompt again from the top (a new width, a menu of completions): up,
    /// then the same rows once more. powerlevel10k marks no end, so nothing else says how many.
    private func movePrompt(by rows: Int) {
        marks.promptRows = max(1, marks.promptRows + rows)
        flagLock.withLock { shownMarks.promptRows = marks.promptRows }
    }

    public init() {}

    /// Counts `n` bytes in; true while output comes faster than `bulkBytes` per `bulkWindow`.
    private func isBulk(_ n: Int) -> Bool {
        let now = clock()
        let elapsed = now &- windowStart
        if elapsed >= Self.bulkWindow {
            // The span that just ended, a pause after it included.
            bulk = Double(windowBytes) * Double(Self.bulkWindow) >= Double(Self.bulkBytes) * Double(elapsed)
            windowStart = now
            windowBytes = 0
        }
        windowBytes += n
        if windowBytes >= Self.bulkBytes { bulk = true }
        return bulk
    }

    /// Output from before this carTerm came (§23.8), all at once: coloured as if it had come
    /// slowly, and no trigger acts on it.
    func processPast(_ input: UnsafeRawBufferPointer, colours: Bool, highlights: [UserHighlight]) -> Data? {
        let own = clock, later = windowStart &+ 1_000_000_000
        clock = { later }
        defer { clock = own }
        return process(input, colours: colours, triggers: (highlights, false, false))
    }

    /// `colours`: the built-in colouring is on. `triggers`: what triggers ask for (tests pass
    /// their own; the app's is process-wide).
    public func process(_ input: UnsafeRawBufferPointer, colours: Bool,
                        fullScreen: Bool = HighlightSettings.fullScreen,
                        triggers: (highlights: [UserHighlight], lines: Bool, partial: Bool)? = nil) -> Data? {
        savedCursors.back = nil
        let fast = isBulk(input.count)
        let bulk = fast || input.count > Self.maxChunk
        let colour = colours && !bulk
        let tap = triggers ?? TriggerTap.current
        let user = bulk ? [] : tap.highlights
        let lineSink = flagLock.withLock { tap.lines || sinkAlways ? sink : nil }
        var ended: [[UInt8]] = []
        var out = Data()
        var changed = false
        var runStart = -1
        out.reserveCapacity(input.count + 64)
        // Where the escape sequence being read starts in `out`.
        var sequence = 0
        if !held.isEmpty { out.append(contentsOf: held); held.removeAll(keepingCapacity: true); changed = true }
        if bulk { forgetWord() }

        func flushRun(_ end: Int) {
            guard runStart >= 0 else { return }
            let run = UnsafeRawBufferPointer(rebasing: input[runStart..<end])
            runStart = -1
            historyErased = false
            if !altScreen { noteText(run) }
            // Triggers see output, not a full-screen program's redraws.
            if lineSink != nil, !altScreen {
                if pendingCR { line.removeAll(keepingCapacity: true); pendingCR = false }
                let room = Self.maxLine - line.count
                if room > 0 { line.append(contentsOf: run.prefix(room)) }
            }
            guard !bulk else { out.append(contentsOf: run); return }
            let builtIn = colour && !fgSet && !inverse && (!altScreen || fullScreen)
            let userRules = !fgSet && !bgSet && !inverse && !altScreen && run.count <= Self.maxLine ? user : []
            var rule: Rule?
            if builtIn || !userRules.isEmpty {
                // A character cut in two by the read: its bytes pass as they are.
                let (head, tail) = Self.brokenEnds(run)
                let whole = UnsafeRawBufferPointer(rebasing: run[head..<(run.count - tail)])
                let before = Before(word: head == 0 ? String(decoding: word, as: UTF8.self) : "", rule: wordRule)
                if let text = String(validating: whole, as: UTF8.self),
                   let (coloured, last) = Self.colour(text, before: before, user: userRules, builtIn: builtIn, bold: !weightSet) {
                    out.append(contentsOf: run[..<head])
                    out.append(contentsOf: coloured.utf8)
                    out.append(contentsOf: run[(run.count - tail)...])
                    changed = true
                    rule = tail == 0 ? last : nil
                } else {
                    out.append(contentsOf: run)
                }
            } else {
                out.append(contentsOf: run)
            }
            wordRule = rule
            if let space = run.lastIndex(where: { $0 == 0x20 || $0 == 0x09 }) {
                word.removeAll(keepingCapacity: true)
                word.append(contentsOf: run[(space + 1)...].suffix(Self.maxWord))
            } else {
                word.append(contentsOf: run)
                if word.count > Self.maxWord { word.removeFirst(word.count - Self.maxWord) }
            }
        }
        func follow() {
            guard !following.isEmpty else { return }
            out.append(contentsOf: following.utf8)
            following = ""
            changed = true
        }
        func control(_ b: UInt8) {
            if b == 0x0A, !altScreen { noteLineFeed() }
            guard lineSink != nil, !altScreen else { return }
            switch b {
            case 0x0A:
                if !line.isEmpty { ended.append(line) }
                line.removeAll(keepingCapacity: true)
                pendingCR = false
            case 0x0D:
                pendingCR = true
            case 0x08:
                // Backspace: the last character goes (continuation bytes with it).
                while let last = line.popLast(), last & 0xC0 == 0x80 {}
            default:
                break
            }
        }

        for i in 0..<input.count {
            let b = input[i]
            switch state {
            case .ground:
                if b == 0x1B {
                    flushRun(i); state = .esc; sequence = out.count; out.append(b)
                } else if (b < 0x20 && b != 0x09) || b == 0x7F {
                    flushRun(i); out.append(b); control(b); moved(b)
                } else if runStart < 0 {
                    runStart = i
                }
            case .esc:
                out.append(b)
                switch b {
                case UInt8(ascii: "["): state = .csi; csiParams.removeAll(keepingCapacity: true)
                case UInt8(ascii: "]"): state = .osc; oscHead.removeAll(keepingCapacity: true)
                case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"): state = .string
                // ESC ( 0, ESC # 8, ESC SP F …: intermediates, then a final byte.
                case 0x20...0x2F: state = .escIntermediate
                // The terminal is as new.
                case UInt8(ascii: "c"): state = .ground; outputState = .init(); altScreen = false
                case UInt8(ascii: "7"): state = .ground; cursorSaved()
                case UInt8(ascii: "8"): state = .ground; cursorBack()
                default: state = .ground
                }
            case .escIntermediate:
                out.append(b)
                if !(0x20...0x2F).contains(b) { state = .ground }
            case .csi:
                out.append(b)
                if b >= 0x40 && b <= 0x7E {
                    if let said = finishCSI(final: b) {
                        out.replaceSubrange(out.index(out.startIndex, offsetBy: sequence)..., with: said.utf8)
                        changed = true
                    }
                    state = .ground
                    follow()
                } else {
                    csiParams.append(b)
                }
            case .osc:
                out.append(b)
                if b == 0x07 { state = .ground; finishOSC(); follow() } else if b == 0x1B { state = .oscEsc; finishOSC() }
                else if oscHead.count < 32 { oscHead.append(b) }
            case .oscEsc:
                out.append(b)
                state = b == UInt8(ascii: "\\") ? .ground : .osc
                if state == .ground { follow() }
            case .string:
                out.append(b)
                if b == 0x1B { state = .stringEsc }
            case .stringEsc:
                out.append(b)
                state = b == UInt8(ascii: "\\") ? .ground : .string
            }
        }
        flushRun(input.count)
        if state == .csi {
            let start = out.index(out.startIndex, offsetBy: sequence)
            held = Array(out[start...])
            out.removeSubrange(start...)
            changed = true
        }
        // What stands unfinished (a prompt): matched if the output pauses here.
        if let lineSink {
            let unfinished = tap.partial && !altScreen && !pendingCR && !line.isEmpty ? line : nil
            if !ended.isEmpty || unfinished != nil { lineSink(ended, unfinished) }
        }
        return changed ? out : nil
    }

    /// The bytes at either end of a run that are part of a character cut in two.
    static func brokenEnds(_ run: UnsafeRawBufferPointer) -> (head: Int, tail: Int) {
        var head = 0
        while head < min(3, run.count), run[head] & 0xC0 == 0x80 { head += 1 }
        for back in 1...3 where run.count - back >= head {
            let b = run[run.count - back]
            if b & 0xC0 == 0x80 { continue }
            let length = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
            return (head, length > back ? back : 0)
        }
        return (head, 0)
    }

    private func forgetWord() { word.removeAll(keepingCapacity: true); wordRule = nil }

    /// A control character moved the cursor: what stands before it now.
    private func moved(_ b: UInt8) {
        switch b {
        case 0x08:
            while let last = word.popLast(), last & 0xC0 == 0x80 {}
            wordRule = nil
        case 0x07, 0x0E, 0x0F: break
        default: forgetWord()
        }
    }

    /// SGR (colour state) and DEC private modes (alternate screen). Returns the sequence to
    /// send instead, when a program names a colour whose place carTerm's own colours have.
    private func finishCSI(final: UInt8) -> String? {
        let text = String(decoding: csiParams, as: UTF8.self)
        if inPrompt {
            let n = min(max(Int(text) ?? 1, 1), 1000)
            switch final {
            case UInt8(ascii: "A"): movePrompt(by: -n)
            case UInt8(ascii: "B"): movePrompt(by: n)
            case UInt8(ascii: "H"): movePrompt(by: -marks.promptRows)      // ⌃L: from the top of the screen
            default: break
            }
        }
        switch final {
        case UInt8(ascii: "m"): break
        case UInt8(ascii: "D"):
            // Left by n: line editors do it before they write a word again.
            for _ in 0..<min(max(Int(text) ?? 1, 1), word.count) { moved(0x08) }
        // Erasing, inserting and modes leave the cursor where it is.
        case UInt8(ascii: "K"), UInt8(ascii: "J"), UInt8(ascii: "P"), UInt8(ascii: "@"), UInt8(ascii: "X"),
             UInt8(ascii: "h"), UInt8(ascii: "l"), UInt8(ascii: "q"), UInt8(ascii: "n"), UInt8(ascii: "p"): break
        // Keyboard modes (`CSI > 1 u`); a bare `CSI u` puts a saved cursor back.
        case UInt8(ascii: "u") where !csiParams.isEmpty: break
        default: forgetWord()
        }
        if final == UInt8(ascii: "m") {
            // `CSI > 4 ; 2 m` and the like set key modes, not colours.
            guard csiParams.first.map({ $0 < 0x3C }) ?? true else { return nil }
            applySGR(text)
            return Self.inFull(text)
        }
        // `clear` empties the history and then the screen, and at that libghostty, which takes
        // it for ⌃L at a prompt, moves the screen's rows into the history: they came back as
        // soon as the terminal got narrower. The history once more, then.
        if final == UInt8(ascii: "J"), !altScreen {
            if text == "2", historyErased { following = "\u{1B}[3J" }
            historyErased = text == "3"
        }
        if final == UInt8(ascii: "h") || final == UInt8(ascii: "l") || final == UInt8(ascii: "u") { noteMode(text, final) }
        if text.isEmpty { if final == UInt8(ascii: "s") { cursorSaved() } else if final == UInt8(ascii: "u") { cursorBack() } }
        if (final == UInt8(ascii: "h") || final == UInt8(ascii: "l")), text.hasPrefix("?") {
            let modes = text.dropFirst().split(separator: ";")
            if let how = modes.first(where: { $0 == "1049" || $0 == "1047" || $0 == "47" }) {
                altScreen = final == UInt8(ascii: "h")
                altMode = String(how)
                outputState.full = altScreen
                line.removeAll(keepingCapacity: true)
                pendingCR = false
                forgetWord()
            }
        }
        return nil
    }

    /// SGR parameters `text` with every colour-table entry that carTerm uses for its own
    /// colours said as the colour a program expects there (`38;5;57` → `38;2;95;0;255`); nil
    /// when there is none.
    static func inFull(_ text: String) -> String? {
        guard text.contains("5") else { return nil }
        var params = text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var found = false
        func direct(_ kind: String, _ n: Int) -> [String] {
            let c = HighlightPalette.cube(n)
            found = true
            return [kind, "2", String(c.r), String(c.g), String(c.b)]
        }
        var i = 0
        while i < params.count {
            let parts = params[i].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let kind = parts[0]
            guard ["38", "48", "58"].contains(kind) else { i += 1; continue }
            if parts.count >= 3 {
                if parts[1] == "5", let n = Int(parts[2]), HighlightPalette.isReserved(n) {
                    params.replaceSubrange(i...i, with: direct(kind, n)); i += 5
                } else { i += 1 }
            } else if parts.count == 1, i + 2 < params.count, params[i + 1] == "5" {
                if let n = Int(params[i + 2]), HighlightPalette.isReserved(n) {
                    params.replaceSubrange(i...(i + 2), with: direct(kind, n)); i += 5
                } else { i += 3 }
            } else if parts.count == 1, i + 1 < params.count, params[i + 1] == "2" {
                i += 5
            } else { i += 1 }
        }
        return found ? "\u{1B}[" + params.joined(separator: ";") + "m" : nil
    }

    private func applySGR(_ text: String) {
        // Sub-parameters (38:2:...) count as one parameter for our purposes.
        let params = text.isEmpty ? ["0"] : text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < params.count {
            let p = params[i]
            let head = Int(p.split(separator: ":").first ?? "") ?? 0
            switch head {
            case 0: fgSet = false; bgSet = false; inverse = false; weightSet = false
            case 1, 2: weightSet = true
            case 22: weightSet = false
            case 7: inverse = true
            case 27: inverse = false
            case 30...37, 90...97: fgSet = true
            case 39: fgSet = false
            case 40...47, 100...107: bgSet = true
            case 49: bgSet = false
            case 38:
                fgSet = true
                if !p.contains(":") {
                    // 38;5;n or 38;2;r;g;b: skip the arguments.
                    let mode = i + 1 < params.count ? Int(params[i + 1]) : nil
                    i += mode == 5 ? 2 : mode == 2 ? 4 : 0
                }
            case 48, 58:
                if head == 48 { bgSet = true }
                if !p.contains(":") {
                    let mode = i + 1 < params.count ? Int(params[i + 1]) : nil
                    i += mode == 5 ? 2 : mode == 2 ? 4 : 0
                }
            default: break
            }
            i += 1
        }
    }

    // MARK: Rules

    enum Rule: String, CaseIterable, Sendable {
        case permissions, error, warn, success, info, url, datetime, address, path, option, string, number

        var role: HighlightPalette.Role {
            switch self {
            case .permissions: .kind
            case .error: .error
            case .warn: .warn
            case .success: .success
            case .info, .url: .info
            case .datetime, .address: .datetime
            case .path: .path
            case .option: .option
            case .string: .string
            case .number: .number
            }
        }
    }

    /// The built-in rules for the service, which goes by them while carTerm is closed
    /// (`Service/src/colour.rs`, technical-design.md §23.8); `entries`: of the colour table.
    public static var rules: (pattern: String, groups: [String], names: String, entries: [String: Int]) {
        (regex.pattern, groups.map(\.rawValue), lsDirName.pattern, Dictionary(uniqueKeysWithValues: Rule.allCases.map { ($0.rawValue, $0.role.index) }))
    }

    /// What stands right before a run of text: the word it may go on with, and that word's
    /// colour so far.
    struct Before { var word = ""; var rule: Rule? }

    /// Chinese, Japanese and Korean text and its punctuation. Written without spaces, it ends a
    /// word like a space does (technical-design.md §4.8 中文旁边).
    private static let cjk = #"\u2E80-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF\uFF00-\uFFEF"#

    /// One regex for all rules; `groups` says which rule each capture group is. At a given
    /// position the earliest alternative wins, and the leftmost match overall. Arranged by
    /// what a match begins with: one look at that character rules out most of them (half the
    /// time of one alternative per rule, §4.8).
    private static let (regex, groups): (NSRegularExpression, [Rule]) = {
        // `\w` and `\b` take Chinese for letters: these do not.
        let w = "[\\w&&[^\(cjk)]]", from = "(?<!\(w))", to = "(?!\(w))", han = "(?<=[\(cjk)])"
        let month = "(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sept?|Oct|Nov|Dec)", clock = #"\d{1,2}:\d{2}(?::\d{2})?"#
        let mac = "(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\(to)"
        // Up to Chinese text or a closing quote stuck to it.
        let inURL = #"[^\s"'<>“”‘’—…\#(cjk)]"#
        let inPath = "[A-Za-z0-9_.@+%=,-]"
        var groups: [Rule] = []
        // In the order in which they stand in the pattern.
        func rule(_ r: Rule, _ p: String...) -> String { groups.append(r); return "(\(p.joined(separator: "|")))" }

        // drwxr-xr-x (after whitespace or at the start)
        var p = rule(.permissions, #"(?<!\S)[-bcCdDlMnpPs?][-r][-w][-xsStT][-r][-w][-xsStT][-r][-w][-xsStT][.+@]?(?=\s|$)"#)
        p += "|\(from)(?:(?=[A-Za-z])(?:(?i:"
        // Errors are the strongest colour, so not in names (error.log, payment-failed) nor
        // where there are none ("0 errors", "no errors").
        p += #"(?<![./-])(?<!\#(from)(?:0|no|zero|without)\s)\#(chineseNone)"#
            + rule(.error, "errors?|err!|fail(?:ed|ure|ures|s)?|fatal|denied|refused|invalid|cannot|can't|couldn't|unable|not found|no such [a-z]+(?: or directory)?|unsupported|unknown|panic|segmentation fault|aborted|forbidden|unauthorized|exception|traceback|killed")
            + #"(?!\#(w)|[/-]|\.\w)|"#
        p += rule(.warn, "warn(?:ing|ings)?|deprecated|caution|skipped|stopped|exited|terminated|disconnected|closed|retrying|timeout|timed out|debug") + to + "|"
        p += rule(.success, "ok|okay|success|successful(?:ly)?|succeeded|passed|done|completed?|ready|enabled|active|running|true|yes") + to + "|"
        p += rule(.info, "info|notice|note|connected|listening|started|starting|loading|login|logged in|password|permission|authentication") + to + ")|"
        p += rule(.url, "(?:https?|ftp|ssh|sftp|file)://\(inURL)+") + "|"
        // Dec 20 09:12 and Dec 20  2025 as ls writes them; month and weekday names.
        p += rule(.datetime, #"\#(month)\s+\d{1,2}(?:,?\s+(?:\d{4}|\#(clock)))?\#(to)"#, month + to, "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\(to)") + "|"
        p += rule(.address, mac) + ")"
        p += "|(?=[0-9])(?:"
        // 12月 20 09:12 as ls writes it, 2026年12月20日; 2026-11-25 04:46:24; 04:46:24.
        p += rule(.datetime, #"(?:\d{4}年\s?)?\d{1,2}月\s*\d{1,2}(?:日|(?=\s))(?:\s+(?:\#(clock)|\d{4})(?!\d))?"#,  // l10n: ignore
                  #"\d{4}[-/]\d{1,2}[-/]\d{1,2}(?:[ T]\#(clock)(?:\.\d+)?Z?)?\#(to)"#, #"\#(clock)(?:\.\d+)?\#(to)"#) + "|"
        // IPv4 (with /prefix or :port), MAC.
        p += rule(.address, #"(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:/\d{1,2}|:\d{1,5})?\#(to)"#, mac) + "|"
        // Numbers, but not those in names (web-01, fastapi-0.115.0).
        p += #"(?<!\.)(?<![A-Za-z]-)"# + rule(.number, #"(?:0x[0-9A-Fa-f]+|\d+(?:\.\d+)*%?)(?!\#(w)|\.)"#) + "))"
        p += "|(?=[错致严语失权没未命不拒连段设无])" + rule(.error, chineseErrors)  // l10n: ignore
        p += "|(?=[警连操请已])" + rule(.warn, chineseWarnings)  // l10n: ignore
        // Paths: /x, ~/x, ./x, ../x. Right after Chinese text only what cannot mean "or" (A/B),
        // and no further than the Latin of it.
        p += "|(?=[~./])" + rule(.path, #"(?<![\w./~-])(?:~|\.\.?)?/[\w.@+%=,-]+(?:/[\w.@+%=,-]*)*"#,
                                 "\(han)(?:(?:~|\\.\\.?)/\(inPath)+|/\(inPath)+/\(inPath)+)(?:/\(inPath)*)*")
        // Options after whitespace: -x, --name[=value].
        p += "|(?=-)" + rule(.option, #"(?:(?<!\S)--?|\#(han)--)[A-Za-z](?:\#(w)|-)*(?:=[^\s，。；、）]*)?"#)  // l10n: ignore
        p += #"|(?=["'])"# + rule(.string, #""[^"\n]*"|'[^'\n]*'"#)
        return (try! NSRegularExpression(pattern: p), groups)
    }()

    /// What the shell, the C library, git and make say in a Chinese locale. A word that prose
    /// uses as well (错误, 失败, 无法) only where a message has it: before a colon or a number,
    /// at the end of the line, after the program's name.
    private static let chineseErrors = #"(?:致命|严重|语法)?错误(?=\s?[:：\]】]|\s\d)|\#(chineseNone)失败(?=\s?[:：]|\s*$)"#  // l10n: ignore
        + "|权限不够|没有那个文件或目录|未找到命令|命令未找到|不允许的操作|拒绝连接|连接被拒绝|段错误|设备上没有空间|没有到主机的路由"  // l10n: ignore
        + #"|(?<=[:：]\s?)无法(?:访问|打开|创建|删除|移动|复制|读取|写入|执行|连接|获取|解析|启动)(?:普通文件|文件|目录)?"#  // l10n: ignore
    private static let chineseWarnings = #"警告(?=\s?[:：\]】])|(?:连接|操作|请求)超时|已弃用"#  // l10n: ignore
    /// 没有 error, 0 个失败.
    private static let chineseNone = #"(?<!没有\s?)(?<!(?<!\d)0\s?个\s?)"#  // l10n: ignore

    /// The name column of an `ls -l` line for a directory or link: what follows the date, in
    /// each way ls writes one. (A directory's size is often 4096, which is no year.)
    private static let lsDirName = try! NSRegularExpression(
        pattern: "^[dl][-r][-w][-xsStT][-r][-w][-xsStT][-r][-w][-xsStT][.+@]?\\s.*?\\s(?:"
            // Dec 20 09:12, 12月 20 2025
            + "(?:\\p{L}{3,9}\\.?|\\d{1,2}月)\\s+\\d{1,2}日?\\s+(?:\\d{1,2}:\\d{2}|\\d{4})"  // l10n: ignore
            // 20 Dec 09:12
            + "|\\d{1,2}\\s+(?:\\p{L}{3,9}\\.?|\\d{1,2}月)\\s+(?:\\d{1,2}:\\d{2}|\\d{4})"  // l10n: ignore
            // 2026-12-20 09:12, with seconds and zone; 12-20 09:12
            + "|\\d{4}-\\d{2}-\\d{2}(?:\\s+\\d{2}:\\d{2}(?::\\d{2}(?:\\.\\d+)?)?(?:\\s+[-+]\\d{4})?)?"
            + "|\\d{2}-\\d{2}\\s+\\d{2}:\\d{2}"
            + ")\\s+(\\S.*?)\\s*$")

    /// Colour on, by role: an entry of the terminal's colour table (`HighlightPalette`).
    private static let on = HighlightPalette.Role.allCases.map { "\u{1B}[38;5;\($0.index)m" }
    private static let reset = "\u{1B}[39m"
    private static let boldError = "\u{1B}[1;38;5;\(HighlightPalette.Role.error.index)m"
    private static let boldReset = "\u{1B}[22;39m"

    private static func sgr(_ code: Int, _ c: HighlightPalette.RGB) -> String { "\u{1B}[\(code);2;\(c.r);\(c.g);\(c.b)m" }

    /// `text` with colours added — the user's highlights, and the built-in ones around and,
    /// under a background-only highlight, inside them — and the built-in rule its last word
    /// got; nil when nothing matched. User rules claim text in list order; a later rule gets
    /// what is left (§17.3). `bold`: errors may be bold (the program set no weight itself).
    static func colour(_ text: String, before: Before = Before(), user: [UserHighlight] = [],
                       builtIn: Bool, bold: Bool = true) -> (text: String, last: Rule?)? {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var claimed: [(range: NSRange, rule: UserHighlight)] = []
        for h in user {
            let start = DispatchTime.now().uptimeNanoseconds
            let found = h.regex.matches(in: text, range: all)
            if Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 > TriggerTap.slow { TriggerTap.dropSlow(h.id); continue }
            for m in found where m.range.length > 0 && !claimed.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }) {
                claimed.append((m.range, h))
            }
        }
        guard !claimed.isEmpty else { return builtIn ? builtInColours(text, before: before, bold: bold) : nil }
        claimed.sort { $0.range.location < $1.range.location }
        func plain(_ r: NSRange) -> (text: String, last: Rule?) {
            let s = ns.substring(with: r)
            guard builtIn, !s.isEmpty else { return (s, nil) }
            return builtInColours(s, before: r.location == 0 ? before : Before(), bold: bold) ?? (s, nil)
        }
        var out = ""
        var pos = 0
        for (r, h) in claimed {
            out += plain(NSRange(location: pos, length: r.location - pos)).text
            if let f = h.foreground { out += sgr(38, f) }
            if let b = h.background { out += sgr(48, b) }
            // Its own text colour replaces the built-in one; a background alone goes under it.
            out += h.foreground == nil ? plain(r).text : ns.substring(with: r)
            if h.foreground != nil { out += reset }
            if h.background != nil { out += "\u{1B}[49m" }
            pos = r.location + r.length
        }
        let rest = plain(NSRange(location: pos, length: ns.length - pos))
        return (out + rest.text, rest.last)
    }

    /// `text` with colour sequences around what the built-in rules match, or nil for none.
    /// The rules see the word it goes on with; what they match across that seam is coloured
    /// from there on when its beginning got the same colour, and left alone otherwise.
    private static func builtInColours(_ text: String, before: Before, bold: Bool) -> (text: String, last: Rule?)? {
        let ns = (before.word + text) as NSString
        let start = (before.word as NSString).length
        let all = NSRange(location: 0, length: ns.length)
        // Directory and link names in `ls -l` output (WindTerm shows them in blue).
        let name = start == 0 ? lsDirName.firstMatch(in: text, range: all).map { $0.range(at: 1) } : nil
        var matches = regex.matches(in: ns as String, range: all).compactMap { m -> (NSRange, Rule)? in
            guard let rule = groups.indices.first(where: { m.range(at: $0 + 1).location != NSNotFound }).map({ groups[$0] }) else { return nil }
            if let name, NSIntersectionRange(name, m.range).length > 0 { return nil }
            let end = m.range.location + m.range.length
            guard end > start else { return nil }
            if m.range.location >= start { return (m.range, rule) }
            return rule == before.rule && rule != .permissions ? (NSRange(location: start, length: end - start), rule) : nil
        }
        if let name { matches.append((name, .info)) }
        matches.sort { $0.0.location < $1.0.location }
        guard let last = matches.last else { return nil }
        var out = ""
        var pos = start
        for (r, rule) in matches {
            out += ns.substring(with: NSRange(location: pos, length: r.location - pos))
            let s = ns.substring(with: r)
            switch rule {
            case .permissions:
                // Runnable is green, as ls itself colours programs: red says something is wrong.
                for (i, ch) in s.enumerated() {
                    let role: HighlightPalette.Role? = i == 0 ? (ch == "-" ? nil : .kind)
                        : ch == "r" ? .info : ch == "w" ? .warn : "xsStT".contains(ch) ? .success : nil
                    out += role.map { on[$0.rawValue] + String(ch) + reset } ?? String(ch)
                }
            case .error where bold:
                out += boldError + s + boldReset
            default:
                out += on[rule.role.rawValue] + s + reset
            }
            pos = r.location + r.length
        }
        out += ns.substring(from: pos)
        return (out, last.0.location + last.0.length == ns.length ? last.1 : nil)
    }
}
