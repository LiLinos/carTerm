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
}
