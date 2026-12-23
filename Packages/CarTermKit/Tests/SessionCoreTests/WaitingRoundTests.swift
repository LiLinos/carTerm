import Foundation
import Testing
@testable import SessionCore

@Suite struct WaitingRoundTests {
    typealias Round = WaitingRound<String>
    func tab(_ id: String, _ rank: Int, _ at: Double) -> Round.Tab { .init(id: id, rank: rank, since: Date(timeIntervalSince1970: at)) }

    @Test func theMostUrgentFirstThenTheLongestWaiting() {
        var r = Round()
        let all = [tab("done", 2, 1), tab("late", 0, 9), tab("early", 0, 5), tab("error", 1, 2)]
        var order: [String?] = []
        for _ in 0..<5 {
            // The one in front is not among them.
            order.append(r.next(all.filter { $0.id != (order.last ?? nil) }))
        }
        #expect(order == ["early", "late", "error", "done", "early"])
    }

    @Test func aFinishedOneIsNoLongerThereOnceSeen() {
        var r = Round()
        let a = tab("a", 0, 1), d1 = tab("d1", 2, 2), d2 = tab("d2", 2, 3)
        #expect(r.next([a, d1, d2]) == "a")
        #expect(r.next([d1, d2]) == "d1")
        #expect(r.next([a, d2]) == "d2")      // a was looked at, and left unanswered
        #expect(r.next([a]) == "a")           // all seen: from the start
    }

    @Test func aNewOneComesNext() {
        var r = Round()
        #expect(r.next([tab("a", 0, 1), tab("d", 2, 2)]) == "a")
        #expect(r.next([tab("d", 2, 2), tab("new", 0, 7)]) == "new")
        // Answered, and waiting again: news as well.
        #expect(r.next([tab("a", 0, 8), tab("d", 2, 2)]) == "a")
    }

    @Test func nobodyWaits() {
        var r = Round()
        #expect(r.next([]) == nil)
    }
}
