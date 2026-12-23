import Foundation

/// When each terminal row was written, for the timestamp column (technical-design.md §4.9).
/// Fed snapshots of the visible rows; rows whose text changed get the snapshot's time.
public final class LineStamps {
    public struct Mark: Equatable, Sendable {
        public var time: Date?
        /// 1-based line number (primary screen only); nil too for a row that only goes on
        /// with the line above, which the terminal cut.
        public var number: Int?
        public var goesOn = false
        /// A command was typed on this row, and it failed.
        public var isCommand = false
        public var failed = false
    }

    /// Rows that go on with the one above. Those found while they were printed are left out
    /// of the numbers; one found later, scrolling back, is not: numbers already seen stay.
    private var joined: Set<Int> = []
    private var uncounted: [Int] = []           // sorted

    /// Where commands were typed, by absolute row: the row as it stood then, and how it ended.
    /// The text tells whether it is still that row (cleared, reflowed, lost count of).
    struct Command: Codable, Equatable { var text: String; var code: Int? }
    private var commands: [Int: Command] = [:]
    private var typed: (row: Int, text: String)?
    /// The command typed last is still running.
    public var isRunning = false

    /// Return was pressed at the shell's prompt, on this row.
    public func commandTyped(_ text: String, row: Int) { typed = (row, text) }
    public func commandEnded(code: Int?) {
        if let t = typed {
            // Text sent at once with its Return was not on the screen yet: only the prompt was.
            let now = texts[t.row] ?? ""
            commands[t.row] = Command(text: now.hasPrefix(t.text) ? now : t.text, code: code)
        }
        typed = nil
        if commands.count > 5000 { for r in commands.keys.sorted().prefix(1000) { commands[r] = nil } }
    }

    private func isStill(_ text: String, at row: Int) -> Bool {
        guard !text.isEmpty, let now = texts[row], !now.isEmpty else { return false }
        return now.hasPrefix(text) || joined.contains(row + 1) && text.hasPrefix(now)
    }

