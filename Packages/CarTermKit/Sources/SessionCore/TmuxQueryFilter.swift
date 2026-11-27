import Foundation

/// Takes terminal queries out of a pane's output before the terminal sees them
/// (technical-design.md §15.3). `%output` carries what the program wrote, queries included;
/// tmux answers some itself, and a terminal fed the same bytes would answer again — the second
/// answer would reach the program as typed input. Queries tmux leaves unanswered stay in, so
/// the terminal answers those (mode 2026, colours: Claude Code asks both). The same pass tells
/// the terminal not to clear the shell's prompt on a resize (`decideOSC`).
public struct TmuxQueryFilter: Sendable {
    public enum Query: Hashable, Sendable {
        /// `CSI c`, `CSI > c`, `CSI = c`.
        case primaryAttributes, secondaryAttributes, tertiaryAttributes
        /// `CSI 5 n`, `CSI 6 n`, `CSI ? … n`.
        case status, cursorPosition, privateStatus
        /// `CSI ? 996 n`: light or dark.
        case colorScheme
        /// XTVERSION `CSI > q`.
        case version
        /// `CSI Ps t` reports (11, 13–16, 18–21).
        case windowReport(Int)
        /// DECRQM `CSI [?] Ps $ p`.
        case mode
        /// `CSI ? u`.
        case kittyKeyboard
        /// XTQMODKEYS `CSI ? Ps m`.
        case modifyKeys
        /// OSC 10 / 11 with `?`: the default foreground and background.
        case foregroundBackground
        /// OSC 4 / 12–19 with `?`.
        case color
        /// OSC 52 with `?`.
        case clipboard
        /// XTGETTCAP `DCS + q`, DECRQSS `DCS $ q`.
        case termcap, setting
    }

    public struct Policy: Sendable, Equatable {
        /// Queries to remove; nil removes every query (the terminal answers nothing, as
        /// under an ordinary tmux).
        public var drop: Set<Query>?

        public static let everything = Policy(drop: nil)

        /// What tmux 3.3a answers itself [S4, docs/spikes/S4-report.md §2.3].
        public static let tmux33 = Policy(drop: [.primaryAttributes, .secondaryAttributes, .status, .cursorPosition,
                                                 .version, .windowReport(18)])

        /// What tmux 3.8 answers itself [measured, docs/spikes/S4-report.md §6]: also mode
        /// requests, the default colours and the colour scheme (from what the client reported
        /// for the pane, `TmuxCommand.reportColor`), settings and the window's pixel size.
        public static let tmux38 = Policy(drop: [.primaryAttributes, .secondaryAttributes, .status, .cursorPosition, .version,
                                                 .mode, .foregroundBackground, .colorScheme, .setting,
                                                 .windowReport(14), .windowReport(18)])

        /// By `#{version}`: only versions whose answers were measured let the terminal answer
        /// the rest. Versions after the newest measured are taken to answer at least as much.
        public static func forVersion(_ version: String) -> Policy {
            guard let v = TmuxVersion(version) else { return .everything }
            if v.major == 3, v.minor == 3 { return .tmux33 }
            if v >= TmuxVersion(major: 3, minor: 8) { return .tmux38 }
            return .everything
        }

        func drops(_ q: Query) -> Bool { drop?.contains(q) ?? true }
    }

    private enum State { case ground, escape, csi, osc, oscEscape, dcsHead, dcsQuery, dcsQueryEscape, string, stringEscape }

    public var policy: Policy
    private var state = State.ground
    /// A sequence not yet decided on.
    private var held: [UInt8] = []
    /// In `string`: BEL ends it too (OSC).
    private var belEnds = false
    /// Queries removed so far.
    public private(set) var dropped = 0

    public init(policy: Policy) { self.policy = policy }

