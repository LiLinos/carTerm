import Foundation
import Testing
@testable import SessionCore

@Suite struct TimedProcessTests {
    @Test func collectsBothStreamsAndStatus() async {
        let r = await TimedProcess.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], timeout: 10)
        #expect(r.status == 3 && r.stdout == "out\n" && r.stderr == "err\n" && !r.timedOut)
    }

    @Test func largeOutputDoesNotDeadlock() async {
        let r = await TimedProcess.run("/bin/sh", ["-c", "head -c 3000000 /dev/zero | tr '\\0' x; echo; seq 1 50000 >&2"], timeout: 20)
        #expect(r.stdout.utf8.count == 3_000_001 && r.stderr.hasSuffix("50000\n"))
    }

    @Test func stopsAtTheDeadline() async {
        let start = Date()
        let r = await TimedProcess.run("/bin/sleep", ["30"], timeout: 1)
        #expect(r.timedOut && Date().timeIntervalSince(start) < 5)
    }

    @Test func aTimedProcessStopsWhenItsTaskIsCancelled() async {
        let t = Task { await TimedProcess.run("/bin/sleep", ["30"], timeout: 60) }
        try? await Task.sleep(for: .milliseconds(300))
        let started = Date()
        t.cancel()
        let r = await t.value
        #expect(Date().timeIntervalSince(started) < 2 && r.status == 15 && !r.timedOut)
        // Cancelled before it started: it does not run on.
        let early = Task { () -> TimedProcess.Result in
            withUnsafeCurrentTask { $0?.cancel() }
            return await TimedProcess.run("/bin/sleep", ["30"], timeout: 60)
        }
        let t1 = Date()
        _ = await early.value
        #expect(Date().timeIntervalSince(t1) < 2)
    }

    /// The deadline outlives a quick command; it must not keep the run's state until then (the
    /// local Git panel's commands have a day: 161 of them were held in a 16-hour-old app).
    @Test func aFinishedRunIsNotHeldUntilItsDeadline() async throws {
        weak var held: TimedProcess.Running?
        do {
            let running = TimedProcess.Running()
            held = running
            let r = await TimedProcess.run("/bin/echo", ["hi"], timeout: 3600, environment: nil, currentDirectory: nil, running: running)
            #expect(r.stdout == "hi\n" && r.status == 0 && !r.timedOut)
        }
        for _ in 0..<50 where held != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(held == nil)
        // A deadline still stops a command that runs past it.
        let slow = await TimedProcess.run("/bin/sleep", ["30"], timeout: 0.5)
        #expect(slow.timedOut && slow.status == 15)
    }
}
