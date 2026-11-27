import Foundation

/// A tmux window layout string (technical-design.md §15.4), e.g.
/// `ee87,70x20,0,0{20x20,0,0[20x10,0,0,0,20x9,0,11,3],49x20,21,0,2}`: checksum, then cells
/// `WxH,X,Y` that are a pane (`,id`), panes side by side (`{…}`) or stacked (`[…]`).
/// Sizes and positions are in character cells; neighbours are one cell apart (the border).
public indirect enum TmuxLayout: Equatable, Sendable {
    case pane(id: Int, Rect)
    /// Left to right.
    case row(Rect, [TmuxLayout])
    /// Top to bottom.
    case column(Rect, [TmuxLayout])

    public struct Rect: Equatable, Sendable {
        public var x, y, width, height: Int
        public init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    public var frame: Rect {
        switch self {
        case .pane(_, let r), .row(let r, _), .column(let r, _): return r
        }
    }

    /// Every pane with its place in the window.
    public var panes: [(id: Int, frame: Rect)] {
        switch self {
        case .pane(let id, let r): return [(id, r)]
        case .row(_, let c), .column(_, let c): return c.flatMap(\.panes)
        }
    }

    /// Parses a layout with or without its leading checksum.
    public static func parse(_ string: String) -> TmuxLayout? {
        var s = Substring(string)
        // The checksum is four hex digits and a comma; a cell starts with digits and "x".
        if let comma = s.firstIndex(of: ","), !s[..<comma].contains("x") { s = s[s.index(after: comma)...] }
        guard let l = cell(&s), s.isEmpty else { return nil }
        return l
    }

    private static func number(_ s: inout Substring) -> Int? {
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let n = Int(digits) else { return nil }
        s = s.dropFirst(digits.count)
        return n
    }

    private static func eat(_ c: Character, _ s: inout Substring) -> Bool {
        guard s.first == c else { return false }
        s = s.dropFirst()
        return true
    }

    private static func cell(_ s: inout Substring) -> TmuxLayout? {
        guard let w = number(&s), eat("x", &s), let h = number(&s), eat(",", &s),
              let x = number(&s), eat(",", &s), let y = number(&s) else { return nil }
        let r = Rect(x: x, y: y, width: w, height: h)
        guard let next = s.first else { return nil }
        if next == "," {
            s = s.dropFirst()
            guard let id = number(&s) else { return nil }
            return .pane(id: id, r)
        }
        guard next == "{" || next == "[" else { return nil }
        let close: Character = next == "{" ? "}" : "]"
        s = s.dropFirst()
        var children: [TmuxLayout] = []
        while true {
            guard let c = cell(&s) else { return nil }
            children.append(c)
            if eat(close, &s) { break }
            guard eat(",", &s) else { return nil }
        }
        return next == "{" ? .row(r, children) : .column(r, children)
    }

    /// The layout without its checksum.
    public var body: String {
        let r = frame
        let head = "\(r.width)x\(r.height),\(r.x),\(r.y)"
        switch self {
        case .pane(let id, _): return head + ",\(id)"
        case .row(_, let c): return head + "{" + c.map(\.body).joined(separator: ",") + "}"
        case .column(_, let c): return head + "[" + c.map(\.body).joined(separator: ",") + "]"
        }
    }

    /// As `select-layout` takes it.
    public var string: String { Self.checksum(body) + "," + body }

    /// tmux `layout_checksum`: rotate the 16-bit sum right by one, add the character.
    /// [S4: a layout with this checksum was accepted, a wrong one refused.]
    public static func checksum(_ body: String) -> String {
        var c: UInt16 = 0
        for b in body.utf8 {
            c = (c >> 1) | ((c & 1) << 15)
            c = c &+ UInt16(b)
        }
        let hex = String(c, radix: 16)
        return String(repeating: "0", count: 4 - hex.count) + hex
    }
}
