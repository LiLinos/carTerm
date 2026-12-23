import Foundation

/// Whole lines of a terminal picked with the arrow keys (technical-design.md §13 按键盘选整行).
/// Rows are numbered from the top of the screen it began on; those above, scrolled to since,
/// are negative. A line is what the program printed: rows the terminal cut it into are one.
public struct LineSelection {
    private var text: [Int: String] = [:]
    private var wraps: Set<Int> = []
    private let columns: Int
    /// The row at the top of the screen now, and how many it shows.
    public private(set) var top = 0
    private var height = 0
    private var anchor: Int, head: Int

    /// Begins at the last line with text above row `cursor` (nil: on the whole screen); nil
    /// for an empty screen.
    public init?(rows: [String], wraps: [Bool], columns: Int, above cursor: Int?) {
        let filled = rows.indices.filter { !rows[$0].isEmpty }
        guard let start = filled.last(where: { cursor == nil || $0 < cursor! }) ?? filled.last else { return nil }
        self.columns = columns
        anchor = start
        head = start
        read(rows, wraps)
    }

    private mutating func read(_ rows: [String], _ wrapped: [Bool]) {
        height = rows.count
        for (i, r) in rows.enumerated() {
            text[top + i] = r
            // The last row's is not known: what an earlier look at it said stays.
            if i < wrapped.count, wrapped[i] { wraps.insert(top + i) }
        }
    }

    private func line(at row: Int) -> ClosedRange<Int> {
        var a = row, b = row
        while text[a - 1] != nil, wraps.contains(a - 1) { a -= 1 }
        while text[b + 1] != nil, wraps.contains(b) { b += 1 }
        return a...b
    }

    /// The rows selected.
    public var rows: ClosedRange<Int> {
        let a = line(at: anchor), h = line(at: head)
        return min(a.lowerBound, h.lowerBound)...max(a.upperBound, h.upperBound)
    }
    /// The line the arrow keys move from.
    public var headRows: ClosedRange<Int> { line(at: head) }

    /// The lines selected, as the program printed them.
    public var lines: [String] {
        var out: [String] = [], goesOn = false
        for r in rows {
            var s = text[r] ?? ""
            let cut = wraps.contains(r)
            // Blanks at the end of a row are not read; where the line goes on they count.
            if cut { s += String(repeating: " ", count: max(0, columns - TerminalLink.width(of: s))) }
            if goesOn { out[out.count - 1] += s } else { out.append(s) }
            goesOn = cut
        }
        return out
    }

    /// One line up (-1) or down (1). False when that is off the screen: scroll there, tell with
    /// `scrolled`, and move again.
    public mutating func move(_ step: Int, extending: Bool) -> Bool {
        let from = line(at: head), to = step < 0 ? from.lowerBound - 1 : from.upperBound + 1
        guard to >= top, to < top + height else { return false }
        head = to
        if !extending { anchor = to }
        return true
    }

    /// The screen shows these rows now, after scrolling by `step` (-1: one row up). False when
    /// it did not: there is nothing further.
    public mutating func scrolled(_ step: Int, rows: [String], wraps w: [Bool]) -> Bool {
        guard rows.count == height, isMoved(by: step, rows) else { return false }
        top += step
        read(rows, w)
        return true
    }

    private func isMoved(by step: Int, _ rows: [String]) -> Bool {
        func matches(_ d: Int) -> Bool { rows.indices.allSatisfy { i in let known = i + d; return known < 0 || known >= height || rows[i] == text[top + known] } }
        return matches(step) && !matches(0)
    }
}
