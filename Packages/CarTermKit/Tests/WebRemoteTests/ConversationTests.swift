import Foundation
import SessionCore
import Testing
import TestSupport
@testable import WebRemote

/// Claude Code's own record of a session (technical-design.md §21.13), as version 2.1.358 writes it,
/// and Pi's, as 1.12.0 does.
@Suite struct ConversationTests {
    private let folder = testFolder.appendingPathComponent("conversation-" + UUID().uuidString)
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
        struct Case: Codable, Equatable { var lines: [String], `is`: [Conversation.Item], pi: String? }
        let asks = claude([["type": "tool_use", "name": "AskUserQuestion", "input": ["questions": [["question": "Which one?"], ["question": "How many?"]]]]])
        let chosen = ##"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"answered"}]},"toolUseResult":{"questions":[{"question":"Which one?"},{"question":"How many?"}],"answers":{"How many?":"Two","Which one?":"B"}}}"##
        let again = [says("start"), you("first try", after: "p"), says("wrong"), says("more"), you("second try", after: "p"), says("right"), you("next", after: "q")]
        let long = [says(String(repeating: "长", count: 20_010)), claude([["type": "tool_use", "name": "Bash", "input": ["command": "\n" + String(repeating: "x", count: 300)]]])]
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../Service/tests/said.json").standardizedFileURL
        let old = try? JSONDecoder().decode([Case].self, from: Data(contentsOf: file))
        // Numbers and the order of keys are others each time: what it was made of stays, as long as it says the same.
        let now = try [session, [asks, chosen], again, long, pi, gone].enumerated().map { i, lines in
            let lines = (old?.indices.contains(i) == true ? old?[i].lines : nil) ?? lines, place = i < 4 ? nil : "/Users/me/project"
            return Case(lines: lines, is: try #require(Conversation(id: id, file: try made(lines).file, pi: place).read()).items, pi: place)
        }
        #expect(try made(session).read()?.items == now[0].is)
        guard old != now else { return }
        let j = JSONEncoder()
        j.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (j.encode(now) + Data("\n".utf8)).write(to: file)
        Issue.record("Service/tests/said.json was behind; it is written anew: run Service/build.sh test")
    }

    // MARK: Pi

