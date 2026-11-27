import Testing
@testable import SessionCore

/// Two-finger swipes between tabs (technical-design.md §13 双指左右滑动切换标签).
@Suite struct SwipeRecognizerTests {
    /// Feeds a gesture: began, then changes, ended, a few momentum events.
    func gesture(_ moves: [(Double, Double)], momentum: Int = 3) -> [SwipeRecognizer.Action] {
        var r = SwipeRecognizer()
        var out: [SwipeRecognizer.Action] = []
        for (i, m) in moves.enumerated() { out.append(r.feed(i == 0 ? .began : .changed, dx: m.0, dy: m.1)) }
        out.append(r.feed(.ended, dx: 0, dy: 0))
        for _ in 0..<momentum { out.append(r.feed(.momentum, dx: 5, dy: 0)) }
        return out
    }

    @Test func aHorizontalSwipeSwitchesOnce() {
        let a = gesture([(-3.0, 0.3)] + Array(repeating: (-10.0, 1.0), count: 12))   // fingers to the left
        #expect(a.filter { $0 == .swipe(1) }.count == 1)
        #expect(!a.contains(.swipe(-1)))
        // The first few points (before deciding) went on; after that all is swallowed,
        // momentum included.
        #expect(a.prefix(1) == [.pass])
        #expect(a.dropFirst(1).allSatisfy { $0 != .pass })
        let b = gesture(Array(repeating: (10.0, -2.0), count: 12))        // to the right
        #expect(b.filter { $0 == .swipe(-1) }.count == 1)
    }

    @Test func verticalScrollingIsLeftAlone() {
        let a = gesture(Array(repeating: (1.0, -12.0), count: 20))
        #expect(a.allSatisfy { $0 == .pass })
        // Diagonal: not clearly horizontal, so it is scrolling.
        let d = gesture(Array(repeating: (8.0, 6.0), count: 20))
        #expect(d.allSatisfy { $0 == .pass })
    }

    @Test func scrollingNeverTurnsIntoASwipe() {
        // Starts vertical, then the fingers drift sideways a long way.
        let moves: [(Double, Double)] = Array(repeating: (0.0, -10.0), count: 3) + Array(repeating: (-20.0, 0.0), count: 10)
        #expect(gesture(moves).allSatisfy { $0 == .pass })
    }

    @Test func aShortSwipeSwitchesNothing() {
        let a = gesture(Array(repeating: (-10.0, 0.0), count: 4))         // 40 pt < 60
        #expect(!a.contains { if case .swipe = $0 { true } else { false } })
    }

    @Test func wheelsAndOtherGesturesPass() {
        var r = SwipeRecognizer()
        #expect(r.feed(.other, dx: -50, dy: 0) == .pass)
        // Momentum after a scroll (not a swipe) goes on.
        #expect(r.feed(.began, dx: 0, dy: -20) == .pass)
        #expect(r.feed(.ended, dx: 0, dy: 0) == .pass)
        #expect(r.feed(.momentum, dx: 0, dy: -5) == .pass)
    }
}