    // Primary screen: by absolute row (scrollback + active area).
    private var texts: [Int: String] = [:]
    private var times: [Int: Date] = [:]
    private var lastTotal = 0
    /// Rows that scrolled out of the history limit: keeps line numbers increasing. Below 0
    /// when lines never read turned out to be cut, at another width.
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
        var joined: [Int]?
        var uncounted: [Int]?
        var commands: [Int: Command]?
    }

    public var saved: Saved {
        var runs: [[Int]] = []
        for (row, time) in times.sorted(by: { $0.key < $1.key }) {
            let t = Int(time.timeIntervalSince1970)
            if let l = runs.last, l[2] == t, l[0] + l[1] == row { runs[runs.count - 1][1] += 1 } else { runs.append([row, 1, t]) }
        }
        return Saved(base: lineBase, total: lastTotal, runs: runs, joined: joined.sorted(), uncounted: uncounted, commands: commands)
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
        let by = total - c.total
        let counted = (c.uncounted ?? []).map { $0 + by }
        // Not below where it was: after a crash nothing is known of the rows that are there.
        lineBase = max(min(0, c.base), c.base - by - counted.count { $0 < 0 })
        uncounted = counted.filter { $0 >= 0 }
        joined = Set((c.joined ?? []).map { $0 + by }.filter { $0 >= 0 })
        for (r, v) in c.commands ?? [:] where r + by >= 0 { commands[r + by] = v }
        for r in c.runs where r.count == 3 {
            for row in r[0]..<(r[0] + r[1]) where row + total - c.total >= 0 { times[row + total - c.total] = Date(timeIntervalSince1970: Double(r[2])) }
        }
        return true
    }

    /// The visible rows of the primary screen; the first is absolute row `offset` of `total`.
    /// `wraps`: whether each goes on in the next; `columns`: the width they are cut at.
    public func updatePrimary(rows: [String], wraps: [Bool] = [], columns: Int = 0, offset: Int, total: Int, now: Date) {
        guard anchor(total: total) else { return }
        if columns > 0 {
            if self.columns > 0, columns != self.columns { reflow(to: columns, rows: rows, offset: offset, total: total) }
            self.columns = columns
        }
        if total < lastTotal - rows.count {
            // History cleared (e.g. clear with scrollback).
            texts.removeAll(); times.removeAll()
            joined.removeAll(); uncounted.removeAll(); commands.removeAll(); typed = nil; unread.removeAll()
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
            let isUnread = !unread.isEmpty && unread.remove(r) != nil
            guard texts[r] != text else { continue }
            let isOld = isUnread || texts[r] == nil && r < oldBelow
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
            for k in total...maxKey { texts[k] = nil; times[k] = nil; joined.remove(k); commands[k] = nil }
            uncounted.removeAll { $0 >= total }
        }
        let isLive = offset + rows.count >= total
        // Nothing was written below the last text. `reflow` may think so: of a prompt that would
        // have been cut in more rows, had the shell not drawn it anew.
        if isLive { for i in rows.indices.reversed() { if rows[i].isEmpty { times[offset + i] = nil } else { break } } }
        for (i, goesOn) in wraps.dropLast().enumerated() { join(offset + i + 1, goesOn, isLive: isLive) }
        trim()
    }

    private func join(_ row: Int, _ goesOn: Bool, isLive: Bool) {
        if goesOn { joined.insert(row) } else { joined.remove(row) }
        guard isLive else { return }
        let i = place(row), isThere = i < uncounted.count && uncounted[i] == row
        if goesOn, !isThere { uncounted.insert(row, at: i) } else if !goesOn, isThere { uncounted.remove(at: i) }
    }

    // MARK: Another width

    private var columns = 0
    /// Rows placed by `reflow` and not read since: another text there is no new line.
    private var unread: Set<Int> = []

    /// The terminal cut its lines anew: every record moves along with its line. The lines are
    /// put together from the rows as last read and cut again; where that is off (rows never
    /// read, a width judged wrongly), the rows on the screen tell by how much.
    private func reflow(to width: Int, rows: [String], offset: Int, total: Int) {
        guard let first = [texts.keys.min(), times.keys.min()].compactMap({ $0 }).min(), first < lastTotal else { return }
        // Each old row's first new row, and the new rows with their text (nil: unknown).
        var starts: [(old: Int, count: Int, new: Int)] = [], cut: [String?] = []
        var r = first
        while r < lastTotal {
            var n = 1
            while r + n < lastTotal, joined.contains(r + n) { n += 1 }
            starts.append((r, n, first + cut.count))
            let parts = (r..<(r + n)).map { texts[$0] }
            if n == 1, let t = parts[0], t.utf8.count <= width { cut.append(t) }
            else if !parts.contains(nil) { cut += Self.cut(parts.map { $0! }, from: columns, to: width) as [String?] }
            else { cut += parts }
            r += n
        }
        // By how much the rows on the screen are elsewhere: what most of them say.
        var seen: [String: [Int]] = [:], votes: [Int: Int] = [:]
        for (i, t) in rows.enumerated() where !t.isEmpty { seen[t, default: []].append(offset + i) }
        for (i, t) in cut.enumerated() { if let t, let at = seen[t] { for a in at { votes[a - first - i, default: 0] += 1 } } }
        let by = votes.max { ($0.value, -abs($0.key)) < ($1.value, -abs($1.key)) }?.key ?? 0

        var texts2: [Int: String] = [:], times2: [Int: Date] = [:], commands2: [Int: Command] = [:]
        var joined2: Set<Int> = [], uncounted2: [Int] = [], typed2: (row: Int, text: String)?
        var dropped = 0
        for (i, l) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1].new : first + cut.count
            let time = times[l.old]
            for n in l.new..<end {
                let row = n + by, goesOn = n > l.new
                guard row >= 0 else { if goesOn { dropped += 1 }; continue }
                guard row < total else { break }
                if let t = cut[n - first] { texts2[row] = t; unread.insert(row) }
                times2[row] = time
                if goesOn { joined2.insert(row); uncounted2.append(row) }
            }
            let row = l.new + by
            if row >= 0, row < total {
                if let c = commands[l.old] { commands2[row] = c }
                if let t = typed, t.row >= l.old, t.row < l.old + l.count { typed2 = (row, t.text) }
            }
        }
        texts = texts2; times = times2; commands = commands2; typed = typed2
        joined = joined2; uncounted = uncounted2
        unread = Set(texts2.keys)
        lineBase -= by + dropped
        oldBelow = min(oldBelow, total)
        lastTotal = total
    }

    /// One line, given as the rows it was cut into at one width, cut at another.
    static func cut(_ parts: [String], from old: Int, to width: Int) -> [String] {
        var line = ""
        for (i, p) in parts.enumerated() {
            line += p
            guard i + 1 < parts.count else { break }
            // Spaces at the end of a row are not read; a wide character that did not fit
            // leaves a cell empty that is none.
            let missing = old - p.reduce(0) { $0 + TerminalLink.cellWidth($1) }
            if missing > 0, !(missing == 1 && parts[i + 1].first.map { TerminalLink.cellWidth($0) == 2 } ?? false) { line += String(repeating: " ", count: missing) }
        }
        var out: [String] = [], row = "", used = 0
        for c in line {
            let n = TerminalLink.cellWidth(c)
            if used + n > width { out.append(row); row = ""; used = 0 }
            row.append(c); used += n
        }
        out.append(row)
        return out.map { r in String(r[..<(r.lastIndex { $0 != " " }.map { r.index(after: $0) } ?? r.startIndex)]) }
    }

    /// How many of the uncounted rows are above this one.
    private func place(_ row: Int) -> Int {
        var a = 0, b = uncounted.count
        while a < b { let m = (a + b) / 2; if uncounted[m] < row { a = m + 1 } else { b = m } }
        return a
    }

    public func primaryMarks(offset: Int, count: Int) -> [Mark] {
        (0..<count).map { i in
            let r = offset + i
            guard let t = times[r] else { return Mark(time: nil, number: nil) }
            if joined.contains(r) { return Mark(time: t, number: nil, goesOn: true) }
            let number = r + 1 + lineBase - place(r)
            var m = Mark(time: t, number: number > 0 ? number : nil)
            if let c = commands[r], isStill(c.text, at: r) {
                m.isCommand = true
                // ⌃C is no failure.
                m.failed = c.code.map { $0 != 0 && $0 != 130 } ?? false
            } else if isRunning, let c = typed, c.row == r, isStill(c.text, at: r) {
                m.isCommand = true
            }
            return m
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
        lineBase += k - place(k)
        uncounted = uncounted.dropFirst(place(k)).map { $0 - k }
        joined = Set(joined.lazy.filter { $0 >= k }.map { $0 - k })
        unread = Set(unread.lazy.filter { $0 >= k }.map { $0 - k })
        commands = commands.reduce(into: [:]) { if $1.key >= k { $0[$1.key - k] = $1.value } }
        typed = typed.flatMap { $0.row >= k ? ($0.row - k, $0.text) : nil }
        oldBelow = max(0, oldBelow - k)
    }

    /// Bounded memory: keep the newest 200 000 rows.
    private func trim() {
        guard texts.count > 220_000, let maxKey = texts.keys.max() else { return }
        let cut = maxKey - 200_000
        texts = texts.filter { $0.key > cut }
        times = times.filter { $0.key > cut }
        joined = joined.filter { $0 > cut }
    }
}
