import Foundation

/// tmux control mode (`tmux -C`), technical-design.md §15.2: what the server says, line by
/// line. Facts marked [S4] were measured on tmux 3.3a (docs/spikes/S4-report.md).
public enum TmuxEvent: Equatable, Sendable {
    /// A pane's program wrote these bytes (`%output` / `%extended-output`, unescaped).
    case output(pane: Int, Data)
    /// The answer to one command: `%begin` … `%end` (ok) or `%error`. `own` is false for the
    /// block tmux sends unasked when the client attaches [S4: its flags field is 0].
    case block(ok: Bool, own: Bool, lines: [String])
    /// `visible` is what shows of it: one pane alone while that is zoomed, else the same.
    case layoutChanged(window: Int, layout: String, visible: String)
    /// A window appeared or went; which session it belongs to is not said, so the client
    /// lists the session's windows again [S4: closing one of the attached session's own
    /// windows arrives as `%unlinked-window-close`].
    case windowsChanged
    case windowRenamed(window: Int, name: String)
    case activePaneChanged(window: Int, pane: Int)
    case activeWindowChanged(window: Int)
    case sessionChanged(id: Int, name: String)
    case sessionRenamed(name: String)
    /// With `pause-after`: this client fell behind and gets no more of the pane's output until
    /// it asks to continue; what was written meanwhile is not sent later [S4].
    case paused(pane: Int)
    case subscription(name: String, pane: Int?, value: String)
    /// The server is done with this client (detached, session or server gone).
    case exit(reason: String?)
    case other(String)
}

/// Splits the control stream into events. Feed it bytes as they arrive; not thread-safe.
public struct TmuxLineParser: Sendable {
    private var partial: [UInt8] = []
    /// Inside `%begin`: its number, whether the command was this client's, and the lines so far.
    private var block: (number: Substring, own: Bool, lines: [String])?

    public init() {}

    public mutating func feed(_ bytes: UnsafeRawBufferPointer) -> [TmuxEvent] {
        var events: [TmuxEvent] = []
        var start = 0
        for i in 0..<bytes.count where bytes[i] == 0x0A {
            if partial.isEmpty {
                line(UnsafeRawBufferPointer(rebasing: bytes[start..<i]), into: &events)
            } else {
                partial.append(contentsOf: bytes[start..<i])
                let whole = partial
                partial.removeAll(keepingCapacity: true)
                whole.withUnsafeBytes { line($0, into: &events) }
            }
            start = i + 1
        }
        if start < bytes.count { partial.append(contentsOf: bytes[start...]) }
        return events
    }

    public mutating func feed(_ data: Data) -> [TmuxEvent] {
        data.withUnsafeBytes { feed($0) }
    }

