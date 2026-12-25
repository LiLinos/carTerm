import Foundation
import Testing
@testable import SessionCore

/// Reading tabs and typing into them (technical-design.md §14.7).
@Suite struct AgentTabsTests {
    @Test func namesAreWhatTheUserSees() {
        #expect(AgentTabs.name(host: "本机", title: "me@MacBook-Air:~/Documents/research/perfSim") == "本机 · ~/Documents/research/perfSim")
        #expect(AgentTabs.name(host: "本机", title: "◐ carTerm M0 技术验证") == "本机 · carTerm M0 技术验证")
        #expect(AgentTabs.name(host: "本机", title: "✳ 技术验证") == "本机 · 技术验证")
        #expect(AgentTabs.name(host: "nas", title: "nas") == "nas")
        #expect(AgentTabs.name(host: "nas", title: "") == "nas")
        #expect(AgentTabs.name(host: "nas", title: "a\tb\nc") == "nas · a b c")
        #expect(AgentTabs.name(host: "nas", title: "a\u{202E}b\u{200B}c") == "nas · abc")
        let long = AgentTabs.name(host: "nas", title: "/" + String(repeating: "d/", count: 60) + "end")
        #expect(long.hasSuffix("/end") && long.count < 70)
    }

    @Test func onlyPlainLinesAreTyped() {
        #expect(AgentTabs.problem(text: "") == nil)
        #expect(AgentTabs.problem(text: "python train.py --名称 '测试' 👩‍💻") == nil)
        for bad in ["a\nb", "a\rb", "\u{1B}[A", "\u{3}", "x\u{202E}y", "x\u{200B}y", "a\u{85}b", "x\u{7F}", String(repeating: "x", count: 2001)] {
            #expect(AgentTabs.problem(text: bad) != nil, "\(bad.debugDescription)")
        }
    }

    @Test func theEndOfTheTextIsKept() {
        #expect(AgentTabs.tail("a  \nb\n\n  \n", lines: 10) == "a\nb")
        #expect(AgentTabs.tail("1\n2\n3\n4\n", lines: 2) == "3\n4")
        #expect(AgentTabs.tail("", lines: 5) == "")
        let cut = AgentTabs.tail((1...2000).map { "第 \($0) 行" }.joined(separator: "\n"), lines: 2000, bytes: 1000)
        #expect(cut.hasPrefix("… [") && cut.hasSuffix("第 2000 行") && !cut.contains("\u{FFFD}") && cut.utf8.count < 1100)
    }

    @Test func spans() {
        #expect([-1, 4, 60, 3599, 3600, 86400 * 2].map(AgentTabs.span) == ["0 s", "4 s", "1 min", "59 min", "1 h", "2 d"])
    }

    @Test func onlyClaudeCodeOfTodayAsksByItself() {
        for yes in ["claude-code/2.1.339", "claude-code/2.1.341", "claude-code/2.2.0", "claude-code/3.0.1 (x)"] { #expect(AgentTabs.asksUser(client: yes), "\(yes)") }
        for no in [nil, "", "claude-code/2.1.338", "claude-code/", "claude-code", "codex/9.9.9", "gemini-cli/1.0"] { #expect(!AgentTabs.asksUser(client: no), "\(no ?? "nil")") }
    }

    @Test func whereSSHGoes() {
        func to(_ s: String) -> String? { AgentTabs.sshDestination(s.split(separator: " ").map(String.init)) }
        #expect(to("ssh prod") == "prod")
        #expect(to("/usr/bin/ssh -tt -p 22 -o A=b me@prod uptime") == "prod")
        #expect(to("ssh -p2222 -vvi key prod") == "prod")
        #expect(to("ssh ssh://me@prod:22/") == "prod")
        #expect(to("ssh -- prod") == "prod")
        #expect(to("ssh -V") == nil)
        #expect(to("scp a prod:") == nil)
        #expect(AgentTabs.sshDestination([]) == nil)
    }

    /// The user is asked on every call: the mark Claude Code looks for is on that tool alone.
    @Test func typingIsMarkedForConfirmation() throws {
        let marked = AgentTools.catalog.filter { $0["_meta"]?["anthropic/requiresUserInteraction"]?.bool == true }
        #expect(marked.compactMap { $0["name"]?.string } == ["send_to_tab"])
    }

    /// carTerm learns who asks from `--mcp`, not from what the model wrote in the call.
    @Test func theCallCannotSayWhoAsks() {
        let env = [AgentWire.tabVariable: "T"]
        let forged: JSONValue = ["id": "x", "_client": "claude-code/9", "_own_tab": "other"]
        #expect(MCPStdio.stamped(forged, client: "codex/1", environment: env) == ["id": "x", "_client": "codex/1", "_own_tab": "T"])
        #expect(MCPStdio.stamped(forged, client: nil, environment: [:]) == ["id": "x"])
        // Nor which of several programs it is (§14.5b).
        #expect(MCPStdio.stamped(["id": "x", "_program": "other"], client: nil, program: "me", environment: [:]) == ["id": "x", "_program": "me"])
        let s = MCPServer(version: "1") { _, _ in .init(ok: true, text: "") }
        #expect(s.client == nil)
        _ = s.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"claude-code","version":"2.1.341"}}}"#)
        #expect(s.client == "claude-code/2.1.341")
    }
}
