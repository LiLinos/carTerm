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
    public static var fullScreen: Bool { lock.withLock { inFullScreen } }
}

/// Colours plain program output the way WindTerm does (technical-design.md §4.8). Fed every
/// chunk a terminal's child writes; returns the chunk with colour sequences added around
/// matches, or nil when nothing changed. Only text in the default foreground colour on the
/// primary screen is touched; escape sequences and anything a program coloured itself pass
/// through byte for byte. One instance per terminal, used from its reader thread only.
public final class OutputHighlighter: @unchecked Sendable {
    /// Larger reads are bulk output: passed through (state still tracked).
    public static let maxChunk = 16 * 1024

    private enum State { case ground, esc, escIntermediate, csi, osc, oscEsc, string, stringEsc }
    private var state = State.ground
    private var csiParams: [UInt8] = []
    /// A program set a foreground colour (or reverse video): leave its text alone.
    private var fgSet = false
    private var inverse = false
    private var altScreen = false {
        didSet { if altScreen != oldValue { flagLock.withLock { altFlag = altScreen } } }
    }
    private let flagLock = NSLock()
    private var altFlag = false

    /// For other threads (the timestamp column, §4.9).
    public var isAlternateScreen: Bool { flagLock.withLock { altFlag } }

    public init() {}

    public func process(_ input: UnsafeRawBufferPointer, palette: HighlightPalette?,
                        fullScreen: Bool = HighlightSettings.fullScreen) -> Data? {
        let colour = palette != nil && input.count <= Self.maxChunk
        var out = Data()
        var changed = false
        var runStart = -1
        out.reserveCapacity(input.count + 64)

        func flushRun(_ end: Int) {
            guard runStart >= 0 else { return }
            let run = UnsafeRawBufferPointer(rebasing: input[runStart..<end])
            runStart = -1
            if colour, !fgSet, !inverse, !altScreen || fullScreen, let palette, let coloured = Self.colour(run, palette) {
                out.append(coloured)
                changed = true
            } else {
                out.append(contentsOf: run)
            }
        }

        for i in 0..<input.count {
            let b = input[i]
            switch state {
            case .ground:
                if b == 0x1B {
                    flushRun(i); state = .esc; out.append(b)
                } else if (b < 0x20 && b != 0x09) || b == 0x7F {
                    flushRun(i); out.append(b)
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
            case 0: fgSet = false; inverse = false
            case 7: inverse = true
            case 27: inverse = false
            case 30...37, 90...97: fgSet = true
            case 39: fgSet = false
            case 38:
                fgSet = true
                if !p.contains(":") {
                    // 38;5;n or 38;2;r;g;b: skip the arguments.
                    let mode = i + 1 < params.count ? Int(params[i + 1]) : nil
                    i += mode == 5 ? 2 : mode == 2 ? 4 : 0
                }
            case 48, 58:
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

    /// The run with colours added, or nil if no rule matched (or it is not UTF-8).
    static func colour(_ run: UnsafeRawBufferPointer, _ p: HighlightPalette) -> Data? {
        guard let text = String(validating: run, as: UTF8.self) else { return nil }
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
        return Data(out.utf8)
    }
}