    private mutating func line(_ raw: UnsafeRawBufferPointer, into events: inout [TmuxEvent]) {
        // ssh with a pty would add CR; tolerate it (the channel uses pipes).
        var raw = raw
        if let last = raw.last, last == 0x0D { raw = UnsafeRawBufferPointer(rebasing: raw.dropLast()) }
        if block == nil, raw.count > 8, raw[0] == 0x25 /* % */ {
            if raw.starts(with: Self.outputPrefix) {
                if let e = Self.output(raw, from: Self.outputPrefix.count, extended: false) { events.append(e) }
                return
            }
            if raw.starts(with: Self.extendedPrefix) {
                if let e = Self.output(raw, from: Self.extendedPrefix.count, extended: true) { events.append(e) }
                return
            }
        }
        let text = String(decoding: raw, as: UTF8.self)
        if let b = block {
            // The end must name the same command: a captured screen may itself contain a line
            // that starts with "%end".
            if text.hasPrefix("%end ") || text.hasPrefix("%error ") {
                let parts = text.split(separator: " ")
                if parts.count >= 3, parts[2] == b.number {
                    events.append(.block(ok: text.hasPrefix("%end "), own: b.own, lines: b.lines))
                    block = nil
                    return
                }
            }
            block?.lines.append(text)
            return
        }
        guard text.hasPrefix("%") else {
            if !text.isEmpty { events.append(.other(text)) }
            return
        }
        let parts = text.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
        func id(_ i: Int, _ sigil: Character) -> Int? {
            guard parts.count > i, parts[i].first == sigil else { return nil }
            return Int(parts[i].dropFirst())
        }
        switch parts[0] {
        case "%begin":
            guard parts.count >= 3 else { break }
            let flags = parts.count > 3 ? Int(parts[3]) ?? 1 : 1
            block = (parts[2], flags & 1 == 1, [])
            return
        case "%layout-change":
            // `parts` ends with all that is left: the visible layout, and the window's flags.
            if let w = id(1, "@"), parts.count > 2 {
                let visible = parts.count > 3 ? parts[3].prefix { $0 != " " } : parts[2]
                events.append(.layoutChanged(window: w, layout: String(parts[2]), visible: String(visible))); return
            }
        case "%window-add", "%window-close", "%unlinked-window-add", "%unlinked-window-close":
            events.append(.windowsChanged); return
        case "%window-renamed", "%unlinked-window-renamed":
            if let w = id(1, "@") {
                let name = text.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).dropFirst(2).first.map(String.init) ?? ""
                events.append(.windowRenamed(window: w, name: name)); return
            }
        case "%window-pane-changed":
            if let w = id(1, "@"), let p = id(2, "%") { events.append(.activePaneChanged(window: w, pane: p)); return }
        case "%session-window-changed":
            if let w = id(2, "@") { events.append(.activeWindowChanged(window: w)); return }
        case "%session-changed":
            if let s = id(1, "$") {
                let name = text.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).dropFirst(2).first.map(String.init) ?? ""
                events.append(.sessionChanged(id: s, name: name)); return
            }
        case "%session-renamed":
            events.append(.sessionRenamed(name: String(text.dropFirst("%session-renamed ".count)))); return
        case "%pause":
            if let p = id(1, "%") { events.append(.paused(pane: p)); return }
        case "%subscription-changed":
            // %subscription-changed name $session @window index %pane : value   [S4]
            if let colon = text.range(of: " : ") {
                let head = text[..<colon.lowerBound].split(separator: " ")
                let pane = head.last.flatMap { $0.first == "%" ? Int($0.dropFirst()) : nil }
                events.append(.subscription(name: head.count > 1 ? String(head[1]) : "", pane: pane,
                                            value: String(text[colon.upperBound...])))
                return
            }
        case "%exit":
            events.append(.exit(reason: parts.count > 1 ? String(text.dropFirst("%exit ".count)) : nil)); return
        default:
            break
        }
        events.append(.other(text))
    }

    private static let outputPrefix = Array("%output %".utf8)
    private static let extendedPrefix = Array("%extended-output %".utf8)

    /// `<pane> <data>`, or with pause-after `<pane> <age> … : <data>`.
    private static func output(_ raw: UnsafeRawBufferPointer, from: Int, extended: Bool) -> TmuxEvent? {
        var i = from
        var pane = 0
        while i < raw.count, raw[i] >= 0x30, raw[i] <= 0x39 { pane = pane * 10 + Int(raw[i] - 0x30); i += 1 }
        guard i > from, i < raw.count, raw[i] == 0x20 else { return nil }
        i += 1
        if extended {
            // Skip to " : ".
            var found = false
            while i + 2 < raw.count {
                if raw[i] == 0x20, raw[i + 1] == 0x3A, raw[i + 2] == 0x20 { i += 3; found = true; break }
                i += 1
            }
            guard found else { return nil }
        }
        return .output(pane: pane, unescape(UnsafeRawBufferPointer(rebasing: raw[i...])))
    }

    /// `\ooo` (three octal digits) back to the byte; everything else as it is.
    static func unescape(_ raw: UnsafeRawBufferPointer) -> Data {
        var out = Data(capacity: raw.count)
        var i = 0
        let n = raw.count
        while i < n {
            let b = raw[i]
            if b == 0x5C, i + 3 < n,
               raw[i + 1] >= 0x30, raw[i + 1] <= 0x37, raw[i + 2] >= 0x30, raw[i + 2] <= 0x37, raw[i + 3] >= 0x30, raw[i + 3] <= 0x37 {
                out.append((raw[i + 1] - 0x30) << 6 | (raw[i + 2] - 0x30) << 3 | (raw[i + 3] - 0x30))
                i += 4
            } else {
                out.append(b)
                i += 1
            }
        }
        return out
    }
}

/// Command lines for the control channel.
public enum TmuxCommand {
    /// Bytes for a pane's program, as typed (keys, paste, mouse reports): `send-keys -H`,
    /// which writes them as they are [S4]. A command with some 20,000 arguments fails with
    /// "yacc stack overflow" [S4], so long input goes in several.
    public static func sendKeys(pane: Int, _ bytes: Data, chunk: Int = 512) -> [String] {
        var out: [String] = []
        var i = bytes.startIndex
        while i < bytes.endIndex {
            let end = min(bytes.endIndex, i + chunk)
            var s = "send-keys -t %\(pane) -H"
            s.reserveCapacity(24 + (end - i) * 3)
            for b in bytes[i..<end] {
                s.append(" ")
                s.append(Self.hex[Int(b >> 4)])
                s.append(Self.hex[Int(b & 15)])
            }
            out.append(s)
            i = end
        }
        return out
    }

    private static let hex = Array("0123456789abcdef")

