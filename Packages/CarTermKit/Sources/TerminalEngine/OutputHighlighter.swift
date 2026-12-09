import Foundation

/// Colours for highlighted output (technical-design.md §4.8).
public struct HighlightPalette: Sendable, Equatable {
    public struct RGB: Sendable, Equatable {
        public let r: UInt8, g: UInt8, b: UInt8
        public init(_ hex: UInt32) { r = UInt8(hex >> 16 & 0xff); g = UInt8(hex >> 8 & 0xff); b = UInt8(hex & 0xff) }
        public var hex: String { String(format: "#%02x%02x%02x", r, g, b) }
    }
    public var error, warn, success, info, kind, number, datetime, option, path, string: RGB

    public var all: [RGB] { [error, warn, success, info, kind, number, datetime, option, path, string] }

    /// After WindTerm's dige-black (Monokai family), checked against carTerm's dark background.
    public static let dark = HighlightPalette(
        error: RGB(0xf44747), warn: RGB(0xe0a43a), success: RGB(0x4ec94e), info: RGB(0x6f9cf0),
        kind: RGB(0xc084fc), number: RGB(0xae81ff), datetime: RGB(0xa6e22e), option: RGB(0xfd971f),
        path: RGB(0xe6db74), string: RGB(0xe6db74))

    /// Darker counterparts for light backgrounds.
    public static let light = HighlightPalette(
        error: RGB(0xc62828), warn: RGB(0xa15c07), success: RGB(0x15803d), info: RGB(0x1d4ed8),
        kind: RGB(0x7e22ce), number: RGB(0x6d28d9), datetime: RGB(0x4d7c0f), option: RGB(0xc2410c),
        path: RGB(0x8a5a00), string: RGB(0x8a5a00))
}

/// Process-wide switch and palette, read by every terminal's reader thread.
public enum HighlightSettings {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var enabled = true
    nonisolated(unsafe) private static var palette = HighlightPalette.dark
    nonisolated(unsafe) private static var inFullScreen = true

    /// `fullScreen`: also in the alternate screen (tmux, vim, …).
    public static func set(enabled e: Bool, fullScreen f: Bool = true, palette p: HighlightPalette) {
        lock.withLock { enabled = e; inFullScreen = f; palette = p }
    }

    static var current: HighlightPalette? { lock.withLock { enabled ? palette : nil } }
    static var isEnabled: Bool { lock.withLock { enabled } }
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

/// How one terminal's output is coloured and what its triggers need, when that differs from
/// the app's (a profile, technical-design.md §18.2).
public struct OutputStyle: Sendable {
    public var palette: HighlightPalette
    public var highlights: [UserHighlight]
    public var lines: Bool
    public var partial: Bool
    public init(palette: HighlightPalette, highlights: [UserHighlight], lines: Bool, partial: Bool) {
        self.palette = palette; self.highlights = highlights; self.lines = lines; self.partial = partial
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
    private let flagLock = NSLock()
    private var altFlag = false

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

    /// `triggers`: what triggers ask for (tests pass their own; the app's is process-wide).
    public func process(_ input: UnsafeRawBufferPointer, palette: HighlightPalette?,
                        fullScreen: Bool = HighlightSettings.fullScreen,
                        triggers: (highlights: [UserHighlight], lines: Bool, partial: Bool)? = nil) -> Data? {
        let fast = isBulk(input.count)
        let bulk = fast || input.count > Self.maxChunk
        let colour = palette != nil && !bulk
        let tap = triggers ?? TriggerTap.current
        let user = bulk ? [] : tap.highlights
        let lineSink = flagLock.withLock { tap.lines || sinkAlways ? sink : nil }
        var ended: [[UInt8]] = []
        var out = Data()
        var changed = false
        var runStart = -1
        out.reserveCapacity(input.count + 64)

        func flushRun(_ end: Int) {
            guard runStart >= 0 else { return }
            let run = UnsafeRawBufferPointer(rebasing: input[runStart..<end])
            runStart = -1
            // Triggers see output, not a full-screen program's redraws.
            if lineSink != nil, !altScreen {
                if pendingCR { line.removeAll(keepingCapacity: true); pendingCR = false }
                let room = Self.maxLine - line.count
                if room > 0 { line.append(contentsOf: run.prefix(room)) }
            }
            let builtIn = colour && !fgSet && !inverse && (!altScreen || fullScreen) ? palette : nil
            if !user.isEmpty, !fgSet, !bgSet, !inverse, !altScreen, run.count <= Self.maxLine,
               let coloured = Self.colour(run, user: user, builtIn: builtIn) {
                out.append(coloured)
                changed = true
            } else if let builtIn, let coloured = Self.colour(run, builtIn) {
                out.append(coloured)
                changed = true
            } else {
                out.append(contentsOf: run)
            }
        }
        func control(_ b: UInt8) {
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
                    flushRun(i); state = .esc; out.append(b)
                } else if (b < 0x20 && b != 0x09) || b == 0x7F {
                    flushRun(i); out.append(b); control(b)
                } else if runStart < 0 {
                    runStart = i
                }
            case .esc:
                out.append(b)
                switch b {
                case UInt8(ascii: "["): state = .csi; csiParams.removeAll(keepingCapacity: true)
                case UInt8(ascii: "]"): state = .osc
                case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"): state = .string
                // ESC ( 0, ESC # 8, ESC SP F …: intermediates, then a final byte.
                case 0x20...0x2F: state = .escIntermediate
                default: state = .ground
                }
            case .escIntermediate:
                out.append(b)
                if !(0x20...0x2F).contains(b) { state = .ground }
            case .csi:
                out.append(b)
                if b >= 0x40 && b <= 0x7E {
                    finishCSI(final: b)
                    state = .ground
                } else {
                    csiParams.append(b)
                }
            case .osc:
                out.append(b)
                if b == 0x07 { state = .ground } else if b == 0x1B { state = .oscEsc }
            case .oscEsc:
                out.append(b)
                state = b == UInt8(ascii: "\\") ? .ground : .osc
            case .string:
                out.append(b)
                if b == 0x1B { state = .stringEsc }
            case .stringEsc:
                out.append(b)
                state = b == UInt8(ascii: "\\") ? .ground : .string
            }
        }
        flushRun(input.count)
        // What stands unfinished (a prompt): matched if the output pauses here.
        if let lineSink {
            let unfinished = tap.partial && !altScreen && !pendingCR && !line.isEmpty ? line : nil
            if !ended.isEmpty || unfinished != nil { lineSink(ended, unfinished) }
        }
        return changed ? out : nil
    }

