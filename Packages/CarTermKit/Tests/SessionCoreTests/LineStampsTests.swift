import Foundation
import Testing
@testable import SessionCore

@Suite struct LineStampsTests {
    let t0 = Date(timeIntervalSince1970: 1000)
    let t1 = Date(timeIntervalSince1970: 1005)
    let t2 = Date(timeIntervalSince1970: 1010)

    @Test func newRowsGetTheTimeTheyAppeared() {
        let s = LineStamps()
        // Screen of 4 rows, nothing scrolled yet.
        s.updatePrimary(rows: ["$ ls", "a", "", ""], offset: 0, total: 4, now: t0)
        s.updatePrimary(rows: ["$ ls", "a", "b", "$ "], offset: 0, total: 4, now: t1)
        let m = s.primaryMarks(offset: 0, count: 4)
        #expect(m.map(\.time) == [t0, t0, t1, t1])
        #expect(m.map(\.number) == [1, 2, 3, 4])
    }

    @Test func blankLinesAboveNewOutputAndBelowNothing() {
        let s = LineStamps()
        s.updatePrimary(rows: ["x", "", "", "y", ""], offset: 0, total: 5, now: t0)
        let m = s.primaryMarks(offset: 0, count: 5)
        #expect(m.map(\.time) == [t0, t0, t0, t0, nil])     // trailing blank: not written yet
    }

    @Test func scrollingKeepsTimesByAbsoluteRow() {
        let s = LineStamps()
        s.updatePrimary(rows: ["a", "b", "c"], offset: 0, total: 3, now: t0)
        // Two new lines: the screen scrolled, history grew.
        s.updatePrimary(rows: ["c", "d", "e"], offset: 2, total: 5, now: t1)
        #expect(s.primaryMarks(offset: 0, count: 5).map(\.time) == [t0, t0, t0, t1, t1])
        // Viewing history (offset 0) does not change anything.
        s.updatePrimary(rows: ["a", "b", "c"], offset: 0, total: 5, now: t2)
        #expect(s.primaryMarks(offset: 0, count: 3).map(\.time) == [t0, t0, t0])
    }

    @Test func rewrittenRowGetsTheNewTime() {
        let s = LineStamps()
        s.updatePrimary(rows: ["progress 10%", ""], offset: 0, total: 2, now: t0)
        s.updatePrimary(rows: ["progress 90%", ""], offset: 0, total: 2, now: t1)
        #expect(s.primaryMarks(offset: 0, count: 1).first?.time == t1)
    }

    @Test func clearDropsTheRowsItBlanked() {
        let s = LineStamps()
        s.updatePrimary(rows: ["$ ls", "a", "b", "$ clear", ""], offset: 0, total: 5, now: t0)
        // clear (with scrollback): the prompt is back on the first row, the rest blank.
        s.updatePrimary(rows: ["$ ", "", "", "", ""], offset: 0, total: 5, now: t1)
        var m = s.primaryMarks(offset: 0, count: 5)
        #expect(m.map(\.time) == [t1, nil, nil, nil, nil])
        #expect(m.map(\.number) == [1, nil, nil, nil, nil])
        // The next line below stamps the blank rows above it only when they are its own.
        s.updatePrimary(rows: ["$ ", "$ ", "", "", ""], offset: 0, total: 5, now: t2)
        m = s.primaryMarks(offset: 0, count: 5)
        #expect(m.map(\.time) == [t1, t2, nil, nil, nil])
    }