    /// Tells tmux the terminal's default foreground (10) or background (11) for a pane, as
    /// 16-bit `rgb:` components. A control client has no terminal tmux could ask, so without
    /// this tmux answers a program's colour query with black and calls every pane dark
    /// [measured on 3.8: the answer to OSC 10 / 11 and to `CSI ? 996 n` follow the report].
    public static func reportColor(pane: Int, osc: Int, red: Double, green: Double, blue: Double) -> String {
        func hex(_ v: Double) -> String {
            let n = Int((min(1, max(0, v)) * 65535).rounded())
            let h = String(n, radix: 16)
            return String(repeating: "0", count: 4 - h.count) + h
        }
        // Double quotes: tmux reads \033 and \\ as the escape character and a backslash.
        return "refresh-client -r \"%\(pane):\\033]\(osc);rgb:\(hex(red))/\(hex(green))/\(hex(blue))\\033\\\\\""
    }

    /// A string as one tmux argument: single quotes keep everything literal.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Session names tmux accepts unchanged (it replaces `.` and `:`); also keeps them safe
    /// inside the remote shell command.
    public static func isValidSessionName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

/// tmux's `#{version}`: "3.3a", "3.8", "next-3.9".
public struct TmuxVersion: Comparable, Equatable, Sendable {
    public var major: Int
    public var minor: Int

    public init(major: Int, minor: Int) { self.major = major; self.minor = minor }

    public init?(_ text: String) {
        // The first "digits.digits" in it.
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            guard CharacterSet.decimalDigits.contains(scalars[i]) else { i += 1; continue }
            var j = i
            while j < scalars.count, CharacterSet.decimalDigits.contains(scalars[j]) { j += 1 }
            guard j < scalars.count, scalars[j] == ".", j + 1 < scalars.count, CharacterSet.decimalDigits.contains(scalars[j + 1]) else { i = j; continue }
            var k = j + 1
            while k < scalars.count, CharacterSet.decimalDigits.contains(scalars[k]) { k += 1 }
            guard let a = Int(String(String.UnicodeScalarView(scalars[i..<j]))), let b = Int(String(String.UnicodeScalarView(scalars[(j + 1)..<k]))) else { return nil }
            major = a; minor = b
            return
        }
        return nil
    }

    public static func < (a: TmuxVersion, b: TmuxVersion) -> Bool { (a.major, a.minor) < (b.major, b.minor) }
}

/// One window of the attached session, from `list-windows`.
public struct TmuxWindowInfo: Equatable, Sendable {
    public var id: Int
    public var active: Bool
    /// The window's active pane.
    public var pane: Int
    public var layout: String
    /// What shows of the layout: one pane alone while that is zoomed.
    public var visible: String
    /// The name given to it in carTerm (§13 标签改名), kept with the window.
    public var given: String?
    public var name: String

    public static let nameOption = "@carterm-name"
    public static let format = "#{window_id}\t#{window_active}\t#{pane_id}\t#{window_layout}\t#{window_visible_layout}\t#{\(nameOption)}\t#{window_name}"

    public static func parse(_ line: String) -> TmuxWindowInfo? {
        let p = line.split(separator: "\t", maxSplits: 6, omittingEmptySubsequences: false)
        guard p.count == 7, p[0].first == "@", let id = Int(p[0].dropFirst()),
              p[2].first == "%", let pane = Int(p[2].dropFirst()) else { return nil }
        return TmuxWindowInfo(id: id, active: p[1] == "1", pane: pane, layout: String(p[3]),
                              visible: String(p[4].isEmpty ? p[3] : p[4]), given: SavedTab.cleanedName(String(p[5])), name: String(p[6]))
    }

    /// The commands that give window `id` a name (seen in plain tmux, too), or have tmux name it again.
    public static func rename(_ id: Int, _ name: String?) -> [String] {
        guard let name else { return ["set-option -wu -t @\(id) \(nameOption)", "set-option -wu -t @\(id) automatic-rename"] }
        // rename-window expands formats, and `#(…)` in one runs a command.
        return ["rename-window -t @\(id) -- \(TmuxCommand.quote(name.replacingOccurrences(of: "#", with: "##")))", keep(id, name)]
    }
    /// It was renamed elsewhere.
    public static func keep(_ id: Int, _ name: String) -> String { "set-option -w -t @\(id) \(nameOption) \(TmuxCommand.quote(name))" }
}

/// A session on the server, from `list-sessions`.
public struct TmuxSessionInfo: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var windows: Int
    public var attached: Int
    public var created: Date?

    public static let format = "#{session_name}\t#{session_windows}\t#{session_attached}\t#{session_created}"

    public static func parse(_ line: String) -> TmuxSessionInfo? {
        let p = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard p.count == 4, !p[0].isEmpty, let w = Int(p[1]) else { return nil }
        return TmuxSessionInfo(name: String(p[0]), windows: w, attached: Int(p[2]) ?? 0,
                               created: Double(p[3]).map { Date(timeIntervalSince1970: $0) })
    }

    public static func parseList(_ stdout: String) -> [TmuxSessionInfo] {
        stdout.split(separator: "\n").compactMap { parse(String($0)) }
    }
}