    /// SGR (colour state) and DEC private modes (alternate screen).
    private func finishCSI(final: UInt8) {
        let text = String(decoding: csiParams, as: UTF8.self)
        if final == UInt8(ascii: "m") {
            applySGR(text)
        } else if (final == UInt8(ascii: "h") || final == UInt8(ascii: "l")), text.hasPrefix("?") {
            let modes = text.dropFirst().split(separator: ";")
            if modes.contains(where: { $0 == "1049" || $0 == "1047" || $0 == "47" }) {
                altScreen = final == UInt8(ascii: "h")
                line.removeAll(keepingCapacity: true)
                pendingCR = false
            }
        }
    }

    private func applySGR(_ text: String) {
        // Sub-parameters (38:2:...) count as one parameter for our purposes.
        let params = text.isEmpty ? ["0"] : text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < params.count {
            let p = params[i]
            let head = Int(p.split(separator: ":").first ?? "") ?? 0
            switch head {
            case 0: fgSet = false; bgSet = false; inverse = false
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

    private enum Rule: Int, CaseIterable {
        case permissions = 1, error, warn, success, info, url, datetime, address, path, option, string, number
    }

    /// One regex, one capture group per rule in priority order: at a given position the
    /// earliest alternative wins, and the leftmost match overall.
    private static let regex: NSRegularExpression = {
        let words = { (list: String) in "(?i:\\b(?:\(list))\\b)" }
        let parts: [String] = [
            // 1 drwxr-xr-x (after whitespace or at the start)
            "(?<!\\S)[-bcCdDlMnpPs?][-r][-w][-xsStT][-r][-w][-xsStT][-r][-w][-xsStT][.+@]?(?=\\s|$)",
            // 2 errors
            words("errors?|fail(?:ed|ure|ures|s)?|fatal|denied|refused|invalid|cannot|can't|couldn't|unable|not found|no such file or directory|unsupported|unknown|panic|segmentation fault|aborted|forbidden|unauthorized|exception|traceback|killed"),
            // 3 warnings
            words("warn(?:ing|ings)?|deprecated|caution|skipped|stopped|exited|terminated|disconnected|closed|retrying|timeout|timed out|debug"),
            // 4 success
            words("ok|okay|success|successful(?:ly)?|succeeded|passed|done|completed?|ready|enabled|active|running|true|yes"),
            // 5 info
            words("info|notice|note|connected|listening|started|starting|loading|login|logged in|password|permission|authentication"),
            // 6 URLs
            "\\b(?:https?|ftp|ssh|sftp|file)://[^\\s\"'<>]+",
            // 7 dates and times, month and weekday names
            "\\b\\d{4}[-/]\\d{1,2}[-/]\\d{1,2}(?:[ T]\\d{1,2}:\\d{2}(?::\\d{2})?(?:\\.\\d+)?Z?)?\\b|\\b\\d{1,2}:\\d{2}(?::\\d{2})?(?:\\.\\d+)?\\b|\\b(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sept?|Oct|Nov|Dec)\\b|\\b(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\\b",
            // 8 IPv4 (with /prefix or :port), MAC
            "\\b(?:(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)(?:/\\d{1,2}|:\\d{1,5})?\\b|\\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\\b",
            // 9 paths: /x, ~/x, ./x, ../x
            "(?<![\\w./~-])(?:~|\\.\\.?)?/[\\w.@+%=,-]+(?:/[\\w.@+%=,-]*)*",
            // 10 options after whitespace: -x, --name[=value]
            "(?<!\\S)--?[A-Za-z][\\w-]*(?:=[^\\s]*)?",
            // 11 quoted strings
            "\"[^\"\\n]*\"|'[^'\\n]*'",
            // 12 numbers
            "(?<![\\w.])(?:0x[0-9A-Fa-f]+|\\d+(?:\\.\\d+)*%?)(?![\\w.])",
        ]
        return try! NSRegularExpression(pattern: parts.map { "(\($0))" }.joined(separator: "|"))
    }()

    /// The name column of an `ls -l` line for a directory or link: after the time or year.
    private static let lsDirName = try! NSRegularExpression(
        pattern: "^[dl][-r][-w][-xsStT][-r][-w][-xsStT][-r][-w][-xsStT][.+@]?\\s.*?\\s(?:\\d{1,2}:\\d{2}|\\d{4})\\s+(\\S.*?)\\s*$")

    private static func rgb(_ c: HighlightPalette.RGB) -> String { "\u{1B}[38;2;\(c.r);\(c.g);\(c.b)m" }
    private static let reset = "\u{1B}[39m"

    private static func sgr(_ code: Int, _ c: HighlightPalette.RGB) -> String { "\u{1B}[\(code);2;\(c.r);\(c.g);\(c.b)m" }

    /// The run with the user's highlights (and the built-in colours around and, under a
    /// background-only highlight, inside them), or nil if no user rule matched. Rules claim
    /// text in list order; a later rule gets what is left (§17.3).
    static func colour(_ run: UnsafeRawBufferPointer, user: [UserHighlight], builtIn: HighlightPalette?) -> Data? {
        guard let text = String(validating: run, as: UTF8.self) else { return nil }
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
        guard !claimed.isEmpty else { return nil }
        claimed.sort { $0.range.location < $1.range.location }
        func plain(_ r: NSRange) -> String {
            let s = ns.substring(with: r)
            return builtIn.flatMap { colour(text: s, $0) } ?? s
        }
        var out = ""
        var pos = 0
        for (r, h) in claimed {
            out += plain(NSRange(location: pos, length: r.location - pos))
            if let f = h.foreground { out += sgr(38, f) }
            if let b = h.background { out += sgr(48, b) }
            // Its own text colour replaces the built-in one; a background alone goes under it.
            out += h.foreground == nil ? plain(r) : ns.substring(with: r)
            if h.foreground != nil { out += reset }
            if h.background != nil { out += "\u{1B}[49m" }
            pos = r.location + r.length
        }
        out += plain(NSRange(location: pos, length: ns.length - pos))
        return Data(out.utf8)
    }

    /// The run with colours added, or nil if no rule matched (or it is not UTF-8).
    static func colour(_ run: UnsafeRawBufferPointer, _ p: HighlightPalette) -> Data? {
        guard let text = String(validating: run, as: UTF8.self) else { return nil }
        return colour(text: text, p).map { Data($0.utf8) }
    }

    /// `text` with colour sequences around what the built-in rules match, or nil for none.
    static func colour(text: String, _ p: HighlightPalette) -> String? {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        // Directory and link names in `ls -l` output (WindTerm shows them in blue).
        let name = lsDirName.firstMatch(in: text, range: all).map { $0.range(at: 1) }
        var matches = regex.matches(in: text, range: all).compactMap { m -> (NSRange, Rule)? in
            guard let rule = Rule.allCases.first(where: { m.range(at: $0.rawValue).location != NSNotFound }) else { return nil }
            if let name, NSIntersectionRange(name, m.range).length > 0 { return nil }
            return (m.range, rule)
        }
        if let name { matches.append((name, .info)) }
        matches.sort { $0.0.location < $1.0.location }
        guard !matches.isEmpty else { return nil }
        var out = ""
        var pos = 0
        for (r, rule) in matches {
            out += ns.substring(with: NSRange(location: pos, length: r.location - pos))
            let s = ns.substring(with: r)
            switch rule {
            case .permissions:
                for (i, ch) in s.enumerated() {
                    let c: HighlightPalette.RGB? = i == 0 ? (ch == "-" ? nil : p.kind)
                        : ch == "r" ? p.info : ch == "w" ? p.warn : "xsStT".contains(ch) ? p.error : nil
                    out += c.map { rgb($0) + String(ch) + reset } ?? String(ch)
                }
            default:
                let c: HighlightPalette.RGB = switch rule {
                case .error: p.error
                case .warn: p.warn
                case .success: p.success
                case .info, .url: p.info
                case .datetime, .address: p.datetime
                case .path: p.path
                case .option: p.option
                case .string: p.string
                case .number: p.number
                case .permissions: p.kind
                }
                out += rgb(c) + s + reset
            }
            pos = r.location + r.length
        }
        out += ns.substring(from: pos)
        return out
    }
}