    /// A window that becomes much lower takes the blank rows below the prompt away: nothing was
    /// cleared.
    @Test func aLowerScreen() {
        let s = LineStamps()
        s.updatePrimary(rows: ["$ ls"] + Array(repeating: "", count: 9), offset: 0, total: 10, now: t0)
        s.commandTyped("$ ls", row: 0); s.typedStands(["$ ls"], now: t0); s.commandEnded(code: 0, seconds: 1)
        // Sent at once with its Return: only the prompt was there, whatever words it has.
        let sent = LineStamps()
        sent.commandTyped("me@mac ~/shop %", row: 0); sent.typedStands(["me@mac ~/shop % make test"], now: t0); sent.commandEnded(code: 2)
        #expect(sent.command(on: "me@mac ~/shop % make test")?.command == "make test")
        // Over before anyone looked.
        let quick = LineStamps()
        quick.commandTyped("me@mac ~/shop %", row: 0, prompt: "me@mac ~/shop % ")
        quick.updatePrimary(rows: ["me@mac ~/shop % seq 3", "1", ""], offset: 0, total: 3, now: t0); quick.commandEnded(code: 0)
        #expect(quick.command(above: 1)?.command == "seq 3")
        let quicker = LineStamps()
        quicker.commandTyped("me@mac ~/shop %", row: 0, prompt: "me@mac ~/shop % "); quicker.commandEnded(code: 0)
        #expect(quicker.command(on: "me@mac ~/shop % seq 3")?.command == "seq 3")
        // The prompt alone fills the row: no word of it is taken for a command.
        for typed in ["me@mac ~/a/very/long/way/to/shop %", "me@mac ~/a/very/long/way/to/shop % make"] {
            let wide = LineStamps()
            wide.commandTyped(typed, row: 0, prompt: "me@mac ~/a/very/long/way/to/shop %"); wide.typedStands(["me@mac ~/a/very/long/wa"], now: t0); wide.commandEnded(code: 0)
            #expect(wide.command(above: 1) == nil && wide.primaryMarks(offset: 0, count: 1)[0].isCommand)
        }
        s.updatePrimary(rows: ["$ ls", "a", "$ "] + Array(repeating: "", count: 7), offset: 0, total: 10, now: t0)
        s.updatePrimary(rows: ["$ ls", "a", "$ ", ""], offset: 0, total: 4, now: t1)
        #expect(s.primaryMarks(offset: 0, count: 4).map(\.time) == [t0, t0, t0, nil])
        #expect(s.commandMarks(from: 0).map(\.row) == [0])
        // The history is cleared: as many rows as the screen has.
        s.updatePrimary(rows: ["6", "7", "8", "9"], offset: 6, total: 10, now: t1)
        s.updatePrimary(rows: ["$ ", "", "", ""], offset: 0, total: 4, now: t2)
        #expect(s.primaryMarks(offset: 0, count: 4).map(\.time) == [t2, nil, nil, nil])
    }

    /// What another screen is told that shows the same lines (§22.10).
    @Test func marksForAnotherScreen() {
        let s = LineStamps()
        func read(_ rows: [String], _ wraps: [Bool] = [], offset: Int = 0, total: Int? = nil, at now: Date? = nil) {
            s.updatePrimary(rows: rows, wraps: wraps, columns: 8, offset: offset, total: total ?? rows.count, now: now ?? t0)
        }
        read(["~/p", "$ make a", "ll", ""], [false, true, false, false])
        s.commandTyped("$ make all", row: 2, promptRows: 2); s.isRunning = true
        #expect(s.commandMarks(from: 0).isEmpty)          // not looked for again yet
        s.typedStands(["$ make a", "ll"], now: t0)
        s.isRunning = false; s.commandEnded(code: 2, seconds: 3)
        read(["~/p", "$ make a", "ll", "bad", "$ ls", ""], [false, true, false, false, false, false], at: t1)
        s.commandTyped("$ ls", row: 4); s.typedStands(["$ ls"], now: t1); s.isRunning = true
        let all = s.commandMarks(from: 0)
        #expect(all.last == .init(id: 4, row: 4, text: "$ ls", isRunning: true))
        #expect(s.commandMarks(from: 4) == [all.last!] && s.commandMarks(from: 5).isEmpty)
        let w = s.written(from: 0, to: 6)
        #expect(w.runs == [[0, 3, Int(t0.timeIntervalSince1970)], [3, 2, Int(t1.timeIntervalSince1970)]])
        #expect(w.last?.row == 4 && w.last?.number == 4)      // one of them only goes on
        #expect(s.written(from: 5, to: 6).runs.isEmpty && s.written(from: 5, to: 2).last == nil)
        // The history is full and moves on: the same command, by its number.
        read(["ll", "bad", "$ ls", "x"], offset: 2, total: 6, at: t2)
        s.isRunning = false; s.commandEnded(code: 0, seconds: 1)
        read(["bad", "$ ls", "x", "y"], offset: 2, total: 6, at: t2)
        #expect(s.commandMarks(from: 0).last == .init(id: 4, row: 3, text: "$ ls", code: 0, seconds: 1))
    }

