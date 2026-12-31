import Foundation
import Testing
@testable import SessionCore

@Suite struct MCPServerTests {
    func server(_ calls: Recorder) -> MCPServer {
        MCPServer(version: "0.1.0") { tool, args in
            calls.add(tool, args)
            return tool == "list_hosts" ? .init(ok: true, text: "nas") : .error("boom")
        }
    }

    func reply(_ s: MCPServer, _ line: String) throws -> JSONValue {
        let out = try #require(s.handle(line))
        return try #require(JSONValue.parse(out))
    }

    final class Recorder: @unchecked Sendable {
        var calls: [(String, JSONValue)] = []
        func add(_ t: String, _ a: JSONValue) { calls.append((t, a)) }
    }

    @Test func initializeNegotiatesTheVersion() throws {
        let s = server(Recorder())
        let r = try reply(s, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        #expect(r["id"] == 1)
        #expect(r["result"]?["protocolVersion"]?.string == "2025-03-26")
        #expect(r["result"]?["capabilities"]?["tools"] != nil)
        #expect(r["result"]?["serverInfo"]?["name"]?.string == "carterm")
        let unknown = try reply(s, #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect(unknown["result"]?["protocolVersion"]?.string == MCPServer.supportedVersions[0])
        #expect(unknown["id"] == "a")
    }

    @Test func notificationsGetNoReply() {
        #expect(server(Recorder()).handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func toolsListHasEveryToolWithASchema() throws {
        let r = try reply(server(Recorder()), #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        guard case .array(let tools)? = r["result"]?["tools"] else { Issue.record("no tools"); return }
        #expect(tools.compactMap { $0["name"]?.string } == AgentTools.names)
        #expect(tools.allSatisfy { $0["inputSchema"]?["type"]?.string == "object" && $0["description"]?.string?.isEmpty == false })
    }

    /// What the client is told beside the schemas (§14.5b): run_command there from the start, but
    /// only where it works; what only looks may run side by side.
    @Test func marksForTheClient() throws {
        func tools(inside: Bool) throws -> [JSONValue] {
            let s = MCPServer(version: "1", inside: inside) { _, _ in .init(ok: true, text: "") }
            guard case .array(let t)? = try reply(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)["result"]?["tools"] else { return [] }
            return t
        }
        func named(_ t: [JSONValue], _ on: (JSONValue) -> Bool) -> [String] { t.filter(on).compactMap { $0["name"]?.string }.sorted() }
        let inside = try tools(inside: true), outside = try tools(inside: false)
        #expect(named(inside) { $0["_meta"]?["anthropic/alwaysLoad"]?.bool == true } == ["run_command"])
        #expect(named(outside) { $0["_meta"]?["anthropic/alwaysLoad"] != nil } == [])
        #expect(named(inside) { $0["annotations"]?["readOnlyHint"]?.bool == true } == ["list_hosts", "list_tabs", "read_file", "read_tab", "where_am_i"])
        #expect(named(outside) { $0["_meta"]?["anthropic/requiresUserInteraction"]?.bool == true } == ["send_to_tab"])
        #expect(outside.count == inside.count)
    }

    @Test func toolsCallPassesArgumentsAndReportsErrors() throws {
        let rec = Recorder()
        let s = server(rec)
        let ok = try reply(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_hosts","arguments":{"x":1}}}"#)
        #expect(ok["result"]?["isError"]?.bool == false)
        #expect(ok["result"]?["content"] == [["type": "text", "text": "nas"]])
        #expect(rec.calls.first?.0 == "list_hosts" && rec.calls.first?.1 == ["x": 1])
        let bad = try reply(s, #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"read_file","arguments":{}}}"#)
        #expect(bad["result"]?["isError"]?.bool == true)
        let unknown = try reply(s, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"rm_rf"}}"#)
        #expect(unknown["error"]?["code"]?.int == -32602)
        let method = try reply(s, #"{"jsonrpc":"2.0","id":6,"method":"resources/list"}"#)
        #expect(method["error"]?["code"]?.int == -32601)
        #expect(try reply(s, "not json")["error"]?["code"]?.int == -32700)
    }

    @Test func jsonLinesStayOnOneLine() {
        let v: JSONValue = ["text": "a\nb", "n": 3, "f": .number(1.5)]
        #expect(!v.line.contains("\n"))
        #expect(JSONValue.parse(v.line) == v)
        #expect(v.line.contains("\"n\":3"))
    }
}

@Suite struct AgentFilesTests {
    @Test func editsExactlyOnce() throws {
        let t = "a = 1\nb = 2\na = 1\n"
        #expect(AgentFiles.applyEdit(t, old: "b = 2", new: "b = 3", replaceAll: false).map(\.0) == .success("a = 1\nb = 3\na = 1\n"))
        #expect(AgentFiles.applyEdit(t, old: "a = 1", new: "x", replaceAll: false).map(\.0) == .failure(.notUnique(2)))
        #expect(AgentFiles.applyEdit(t, old: "a = 1", new: "x", replaceAll: true).map(\.1) == .success(2))
        #expect(AgentFiles.applyEdit(t, old: "zzz", new: "x", replaceAll: false).map(\.0) == .failure(.notFound))
        #expect(AgentFiles.applyEdit(t, old: "", new: "x", replaceAll: false).map(\.0) == .failure(.emptyOld))
        #expect(AgentFiles.applyEdit(t, old: "b", new: "b", replaceAll: false).map(\.0) == .failure(.unchanged))
    }

    @Test func numbersLines() {
        #expect(AgentFiles.numbered("x\ny\nz\n") == "     1\tx\n     2\ty\n     3\tz")
        #expect(AgentFiles.numbered("x\ny\nz\n", offset: 2, limit: 1) == "     2\ty\n… (1 more lines; read again with offset 3)")
        #expect(AgentFiles.numbered("") == "(empty file)")
        #expect(AgentFiles.numbered("x\n", offset: 5) == "(the file has 1 lines)")
    }

    @Test func textDetectionAndCapping() {
        #expect(AgentFiles.text(Data("héllo".utf8)) == "héllo")
        #expect(AgentFiles.text(Data([0x61, 0x00, 0x62])) == nil)
        #expect(AgentFiles.text(Data([0xff, 0xfe, 0x41])) == nil)
        let big = String(repeating: "x", count: 100_000)
        let c = AgentFiles.capped(big, limit: 1000)
        #expect(c.contains("bytes omitted") && c.utf8.count < 1200)
        #expect(AgentFiles.capped("short") == "short")
    }

    @Test func paths() {
        #expect(AgentFiles.absolute("~/p/x", home: "/home/u") == "/home/u/p/x")
        #expect(AgentFiles.absolute("p/x", home: "/home/u") == "/home/u/p/x")
        #expect(AgentFiles.absolute("/etc/x", home: "/home/u") == "/etc/x")
        #expect(AgentFiles.absolute("~", home: "/home/u") == "/home/u")
        // On Windows: as its programs write them, Git's bash, and carTerm.
        for p in ["C:\\Users\\me\\a b.txt", "C:/Users/me/a b.txt", "/c/Users/me/a b.txt", "/C:/Users/me/a b.txt", "~/a b.txt", "a b.txt"] {
            #expect(AgentFiles.absolute(p, home: "/C:/Users/me") == "/C:/Users/me/a b.txt")
        }
        #expect(AgentFiles.absolute("/c/x", home: "/home/u") == "/c/x")
    }
}

@Suite struct AgentSocketTests {
    /// The blocking client on its own thread: the server's handler needs the async pool.
    static func send(_ path: String, _ line: String) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            Thread { cont.resume(with: Result { try AgentSocket.send(path: path, line: line, timeout: 5) }) }.start()
        }
    }

    @Test func roundTripWithTokenCheck() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cta-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("a.sock").path
        let server = AgentSocketServer(path: path, token: "secret") { tool, args in
            .init(ok: true, text: "\(tool):\(args["n"]?.int ?? -1)")
        }
        try server.start()
        defer { server.stop() }
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let ok = try await Self.send(path, AgentWire.request(token: "secret", tool: "t", args: ["n": 7]).line)
        let okJSON = try #require(JSONValue.parse(ok))
        #expect(AgentWire.Reply(okJSON) == .init(ok: true, text: "t:7"))
        let bad = try await Self.send(path, AgentWire.request(token: "wrong", tool: "t", args: [:]).line)
        let badJSON = try #require(JSONValue.parse(bad))
        #expect(AgentWire.Reply(badJSON)?.ok == false)
        // Clients that leave at once do not end it.
        for _ in 0..<50 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            var a = try AgentSocket.address(path)
            _ = withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            close(fd)
        }
        let again = try await Self.send(path, AgentWire.request(token: "secret", tool: "t", args: ["n": 8]).line)
        let againJSON = try #require(JSONValue.parse(again))
        #expect(AgentWire.Reply(againJSON) == .init(ok: true, text: "t:8"))
    }
}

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
}

