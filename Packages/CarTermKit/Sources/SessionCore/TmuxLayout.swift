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

/// What a pane's view needs on screen (technical-design.md §15.10), in points.
public struct TmuxPaneMetrics: Equatable, Sendable {
    public var cellWidth: Double
    public var cellHeight: Double
    /// Beyond its cells: the view's insets and the terminal's padding.
    public var chromeWidth: Double
    public var chromeHeight: Double
    /// Thickness of the line between neighbouring panes.
    public var divider: Double

    public init(cellWidth: Double, cellHeight: Double, chromeWidth: Double, chromeHeight: Double, divider: Double = 1) {
        self.cellWidth = cellWidth; self.cellHeight = cellHeight
        self.chromeWidth = chromeWidth; self.chromeHeight = chromeHeight
        self.divider = divider
    }
}

public enum TmuxDirection: Sendable, Equatable { case left, right, up, down }

extension TmuxLayout {
    public struct Frame: Equatable, Sendable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    /// The line between two neighbours. `pane` is the one before it that touches it: growing
    /// or shrinking that pane moves the line.
    public struct Divider: Equatable, Sendable {
        public var frame: Frame
        /// A vertical line, between panes side by side.
        public var vertical: Bool
        public var pane: Int
    }

    public struct Placement: Equatable, Sendable {
        public var panes: [Int: Frame] = [:]
        public var dividers: [Divider] = []
    }

    /// Pixel size = cells × cell + this, along each axis: panes add their chrome; a line
    /// between neighbours replaces the cell tmux leaves there.
    private func extra(_ m: TmuxPaneMetrics) -> (w: Double, h: Double) {
        switch self {
        case .pane:
            return (m.chromeWidth, m.chromeHeight)
        case .row(_, let c):
            let k = c.map { $0.extra(m) }
            return (k.reduce(0) { $0 + $1.w } + Double(c.count - 1) * (m.divider - m.cellWidth), k.map(\.h).max() ?? 0)
        case .column(_, let c):
            let k = c.map { $0.extra(m) }
            return (k.map(\.w).max() ?? 0, k.reduce(0) { $0 + $1.h } + Double(c.count - 1) * (m.divider - m.cellHeight))
        }
    }

    /// The points this layout needs at its own size.
    public func size(_ m: TmuxPaneMetrics) -> (width: Double, height: Double) {
        let k = extra(m)
        return (Double(frame.width) * m.cellWidth + k.w, Double(frame.height) * m.cellHeight + k.h)
    }

    /// The largest window (columns, rows) that, split like this one, fits `width` x `height`.
    public func windowSize(fittingWidth width: Double, height: Double, _ m: TmuxPaneMetrics) -> (cols: Int, rows: Int) {
        let k = extra(m)
        return (max(2, Int(((width - k.w) / m.cellWidth).rounded(.down))), max(2, Int(((height - k.h) / m.cellHeight).rounded(.down))))
    }

    /// Where every pane and dividing line goes inside `width` x `height`, from the top left
    /// (y grows downward). Each pane gets exactly the points its cells need; a pane at the
    /// right or bottom edge takes up to (just under) a cell of leftover space, so the
    /// terminal's grid stays what tmux says.
    public func place(width: Double, height: Double, _ m: TmuxPaneMetrics) -> Placement {
        var p = Placement()
        place(x: 0, y: 0, width: width, height: height, m, into: &p)
        return p
    }

    private static func fit(_ exact: Double, in available: Double, cell: Double) -> Double {
        let spare = available - exact
        return spare >= 0 && spare < cell - 1 ? available : exact
    }

    private func place(x: Double, y: Double, width: Double, height: Double, _ m: TmuxPaneMetrics, into p: inout Placement) {
        let exact = size(m)
        let w = Self.fit(exact.width, in: width, cell: m.cellWidth), h = Self.fit(exact.height, in: height, cell: m.cellHeight)
        switch self {
        case .pane(let id, _):
            p.panes[id] = Frame(x: x, y: y, width: w, height: h)
        case .row(_, let children):
            var cx = x
            for (i, c) in children.enumerated() {
                let last = i == children.count - 1
                let cw = last ? w - (cx - x) : c.size(m).width
                c.place(x: cx, y: y, width: cw, height: h, m, into: &p)
                cx += cw
                if !last {
                    p.dividers.append(Divider(frame: Frame(x: cx, y: y, width: m.divider, height: h), vertical: true, pane: c.edgePane(.right)))
                    cx += m.divider
                }
            }
        case .column(_, let children):
            var cy = y
            for (i, c) in children.enumerated() {
                let last = i == children.count - 1
                let ch = last ? h - (cy - y) : c.size(m).height
                c.place(x: x, y: cy, width: w, height: ch, m, into: &p)
                cy += ch
                if !last {
                    p.dividers.append(Divider(frame: Frame(x: x, y: cy, width: w, height: m.divider), vertical: false, pane: c.edgePane(.down)))
                    cy += m.divider
                }
            }
        }
    }

    /// A pane of this subtree that touches its right (or bottom) edge.
    private func edgePane(_ side: TmuxDirection) -> Int {
        let f = frame
        let all = panes
        let hit = all.first { p in
            side == .right ? p.frame.x + p.frame.width == f.x + f.width : p.frame.y + p.frame.height == f.y + f.height
        }
        return (hit ?? all[all.count - 1]).id
    }

    /// The pane next to `pane` in a direction: the one across the border that shares the most
    /// of it, nil at the window's edge.
    public func neighbour(of pane: Int, _ d: TmuxDirection) -> Int? {
        let all = panes
        guard let me = all.first(where: { $0.id == pane })?.frame else { return nil }
        func overlap(_ a0: Int, _ a1: Int, _ b0: Int, _ b1: Int) -> Int { min(a1, b1) - max(a0, b0) }
        var best: (id: Int, shared: Int)?
        for p in all where p.id != pane {
            let f = p.frame
            let shared: Int
            switch d {
            case .right: shared = f.x == me.x + me.width + 1 ? overlap(me.y, me.y + me.height, f.y, f.y + f.height) : 0
            case .left: shared = f.x + f.width + 1 == me.x ? overlap(me.y, me.y + me.height, f.y, f.y + f.height) : 0
            case .down: shared = f.y == me.y + me.height + 1 ? overlap(me.x, me.x + me.width, f.x, f.x + f.width) : 0
            case .up: shared = f.y + f.height + 1 == me.y ? overlap(me.x, me.x + me.width, f.x, f.x + f.width) : 0
            }
            if shared > 0, shared > (best?.shared ?? 0) { best = (p.id, shared) }
        }
        return best?.id
    }
}
