import Foundation
import Testing
@testable import SSHControl

@Suite struct ConnectionReducerTests {
    typealias R = ConnectionReducer

    @Test func happyPath() {
        var s = ConnectionState.idle
        s = R.reduce(s, .terminalStarted); #expect(s == .authenticating)
        s = R.reduce(s, .checkFailed); #expect(s == .authenticating)
        s = R.reduce(s, .checkSucceeded); #expect(s == .ready)
        s = R.reduce(s, .terminalStarted); #expect(s == .ready)
        s = R.reduce(s, .terminalExited(code: 255)); #expect(s == .ready)
        s = R.reduce(s, .checkFailed); #expect(s == .disconnected)
        s = R.reduce(s, .terminalStarted); #expect(s == .authenticating)
    }

    @Test func authFailures() {
        #expect(R.reduce(.authenticating, .terminalExited(code: 255)) == .failed("ssh exited with status 255"))
        #expect(R.reduce(.authenticating, .terminalExited(code: 0)) == .idle)
        #expect(R.reduce(.authenticating, .authenticationTimedOut) == .failed("timed out waiting for authentication"))
        #expect(R.reduce(.failed("x"), .terminalStarted) == .authenticating)
    }
}

/// Scripted `ssh -O check` results.
final class FakeRunner: SSHRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Int32]
    private(set) var calls: [[String]] = []

    init(_ results: [Int32]) { self.results = results }

    func run(_ arguments: [String]) async -> SSHRunResult {
        lock.withLock {
            calls.append(arguments)
            let s = results.isEmpty ? 0 : results.removeFirst()
            return SSHRunResult(status: s)
        }
    }

    var callCount: Int { lock.withLock { calls.count } }
}

@MainActor @Suite struct HostConnectionTests {
    func fastTiming() -> HostConnection.Timing {
        var t = HostConnection.Timing()
        t.authPollInterval = .milliseconds(5)
        t.keepaliveInterval = .milliseconds(20)
        t.authTimeout = .milliseconds(200)
        return t
    }

    /// Up to 10 s: a shared CI runner running tests in parallel can be slow.
    func wait(_ c: HostConnection, for state: ConnectionState) async -> Bool {
        for _ in 0..<2000 {
            if c.state == state { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test func pollsUntilReadyThenKeepsAlive() async throws {
        let runner = FakeRunner([255, 255, 0, 0, 0, 255])
        // Not about the timeout (see authenticationTimesOut): three 5 ms polls missed 200 ms
        // on a busy CI runner.
        var timing = fastTiming()
        timing.authTimeout = .seconds(10)
        let c = HostConnection(target: try SSHTarget("h"), controlPath: "/x/%C", runner: runner, timing: timing)
        var seen: [ConnectionState] = []
        c.observe { seen.append($0) }
        c.send(.terminalStarted)
        #expect(await wait(c, for: .ready))
        #expect(await wait(c, for: .disconnected))
        #expect(seen == [.idle, .authenticating, .ready, .disconnected])
        #expect(runner.calls.first == ["-o", "ControlPath=/x/%C", "-O", "check", "--", "h"])
    }

    @Test func authenticationTimesOut() async throws {
        let runner = FakeRunner(Array(repeating: 255, count: 1000))
        let c = HostConnection(target: try SSHTarget("h"), controlPath: "/x/%C", runner: runner, timing: fastTiming())
        c.send(.terminalStarted)
        #expect(await wait(c, for: .failed("timed out waiting for authentication")))
    }

    @Test func terminalExitDuringAuthFails() async throws {
        let c = HostConnection(target: try SSHTarget("h"), controlPath: "/x/%C",
                               runner: FakeRunner(Array(repeating: 255, count: 1000)), timing: fastTiming())
        c.send(.terminalStarted)
        c.send(.terminalExited(code: 255))
        #expect(c.state == .failed("ssh exited with status 255"))
    }

    @Test func closeMasterSendsExit() async throws {
        let runner = FakeRunner([0])
        let c = HostConnection(target: try SSHTarget("h"), controlPath: "/x/%C", runner: runner, timing: fastTiming())
        await c.closeMaster()
        #expect(runner.calls.last?.contains("exit") == true)
        #expect(c.state == .idle)
    }
}
