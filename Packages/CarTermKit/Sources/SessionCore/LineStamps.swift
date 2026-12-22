import Foundation

/// When each terminal row was written, for the timestamp column (technical-design.md §4.9).
/// Fed snapshots of the visible rows; rows whose text changed get the snapshot's time.
public final class LineStamps {
    public struct Mark: Equatable, Sendable {
        public var time: Date?
        /// 1-based line number (primary screen only).
        public var number: Int?
    }

    // Primary screen: by absolute row (scrollback + active area).
    private var texts: [Int: String] = [:]
    private var times: [Int: Date] = [:]
    private var lastTotal = 0
    /// Rows that scrolled out of the history limit: keeps line numbers increasing.
    public private(set) var lineBase = 0

    // Alternate screen: by screen row.
    private var altTexts: [String] = []
    private var altTimes: [Date?] = []

    public init() {}

    // MARK: Over to the next run (technical-design.md §20)

    /// The times of the primary screen's rows, counted from its end: the next run shows the
    /// same rows, and may have kept fewer.
    public struct Saved: Codable, Equatable, Sendable {
        var base: Int
        var total: Int
        /// Rows one after the other with the same second: [first, how many, seconds since 1970].
        var runs: [[Int]]
    }

    public var saved: Saved {
        var runs: [[Int]] = []
        for (row, time) in times.sorted(by: { $0.key < $1.key }) {
            let t = Int(time.timeIntervalSince1970)
            if let l = runs.last, l[2] == t, l[0] + l[1] == row { runs[runs.count - 1][1] += 1 } else { runs.append([row, 1, t]) }
        }
        return Saved(base: lineBase, total: lastTotal, runs: runs)
    }

    /// What the terminal shows when it is first read was there before: nil, and nobody knows
    /// since when.
    public func carry(_ s: Saved?) { carried = s ?? Saved(base: 0, total: 0, runs: []); patience = 20 }
    private var carried: Saved?
    /// Reads to wait through until the terminal says how many rows it has.
    private var patience = 0
    /// Not to be read yet: it has said nothing.
    public func waitsForRows() -> Bool {
        guard carried != nil, patience > 0 else { return false }
        patience -= 1
        return true
    }
    /// Rows above this one have no other time than the one carried over.
    private var oldBelow = 0

    /// False: not all the rows are there yet.
    private func anchor(total: Int) -> Bool {
        guard let c = carried else { return true }
        if total < c.total, patience > 0 { patience -= 1; return false }
        carried = nil
        oldBelow = total
        lineBase = max(0, c.base + c.total - total)
        for r in c.runs where r.count == 3 {
            for row in r[0]..<(r[0] + r[1]) where row + total - c.total >= 0 { times[row + total - c.total] = Date(timeIntervalSince1970: Double(r[2])) }
        }
        return true
    }

    /// The visible rows of the primary screen; the first is absolute row `offset` of `total`.
    public func updatePrimary(rows: [String], offset: Int, total: Int, now: Date) {
        guard anchor(total: total) else { return }
        if total < lastTotal - rows.count {
            // History cleared (e.g. clear with scrollback).
            texts.removeAll(); times.removeAll()
            oldBelow = 0
        } else if total == lastTotal, total > rows.count {
            // At the history limit the content moves up without the total growing.
            let old = (0..<rows.count).map { texts[offset + $0] ?? "" }
            let k = Self.shift(old: old, new: rows)
            if k > 0 { shiftPrimary(by: k) }
        }
        lastTotal = total
        for (i, text) in rows.enumerated() {
            let r = offset + i
            guard texts[r] != text else { continue }
            let isOld = texts[r] == nil && r < oldBelow
            texts[r] = text
            if isOld { continue }
            // A row that became blank (clear, erased line) no longer has a write time.
            if text.isEmpty { times[r] = nil; continue }
            times[r] = now
            // Blank lines just above a new line were written with it.
            var up = r - 1
            while up >= 0, (texts[up] ?? "").isEmpty, times[up] == nil, texts[up] != nil {
                times[up] = now
                up -= 1
            }
        }
        // Rows beyond the end (screen shrank, cleared) are gone.
        if let maxKey = texts.keys.max(), maxKey >= total {
            for k in total...maxKey { texts[k] = nil; times[k] = nil }
        }
        trim()
    }

    public func primaryMarks(offset: Int, count: Int) -> [Mark] {
        (0..<count).map { i in
            let r = offset + i
            guard let t = times[r] else { return Mark(time: nil, number: nil) }
            return Mark(time: t, number: r + 1 + lineBase)
        }
    }

    /// The rows of the alternate screen (tmux, vim). A scroll keeps the moved rows' times.
    public func updateAlternate(rows: [String], now: Date) {
        if altTexts.count != rows.count {
            altTexts = Array(repeating: "", count: rows.count)
            altTimes = Array(repeating: nil, count: rows.count)
        }
        let k = Self.shift(old: altTexts, new: rows)
        var newTimes: [Date?] = Array(repeating: nil, count: rows.count)
        for (i, text) in rows.enumerated() {
            if text.isEmpty { continue }
            if text == altTexts[i] {
                newTimes[i] = altTimes[i] ?? now
            } else if k > 0, i + k < rows.count, text == altTexts[i + k] {
                newTimes[i] = altTimes[i + k] ?? now
            } else {
                newTimes[i] = now
            }
        }
        altTexts = rows
        altTimes = newTimes
    }

    public var alternateMarks: [Mark] { altTimes.map { Mark(time: $0, number: nil) } }

    /// Leaving the alternate screen: its rows are gone.
    public func resetAlternate() {
        altTexts = []
        altTimes = []
    }

    /// The upward shift k that makes most non-empty new rows equal old rows i + k (0: none).
    static func shift(old: [String], new: [String]) -> Int {
        let n = min(old.count, new.count)
        guard n > 2 else { return 0 }
        func score(_ k: Int) -> Int {
            var s = 0
            for i in 0..<(n - k) where !new[i].isEmpty && new[i] == old[i + k] { s += 1 }
            return s
        }
        let still = score(0)
        var best = (k: 0, s: still)
        for k in 1..<n {
            let s = score(k)
            if s > best.s { best = (k, s) }
        }
        // A real scroll: clearly more rows line up shifted than in place, and enough of them.
        return best.k > 0 && best.s >= 2 && best.s > still ? best.k : 0
    }

    private func shiftPrimary(by k: Int) {
        var t2: [Int: String] = [:], d2: [Int: Date] = [:]
        for (r, v) in texts where r - k >= 0 { t2[r - k] = v }
        for (r, v) in times where r - k >= 0 { d2[r - k] = v }
        texts = t2; times = d2
        lineBase += k
        oldBelow = max(0, oldBelow - k)
    }

    /// Bounded memory: keep the newest 200 000 rows.
    private func trim() {
        guard texts.count > 220_000, let maxKey = texts.keys.max() else { return }
        let cut = maxKey - 200_000
        texts = texts.filter { $0.key > cut }
        times = times.filter { $0.key > cut }
    }
}
