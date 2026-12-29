import Foundation
import Testing
@testable import TerminalEngine

/// Light/dark reports carTerm's own changes cause do not reach a shell at its prompt
/// (technical-design.md §4.10).
@Suite struct SchemeReportTests {
    @Test func stripsOrSetsOnlyTheReports() {
        let light = "\u{1B}[?997;2n", dark = "\u{1B}[?997;1n"
        #expect(SchemeReport.strip(Data((light + light).utf8)).isEmpty)
        #expect(SchemeReport.strip(Data(("a" + dark + "b" + light + "\u{1B}[?996n").utf8)) == Data("ab\u{1B}[?996n".utf8))
        #expect(SchemeReport.contains(Data(("x" + light).utf8)))
        #expect(!SchemeReport.contains(Data("\u{1B}[?997;3n 997;2n".utf8)))
        #expect(SchemeReport.setting(Data((light + "x" + light).utf8), dark: true) == Data((dark + "x" + dark).utf8))
        #expect(SchemeReport.setting(Data((dark + light).utf8), dark: false) == Data((light + light).utf8))
    }

    final class Sent: @unchecked Sendable {
        let lock = NSLock()
        var data = Data()
    }

    /// libghostty's report (always "light") through the bridge of a dark terminal, with or
    /// without a config change by carTerm just before.
    func deliver(_ argv: [String], changing: Bool) async throws -> (atPrompt: Bool, reached: String) {
        let out = Sent()
        guard let pty = HostPTY.spawn(argv: argv, environment: ["PATH": "/usr/bin:/bin", "PS1": "$ "], cwd: "/tmp", cols: 80, rows: 24) else {
            return (false, "spawn failed")
        }
        pty.start(output: { b in out.lock.withLock { out.data.append(contentsOf: b) } }, exit: { _, _ in })
        defer { pty.terminate() }
        let bridge = HostIOBridge()
        bridge.attach(program: pty)
        bridge.setScheme(dark: true)
        try await Task.sleep(for: .milliseconds(500))
        let atPrompt = pty.atShellPrompt
        if changing { bridge.schemeChanging(dark: true) }
        Array("\u{1B}[?997;2n".utf8).withUnsafeBytes { bridge.received($0) }
        try await Task.sleep(for: .milliseconds(500))
        let text = out.lock.withLock { String(decoding: out.data, as: UTF8.self) }
        return (atPrompt, text)
    }

    @Test func aShellAtItsPromptDoesNotGetThem() async throws {
        let shell = try await deliver(["/bin/sh", "-i"], changing: true)
        #expect(shell.atPrompt)
        #expect(!shell.reached.contains("997"), "\(shell.reached.debugDescription)")
        // `cat -uv` shows what it receives (^[ for ESC).
        let program = try await deliver(["/bin/sh", "-c", "stty -echo -icanon; cat -uv"], changing: true)
        #expect(!program.atPrompt)
        #expect(program.reached.contains("^[[?997;1n") && !program.reached.contains("997;2n"), "\(program.reached.debugDescription)")
        // Not caused by carTerm (a program's own question): through, saying dark.
        let asked = try await deliver(["/bin/sh", "-i"], changing: false)
        #expect(asked.reached.contains("997;1n") && !asked.reached.contains("997;2n"), "\(asked.reached.debugDescription)")
    }

    @Test func aTmuxPaneDoesNotGetThem() {
        // No pty: the pane's theme notices are tmux's own; an answer still goes through.
        let bridge = HostIOBridge()
        let got = Sent()
        bridge.sink = { d in got.lock.withLock { got.data.append(d) } }
        bridge.setScheme(dark: false)
        Array("\u{1B}[?997;1n".utf8).withUnsafeBytes { bridge.received($0) }
        bridge.schemeChanging(dark: false)
        Array("\u{1B}[?997;1nk".utf8).withUnsafeBytes { bridge.received($0) }
        #expect(got.lock.withLock { got.data } == Data("\u{1B}[?997;2nk".utf8))
    }
}
