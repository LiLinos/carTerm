import Testing
@testable import SessionCore

@Suite struct LineSelectionTests {
    let screen = ["$ make", "one", "two is lo", "ng", "three", "$", "", ""]
    let wraps = [false, false, true, false, false, false, false, false]
    func begin(above: Int? = 5) -> LineSelection { LineSelection(rows: screen, wraps: wraps, columns: 9, above: above)! }

    @Test func beginsAboveTheCursor() {
        #expect(begin().lines == ["three"])
        #expect(begin(above: nil).lines == ["$"])
        #expect(LineSelection(rows: ["", ""], wraps: [false, false], columns: 9, above: nil) == nil)
        // Nothing above the prompt: the prompt.
        #expect(LineSelection(rows: ["$ ls", ""], wraps: [false, false], columns: 9, above: 0)?.lines == ["$ ls"])
    }

    @Test func aLineTheTerminalCutIsOne() {
        var s = begin()
        do { let ok = s.move(-1, extending: false); #expect(ok) }
        #expect(s.lines == ["two is long"] && s.rows == 2...3)
        do { let ok = s.move(-1, extending: false); #expect(ok) }
        #expect(s.lines == ["one"])
        do { let ok = s.move(1, extending: true); #expect(ok) }
        #expect(s.lines == ["one", "two is long"])
    }

    @Test func blanksWhereItWasCutAreKept() {
        let s = LineSelection(rows: ["ab", "cd"], wraps: [true, false], columns: 4, above: nil)!
        #expect(s.lines == ["ab  cd"])
    }

    @Test func extendsAndShrinks() {
        var s = begin()
        for _ in 0..<3 { do { let ok = s.move(-1, extending: true); #expect(ok) } }
        #expect(s.lines == ["$ make", "one", "two is long", "three"])
        do { let ok = s.move(1, extending: true); #expect(ok) }
        #expect(s.lines.count == 3)
        // Without ⇧: one line again, next to where the last move ended.
        do { let ok = s.move(1, extending: false); #expect(ok) }
        #expect(s.lines == ["two is long"])
    }

    @Test func goesOnIntoTheHistory() {
        var s = begin()
        for _ in 0..<3 { _ = s.move(-1, extending: true) }
        do { let ok = s.move(-1, extending: true); #expect(!ok) }
        do { let ok = s.scrolled(-1, rows: ["before"] + screen.dropLast(), wraps: [false] + wraps.dropLast()); #expect(ok) }
        #expect(s.top == -1)
        do { let ok = s.move(-1, extending: true); #expect(ok) }
        #expect(s.lines.first == "before" && s.lines.count == 5 && s.rows == -1...4)
        // The end of the history: the screen stays as it is.
        do { let ok = s.move(-1, extending: true); #expect(!ok) }
        do { let ok = s.scrolled(-1, rows: ["before"] + screen.dropLast(), wraps: [false] + wraps.dropLast()); #expect(!ok) }
        #expect(s.lines.count == 5)
    }

    @Test func aScreenOfEqualRowsIsTakenAsNotMoved() {
        var s = LineSelection(rows: ["x", "x"], wraps: [false, false], columns: 4, above: nil)!
        do { let ok = s.scrolled(-1, rows: ["x", "x"], wraps: [false, false]); #expect(!ok) }
    }
}
