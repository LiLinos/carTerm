#if DEBUG
import AppKit
import SessionCore
import TerminalEngine

/// `-selfTest agents -selfTestAgentSSHFile <config with agents-server> -selfTestAgentDir <dir>`
/// (technical-design.md §14.5b): two programs at once, each with its own `CarTerm --mcp`, on
/// one server's files and in one tab.
extension DebugDesignTests {
    static func agents(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1100, height: 640)), center = c.centerForTests
        guard let dir = UserDefaults.standard.string(forKey: "selfTestAgentDir") else { log("needs -selfTestAgentDir"); return }
        var prefs = AppContext.shared.settings.preferences
        prefs.agentEnabled = true
        AppContext.shared.updatePreferences(prefs)
        await AgentService.shared.readyForTests()
        guard let a = Program("claude-code"), let b = Program("claude-code") else { log("no agent socket of this app"); return }
        defer { a.end(); b.end() }

        // What the client is told about the tools.
        let tools = await a.ask("tools/list", [:])
        if case .array(let list)? = tools["result"]?["tools"] {
            func named(_ on: (JSONValue) -> Bool) -> String { list.filter(on).compactMap { $0["name"]?.string }.joined(separator: " ") }
            log("loaded up front: [\(named { $0["_meta"]?["anthropic/alwaysLoad"]?.bool == true })]; read-only: [\(named { $0["annotations"]?["readOnlyHint"]?.bool == true })]")
        }

        // One file, two programs: what one has read says nothing about the other.
        let host: JSONValue = "agents-server", shared: JSONValue = .string(dir + "/shared.txt")
        func onDisk(_ name: String = "shared.txt") -> String { ((try? String(contentsOfFile: dir + "/" + name, encoding: .utf8)) ?? "?").replacingOccurrences(of: "\n", with: "⏎") }
        try? "one\ntwo\n".write(toFile: dir + "/shared.txt", atomically: true, encoding: .utf8)
        _ = await a.call("read_file", ["host": host, "path": shared])
        _ = await b.call("read_file", ["host": host, "path": shared])
        log("B writes: \(await b.call("write_file", ["host": host, "path": shared, "content": "one\ntwo\nadded by B\n"]))")
        log("A, who has not seen that, writes: \(await a.call("write_file", ["host": host, "path": shared, "content": "one\ntwo\nadded by A\n"]))")
        log("on the server: \(onDisk())")
        // The same length within the same second: size and time say nothing.
        try? "aaaa\n".write(toFile: dir + "/shared.txt", atomically: true, encoding: .utf8)
        _ = await a.call("read_file", ["host": host, "path": shared])
        _ = await b.call("read_file", ["host": host, "path": shared])
        _ = await b.call("write_file", ["host": host, "path": shared, "content": "bbbb\n"])
        log("same size, same second: \(await a.call("write_file", ["host": host, "path": shared, "content": "cccc\n"])) → \(onDisk())")

        // Replacing text needs no reading first; overwriting still does, also after an edit.
        try? "listen 80\nname x\n".write(toFile: dir + "/conf.txt", atomically: true, encoding: .utf8)
        let conf: JSONValue = .string(dir + "/conf.txt")
        log("edit without reading: \(await a.call("edit_file", ["host": host, "path": conf, "old_string": "listen 80", "new_string": "listen 8080"])) → \(onDisk("conf.txt"))")
        log("overwrite after only an edit: \(await a.call("write_file", ["host": host, "path": conf, "content": "gone\n"]))")
        log("text that is not there: \(await a.call("edit_file", ["host": host, "path": conf, "old_string": "listen 81", "new_string": "x"]))")
        _ = await a.call("read_file", ["host": host, "path": conf])
        _ = await a.call("edit_file", ["host": host, "path": conf, "old_string": "name x", "new_string": "name y"])
        log("overwrite after reading and one's own edit: \(await a.call("write_file", ["host": host, "path": conf, "content": "all new\n"])) → \(onDisk("conf.txt"))")

        // Many edits of one file at the same time, from both: none lost.
        try? (1...12).map { "line \($0) old" }.joined(separator: "\n").write(toFile: dir + "/many.txt", atomically: true, encoding: .utf8)
        let many: JSONValue = .string(dir + "/many.txt")
        for p in [a, b] { _ = await p.call("read_file", ["host": host, "path": many]) }
        let edits = (1...12).map { i in
            Task { await (i % 2 == 0 ? a : b).call("edit_file", ["host": host, "path": many, "old_string": .string("line \(i) old"), "new_string": .string("line \(i) new")]) }
        }
        var answers: [String] = []
        for e in edits { answers.append(await e.value) }
        log("12 edits at once: \(answers.filter { $0.hasPrefix("Edited") }.count) said done, \(onDisk("many.txt").components(separatedBy: "new").count - 1) are in the file")

        // A tab one has read is not a tab the other may type in.
        let tab = center.openTab(nil)
        await pause(1.2)
        let short = String(tab.id.uuidString.lowercased().prefix(8)), id: JSONValue = .string(short)
        func name(_ p: Program) async -> JSONValue {
            let row = (await p.call("list_tabs", [:])).split(separator: "\n").first { $0.hasPrefix(short) }
            return .string(row.map { String($0.split(separator: "\t", omittingEmptySubsequences: false)[2]) } ?? "?")
        }
        let nameA = await name(a), nameB = await name(b)
        _ = await b.call("read_tab", ["id": id])
        log("A types in a tab only B has read: \(await a.call("send_to_tab", ["id": id, "tab_name": nameA, "text": "echo from-a", "keys": ["enter"]]))")
        log("B types there: \((await b.call("send_to_tab", ["id": id, "tab_name": nameB, "text": "echo from-b", "keys": ["enter"]])).contains("from-b"))")

        // What the end of the tab strip says about a command that starts with a long cd.
        center.openTab(AppContext.shared.target(for: "agents-server")!)
        await pause(2)
        let long = dir + "/projects/a-rather-long-name/experiments/01_alignment"
        for cmd in ["cd \(long) && sleep 1.2; make test", "set -e\ncd '\(long)'\nsleep 1.2\nmake test"] {
            async let r = a.call("run_command", ["host": host, "command": .string(cmd)])
            await pause(0.7)
            log("the strip: \(center.statusForTests.backgroundTextForTests)")
            _ = await r
        }
        await picture(w, "agents-strip")

        // The connection goes away under a command: said so, not just "255".
        async let cut = a.call("run_command", ["host": host, "command": "sleep 20", "timeout_seconds": 100_000])
        await pause(1.5)
        await AppContext.shared.registry.connection(for: AppContext.shared.target(for: "agents-server")!).closeMaster()
        log("connection closed under a command: \((await cut).replacingOccurrences(of: "\n", with: " ⏎ "))")
        log("done")
    }

    /// `-selfTest agentSetup`: the window that tells how agents are connected (§14.6). Nothing is pressed.
    static func agentSetup(_ c: MainWindowController) async {
        _ = place(c, NSSize(width: 700, height: 300))
        AgentSetupWindowController.show()
        await pause(4)
        guard let w = NSApp.windows.first(where: { $0.title == L("接入 agent") }) else { log("no window"); return }
        for i in 0..<5 {
            AgentSetupWindowController.pickForTests(i)
            await picture(w, "agent-setup-\(i)")
            log("\(i): \(Int(w.frame.width)) × \(Int(w.frame.height))")
        }
        w.close()
    }

    /// `-selfTest agentAsks`: what the user is asked (§24.5), one after the other, and gone when
    /// it is answered elsewhere. No service hears the answers.
    static func agentAsks(_ c: MainWindowController) async {
        _ = place(c, NSSize(width: 1000, height: 640))
        func q(_ id: String, _ v: [String: JSONValue]) -> Asks.Question { .init(.object(v.merging(["id": .string(id)]) { $1 }))! }
        let all = [
            q("1", ["kind": "run", "by": "claude", "from": "checkout-service · 修复折扣计算的舍入误差", "machine": "prod-db-02.internal.example.com", "red": true, "always": true,        // l10n: ignore
                    "detail": "cd /srv/checkout-service\npsql -h 127.0.0.1 -U readonly checkout -c \"select count(*), date_trunc('day', created_at) from orders where currency = 'JPY' group by 2 order by 2 desc limit 30\""]),
            q("2", ["kind": "edit", "by": "pi", "from": "~/proj/infra", "machine": "web-01", "what": "/etc/nginx/sites-available/checkout.example.com.conf", "detail": "- client_max_body_size 1m;\n+ client_max_body_size 20m;"]),
            q("3", ["kind": "ask", "title": "新的接口从哪个数据库读？两边的数据差大约五分钟。", "from": "docs-api", "options": ["主库", "只读副本"]]),        // l10n: ignore
            q("4", ["kind": "ask", "title": "Remove 214 branches that are merged?", "from": "docs-api"]),
        ]
        for i in all.indices {
            Asks.shared.show(Array(all[i...]))
            await pause(1.4)
            guard let w = Asks.shared.shownForTests else { log("\(i): nothing shown"); continue }
            // As it is laid out: a sheet has no picture of its own while another app is in front.
            if await picture(w, "ask-\(i)") == nil, let v = w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds), let dir = UserDefaults.standard.string(forKey: "selfTestPictures") {
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/ask-\(i).png"))
            }
            log("\(i): \(Int(w.frame.width)) × \(Int(w.frame.height)) \(Asks.shared.wordsForTests)")
        }
        Asks.shared.show([])
        await pause(0.8)
        log("all gone: \(Asks.shared.shownForTests == nil)")
    }

    /// A program with its own `CarTerm --mcp`, as each Claude Code has.
    @MainActor
    final class Program {
        private final class Replies: @unchecked Sendable {
            private let lock = NSLock(); private var got: [Int: JSONValue] = [:]
            func add(_ v: JSONValue) { if let id = v["id"]?.int { lock.withLock { got[id] = v } } }
            func take(_ id: Int) -> JSONValue? { lock.withLock { got.removeValue(forKey: id) } }
        }
        private let process = Process(), input = Pipe(), output = Pipe(), replies = Replies()
        private var last = 0

        init?(_ client: String, tab: String = "selftest") {
            // This app's own socket, never one inherited from a carTerm that launched it.
            let own = AgentService.shared.environment(tab: tab)
            guard own[AgentWire.socketVariable] != nil else { return nil }
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--mcp"]
            process.environment = ProcessInfo.processInfo.environment.merging(own) { $1 }
            process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let h = output.fileHandleForReading, replies = replies
            Thread {
                var buf = Data()
                while case let d = h.availableData, !d.isEmpty {
                    buf.append(d)
                    while let nl = buf.firstIndex(of: 10) {
                        if let v = JSONValue.parse(String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)) { replies.add(v) }
                        buf = Data(buf[buf.index(after: nl)...])
                    }
                }
            }.start()
            write(["jsonrpc": "2.0", "id": 0, "method": "initialize",
                   "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": .string(client), "version": "2.1.358"]]])
        }

        private func write(_ v: JSONValue) { input.fileHandleForWriting.write(Data((v.line + "\n").utf8)) }

        func ask(_ method: String, _ params: JSONValue, seconds: Double = 30) async -> JSONValue {
            last += 1
            let id = last
            write(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
            for _ in 0..<Int(seconds * 50) { if let r = replies.take(id) { return r }; try? await Task.sleep(for: .milliseconds(20)) }
            return .null
        }

        func call(_ tool: String, _ args: [String: JSONValue]) async -> String {
            let r = await ask("tools/call", ["name": .string(tool), "arguments": .object(args)])
            guard case .array(let a)? = r["result"]?["content"] else { return r == .null ? "NO REPLY" : r.line }
            return a.first?["text"]?.string ?? "?"
        }

        func end() { input.fileHandleForWriting.closeFile(); if process.isRunning { process.terminate() } }
    }
}
#endif
