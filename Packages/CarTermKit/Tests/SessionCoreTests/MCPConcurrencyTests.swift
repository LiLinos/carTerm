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

        // Two 3-second calls side by side: one after the other they would take 6 s. The room is
        // for a machine that is busy with the other tests.
        let t0 = Date()
        loop.feed(call(1, seconds: 3))
        loop.feed(call(2, seconds: 3))
        for _ in 0..<60 where out.reply(1) == nil || out.reply(2) == nil { try await Task.sleep(for: .milliseconds(100)) }
        let a = try #require(out.reply(1)), b = try #require(out.reply(2))
        #expect(a.0.timeIntervalSince(t0) < 5.5 && b.0.timeIntervalSince(t0) < 5.5)
        #expect(a.1.line.contains("done sleep 3") && b.1.line.contains("done sleep 3"))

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

    /// Signs of life for a call that asks for them, none after its answer (§14.5b); and carTerm
    /// gone in the middle of a call is said, not left hanging.
    @Test func aLongCallReportsProgress() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ctmcp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let programs = Log()
        let server = AgentSocketServer(path: dir.appendingPathComponent("a.sock").path, token: "t") { _, args in
            programs.add(args["_program"]?.string ?? "-")
            try? await Task.sleep(for: .milliseconds(args["ms"]?.int ?? 0))
            return .init(ok: true, text: "done")
        }
        try server.start()
        defer { server.stop() }
        let out = Lines()
        let env = [AgentWire.socketVariable: server.path, AgentWire.tokenVariable: "t"]
        let loop = MCPStdio.Loop(version: "test", environment: env, progressEvery: 0.2) { out.add($0) }
        func call(_ id: Int, _ ms: Int, token: String?) -> String {
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"run_command","arguments":{"ms":\#(ms)}\#(token.map { #","_meta":{"progressToken":"\#($0)"}"# } ?? "")}}"#
        }
        loop.feed(call(1, 1000, token: "p1"))
        loop.feed(call(2, 1000, token: nil))
        for _ in 0..<60 where out.reply(1) == nil || out.reply(2) == nil { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
        let all = out.all.map(\.1)
        let steps = all.filter { $0["method"]?.string == "notifications/progress" }
        #expect((2...5).contains(steps.count) && steps.allSatisfy { $0["params"]?["progressToken"]?.string == "p1" })
        let values = steps.compactMap { v -> Double? in if case .number(let n)? = v["params"]?["progress"] { n } else { nil } }
        #expect(values.count == steps.count && zip(values, values.dropFirst()).allSatisfy(<))
        let answered = try #require(all.firstIndex { $0["id"]?.int == 1 })
        #expect(!all[answered...].contains { $0["method"]?.string == "notifications/progress" })
        // Each process says who it is, the same every time and not the same as another.
        let other = MCPStdio.Loop(version: "test", environment: env) { out.add($0) }
        other.feed(call(3, 0, token: nil))
        for _ in 0..<60 where out.reply(3) == nil { try await Task.sleep(for: .milliseconds(50)) }
        let ids = programs.all
        #expect(ids.count == 3 && ids[0] == ids[1] && ids[0] != ids[2] && !ids.contains("-"))
    }

    /// carTerm gone in the middle of a call: said at once, whatever the call would have waited.
    @Test func carTermQuittingUnderACallIsSaid() async throws {
        let path = NSTemporaryDirectory() + "ctq-\(UUID().uuidString.prefix(6)).sock"
        defer { unlink(path) }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = try AgentSocket.address(path)
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        listen(s, 1)
        Thread {
            let c = accept(s, nil, nil)
            _ = try? AgentSocket.readLine(c, limit: 1 << 20)
            close(c); close(s)
        }.start()
        let env = [AgentWire.socketVariable: path, AgentWire.tokenVariable: "t"]
        let r = await withCheckedContinuation { c in Thread { c.resume(returning: MCPStdio.forward("run_command", ["timeout_seconds": 86400], environment: env)) }.start() }
        #expect(!r.ok && r.text.contains("quit or restarted"))
    }

    /// A job goes on without carTerm: the call waits for it to be back and asks again (§14.9).
    @Test func aJobsCallOutlivesARestart() async throws {
        let path = NSTemporaryDirectory() + "ctj-\(UUID().uuidString.prefix(6)).sock"
        let env = [AgentWire.socketVariable: path, AgentWire.tokenVariable: "t"]
        final class Asked: @unchecked Sendable { private let l = NSLock(); private var a: [String] = []; func add(_ s: String) { l.withLock { a.append(s) } }; var all: [String] { l.withLock { a } } }
        let asked = Asked()
        // The first carTerm ends under the call.
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = try AgentSocket.address(path)
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        listen(s, 1)
        Thread {
            let c = accept(s, nil, nil)
            _ = try? AgentSocket.readLine(c, limit: 1 << 20)
            Thread.sleep(forTimeInterval: 1.2)
            close(c); close(s)
        }.start()
        async let answer = withCheckedContinuation { c in
            Thread { c.resume(returning: MCPStdio.forward("run_command", ["job": "train", "command": "x", "timeout_seconds": 600], environment: env)) }.start()
        }
        try await Task.sleep(for: .seconds(2.5))
        let next = AgentSocketServer(path: path, token: "t") { _, args in
            asked.add("\(args["job"]?.string ?? "-") \(args["timeout_seconds"]?.int ?? -1)")
            return .init(ok: true, text: "exit code: 0")
        }
        try next.start()
        defer { next.stop() }
        #expect(await answer.text == "exit code: 0")
        let left = try #require(asked.all.first?.split(separator: " ").last.flatMap { Int($0) })
        #expect(asked.all.count == 1 && asked.all[0].hasPrefix("train ") && (590...599).contains(left), "\(asked.all)")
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