    /// One of its lines: which it is, which it goes on from, and the rest in its order.
    private func event(_ id: String, _ before: String?, _ type: String, _ rest: String) -> String {
        #"{"type":"\#(type)","id":"\#(id)","parentId":\#(before.map { "\"\($0)\"" } ?? "null"),"timestamp":"2027-01-01T13:58:02.662Z",\#(rest)}"#
    }
    private func event(_ id: String, _ before: String?, _ rest: String) -> String { event(id, before, "message", rest) }
    private func asks(_ id: String, _ before: String?, _ s: String) -> String { event(id, before, #""message":{"role":"user","content":[{"type":"text","text":"\#(s)"}],"timestamp":1}"#) }
    private func answers(_ id: String, _ before: String?, _ s: String) -> String { event(id, before, #""message":{"role":"assistant","content":[{"type":"text","text":"\#(s)"}],"stopReason":"stop"}"#) }
    private func result(_ id: String, _ before: String?, _ s: String = "ok") -> String { event(id, before, #""message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"\#(s)"}],"isError":false}"#) }

    private var pi: [String] {
        [
            #"{"type":"session","version":3,"id":"01a2d18a-d723-740d-9f65-4c2ae1600801","timestamp":"2027-01-01T13:57:46.916Z","cwd":"/Users/me/project"}"#,
            event("a0", nil, "model_change", #""provider":"fake","modelId":"fake""#),
            event("a1", "a0", #""message":{"role":"system","content":"","sections":{"preamble":"secret"}}"#),
            asks("a2", "a1", #"Fix the bug\n请"#),
            event("a3", "a2", #""message":{"role":"assistant","content":[{"type":"thinking","thinking":"hm","thinkingSignature":"x"},{"type":"text","text":"Looking."},{"type":"toolCall","id":"c1","name":"read","arguments":{"path":"/Users/me/project/src/a.swift","limit":9}},{"type":"toolCall","id":"c2","name":"bash","arguments":{"command":"make test\nls"}},{"type":"toolCall","id":"c3","name":"codemode","arguments":{"code":"const a = 1;\nb()"}}],"stopReason":"toolUse"}"#),
            result("a4", "a3", #"text that says \"role\":\"user\""#),
            // Its own fields come before the two that say where it is.
            #"{"type":"custom","customType":"web","data":{"id":"zz","n":1},"id":"a5","parentId":"a4","timestamp":"2027-01-01T13:58:02.662Z"}"#,
            event("a6", "a5", "context_edit", #""targetId":"a4","replacement":null"#),
            event("a7", "a6", #""message":{"role":"assistant","content":[],"stopReason":"error","errorMessage":"429 too many"}"#),
            event("a8", "a7", "compaction", #""summary":"what was said","firstKeptEntryId":"a2","tokensBefore":5"#),
            asks("a9", "a8", #"<skill name=\"pdf\" location=\"/x/SKILL.md\">\nReferences\n\nlong\n</skill>\n\nread it"#),
            event("b0", "a9", #""message":{"role":"bashExecution","command":"ls","output":"\u001b[1ma\u001b[0m\nb","exitCode":0}"#),
            #"{"type":"custom_message","customType":"ext","content":"seen","display":true,"id":"b1","parentId":"b0","timestamp":"2027-01-01T13:58:02.662Z"}"#,
            #"{"type":"custom_message","customType":"ext","content":"not seen","display":false,"id":"b2","parentId":"b1","timestamp":"2027-01-01T13:58:02.662Z"}"#,
            event("b3", "b2", #""message":{"role":"user","content":"plain"}"#),
            "not json", "{}",
            answers("b4", "b3", "Done."),
        ]
    }
    /// Gone back twice: once to ask again, once to the beginning.
    private var gone: [String] {
        [asks("a1", nil, "one"), answers("a2", "a1", "1"), asks("a3", "a2", "two"), result("a4", "a3"), answers("a5", "a4", "wrong"),
         event("a6", "a2", "branch_summary", #""fromId":"a5","summary":"left""#), asks("a7", "a6", "two again"), answers("a8", "a7", "2"),
         asks("b1", nil, "another start"), answers("b2", "b1", "no"), asks("b3", "a8", "three"), answers("b4", "b3", "3")]
    }

    @Test func whatIsShownOfPi() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        func said(_ lines: [String]) throws -> [String] { shown(Conversation(id: id, file: try made(lines).file, pi: "/Users/me/project").read()) }
        #expect(try said(pi) == [
            "you: Fix the bug\n请", "claude: Looking.", "tool: read src/a.swift", "tool: bash make test", "tool: codemode const a = 1;", "note: 429 too many", "cut: ",
            "you: /skill:pdf read it", "you: ! ls", "note: a\nb", "note: seen", "you: plain", "claude: Done.",
        ])
        #expect(try said(gone) == ["you: one", "claude: 1", "you: two again", "claude: 2", "you: three", "claude: 3"])
    }

    /// 400 answers; from 200 to 240 is what was left, and after that it goes on from 199.
    private func long(_ big: String) -> [String] {
        var lines: [String] = [], before: String?
        for i in 0..<400 {
            if i == 240 { before = "r199" }
            lines += [answers("a\(i)", before, "answer \(i)"), result("r\(i)", "a\(i)", i % 150 == 0 || i == 220 ? big : "ok")]
            before = "r\(i)"
        }
        return lines
    }
    private let kept = (Array(0..<200) + Array(240..<400)).map { "answer \($0)" }

    @Test func piInPieces() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = Conversation(id: id, file: try made(long(String(repeating: "x", count: 3 << 20))).file, pi: "/a"), size = try Data(contentsOf: c.file).count
        var p = try #require(c.read()), all = p.items
        #expect(p.to == size && p.items.count == Conversation.count)
        while p.from > 0 {
            let e = try #require(c.read(before: p.from))
            #expect(e.to == p.from)
            all = e.items + all
            p = e
        }
        #expect(all.map(\.s) == kept)
        func write(_ lines: [String]) throws {
            let h = try FileHandle(forWritingTo: c.file)
            try h.seekToEnd()
            try h.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        }
        #expect(c.read(after: size) == .init(from: size, to: size, items: []))
        try write([asks("n1", "r399", "next"), answers("n2", "n1", "yes")])
        let new = try #require(c.read(after: size))
        #expect(new.from == size && new.items.map(\.s) == ["next", "yes"])
        // Gone back to before what the page has: all of it anew.
        try write([asks("n3", "r398", "instead")])
        let other = try #require(c.read(after: new.to))
        #expect(other.from < size && other.items.suffix(2).map(\.s) == ["answer 398", "instead"])
    }

    @Test func whichOneIsPis() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let d = folder.appendingPathComponent("sessions/--Users-me-my.project--"), began = Date(timeIntervalSinceNow: -100)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        func file(_ id: String, _ ago: Double) throws {
            let f = d.appendingPathComponent("2027-01-01T13-57-46-916Z_\(id).jsonl")
            try "".write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -ago)], ofItemAtPath: f.path)
        }
        func found(_ not: [String] = []) -> String? { Conversation.ofPi(config: folder, place: "/Users/me/my.project", since: began, not: not).map { $0.id + ($0.maybe ? "?" : "") } }
        #expect(found() == nil)
        try file("old", 900)
        try file("older", 1000)
        try "".write(to: d.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "".write(to: d.appendingPathComponent("x_a b.jsonl"), atomically: true, encoding: .utf8)
        // Nothing written yet: it may have taken up the last one, and no other.
        #expect(found() == "pi:old?" && found(["pi:old"]) == nil)
        try file("own", 50)
        #expect(found() == "pi:own")
        try file("other", 10)
        #expect(found() == "pi:other?" && found(["pi:other"]) == "pi:own?" && found(["pi:other", "pi:own"]) == nil)
        #expect(Conversation.ofPi(config: folder, place: "/Users/me", since: began) == nil)
        #expect(AgentPrograms.isPi(["pi"]) && AgentPrograms.isPi(["node", "/x/node_modules/@earendil-works/pi-coding-agent/dist/cli.js"]) && !AgentPrograms.isPi(["node", "pi.js"]) && !AgentPrograms.isPi([]))
        #expect(AgentPrograms.isOne("node", args: ["pi", ""]) && !AgentPrograms.isOne("python3", args: ["python3", "pi/x.py"]))
    }

    /// Of a server, as `onAServer`.
    @Test func piOnAServer() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let place = folder.appendingPathComponent("my project")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let front = Process(), real = URL(fileURLWithPath: realpath(place.path, nil).map { String(cString: $0) } ?? "")
        front.executableURL = URL(fileURLWithPath: "/bin/bash")
        front.arguments = ["-c", "cd \"$0\"; (exec -a pi sleep 60) & echo $!; wait", place.path]
        let said = Pipe()
        front.standardOutput = said
        try front.run()
        let child = Int32(String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .newlines)) ?? 0
        defer { kill(child, SIGTERM); front.terminate() }
        try #require(child > 0)
        func run(_ p: PastPlace = .init()) throws -> (status: Int32, found: (id: String, maybe: Bool, piece: Conversation.Piece)?) {
            let s = Process(), o = Pipe()
            s.executableURL = URL(fileURLWithPath: "/bin/dash")
            s.arguments = ["-c", p.put(in: Conversation.script) + "said \(front.processIdentifier)"]
            s.environment = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": "/var/empty", "PI_CODING_AGENT_DIR": folder.path]
            s.standardOutput = o
            try s.run()
            let d = o.fileHandleForReading.readDataToEndOfFile()
            s.waitUntilExit()
            return (s.terminationStatus, Conversation.there(String(decoding: d, as: UTF8.self)))
        }
        #expect(try run().status == Conversation.noneStatus)
        let d = folder.appendingPathComponent("sessions/--" + String(real.path.dropFirst().map { $0 == "/" ? "-" : $0 }) + "--"), file = d.appendingPathComponent("2027-01-01T13-57-46-916Z_own.jsonl")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let picture = asks("p", nil, "look 中文").replacingOccurrences(of: "}],", with: #"},{"type":"image","mimeType":"image/png","data":"\#(String(repeating: "iVB+/w==", count: 40_000))"}],"#)
        let write = event("w", "p", #""message":{"role":"assistant","content":[{"type":"toolCall","id":"c","name":"write","arguments":{"path":"\#(real.path)/a.c","content":"\#(String(repeating: #"say(\"hi\\n\");\n"#, count: 9000))"}}],"stopReason":"toolUse"}"#)
        var lines = long(String(repeating: "x", count: 3 << 20))
        lines[0] = answers("a0", "w", "answer 0")
        try FileManager.default.moveItem(at: try made([picture, write] + lines, end: "\n{\"type\":\"mess").file, to: file)
        let here = Conversation(id: "pi:own", file: file, pi: real.path), size = try Data(contentsOf: file).count, to = size - 13
        var r = try #require(try run().found), all = r.piece.items
        #expect(r.id == "pi:own" && !r.maybe && r.piece.to == to && 60...150 ~= r.piece.items.count)
        while r.piece.from > 0 {
            let e = try #require(try run(.init(before: r.piece.from)).found)
            #expect(e.piece.to == r.piece.from && e.piece.from < e.piece.to)
            all = e.piece.items + all
            r = e
        }
        #expect(all.map(\.s) == ["look 中文", "a.c"] + kept)
        let h = try FileHandle(forWritingTo: file)
        #expect(try run(.init(after: to)).found?.piece == .init(from: to, to: to, items: []))
        try h.truncate(atOffset: UInt64(to))
        try h.seekToEnd()
        try h.write(contentsOf: Data(([asks("n1", "r399", "next"), result("n2", "n1", String(repeating: "y", count: 1 << 20)), answers("n3", "n2", "yes")].joined(separator: "\n") + "\n").utf8))
        let new = try #require(try run(.init(after: to)).found?.piece)
        #expect(new == here.read(after: to) && new.items.map(\.s) == ["next", "yes"])
        // Numbers, and the same one, if an awk may have it its way.
        try h.write(contentsOf: Data(([asks("000012e1", "n3", "this"), asks("00000120", "n3", "another"), answers("684e4837", "000012e1", "one"), answers("n4", "684e4837", "two")].joined(separator: "\n") + "\n").utf8))
        #expect(try run(.init(after: new.to)).found?.piece.items.map(\.s) == ["this", "one", "two"])
        // Others of that folder.
        try "{}\n".write(to: d.appendingPathComponent("2027-01-01T13-57-46-916Z_other.jsonl"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: d.path + "/2027-01-01T13-57-46-916Z_other.jsonl")
        let two = try #require(try run().found), own = try #require(try run(.init(not: ["pi:other"])).found)
        #expect(two.id == "pi:other" && two.maybe && own.id == "pi:own" && own.maybe)
        #expect(try run(.init(not: ["pi:other", "pi:own"])).status == Conversation.noneStatus)
        #expect(Conversation.there("pi:a 1 2\n") == nil && Conversation.there("pi:a;b 1 2 sure /x\n") == nil && Conversation.there("\(id) 1 2 sure /x\n") == nil)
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
        #expect(WebRequest(#"{"t":"past","n":3,"tab":"\#(tab)","before":90}"#) == .past(n: 3, tab: tab, .init(before: 90)))
        #expect(WebRequest(#"{"t":"past","n":4,"tab":"\#(tab)"}"#) == .past(n: 4, tab: tab, .init()))
        #expect(WebRequest(#"{"t":"past","n":5,"tab":"\#(tab)","seen":1800,"have":1000}"#) == .past(n: 5, tab: tab, .init(seen: 1800, have: 1000)))
        // What is put into a script is a name and nothing else.
        #expect(WebRequest(#"{"t":"past","n":6,"tab":"\#(tab)","not":["pi:a-1","pi:a b","pi:$(x)","\#(id)"]}"#) == .past(n: 6, tab: tab, .init(not: ["pi:a-1", id])))
        #expect(PastPlace(not: ["pi:a-1", "pi:b"]).put(in: "<@not@> @after@") == "<pi:a-1 pi:b> -1")
        #expect(WebRequest(#"{"t":"past","tab":"\#(tab)"}"#) == nil)
        let p = Conversation.Piece(from: 0, to: 9, items: [.init("tool", "a/b", name: "Read")])
        #expect(String(decoding: WebReply.past(3, "s", p).json, as: UTF8.self) == #"{"from":0,"id":"s","items":[{"k":"tool","name":"Read","s":"a/b"}],"n":3,"t":"past","to":9}"#)
        #expect(String(decoding: WebReply.past(3, "pi:s", maybe: true, .init(from: 0, to: 9, items: [])).json, as: UTF8.self) == #"{"from":0,"id":"pi:s","items":[],"maybe":true,"n":3,"t":"past","to":9}"#)
        #expect(String(decoding: WebReply.past(3, "s", nil).json, as: UTF8.self) == #"{"n":3,"t":"past"}"#)
        let r = TmuxRows("tmux %3 1800 1 0 1\n$ ls\n\n a\n")
        #expect(r?.text == "$ ls\n\n a" && r?.under == 1 && r?.end == false && r?.fresh == true && TmuxRows("no") == nil && TmuxRows("tmux %3 0 0 1 1\n")?.text == "")
        #expect(String(decoding: WebReply.rows(3, r!).json, as: UTF8.self) == #"{"n":3,"rows":{"end":false,"fresh":true,"pane":"%3","text":"$ ls\n\n a","to":1800,"under":1},"t":"past"}"#)
    }
}