    @Test func historyLimitShiftsRecords() {
        let s = LineStamps()
        s.updatePrimary(rows: ["1", "2", "3", "4"], offset: 2, total: 6, now: t0)
        // At the limit: total unchanged, content moved up by one.
        s.updatePrimary(rows: ["2", "3", "4", "5"], offset: 2, total: 6, now: t1)
        let m = s.primaryMarks(offset: 2, count: 4)
        #expect(m.map(\.time) == [t0, t0, t0, t1])
        #expect(s.lineBase == 1)
        #expect(m.last?.number == 7)
    }

    @Test func alternateScreenScrollKeepsTimes() {
        let s = LineStamps()
        s.updateAlternate(rows: ["a", "b", "c", "d", "status"], now: t0)
        // tmux scrolled the pane by one line and wrote "e"; the status line stayed.
        s.updateAlternate(rows: ["b", "c", "d", "e", "status"], now: t1)
        #expect(s.alternateMarks.map(\.time) == [t0, t0, t0, t1, t0])
        #expect(s.alternateMarks.allSatisfy { $0.number == nil })
    }

    @Test func shiftDetection() {
        #expect(LineStamps.shift(old: ["a", "b", "c", "d"], new: ["b", "c", "d", "e"]) == 1)
        #expect(LineStamps.shift(old: ["a", "b", "c", "d"], new: ["a", "b", "c", "x"]) == 0)
        #expect(LineStamps.shift(old: ["", "", "", ""], new: ["", "", "", ""]) == 0)
    }

    // MARK: Over to the next run (technical-design.md §20)

    @Test func timesGoOnInTheNextRun() throws {
        let a = LineStamps()
        a.updatePrimary(rows: ["a", "", "c"], offset: 0, total: 3, now: t0)
        a.updatePrimary(rows: ["c", "d", "$"], offset: 2, total: 5, now: t1)
        let saved = try JSONDecoder().decode(LineStamps.Saved.self, from: JSONEncoder().encode(a.saved))
        let b = LineStamps()
        b.carry(saved)
        // The terminal has not said yet how long its history is.
        b.updatePrimary(rows: ["c", "d", "$"], offset: 0, total: 3, now: t2)
        #expect(b.primaryMarks(offset: 0, count: 3).allSatisfy { $0.time == nil })
        b.updatePrimary(rows: ["c", "d", "$"], offset: 2, total: 5, now: t2)
        #expect(b.primaryMarks(offset: 0, count: 5) == a.primaryMarks(offset: 0, count: 5))
        // New output is new, and history first looked at now is not.
        b.updatePrimary(rows: ["d", "$ ls", "x"], offset: 3, total: 6, now: t2)
        b.updatePrimary(rows: ["a", "", "c"], offset: 0, total: 6, now: Date(timeIntervalSince1970: 2000))
        #expect(b.primaryMarks(offset: 0, count: 6).map(\.time) == [t0, t0, t0, t1, t2, t2])
    }

    /// Fewer rows than before (another width, a shorter history): counted from the end.
    @Test func aShorterHistory() {
        let a = LineStamps()
        a.updatePrimary(rows: ["a", "b", "c"], offset: 0, total: 3, now: t0)
        a.updatePrimary(rows: ["c", "d", "e"], offset: 2, total: 5, now: t1)
        let b = LineStamps()
        b.carry(a.saved)
        for _ in 0..<21 { b.updatePrimary(rows: ["c", "d", "e"], offset: 0, total: 3, now: t2) }
        #expect(b.primaryMarks(offset: 0, count: 3) == a.primaryMarks(offset: 2, count: 3))
    }

