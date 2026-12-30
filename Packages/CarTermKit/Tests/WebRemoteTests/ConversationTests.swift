import Foundation
import Testing
@testable import WebRemote

/// Claude Code's own record of a session (technical-design.md §21.13), as version 2.1.358 writes it.
@Suite struct ConversationTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-" + UUID().uuidString)
    private let id = "0f0e0d0c-1111-4222-8333-444455556666"

    private func line(_ type: String, _ more: [String: Any]) -> String {
        var o = more
        o["type"] = type
        o["uuid"] = o["uuid"] ?? UUID().uuidString
        o["cwd"] = "/Users/me/project"
        return String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), as: UTF8.self)
    }
    private func you(_ s: Any, after: String? = nil, _ more: [String: Any] = [:]) -> String {
        line("user", more.merging(["message": ["role": "user", "content": s], "parentUuid": after ?? NSNull() as Any]) { $1 })
    }
    private func claude(_ blocks: [[String: Any]]) -> String { line("assistant", ["message": ["role": "assistant", "content": blocks]]) }
    private func says(_ s: String) -> String { claude([["type": "text", "text": s]]) }

    private func made(_ lines: [String], end: String = "\n") throws -> Conversation {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = folder.appendingPathComponent(id + ".jsonl")
        try (lines.joined(separator: "\n") + end).write(to: f, atomically: true, encoding: .utf8)
        return Conversation(id: id, file: f)
    }
    private func shown(_ p: Conversation.Piece?) -> [String] { p?.items.map { "\($0.k): " + ($0.name.map { $0 + " " } ?? "") + $0.s } ?? [] }

    /// Claude asked, and an answer was chosen.
    @Test func questionsAndAnswers() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let q: [[String: Any]] = [["question": "Which one?", "options": [["label": "A"], ["label": "B"]]], ["question": "How many?"]]
        // `questions` first, as Claude Code writes it.
        let written = ##"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"answered"}]},"toolUseResult":{"questions":[{"question":"Which one?"},{"question":"How many?"}],"answers":{"How many?":"Two","Which one?":"B"}}}"##
        let c = try made([claude([["type": "tool_use", "name": "AskUserQuestion", "input": ["questions": q]]]), written])
        #expect(shown(c.read()) == ["tool: AskUserQuestion Which one? · How many?", "you: B", "you: Two"])
    }

    private var session: [String] {
        [
            line("mode", ["mode": "normal"]),
            you("Fix the <b>bug</b>\nplease", after: "a", ["origin": ["kind": "human"]]),
            you("not mine", ["isMeta": true]),
            claude([["type": "thinking", "thinking": "hm", "signature": "x"]]),
            claude([["type": "text", "text": "Looking.\n"], ["type": "tool_use", "name": "Read", "input": ["file_path": "/Users/me/project/src/a.swift"]]]),
            you([["type": "tool_result", "tool_use_id": "1", "content": "text that says \"type\":\"text\""]]),
            claude([["type": "tool_use", "name": "Bash", "input": ["command": "make test\nls", "description": "Run the tests"]]]),
            claude([["type": "tool_use", "name": "mcp__carterm__list_tabs", "input": [String: Any]()]]),
            line("assistant", ["isSidechain": true, "message": ["content": [["type": "text", "text": "a helper"]]]]),
            line("attachment", ["attachment": ["type": "queued_command", "commandMode": "prompt", "prompt": "and this", "origin": ["kind": "human"]]]),
            line("attachment", ["attachment": ["type": "queued_command", "commandMode": "prompt", "prompt": "from an agent", "origin": ["kind": "peer"]]]),
            line("attachment", ["attachment": ["type": "queued_command", "commandMode": "task-notification", "prompt": "done"]]),
            you("<task-notification>x</task-notification>"),
            you([["type": "text", "text": "[Image #1] what is this?"], ["type": "image", "source": ["data": "AAAA"]]]),
            you("[Request interrupted by user]"),
            line("system", ["subtype": "compact_boundary", "content": "Conversation compacted"]),
            you("The summary", ["isCompactSummary": true]),
            line("system", ["subtype": "local_command", "content": "<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>"]),
            you("<local-command-stdout>Set to \u{1B}[1mopus\u{1B}[22m</local-command-stdout>"),
            you("<bash-input>ls</bash-input>"),
            you("<bash-stdout>a\nb</bash-stdout><bash-stderr></bash-stderr>"),
            you("see <pasted_content id=\"9\">a log</pasted_content>\n<system-reminder>\nsecret\n</system-reminder>"),
            "not json", "{}",
            says("Done."),
        ]
    }

    @Test func whatIsShown() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(shown(try made(session).read()) == [
            "you: Fix the <b>bug</b>\nplease", "claude: Looking.", "tool: Read src/a.swift", "tool: Bash Run the tests", "tool: carterm · list_tabs ",
            "you: and this", "you: [Image #1] what is this?", "note: [Request interrupted by user]", "cut: ", "you: /model opus", "note: Set to opus",
            "you: ! ls", "note: a\nb", "you: see a log", "claude: Done.",
        ])
    }

    @Test func goingBackAndAskingAgain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = try made([says("start"), you("first try", after: "p"), says("wrong"), says("more"), you("second try", after: "p"), says("right"), you("next", after: "q")])
        #expect(shown(c.read()) == ["claude: start", "you: second try", "claude: right", "you: next"])
    }

    /// The service on a server reads them itself (§23.7): its tests check what it makes of the same.
    @Test func forTheService() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        struct Case: Codable, Equatable { var lines: [String], `is`: [Conversation.Item] }
        let asks = claude([["type": "tool_use", "name": "AskUserQuestion", "input": ["questions": [["question": "Which one?"], ["question": "How many?"]]]]])
        let chosen = ##"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"answered"}]},"toolUseResult":{"questions":[{"question":"Which one?"},{"question":"How many?"}],"answers":{"How many?":"Two","Which one?":"B"}}}"##
        let again = [says("start"), you("first try", after: "p"), says("wrong"), says("more"), you("second try", after: "p"), says("right"), you("next", after: "q")]
        let long = [says(String(repeating: "长", count: 20_010)), claude([["type": "tool_use", "name": "Bash", "input": ["command": "\n" + String(repeating: "x", count: 300)]]])]
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../Service/tests/said.json").standardizedFileURL
        let old = try? JSONDecoder().decode([Case].self, from: Data(contentsOf: file))
        // Numbers and the order of keys are others each time: what it was made of stays, as long as it says the same.
        let now = try [session, [asks, chosen], again, long].enumerated().map { i, lines in
            let lines = (old?.indices.contains(i) == true ? old?[i].lines : nil) ?? lines
            return Case(lines: lines, is: try #require(try made(lines).read()).items)
        }
        #expect(try made(session).read()?.items == now[0].is)
        guard old != now else { return }
        let j = JSONEncoder()
        j.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (j.encode(now) + Data("\n".utf8)).write(to: file)
        Issue.record("Service/tests/said.json was behind; it is written anew: run Service/build.sh test")
    }

    @Test func inPieces() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Results between them larger than what is read at once.
        let big = you([["type": "tool_result", "content": String(repeating: "x", count: 3 << 20)]])
        var lines: [String] = []
        for i in 0..<400 { lines.append(says("answer \(i)")); if i % 150 == 0 { lines.append(big) } }
        let c = try made(lines, end: "\n{\"type\":\"assis")
        let size = try Data(contentsOf: c.file).count
        var p = try #require(c.read()), all = p.items
        #expect(p.to == size - 14 && p.items.count == Conversation.count && p.items.last?.s == "answer 399")
        while p.from > 0 {
            let e = try #require(c.read(before: p.from))
            #expect(e.to == p.from)
            all = e.items + all
            p = e
        }
        #expect(all.map(\.s) == (0..<400).map { "answer \($0)" })
        // What has come since; the line that was being written is whole now.
        let h = try FileHandle(forWritingTo: c.file), to = size - 14
        #expect(c.read(after: to) == .init(from: to, to: to, items: []))
        try h.truncate(atOffset: UInt64(to))
        try h.seekToEnd()
        try h.write(contentsOf: Data((says("answer 400") + "\n" + says("answer 401") + "\n").utf8))
        let new = try #require(c.read(after: to))
        #expect(new.from == to && new.items.map(\.s) == ["answer 400", "answer 401"] && c.read(after: new.to)?.items == [])
        // Another file than the one the place was in.
        #expect(c.read(after: 1 << 40)?.items.last?.s == "answer 401")
        #expect(c.read(before: -5) == .init(from: 0, to: 0, items: []))
        #expect(Conversation(id: "x", file: folder.appendingPathComponent("none")).read() == nil)
    }

    @Test func notOneWholeLine() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = try made(["{\"type\":"], end: "")
        #expect(c.read() == .init(from: 0, to: 0, items: []))
        #expect(c.read(after: 0) == .init(from: 0, to: 0, items: []))
    }

    /// Of a server: the script, run here, finds and sends the same.
    @Test func onAServer() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for d in ["sessions", "projects/-a"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(d), withIntermediateDirectories: true) }
        // It is a child of what is in front.
        let front = Process()
        front.executableURL = URL(fileURLWithPath: "/bin/sh")
        front.arguments = ["-c", "sleep 60 & echo $!; wait"]
        let said = Pipe()
        front.standardOutput = said
        try front.run()
        let child = Int32(String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .newlines)) ?? 0
        defer { kill(child, SIGTERM); front.terminate() }
        try #require(child > 0)
        func run(before: Int? = nil, after: Int? = nil) throws -> (status: Int32, piece: Conversation.Piece?) {
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/dash")
            p.arguments = ["-c", PastPlace(before: before, after: after).put(in: Conversation.script) + "said \(front.processIdentifier)"]
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "CLAUDE_CONFIG_DIR": folder.path]
            p.standardOutput = o
            try p.run()
            let d = o.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let r = Conversation.there(String(decoding: d, as: UTF8.self))
            #expect(r == nil || r?.id == id)
            return (p.terminationStatus, r?.piece)
        }
        #expect(try run().status == Conversation.noneStatus)
        try "{\"pid\":\(child),\"sessionId\":\"\(id)\",\"cwd\":\"/a\"}".write(to: folder.appendingPathComponent("sessions/\(child).json"), atomically: true, encoding: .utf8)
        #expect(try run().status == Conversation.noneStatus)

        let big = you([["type": "tool_result", "content": String(repeating: "x", count: 3 << 20)]])
        let picture = you([["type": "text", "text": "look 中文"], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": String(repeating: "iVB+/w==", count: 40_000)]]], after: "p1")
        let write = claude([["type": "tool_use", "name": "Write", "input": ["file_path": "/Users/me/project/a.c", "content": String(repeating: "say(\"hi\\n\");\n", count: 9000)]]])
        var lines = [picture, write]
        for i in 0..<400 { lines.append(says("answer \(i)")); if i % 150 == 0 { lines.append(big) } }
        let c = try made(lines, end: "\n{\"type\":\"assis"), size = try Data(contentsOf: c.file).count, file = folder.appendingPathComponent("projects/-a/\(id).jsonl")
        try FileManager.default.moveItem(at: c.file, to: file)
        let here = Conversation(id: id, file: file)
        var p = try #require(try run().piece), all = p.items
        #expect(p.to == size - 14 && 60...150 ~= p.items.count && p.items.last?.s == "answer 399")
        while p.from > 0 {
            let e = try #require(try run(before: p.from).piece)
            #expect(e.to == p.from && e.from < e.to)
            all = e.items + all
            p = e
        }
        #expect(all.map(\.s) == ["look 中文", "a.c"] + (0..<400).map { "answer \($0)" })
        let to = size - 14, h = try FileHandle(forWritingTo: file)
        #expect(try run(after: to).piece == .init(from: to, to: to, items: []))
        try h.truncate(atOffset: UInt64(to))
        #expect(try run(after: to).piece == .init(from: to, to: to, items: []))
        try h.seekToEnd()
        try h.write(contentsOf: Data((says("answer 400") + "\n" + big + "\n" + says("answer 401") + "\n").utf8))
        let new = try #require(try run(after: to).piece)
        #expect(new == here.read(after: to) && new.items.map(\.s) == ["answer 400", "answer 401"])
        #expect(try run(after: 1 << 40).piece?.items.last?.s == "answer 401")
        #expect(try run(before: 0).piece == .init(from: 0, to: 0, items: []))
        try h.truncate(atOffset: 9)
        #expect(try run().piece == .init(from: 0, to: 0, items: []))
        #expect(Conversation.there("") == nil && Conversation.there("x 1 2\n") == nil && Conversation.there("\(id) 5 2\n") == nil)
    }

    @Test func foundByItsProcess() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessions = folder.appendingPathComponent("sessions"), a = folder.appendingPathComponent("projects/-a"), b = folder.appendingPathComponent("projects/-b")
        for d in [sessions, a, b] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try "{\"pid\":77,\"sessionId\":\"\(id)\",\"cwd\":\"/a\"}".write(to: sessions.appendingPathComponent("77.json"), atomically: true, encoding: .utf8)
        try "{\"sessionId\":\"../../etc\"}".write(to: sessions.appendingPathComponent("78.json"), atomically: true, encoding: .utf8)
        #expect(Conversation.of(77, config: folder) == nil)
        try "".write(to: a.appendingPathComponent(id + ".jsonl"), atomically: true, encoding: .utf8)
        try "".write(to: b.appendingPathComponent(id + ".jsonl"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: a.path + "/" + id + ".jsonl")
        let c = try #require(Conversation.of(77, config: folder))
        #expect(c.id == id && c.file.path.hasSuffix("projects/-b/\(id).jsonl"))
        #expect(Conversation.of(78, config: folder) == nil && Conversation.of(79, config: folder) == nil)
    }

    @Test func messages() {
        let tab = UUID()
        #expect(WebRequest(#"{"t":"past","n":3,"tab":"\#(tab)","before":90}"#) == .past(n: 3, tab: tab, before: 90, after: nil, seen: nil, have: nil))
        #expect(WebRequest(#"{"t":"past","n":4,"tab":"\#(tab)"}"#) == .past(n: 4, tab: tab, before: nil, after: nil, seen: nil, have: nil))
        #expect(WebRequest(#"{"t":"past","n":5,"tab":"\#(tab)","seen":1800,"have":1000}"#) == .past(n: 5, tab: tab, before: nil, after: nil, seen: 1800, have: 1000))
        #expect(WebRequest(#"{"t":"past","tab":"\#(tab)"}"#) == nil)
        let p = Conversation.Piece(from: 0, to: 9, items: [.init("tool", "a/b", name: "Read")])
        #expect(String(decoding: WebReply.past(3, "s", p).json, as: UTF8.self) == #"{"from":0,"id":"s","items":[{"k":"tool","name":"Read","s":"a/b"}],"n":3,"t":"past","to":9}"#)
        #expect(String(decoding: WebReply.past(3, "s", nil).json, as: UTF8.self) == #"{"n":3,"t":"past"}"#)
        let r = TmuxRows("tmux %3 1800 1 0 1\n$ ls\n\n a\n")
        #expect(r?.text == "$ ls\n\n a" && r?.under == 1 && r?.end == false && r?.fresh == true && TmuxRows("no") == nil && TmuxRows("tmux %3 0 0 1 1\n")?.text == "")
        #expect(String(decoding: WebReply.rows(3, r!).json, as: UTF8.self) == #"{"n":3,"rows":{"end":false,"fresh":true,"pane":"%3","text":"$ ls\n\n a","to":1800,"under":1},"t":"past"}"#)
    }
}