    public mutating func filter(_ input: Data) -> Data {
        var out = Data(capacity: input.count)
        input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var i = 0
            let n = raw.count
            while i < n {
                if state == .ground {
                    // Plain text: copy up to the next ESC in one go.
                    var j = i
                    while j < n, raw[j] != 0x1B { j += 1 }
                    if j > i { out.append(contentsOf: UnsafeRawBufferPointer(rebasing: raw[i..<j])) }
                    i = j
                    if i < n { held = [0x1B]; state = .escape; i += 1 }
                    continue
                }
                step(raw[i], &out)
                i += 1
            }
        }
        return out
    }

    private mutating func flush(_ out: inout Data) {
        out.append(contentsOf: held)
        held.removeAll(keepingCapacity: true)
    }

    private mutating func step(_ b: UInt8, _ out: inout Data) {
        switch state {
        case .ground:
            if b == 0x1B { held = [b]; state = .escape } else { out.append(b) }
        case .escape:
            switch b {
            case 0x5B: held.append(b); state = .csi                    // [
            case 0x5D: held.append(b); state = .osc                    // ]
            case 0x50: held.append(b); state = .dcsHead                // P
            case 0x5F, 0x5E, 0x58:                                     // _ ^ X: strings to ST
                held.append(b); flush(&out); belEnds = false; state = .string
            case 0x1B: flush(&out); held = [b]
            default: held.append(b); flush(&out); state = .ground
            }
        case .csi:
            if b == 0x1B { flush(&out); held = [b]; state = .escape; return }
            held.append(b)
            if b >= 0x40, b <= 0x7E {
                if let q = Self.csiQuery(held), policy.drops(q) { held.removeAll(keepingCapacity: true); dropped += 1 } else { flush(&out) }
                state = .ground
            } else if b < 0x20 || held.count > 64 {
                flush(&out); state = .ground
            }
        case .osc:
            held.append(b)
            if b == 0x07 { decideOSC(end: 1, &out) }
            else if b == 0x1B { state = .oscEscape }
            else if held.count > 256 { flush(&out); belEnds = true; state = .string }
        case .oscEscape:
            if b == 0x5C { held.append(b); decideOSC(end: 2, &out) }
            else {
                // Not ST: the ESC starts something else.
                held.removeLast(); flush(&out); held = [0x1B]; state = .escape
                step(b, &out)
            }
        case .dcsHead:
            if b == 0x1B { flush(&out); belEnds = false; state = .string; step(b, &out); return }
            held.append(b)
            if held.count == 4 {
                if held[3] == 0x71, held[2] == 0x2B || held[2] == 0x24 { state = .dcsQuery }       // +q, $q
                else { flush(&out); belEnds = false; state = .string }
            }
        case .dcsQuery:
            held.append(b)
            if b == 0x1B { state = .dcsQueryEscape }
            else if held.count > 512 { flush(&out); belEnds = false; state = .string }
        case .dcsQueryEscape:
            held.append(b)
            if b == 0x5C {
                let q: Query = held[2] == 0x2B ? .termcap : .setting
                if policy.drops(q) { held.removeAll(keepingCapacity: true); dropped += 1 } else { flush(&out) }
                state = .ground
            } else if b != 0x1B {
                state = .dcsQuery
            }
        case .string:
            out.append(b)
            if b == 0x1B { state = .stringEscape } else if belEnds, b == 0x07 { state = .ground }
        case .stringEscape:
            out.append(b)
            if b == 0x5C { state = .ground } else if b != 0x1B { state = .string }
        }
    }

    private mutating func decideOSC(end: Int, _ out: inout Data) {
        let body = held[2..<(held.count - end)]
        if let q = Self.oscQuery(body), policy.drops(q) {
            held.removeAll(keepingCapacity: true); dropped += 1
        } else if Self.isPromptStart(body) {
            // The shell marks its prompt (OSC 133 A). A terminal clears a marked prompt when it
            // is resized, counting on the shell to draw it again at once — but here the shell's
            // redraw comes through tmux and may already have arrived when the pane's terminal
            // is resized, and the prompt would be gone for good. `redraw=0` says: leave it.
            out.append(contentsOf: held[..<(held.count - end)])
            out.append(contentsOf: Array(";redraw=0".utf8))
            out.append(contentsOf: held[(held.count - end)...])
            held.removeAll(keepingCapacity: true)
        } else {
            flush(&out)
        }
        state = .ground
    }

    /// `133;A` or `133;N`, with or without options, unless it already says how to redraw.
    static func isPromptStart(_ body: ArraySlice<UInt8>) -> Bool {
        let text = String(decoding: body, as: UTF8.self)
        guard text == "133;A" || text.hasPrefix("133;A;") || text == "133;N" || text.hasPrefix("133;N;") else { return false }
        return !text.contains("redraw=")
    }

    /// `ESC [ <prefix> <params> <intermediates> <final>` as a query, if it is one.
    static func csiQuery(_ s: [UInt8]) -> Query? {
        guard s.count >= 3, let final = s.last else { return nil }
        var i = 2
        var prefix: UInt8?
        if i < s.count - 1, s[i] >= 0x3C, s[i] <= 0x3F { prefix = s[i]; i += 1 }
        var params: [UInt8] = []
        while i < s.count - 1, s[i] >= 0x30, s[i] <= 0x3B { params.append(s[i]); i += 1 }
        let intermediates = Array(s[i..<(s.count - 1)])
        guard intermediates.allSatisfy({ $0 >= 0x20 && $0 <= 0x2F }) else { return nil }
        let p = String(decoding: params, as: UTF8.self)
        let zero = p.isEmpty || p == "0"
        switch (final, prefix, intermediates) {
        case (0x63, nil, []) where zero: return .primaryAttributes             // c
        case (0x63, 0x3E, []) where zero: return .secondaryAttributes          // > c
        case (0x63, 0x3D, []) where zero: return .tertiaryAttributes           // = c
        case (0x6E, nil, []) where p == "5": return .status                    // n
        case (0x6E, nil, []) where p == "6": return .cursorPosition
        case (0x6E, 0x3F, []) where p == "996": return .colorScheme
        case (0x6E, 0x3F, []): return .privateStatus
        case (0x71, 0x3E, []) where zero: return .version                      // > q
        case (0x74, nil, []):                                                  // t
            guard let n = Int(p.split(separator: ";").first ?? ""), [11, 13, 14, 15, 16, 18, 19, 20, 21].contains(n) else { return nil }
            return .windowReport(n)
        case (0x70, nil, [0x24]), (0x70, 0x3F, [0x24]): return .mode           // $ p
        case (0x75, 0x3F, []) where p.isEmpty: return .kittyKeyboard           // ? u
        case (0x6D, 0x3F, []): return .modifyKeys                              // ? m
        default: return nil
        }
    }

    /// An OSC's text (between `ESC ]` and its terminator) as a query, if it is one.
    static func oscQuery(_ body: ArraySlice<UInt8>) -> Query? {
        let parts = body.split(separator: 0x3B, omittingEmptySubsequences: false)
        guard let first = parts.first, let n = Int(String(decoding: first, as: UTF8.self)) else { return nil }
        let asks = parts.dropFirst().contains { $0.elementsEqual([0x3F]) }
        if n == 10 || n == 11 { return asks ? .foregroundBackground : nil }
        if n == 4 || (12...19).contains(n) { return asks ? .color : nil }
        if n == 52 { return asks ? .clipboard : nil }
        return nil
    }
}
