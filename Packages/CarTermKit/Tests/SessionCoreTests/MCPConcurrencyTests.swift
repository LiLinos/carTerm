import Foundation
import Testing
@testable import SessionCore

/// `--mcp` answers calls side by side and stops one the program cancels (§14.5a), against a
/// real socket server whose handler runs a real process.
@Suite(.serialized) struct MCPConcurrencyTests {
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [(Date, JSONValue)] = []
        func add(_ s: String) { if let v = JSONValue.parse(s) { lock.withLock { lines.append((Date(), v)) } } }
        var all: [(Date, JSONValue)] { lock.withLock { lines } }
        func reply(_ id: Int) -> (Date, JSONValue)? { all.first { $0.1["id"]?.int == id } }
    }
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.withLock { items.append(s) } }
        var all: [String] { lock.withLock { items } }
    }

    func call(_ id: Int, seconds: Int) -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"run_command","arguments":{"host":"h","command":"sleep \#(seconds)"}}}"#
    }

    @Test func callsRunSideBySideAndACancelledOneStops() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ctmcp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = Log()
        // The app's side: the command's seconds of sleep, in a process that cancelling stops.
        let server = AgentSocketServer(path: dir.appendingPathComponent("a.sock").path, token: "t") { _, args in
            let cmd = args["command"]?.string ?? ""
            let started = Date()
            let r = await TimedProcess.run("/bin/sh", ["-c", cmd], timeout: 60)
            log.add("\(cmd): status \(r.status) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s, cancelled \(Task.isCancelled)")
            return .init(ok: true, text: "done \(cmd)")
        }
        try server.start()
        defer { server.stop() }
        let out = Lines()
        let loop = MCPStdio.Loop(version: "test", environment: [AgentWire.socketVariable: server.path, AgentWire.tokenVariable: "t"]) { out.add($0) }

        // Two 2-second calls side by side: both answered about 2 s after they were sent.
        let t0 = Date()
        loop.feed(call(1, seconds: 2))
        loop.feed(call(2, seconds: 2))
        for _ in 0..<60 where out.reply(1) == nil || out.reply(2) == nil { try await Task.sleep(for: .milliseconds(100)) }
        let a = try #require(out.reply(1)), b = try #require(out.reply(2))
        #expect(a.0.timeIntervalSince(t0) < 3.5 && b.0.timeIntervalSince(t0) < 3.5)
        #expect(a.1.line.contains("done sleep 2") && b.1.line.contains("done sleep 2"))

        // A long one cancelled: no answer for it, its process stopped at once, and a call
        // sent after it is answered without waiting.
        loop.feed(call(3, seconds: 30))
        try await Task.sleep(for: .milliseconds(500))
        loop.feed(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3,"reason":"user pressed Esc"}}"#)
        loop.feed(call(4, seconds: 0))
        for _ in 0..<40 where out.reply(4) == nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(out.reply(4) != nil)
        for _ in 0..<30 where !log.all.contains(where: { $0.hasPrefix("sleep 30") }) { try await Task.sleep(for: .milliseconds(100)) }
        let stopped = try #require(log.all.first { $0.hasPrefix("sleep 30") })
        #expect(stopped.contains("cancelled true") && stopped.contains("status 15"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(out.reply(3) == nil)
        // Other requests are still answered inline.
        loop.feed(#"{"jsonrpc":"2.0","id":9,"method":"ping"}"#)
        #expect(out.reply(9) != nil)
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
