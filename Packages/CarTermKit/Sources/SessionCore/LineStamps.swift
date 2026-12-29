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
    /// `prompt`: how many characters of the text are the prompt's (nil: not known).
    struct Command: Codable, Equatable {
        var text: String; var code: Int?; var prompt: Int?
        /// How long it ran, and the rows of its prompt above the one it was typed on.
        var seconds: Double?; var above: Int?
    }
    private var commands: [Int: Command] = [:]
    private struct Typed {
        var row: Int, text: String
        /// The prompt it was typed at: its rows, and what its last one says.
        var rows = 1, prompt = ""
        var skip: Int?
        /// Looked for again after Return.
        var settled = false
        /// Rows of the prompt that stay above this one.
        var above: Int
    }
    private var typed: Typed?
    /// The command typed last is still running.
    public var isRunning = false

    /// Return was pressed at the shell's prompt, on this row.
    public func commandTyped(_ text: String, row: Int, promptRows: Int = 1, prompt: String = "") {
        let rows = min(max(1, promptRows), 20, row + 1)
        typed = Typed(row: row, text: text, rows: rows, prompt: prompt, above: rows - 1)
    }

    /// The rows the command typed last may stand on: to be read once after Return and given to
    /// `typedStands`. Many a prompt is drawn again then, shorter (powerlevel10k's transient
    /// prompt, starship's): `╰─ make` becomes `❯ make`, a row further up.
    public var typedRows: Range<Int>? { typed.flatMap { $0.settled ? nil : ($0.row - $0.rows + 1)..<($0.row + 1) } }

    public func typedStands(_ rows: [String], now: Date) {
        guard var t = typed, !t.settled, rows.count == t.rows else { return }
        t.settled = true
        let first = t.row - t.rows + 1
        // They may never have been read since (a long output rushed by): no new lines later.
        for (i, line) in rows.enumerated() where texts[first + i] != line {
            texts[first + i] = line
            times[first + i] = line.isEmpty ? nil : times[first + i] ?? now
        }
        // Text sent at once with its Return was not on the screen yet: only the prompt was.
        if let line = rows.last, line == t.text, Self.isBare(line) {
            // `clear`, sent at once: the prompt that stands there is the next one.
            t.text = ""
        } else if let line = rows.last, line.hasPrefix(t.text) {
            t.skip = Self.skip(t, in: line)
            t.text = line
        } else {
            for (i, line) in rows.enumerated() where !line.isEmpty {
                guard var skip = Self.prompt(of: line, typed: t.text) else { continue }
                // A prompt that is wider than the terminal: the command is not on this row.
                if t.text.count > line.count, t.text.hasPrefix(line), Self.isBare(t.text) || t.prompt.count >= line.count { skip = line.count }
                (t.row, t.text, t.skip, t.above) = (first + i, line, skip, 0)
                break
            }
        }
        typed = t
    }

    /// The same for a line that begins with what was there at Return.
    private static func skip(_ t: Typed, in line: String) -> Int? {
        !t.prompt.isEmpty && line.hasPrefix(t.prompt) ? t.prompt.count : isBare(t.text) && line.count > t.text.count ? t.text.count : nil
    }

    /// How many characters of `line` stand before the command that was typed as the end of
    /// `typed`, after another prompt; nil: it is not there.
    static func prompt(of line: String, typed: String) -> Int? {
        // Where words begin.
        func words(_ s: String) -> [String.Index] {
            s.indices.filter { !s[$0].isWhitespace && ($0 == s.startIndex || s[s.index(before: $0)].isWhitespace) }
        }
        let at = words(line)
        // Not on the screen yet at Return: any line that has something after its prompt.
        if isBare(typed) { return bare(line) }
        for w in words(typed) {
            // The line may be cut at the terminal's edge.
            for p in at where line[p...].hasPrefix(typed[w...]) || line[p...].count > 20 && typed[w...].hasPrefix(line[p...]) {
                return line.distance(from: line.startIndex, to: p) + bare(String(line[p...]))
            }
        }
        return nil
    }
    /// Only a prompt, as far as its last sign tells.
    private static func isBare(_ line: String) -> Bool {
        line.last.map { "$#%>".contains($0) || !$0.isASCII && !$0.isLetter && !$0.isNumber } ?? false
    }
    /// The signs a prompt ends with, at the beginning of the line.
    private static func bare(_ line: String) -> Int {
        var n = 0
        for w in line.split(separator: " ", omittingEmptySubsequences: false) {
            guard w.allSatisfy({ "$#%>".contains($0) || !$0.isASCII && !$0.isLetter && !$0.isNumber }), n + w.count < line.count else { break }
            n += w.count + 1
        }
        return min(n, line.count)
    }

    public func commandEnded(code: Int?, seconds: Double? = nil) {
        if let t = typed, !t.text.isEmpty {
            let now = texts[t.row] ?? "", line = now.hasPrefix(t.text) ? now : t.text
            // Over before anyone looked where it stands.
            commands[t.row] = Command(text: line, code: code, prompt: t.settled ? t.skip : Self.skip(t, in: line), seconds: seconds, above: t.above)
        }
        typed = nil
        if commands.count > 5000 { for r in commands.keys.sorted().prefix(1000) { commands[r] = nil } }
    }

    // MARK: Which command (technical-design.md §4.9)

    public struct Line: Equatable, Sendable {
        public var row: Int
        /// Without the prompt, as far as that is known.
        public var command: String
        public var number: Int?
        public var time: Date?
        public var code: Int?
        public var failed: Bool
        public var seconds: Double?
    }

    /// ⌃C is no failure.
    private static func failed(_ code: Int?) -> Bool { code.map { $0 != 0 && $0 != 130 } ?? false }

    /// The command that printed row `row`: the nearest one above. nil when a command stands on
    /// the row itself or just below (its prompt may be of a few rows), or it can no longer be told.
    public func command(above row: Int) -> Line? {
        var at = commands.keys.lazy.filter { $0 <= row }.max() ?? -1, c = commands[at]
        if isRunning, let t = typed, t.row <= row, t.row > at { (at, c) = (t.row, Command(text: t.text, prompt: t.skip)) }
        guard let c, at < row, isStill(c.text, at: at), !(1...2).contains(where: { commands[row + $0] != nil }) else { return nil }
        return line(c, at: at)
    }

    /// The newest command that stands on a line saying `text` (which may go on over more rows).
    public func command(on text: String) -> Line? {
        guard !text.isEmpty, let at = commands.lazy.filter({ !$0.value.text.isEmpty && (text.hasPrefix($0.value.text) || $0.value.text.hasPrefix(text)) }).map(\.key).max(),
              var c = commands[at] else { return nil }
        if text.count > c.text.count {
            // Only its prompt was seen before it was over.
            if c.prompt == nil, Self.isBare(c.text) { c.prompt = c.text.count }
            c.text = text
        }
        return line(c, at: at)
    }

    private func line(_ c: Command, at: Int) -> Line? {
        let command = c.text.dropFirst(c.prompt ?? Self.bare(c.text)).drop(while: \.isWhitespace)
        return command.isEmpty ? nil : Line(row: at, command: String(command), number: number(at), time: times[at], code: c.code, failed: Self.failed(c.code), seconds: c.seconds)
    }

    /// A command and what it printed.
    public struct Segment: Equatable, Sendable {
        /// Rows from the beginning of the history: where the command stands, and the last one
        /// with anything it printed (its own, when it printed nothing).
        public var row: Int, end: Int
        /// Rows the command itself takes, cut at the terminal's edge.
        public var lines = 1
        public var code: Int?, seconds: Double?
        public var failed = false

        public init(row: Int, end: Int, lines: Int = 1, code: Int? = nil, seconds: Double? = nil, failed: Bool = false) {
            (self.row, self.end, self.lines, self.code, self.seconds, self.failed) = (row, end, lines, code, seconds, failed)
        }
    }

    /// Those that reach into the rows shown. `prompt`: where the prompt begins that waits for
    /// the next command; nil while one runs.
    public func segments(offset: Int, count: Int, prompt: Int?) -> [Segment] {
        func command(_ r: Int) -> Command? {
            if let c = commands[r], isStill(c.text, at: r) { return c }
            if isRunning, let t = typed, t.row == r, isStill(t.text, at: r) { return Command(text: t.text, above: t.above) }
            return nil
        }
        let bottom = offset + count
        var starts = (offset..<bottom).filter { command($0) != nil }
        // The one before the first of them, or before the view.
        var before = commands.keys.lazy.filter { $0 < offset }.max()
        if isRunning, let t = typed, t.row < offset, t.row > before ?? -1 { before = t.row }
        if let b = before, command(b) != nil { starts.insert(b, at: 0) }
        // What follows the last one: a command below the view, or the prompt.
        let next = commands.keys.lazy.filter { $0 >= bottom }.min().flatMap { r in command(r).map { r - ($0.above ?? 0) } }
            ?? prompt.flatMap { $0 > starts.last ?? 0 ? $0 : nil } ?? (bottom >= lastTotal ? bottom : bottom + 1)
        return starts.enumerated().compactMap { i, r in
            guard let c = command(r) else { return nil }
            var end = min(bottom, next - 1)
            if i + 1 < starts.count { end = starts[i + 1] - (command(starts[i + 1])?.above ?? 0) - 1 }
            // Blank rows at the end belong to nobody.
            while end > r, end < bottom, texts[end]?.isEmpty ?? true { end -= 1 }
            guard end >= offset else { return nil }
            var lines = 1
            while joined.contains(r + lines) { lines += 1 }
            return Segment(row: r, end: end, lines: lines, code: c.code, seconds: c.seconds, failed: Self.failed(c.code))
        }
    }

    // MARK: For another screen that shows the same lines (technical-design.md §22.10)

    /// Where a command stands. `id`: the same as long as it is there.
    public struct CommandMark: Equatable, Sendable {
        public var id: Int, row: Int
        /// The line it stands on, as far as it is known.
        public var text: String
        public var code: Int?, seconds: Double?
        /// Rows of its prompt above it.
        public var above = 0
        public var isRunning = false
    }

    /// Those from row `row` on, in their order.
    public func commandMarks(from row: Int) -> [CommandMark] {
        var out = commands.filter { $0.key >= row && isStill($0.value.text, at: $0.key) }.sorted { $0.key < $1.key }
            .map { CommandMark(id: $0.key + gone, row: $0.key, text: $0.value.text, code: $0.value.code, seconds: $0.value.seconds, above: $0.value.above ?? 0) }
        if isRunning, let t = typed, t.settled, t.row >= row, isStill(t.text, at: t.row) {
            out.removeAll { $0.row >= t.row }
            out.append(CommandMark(id: t.row + gone, row: t.row, text: t.text, above: t.above, isRunning: true))
        }
        return out
    }

    /// When the rows from `row` up to `end` were written, [row, how many, seconds since 1970]
    /// for those one after the other; and the last of them with a number.
    public func written(from row: Int, to end: Int) -> (runs: [[Int]], last: (row: Int, number: Int)?) {
        var runs: [[Int]] = [], last: (row: Int, number: Int)?
        for r in max(0, row)..<max(0, row, end) {
            guard let time = times[r] else { continue }
            let t = Int(time.timeIntervalSince1970.rounded(.down))
            if let l = runs.last, l[2] == t, l[0] + l[1] == r { runs[runs.count - 1][1] += 1 } else { runs.append([r, 1, t]) }
            if !joined.contains(r), let n = number(r) { last = (r, n) }
        }
        return (runs, last)
    }

    /// The nearest command above row `row` that failed.
    public func failure(above row: Int) -> Int? {
        commands.lazy.filter { $0.key < row && Self.failed($0.value.code) && self.isStill($0.value.text, at: $0.key) }.map(\.key).max()
    }

    private func number(_ row: Int) -> Int? {
        let n = row + 1 + lineBase - place(row)
        return n > 0 ? n : nil
    }

    private func isStill(_ text: String, at row: Int) -> Bool {
        guard !text.isEmpty, let now = texts[row], !now.isEmpty else { return false }
        return now.hasPrefix(text) || joined.contains(row + 1) && text.hasPrefix(now)
    }

    // Primary screen: by absolute row (scrollback + active area).
    private var texts: [Int: String] = [:]
    private var times: [Int: Date] = [:]
    private var lastTotal = 0
    /// The rows of the screen, when it was last read.
    private var lastCount = 0
    /// Rows that scrolled out of the history limit: keeps line numbers increasing. Below 0
    /// when lines never read turned out to be cut, at another width.
    public private(set) var lineBase = 0
    /// How many rows have moved out at the top since the beginning.
    private var gone = 0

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
        #if DEBUG
        public var runsForTests: [[Int]] { runs }
        #endif

        /// With `rows` more, written while nobody looked: `times` as `runs`, but counted from
        /// the new end (technical-design.md §23.8).
        public func adding(rows: Int, times: [[Int]]) -> Saved {
            var s = self
            s.total += rows
            s.runs += times.filter { $0.count == 3 }.map { [s.total + $0[0], $0[1], $0[2]] }
            return s
        }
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
        if total < lastTotal - lastCount {
            // History cleared (e.g. clear with scrollback). A screen that only became lower,
            // with nothing in its last rows, has as much of it as before.
            texts.removeAll(); times.removeAll()
            joined.removeAll(); uncounted.removeAll(); commands.removeAll(); typed = nil; unread.removeAll()
            oldBelow = 0
        } else if total == lastTotal, total > rows.count {
            // At the history limit the content moves up without the total growing.
            let old = (0..<rows.count).map { texts[offset + $0] ?? "" }
            let k = Self.shift(old: old, new: rows)
            if k > 0 { shiftPrimary(by: k) }
        }
        let before = lastTotal
        lastTotal = total
        lastCount = rows.count
        for (i, text) in rows.enumerated() {
            let r = offset + i
            // It rushed by and is seen for the first time, scrolling back or in a taller window
            // (or was blank when it was): printed no later than the next line whose time is known.
            var now = now
            if r < before, !text.isEmpty, texts[r] == nil || texts[r] == "" && offset + rows.count < total {
                now = (r + 1..<before).lazy.compactMap { self.times[$0] }.first ?? now
            }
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
        var joined2: Set<Int> = [], uncounted2: [Int] = [], typed2: Typed?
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
                if let t = typed, t.row >= l.old, t.row < l.old + l.count { typed2 = t; typed2?.row = row }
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
            var m = Mark(time: t, number: number(r))
            if let c = commands[r], isStill(c.text, at: r) {
                m.isCommand = true
                m.failed = Self.failed(c.code)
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
        gone += k
        uncounted = uncounted.dropFirst(place(k)).map { $0 - k }
        joined = Set(joined.lazy.filter { $0 >= k }.map { $0 - k })
        unread = Set(unread.lazy.filter { $0 >= k }.map { $0 - k })
        commands = commands.reduce(into: [:]) { if $1.key >= k { $0[$1.key - k] = $1.value } }
        typed?.row -= k
        if let t = typed, t.row - t.rows + 1 < 0 { typed = nil }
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