    /// A line the terminal cut has one number; the rows it goes on in have none.
    @Test func cutLinesCountOnce() throws {
        let s = LineStamps()
        s.updatePrimary(rows: ["long li", "ne", "b", "$"], wraps: [true, false, false, false], offset: 0, total: 4, now: t0)
        #expect(s.primaryMarks(offset: 0, count: 4).map(\.number) == [1, nil, 2, 3])
        #expect(s.primaryMarks(offset: 0, count: 4).map(\.goesOn) == [false, true, false, false])
        // Into the history, and over to the next run with fewer rows kept.
        s.updatePrimary(rows: ["b", "$", "c", "$"], wraps: [false, false, false, false], offset: 2, total: 6, now: t1)
        #expect(s.primaryMarks(offset: 0, count: 6).map(\.number) == [1, nil, 2, 3, 4, 5])
        let b = LineStamps()
        b.carry(try JSONDecoder().decode(LineStamps.Saved.self, from: JSONEncoder().encode(s.saved)))
        for _ in 0..<21 { b.updatePrimary(rows: ["b", "$", "c", "$"], wraps: [false, false, false, false], offset: 0, total: 4, now: t2) }
        #expect(b.primaryMarks(offset: 0, count: 4).map(\.number) == [2, 3, 4, 5])
    }

    @Test func cutLinesFoundLaterLeaveTheNumbers() {
        let s = LineStamps()
        s.updatePrimary(rows: ["$", ""], wraps: [false, false], offset: 0, total: 2, now: t0)
        s.updatePrimary(rows: ["y", "$"], wraps: [false, false], offset: 4, total: 6, now: t0)
        #expect(s.primaryMarks(offset: 4, count: 2).map(\.number) == [5, 6])
        s.updatePrimary(rows: ["long", "er"], wraps: [true, false], offset: 2, total: 6, now: t1)
        #expect(s.primaryMarks(offset: 2, count: 4).map(\.number) == [3, nil, 5, 6])
    }

    @Test func cutLinesAtTheHistoryLimit() {
        let s = LineStamps()
        s.updatePrimary(rows: ["aa", "a", "b", "c", "d"], wraps: [true, false, false, false, false], offset: 0, total: 5, now: t0)
        s.updatePrimary(rows: ["a", "b", "c", "d", "e"], wraps: [false, false, false, false, false], offset: 1, total: 6, now: t0)
        #expect(s.primaryMarks(offset: 1, count: 5).map(\.number) == [nil, 2, 3, 4, 5])
        s.updatePrimary(rows: ["b", "c", "d", "e", "f"], wraps: [false, false, false, false, false], offset: 1, total: 6, now: t1)
        #expect(s.primaryMarks(offset: 1, count: 5).map(\.number) == [2, 3, 4, 5, 6])
    }

    @Test func commandsAndHowTheyEnded() throws {
        let s = LineStamps()
        s.updatePrimary(rows: ["% make", "", "", ""], offset: 0, total: 4, now: t0)
        s.commandTyped("% make", row: 0)
        #expect(!s.primaryMarks(offset: 0, count: 1)[0].isCommand)     // an empty line, for all we know
        s.isRunning = true
        #expect(s.primaryMarks(offset: 0, count: 1)[0].isCommand)
        s.isRunning = false
        s.commandEnded(code: 2)
        s.updatePrimary(rows: ["% make", "error", "% ls", ""], offset: 0, total: 4, now: t0)
        s.commandTyped("% ls", row: 2)
        s.commandEnded(code: 0)
        s.updatePrimary(rows: ["% make", "error", "% ls", "% sleep"], offset: 0, total: 4, now: t0)
        s.commandTyped("% sleep", row: 3)
        s.commandEnded(code: 130)
        let m = s.primaryMarks(offset: 0, count: 4)
        #expect(m.map(\.isCommand) == [true, false, true, true])
        #expect(m.map(\.failed) == [true, false, false, false])
        let b = LineStamps()
        b.carry(try JSONDecoder().decode(LineStamps.Saved.self, from: JSONEncoder().encode(s.saved)))
        b.updatePrimary(rows: ["% make", "error", "% ls", "% sleep"], offset: 0, total: 4, now: t1)
        #expect(b.primaryMarks(offset: 0, count: 4) == m)
        // The screen was cleared: the prompt there now is not that command.
        s.updatePrimary(rows: ["%", "", "", ""], offset: 0, total: 4, now: t1)
        #expect(!s.primaryMarks(offset: 0, count: 1)[0].isCommand)
    }

