import Foundation
import Testing
@testable import SessionCore

@Suite struct AgentRegistrationTests {
    let exe = "/Applications/CarTerm.app/Contents/MacOS/CarTerm"

    @Test func claudeAddIsUserScoped() {
        #expect(AgentRegistration.shellLine("claude", AgentRegistration.claudeAdd(executable: exe))
            == "claude mcp add -s user carterm -- /Applications/CarTerm.app/Contents/MacOS/CarTerm --mcp")
        #expect(AgentRegistration.shellLine("claude", AgentRegistration.claudeRemove) == "claude mcp remove carterm -s user")
    }

    @Test func shellQuotingOfPathsWithSpacesAndQuotes() {
        #expect(AgentRegistration.shellQuote("/Users/a/My Apps/CarTerm") == "'/Users/a/My Apps/CarTerm'")
        #expect(AgentRegistration.shellQuote("it's") == "'it'\\''s'")
        #expect(AgentRegistration.shellQuote("") == "''")
        #expect(AgentRegistration.shellQuote("--mcp") == "--mcp")
    }

    @Test func parsesUserScopedRegistration() {
        let out = """
            carterm:
              Scope: User config (available in all your projects)
              Status: ✔ Connected
              Type: stdio
              Command: /Applications/CarTerm.app/Contents/MacOS/CarTerm
              Args: --mcp
              Environment:

            To remove this server, run: claude mcp remove carterm -s user
            """
        #expect(AgentRegistration.parseClaudeGet(status: 0, output: out)
            == .added(userScope: true, command: AgentRegistration.expectedCommand(executable: exe)))
    }

    @Test func parsesLocalScopedRegistration() {
        let out = """
            carterm:
              Scope: Local config (private to you in this project)
              Command: /tmp/Debug/CarTerm.app/Contents/MacOS/CarTerm
              Args: --mcp
            """
        #expect(AgentRegistration.parseClaudeGet(status: 0, output: out)
            == .added(userScope: false, command: "/tmp/Debug/CarTerm.app/Contents/MacOS/CarTerm --mcp"))
    }

    @Test func parsesMissingRegistration() {
        let out = #"No MCP server named "carterm". Configured servers: claude.ai Claude Docs"#
        #expect(AgentRegistration.parseClaudeGet(status: 1, output: out) == .notAdded)
        #expect(AgentRegistration.parseClaudeGet(status: 0, output: out) == .notAdded)
    }

    @Test func unrecognisedOutputIsReported() {
        #expect(AgentRegistration.parseClaudeGet(status: 0, output: "something new\n") == .unknown("something new"))
    }

    @Test func codexSnippetForwardsBothVariables() {
        let s = AgentRegistration.codexSnippet(executable: #"/Users/a/x "y"\CarTerm"#)
        #expect(s == """
            [mcp_servers.carterm]
            command = "/Users/a/x \\"y\\"\\\\CarTerm"
            args = ["--mcp"]
            env_vars = ["CARTERM_AGENT_SOCKET", "CARTERM_AGENT_TOKEN"]
            """)
    }

    @Test func geminiSnippetIsValidJSONWithExpandedVariables() throws {
        let s = AgentRegistration.geminiSnippet(executable: #"/Users/a/My "Apps"/CarTerm"#)
        let obj = try #require(try JSONSerialization.jsonObject(with: Data("{\(s)}".utf8)) as? [String: Any])
        let entry = try #require((obj["mcpServers"] as? [String: Any])?["carterm"] as? [String: Any])
        #expect(entry["command"] as? String == #"/Users/a/My "Apps"/CarTerm"#)
        #expect(entry["args"] as? [String] == ["--mcp"])
        #expect(entry["env"] as? [String: String] == [
            "CARTERM_AGENT_SOCKET": "$CARTERM_AGENT_SOCKET", "CARTERM_AGENT_TOKEN": "$CARTERM_AGENT_TOKEN",
        ])
    }

    @Test func timedProcessUsesGivenEnvironmentAndDirectory() async {
        let r = await TimedProcess.run("/bin/sh", ["-c", "printf '%s|%s' \"$CT_PROBE\" \"$(pwd -P)\""], timeout: 10,
                                       environment: ["CT_PROBE": "ok"], currentDirectory: "/private/tmp")
        #expect(r.status == 0)
        #expect(r.stdout == "ok|/private/tmp")
    }
}
