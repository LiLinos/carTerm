import Foundation
import Testing
@testable import SessionCore

/// §5.3 睡眠、断网回来后自动重连.
@Suite struct AutoReconnectPolicyTests {
    let p = AutoReconnectPolicy()
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    func drop(at s: TimeInterval, event e: TimeInterval?, up: Bool = true, attempts: Int = 0) -> AutoReconnectPolicy.Decision {
        p.onDrop(now: t0 + s, lastEvent: e.map { t0 + $0 }, networkUp: up, attempts: attempts)
    }

    @Test func onlyAroundANetworkEvent() {
        #expect(drop(at: 10, event: nil) == .leave)                          // a server restart
        #expect(drop(at: 1, event: 0) == .reconnect(after: 2))               // waits out the settle time
        #expect(drop(at: 50, event: 0) == .reconnect(after: 0))              // keepalives ran out after wake
        #expect(drop(at: 121, event: 0) == .leave)
        #expect(drop(at: 10, event: nil, up: false) == .whenNetworkReturns)
    }

    @Test func aFewRetriesThenTheBar() {
        #expect(drop(at: 10, event: 0, attempts: 1) == .reconnect(after: 5))
        #expect(drop(at: 20, event: 0, attempts: 2) == .reconnect(after: 15))
        #expect(drop(at: 40, event: 0, attempts: 3) == .reconnect(after: 30))
        #expect(drop(at: 80, event: 0, attempts: 4) == .leave)
        #expect(drop(at: 20, event: 0, up: false, attempts: 2) == .whenNetworkReturns)
        // Retries go on past the window: they belong to the event that started them.
        #expect(drop(at: 200, event: 0, attempts: 2) == .reconnect(after: 15))
    }
}