    /// A command and what it printed, for the bands over the terminal.
    @Test func segmentsOfTheOutput() throws {
        let s = LineStamps()
        func read(_ rows: [String], _ wraps: [Bool] = [], offset: Int = 0, total: Int? = nil) {
            s.updatePrimary(rows: rows, wraps: wraps, columns: 8, offset: offset, total: total ?? rows.count, now: t0)
        }
        read(["% make", "", "", "", "", "", "", ""])
        s.commandTyped("% make", row: 0)
        s.commandEnded(code: 2, seconds: 1.5)
        read(["% make", "one", "", "two", "", "% true", "%", ""])
        s.commandTyped("% true", row: 5)
        s.commandEnded(code: 0, seconds: 0)
        // Blank rows in the middle belong to the output, those after it do not; without output
        // a command stands alone.
        typealias G = LineStamps.Segment
        #expect(s.segments(offset: 0, count: 8, prompt: 6) == [G(row: 0, end: 3, code: 2, seconds: 1.5, failed: true), G(row: 5, end: 5, code: 0, seconds: 0)])
        // The command is further up; with the view below it, nothing of it is left.
        #expect(s.segments(offset: 2, count: 3, prompt: nil).map(\.end) == [3])
        #expect(s.segments(offset: 4, count: 1, prompt: nil).isEmpty)
        // Its output goes on below.
        #expect(s.segments(offset: 0, count: 2, prompt: nil).first?.end == 2)

        // While it runs, down to what it printed last; its line is cut at the edge.
        let r = LineStamps()
        r.updatePrimary(rows: ["% sleep ", "5; ls", "", ""], wraps: [true, false, false, false], columns: 8, offset: 0, total: 4, now: t0)
        r.commandTyped("% sleep 5; ls", row: 0)
        r.isRunning = true
        r.updatePrimary(rows: ["% sleep ", "5; ls", "a", ""], wraps: [true, false, false, false], columns: 8, offset: 0, total: 4, now: t0)
        #expect(r.segments(offset: 0, count: 4, prompt: nil) == [G(row: 0, end: 2, lines: 2)])

        // The next prompt has two rows: the first is not the output's.
        let p = LineStamps()
        p.updatePrimary(rows: ["% ls", "a", "~/dir", "% pwd", ""], columns: 8, offset: 0, total: 5, now: t0)
        p.commandTyped("% ls", row: 0)
        p.commandEnded(code: 0, seconds: 1)
        p.commandTyped("% pwd", row: 3, promptRows: 2, prompt: "%")
        p.commandEnded(code: 0, seconds: 1)
        #expect(p.segments(offset: 0, count: 5, prompt: nil).map(\.end) == [1, 3])
        // They go along when the programs are handed over.
        let b = LineStamps()
        b.carry(try JSONDecoder().decode(LineStamps.Saved.self, from: JSONEncoder().encode(p.saved)))
        b.updatePrimary(rows: ["% ls", "a", "~/dir", "% pwd", ""], columns: 8, offset: 0, total: 5, now: t1)
        #expect(b.segments(offset: 0, count: 5, prompt: nil) == p.segments(offset: 0, count: 5, prompt: nil))
    }

