import Testing
@testable import SessionCore

/// Two-finger swipes between tabs (technical-design.md §13 双指左右滑动切换标签).
@Suite struct SwipeRecognizerTests {
    /// Feeds a gesture, one event every 10 ms: began, changes, ended, a few momentum events.
    func gesture(_ moves: [(Double, Double)], momentum: Int = 3, cancel: Bool = false) -> [SwipeRecognizer.Action] {
        var r = SwipeRecognizer()
        var out: [SwipeRecognizer.Action] = []
        var t = 0.0
        for (i, m) in moves.enumerated() {
            out.append(r.feed(i == 0 ? .began : .changed, dx: m.0, dy: m.1, time: t))
            t += 0.01
        }
        out.append(r.feed(cancel ? .cancelled : .ended, dx: 0, dy: 0, time: t))
        for _ in 0..<momentum { t += 0.01; out.append(r.feed(.momentum, dx: 5, dy: 0, time: t)) }
        return out
    }

    @Test func aSwipeIsFollowedFromTheStart() {
        let a = gesture([(-3, 0.3)] + Array(repeating: (-10.0, 1.0), count: 5))   // fingers to the left
        #expect(a[0] == .pass)                     // still deciding: the terminal gets it
        #expect(a[1] == .began(-13))
        #expect(a[2] == .moved(-23))
        #expect(a[5] == .moved(-53))
        // Lifted while moving: 10 pt per 10 ms is 1000 pt/s.
        guard case .ended(let total, let v) = a[6] else { Issue.record("no end: \(a[6])"); return }
        #expect(total == -53)
        #expect(v < -700)
        #expect(a.suffix(3).allSatisfy { $0 == .consume })        // momentum swallowed
    }

    @Test func verticalScrollingIsLeftAlone() {
        #expect(gesture(Array(repeating: (1.0, -12.0), count: 20)).allSatisfy { $0 == .pass })
        #expect(gesture(Array(repeating: (8.0, 6.0), count: 20)).allSatisfy { $0 == .pass })   // diagonal
        // Starts vertical, then drifts sideways: still a scroll.
        let moves: [(Double, Double)] = Array(repeating: (0.0, -10.0), count: 3) + Array(repeating: (-20.0, 0.0), count: 10)
        #expect(gesture(moves).allSatisfy { $0 == .pass })
    }

    @Test func pausingBeforeLiftingIsNoFlick() {
        var r = SwipeRecognizer()
        _ = r.feed(.began, dx: 10, dy: 0, time: 0)
        _ = r.feed(.changed, dx: 30, dy: 0, time: 0.02)
        _ = r.feed(.changed, dx: 0, dy: 0, time: 0.3)
        #expect(r.feed(.ended, dx: 0, dy: 0, time: 0.5) == .ended(total: 40, velocity: 0))
    }

    @Test func aCancelledSwipeGoesBack() {
        let a = gesture(Array(repeating: (12.0, 0.0), count: 4), cancel: true)
        #expect(a[4] == .cancelled)
    }

    @Test func whereASwipeEnds() {
        let w = 600.0
        #expect(SwipeRecognizer.outcome(total: 200, velocity: 0, width: w) == -1)     // a third: through
        #expect(SwipeRecognizer.outcome(total: -200, velocity: 0, width: w) == 1)
        #expect(SwipeRecognizer.outcome(total: 100, velocity: 0, width: w) == 0)      // short and slow: back
        #expect(SwipeRecognizer.outcome(total: 60, velocity: 900, width: w) == -1)    // a flick
        #expect(SwipeRecognizer.outcome(total: 60, velocity: -900, width: w) == 0)    // flicked back
        #expect(SwipeRecognizer.outcome(total: 0, velocity: 900, width: w) == 0)
    }

    @Test func rubberBandStaysShort() {
        let r = [10.0, 50, 200, 1000].map { SwipeRecognizer.rubberBand($0) }
        #expect(r == r.sorted() && r.allSatisfy { $0 > 0 && $0 < 70 })
        #expect(SwipeRecognizer.rubberBand(-200) == -SwipeRecognizer.rubberBand(200))
        #expect(SwipeRecognizer.rubberBand(10) < 10)
    }

    @Test func wheelsAndOtherGesturesPass() {
        var r = SwipeRecognizer()
        #expect(r.feed(.other, dx: -50, dy: 0) == .pass)
        #expect(r.feed(.began, dx: 0, dy: -20) == .pass)
        #expect(r.feed(.ended, dx: 0, dy: 0) == .pass)
        #expect(r.feed(.momentum, dx: 0, dy: -5) == .pass)
    }
}