@Suite struct WhereAmITests {
    @Test func listedAndOutsideAnsweredWithoutTheApp() throws {
        #expect(AgentTools.names.contains("where_am_i"))
        let r = MCPStdio.whereAmI(environment: [:])
        #expect(r.ok && r.text.hasPrefix("Not inside carTerm"))
        // Started in carTerm, but that carTerm has quit.
        let gone = MCPStdio.whereAmI(environment: [AgentWire.socketVariable: "/nonexistent/agent-1.sock", AgentWire.tokenVariable: "t"])
        #expect(gone.ok && gone.text.contains("no longer reachable"))
    }

    @Test func instructionsSayWhereTheServerStarted() throws {
        let inside = MCPServer(version: "1", inside: true) { _, _ in .init(ok: true, text: "") }
        let outside = MCPServer(version: "1", inside: false) { _, _ in .init(ok: true, text: "") }
        let req = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        let a = try #require(JSONValue.parse(inside.handle(req) ?? ""))["result"]?["instructions"]?.string
        let b = try #require(JSONValue.parse(outside.handle(req) ?? ""))["result"]?["instructions"]?.string
        #expect(a?.contains("call where_am_i") == true)
        #expect(b?.contains("not started from a carTerm terminal tab") == true)
    }

    /// The tab variable travels with the request to the app.
    @Test func tabTravelsToTheApp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cta-w\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("a.sock").path
        let server = AgentSocketServer(path: path, token: "k") { tool, args in
            .init(ok: true, text: "\(tool) tab=\(args["tab"]?.string ?? "-")")
        }
        try server.start()
        defer { server.stop() }
        let env = [AgentWire.socketVariable: path, AgentWire.tokenVariable: "k", AgentWire.tabVariable: "abc-123"]
        let r = await withCheckedContinuation { c in Thread { c.resume(returning: MCPStdio.whereAmI(environment: env)) }.start() }
        #expect(r.text == "where_am_i tab=abc-123")
    }
}
