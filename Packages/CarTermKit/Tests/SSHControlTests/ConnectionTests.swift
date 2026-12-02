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
    /// The next checks' results, replacing what is left.
    func answer(_ r: [Int32]) { lock.withLock { results = r } }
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

    /// Ready, then the host's last tab closed (polling stops, as `HostRegistry.tabClosed`).
    func readyThenUnwatched(_ runner: FakeRunner) async throws -> HostConnection {
        let c = HostConnection(target: try SSHTarget("h"), controlPath: "/x/%C", runner: runner, timing: fastTiming())
        c.send(.terminalStarted)
        #expect(await wait(c, for: .ready))
        c.stopPolling()
        try? await Task.sleep(for: .milliseconds(30))
        return c
    }

    @Test func staleReadyIsVerified() async throws {
        let runner = FakeRunner([0])
        let c = try await readyThenUnwatched(runner)
        #expect(!c.isWatched)
        // The master still there: confirmed, and nothing starts polling for it.
        runner.answer([0])
        #expect(await c.verify())
        #expect(c.state == .ready && !c.isWatched)
        // Expired since (ControlPersist): disconnected.
        runner.answer([255])
        #expect(await c.verify() == false)
        #expect(c.state == .disconnected)
        // While a tab keeps it watched, no extra check.
        let watched = HostConnection(target: try SSHTarget("h"), controlPath: "/x/%C", runner: FakeRunner([0]), timing: fastTiming())
        watched.send(.terminalStarted)
        #expect(await wait(watched, for: .ready))
        #expect(watched.isWatched)
        let before = runner.callCount
        #expect(await watched.verify())
        #expect(runner.callCount == before)
    }

    @Test func newTabAfterTheMasterExpired() async throws {
        let runner = FakeRunner([0])
        let c = try await readyThenUnwatched(runner)
        var seen: [ConnectionState] = []
        c.observe { seen.append($0) }
        // Checked at once: gone; then this terminal's login is waited for as a new one.
        runner.answer([255, 255, 0])
        c.send(.terminalStarted)
        #expect(await wait(c, for: .authenticating))
        #expect(await wait(c, for: .ready))
        #expect(seen.prefix(4) == [.ready, .disconnected, .authenticating, .ready])
        #expect(c.isWatched)
    }

    @Test func newTabWhileTheMasterLives() async throws {
        let runner = FakeRunner([0])
        let c = try await readyThenUnwatched(runner)
        var seen: [ConnectionState] = []
        c.observe { seen.append($0) }
        runner.answer([0])
        c.send(.terminalStarted)
        for _ in 0..<200 where !c.isWatched { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(c.isWatched && c.state == .ready && seen == [.ready])
    }

    @Test func closeMasterSendsExit() async throws {
        let runner = FakeRunner([0])
        let c = HostConnection(target: try SSHTarget("h"), controlPath: "/x/%C", runner: runner, timing: fastTiming())
        await c.closeMaster()
        #expect(runner.calls.last?.contains("exit") == true)
        #expect(c.state == .idle)
    }
}