    /// Sent by the app: when Return went, the line showed only the prompt.
    @Test func commandsSentAtOnce() {
        let s = LineStamps()
        s.updatePrimary(rows: ["%", "", ""], offset: 0, total: 3, now: t0)
        s.commandTyped("%", row: 0)
        s.updatePrimary(rows: ["% false", "%", ""], offset: 0, total: 3, now: t0)
        s.commandEnded(code: 1)
        #expect(s.primaryMarks(offset: 0, count: 2).map(\.failed) == [true, false])
        // `clear`: the prompt there now is the next one.
        let c = LineStamps()
        c.updatePrimary(rows: ["%", ""], offset: 0, total: 2, now: t0)
        c.commandTyped("%", row: 0)
        c.typedStands(["%"], now: t0)
        c.commandEnded(code: 0)
        #expect(!c.primaryMarks(offset: 0, count: 1)[0].isCommand)
        // Another command there after a change of width: not the one that failed.
        s.updatePrimary(rows: ["% true", "%", ""], offset: 0, total: 3, now: t1)
        #expect(!s.primaryMarks(offset: 0, count: 1)[0].isCommand)
    }

    /// powerlevel10k's transient prompt: two rows while one types, one row afterwards.
    @Test func promptsThatShrink() throws {
        let s = LineStamps()
        func read(_ rows: [String], _ offset: Int = 0, _ total: Int = 8) { s.updatePrimary(rows: rows, columns: 40, offset: offset, total: total, now: t0) }
        read(["╭─ ~ ─ 10:00 ─╮", "╰─ make -j8  ─╯", "", "", "", "", "", ""])
        s.commandTyped("╰─ make -j8", row: 1, promptRows: 2, prompt: "╰─   ─╯")
        #expect(s.typedRows == 0..<2)
        s.typedStands(["❯ make -j8", "cc a.c"], now: t0)
        #expect(s.typedRows == nil)
        s.commandEnded(code: 2)
        read(["❯ make -j8", "cc a.c", "error", "╭─ ~ ─ 10:01 ─╮", "╰─           ─╯", "", "", ""])
        #expect(s.primaryMarks(offset: 0, count: 5).map(\.failed) == [true, false, false, false, false])
        #expect(s.command(above: 0) == nil)
        #expect(s.command(above: 2) == .init(row: 0, command: "make -j8", number: 1, time: t0, code: 2, failed: true))
        #expect(s.command(above: 3) != nil)
        #expect(s.failure(above: 8) == 0 && s.failure(above: 0) == nil)
        // Sent at once with its Return, and the output rushed by.
        s.commandTyped("╰─", row: 4, promptRows: 2, prompt: "╰─")
        read(["x", "y", "z", "", "", "", "", ""], 90, 98)
        s.typedStands(["❯ ls -l | head", "total 0"], now: t0)
        s.isRunning = true
        #expect(s.command(above: 90)?.command == "ls -l | head")
        s.isRunning = false
        s.commandEnded(code: 0)
        #expect(s.command(above: 90)?.row == 3)
        // The rows were wiped: nobody knows.
        read(["", "", "", "", "", "", "", ""])
        #expect(s.command(above: 6) == nil)
        // What 0.9.3 left behind does not say how long the prompt is.
        let b = LineStamps()
        b.carry(try JSONDecoder().decode(LineStamps.Saved.self, from: Data(#"{"base":0,"total":2,"runs":[[0,2,1700000000]],"commands":{"0":{"text":"% a","code":1}}}"#.utf8)))
        b.updatePrimary(rows: ["% a", "b"], offset: 0, total: 2, now: t0)
        #expect(b.command(above: 1)?.command == "a")
    }

    /// Lines that rushed by between two reads do not take the time they are first looked at.
    @Test func linesSeenLater() {
        let s = LineStamps()
        s.updatePrimary(rows: ["% ls", "", ""], offset: 0, total: 3, now: t0)
        s.updatePrimary(rows: ["y", "z", "%"], offset: 20, total: 23, now: t1)
        s.updatePrimary(rows: ["w", "", "x"], offset: 17, total: 23, now: t2)
        #expect(s.primaryMarks(offset: 17, count: 6).map(\.time) == [t1, t1, t1, t1, t1, t1])
        s.updatePrimary(rows: ["y", "z", "% date"], offset: 20, total: 23, now: t2)
        #expect(s.primaryMarks(offset: 20, count: 3).map(\.time) == [t1, t1, t2])
        // A taller window shows more above.
        s.updatePrimary(rows: ["u", "v", "w", "", "x", "y", "z", "% date", ""], offset: 15, total: 24, now: t2)
        #expect(s.primaryMarks(offset: 15, count: 8).map(\.time) == [t1, t1, t1, t1, t1, t1, t1, t2])
    }

    @Test func promptAndCommand() {
        #expect(LineStamps.prompt(of: "❯ echo one; echo two", typed: "╰─ echo one; echo two") == 2)
        #expect(LineStamps.prompt(of: "❯ echo one", typed: "~/a b ❯ echo on") == 2)
        #expect(LineStamps.prompt(of: "10:01 ❯ git log", typed: "╰─❯ git log") == 8)
        #expect(LineStamps.prompt(of: "total 12", typed: "╰─ ls") == nil)
        #expect(LineStamps.prompt(of: "❯ ls", typed: "╰─") == 2)
        let long = String(repeating: "word ", count: 12)
        #expect(LineStamps.prompt(of: "❯ " + long.prefix(38), typed: "╰─ " + long) == 2)
    }

    /// Another width moves the rows; times, numbers and results stay with their lines.
    @Test func anotherWidth() {
        let s = LineStamps()
        let line = "0123456789 中文字 end"
        let wide = ["% cat x", line, "% false", "%", "", ""]
        s.updatePrimary(rows: ["% cat x", "", "", "", "", ""], columns: 30, offset: 0, total: 6, now: t0)
        s.commandTyped("% cat x", row: 0); s.commandEnded(code: 0)
        s.updatePrimary(rows: wide, wraps: Array(repeating: false, count: 6), columns: 30, offset: 0, total: 6, now: t1)
        s.commandTyped("% false", row: 2); s.commandEnded(code: 1)
        let before = s.primaryMarks(offset: 0, count: 4)
        let narrow = ["% cat x", "0123456789", " 中文字 en", "d", "% false", "%"]
        s.updatePrimary(rows: narrow, wraps: [false, true, true, false, false, false], columns: 10, offset: 0, total: 6, now: t2)
        var m = s.primaryMarks(offset: 0, count: 6)
        #expect(m.map(\.number) == [1, 2, nil, nil, 3, 4])
        #expect(m.map(\.time) == [t0, t1, t1, t1, t1, t1])
        #expect(m.map(\.failed) == [false, false, false, false, true, false])
        // And back.
        s.updatePrimary(rows: wide, wraps: Array(repeating: false, count: 6), columns: 30, offset: 0, total: 6, now: t2)
        m = s.primaryMarks(offset: 0, count: 4)
        #expect(m == before)
        // What is printed afterwards is new.
        s.updatePrimary(rows: Array(wide.prefix(3)) + ["% ls", "a", "%"], columns: 30, offset: 0, total: 6, now: t2)
        #expect(s.primaryMarks(offset: 0, count: 6).map(\.time) == [t0, t1, t1, t2, t2, t2])
    }

    /// Rows that rushed by were never read, and may be cut too: what is on the screen counts.
    /// A prompt as wide as the terminal would be cut in three; the shell draws it anew, shorter.
    @Test func noNumbersBelowAPromptDrawnAnew() {
        let s = LineStamps(), t = Date(timeIntervalSince1970: 1_700_000_000)
        func read(_ rows: [String], _ columns: Int, _ after: Double) {
            s.updatePrimary(rows: rows, wraps: Array(repeating: false, count: 8), columns: columns, offset: 0, total: 8, now: t.addingTimeInterval(after))
        }
        func prompt(_ n: Int) -> [String] { ["out", "", "+-" + String(repeating: "=", count: n - 4) + "-+", "+-", "", "", "", ""] }
        read(prompt(30), 30, 0)
        for (i, n) in [12, 30, 10, 30].enumerated() { read(prompt(n), n, Double(i + 1)) }
        let m = s.primaryMarks(offset: 0, count: 8)
        #expect(m.map(\.number) == [1, 2, 3, 4, nil, nil, nil, nil])
        #expect(m.map { $0.time == nil } == [false, false, false, false, true, true, true, true])
    }

    @Test func anotherWidthWithRowsNeverRead() {
        let s = LineStamps()
        s.updatePrimary(rows: ["a", "b"], columns: 20, offset: 0, total: 2, now: t0)
        s.updatePrimary(rows: ["% false", "%"], columns: 20, offset: 8, total: 10, now: t1)
        s.commandTyped("% false", row: 8); s.commandEnded(code: 1)
        s.updatePrimary(rows: ["% false", "%"], columns: 10, offset: 12, total: 14, now: t2)
        let m = s.primaryMarks(offset: 12, count: 2)
        #expect(m.map(\.time) == [t1, t1])
        #expect(m.map(\.number) == [9, 10])
        #expect(m.map(\.failed) == [true, false])
    }

    @Test func cutting() {
        #expect(LineStamps.cut(["ab  cd"], from: 10, to: 3) == ["ab", " cd"])
        #expect(LineStamps.cut(["ab", " cd"], from: 3, to: 10) == ["ab  cd"])
        #expect(LineStamps.cut(["中文"], from: 10, to: 3) == ["中", "文"])
        #expect(LineStamps.cut(["中", "文"], from: 3, to: 10) == ["中文"])
    }

    @Test func aLongHistoryAtAnotherWidth() {
        let s = LineStamps()
        for i in stride(from: 0, to: 100_000, by: 50) {
            s.updatePrimary(rows: (i..<(i + 50)).map { "line \($0) of a long history" }, columns: 80, offset: i, total: i + 50, now: t0)
        }
        let t = ContinuousClock.now
        s.updatePrimary(rows: (99_950..<100_000).map { "line \($0) of a long history" }, columns: 100, offset: 99_950, total: 100_000, now: t1)
        print("reflow of 100000 rows: \(ContinuousClock.now - t)")
        #expect(s.primaryMarks(offset: 99_950, count: 50).allSatisfy { $0.time == t0 })
    }

    /// What an older version saved has none of this.
    @Test func savedByAnOlderVersion() throws {
        let old = #"{"base":3,"total":2,"runs":[[0,2,1000]]}"#
        let b = LineStamps()
        b.carry(try JSONDecoder().decode(LineStamps.Saved.self, from: Data(old.utf8)))
        b.updatePrimary(rows: ["a", "b"], offset: 0, total: 2, now: t1)
        #expect(b.primaryMarks(offset: 0, count: 2).map(\.number) == [4, 5])
    }

    /// After a crash nobody knows when what is shown was printed.
    @Test func unknownTimes() {
        let b = LineStamps()
        b.carry(nil)
        b.updatePrimary(rows: ["a", "b", "$"], offset: 1, total: 4, now: t0)
        b.updatePrimary(rows: ["b", "$ ls", "x"], offset: 2, total: 5, now: t1)
        b.updatePrimary(rows: ["0", "a", "b"], offset: 0, total: 5, now: t2)
        #expect(b.primaryMarks(offset: 0, count: 5).map(\.time) == [nil, nil, nil, t1, t1])
        #expect(b.primaryMarks(offset: 0, count: 5).map(\.number) == [nil, nil, nil, 4, 5])
    }
}

@Suite struct CommandOnALineTests {
    @Test func theNewestOne() {
        let s = LineStamps(), now = Date()
        s.updatePrimary(rows: ["$ make", "bad", "$ make", "worse", "$ "], offset: 0, total: 5, now: now)
        s.commandTyped("$ make", row: 0); s.typedStands(["$ make"], now: now); s.commandEnded(code: 1, seconds: 3)
        s.commandTyped("$ make", row: 2); s.typedStands(["$ make"], now: now); s.commandEnded(code: 2, seconds: 14)
        let l = s.command(on: "$ make")
        #expect(l?.row == 2 && l?.command == "make" && l?.code == 2 && l?.seconds == 14)
        // The line on the screen goes on where its first row was cut.
        #expect(s.command(on: "$ make CFLAGS=-O2")?.command == "make CFLAGS=-O2")
        #expect(s.command(on: "$ ls") == nil && s.command(on: "") == nil)
    }
}
