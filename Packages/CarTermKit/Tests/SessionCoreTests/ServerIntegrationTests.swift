import Foundation
import Testing
@testable import SessionCore

@Suite struct ServerIntegrationBlockTests {
    let body = ServerIntegration.rcSnippet(for: .bash)

    @Test func installAppendsOnceAndIsIdempotent() {
        let rc = "export A=1\nalias ll='ls -l'"
        let once = ServerIntegration.installing(body, into: rc)
        #expect(once == "export A=1\nalias ll='ls -l'\n\n# >>> carTerm >>>\n\(body)\n# <<< carTerm <<<\n")
        #expect(ServerIntegration.installing(body, into: once) == once)
        #expect(ServerIntegration.installedBody(once) == body)
    }

    @Test func installReplacesOldBodyInPlace() {
        let rc = "a\n# >>> carTerm >>>\nold stuff\n# <<< carTerm <<<\nb\n"
        let out = ServerIntegration.installing("new", into: rc)
        #expect(out == "a\n# >>> carTerm >>>\nnew\n# <<< carTerm <<<\nb\n")
    }

    @Test func removeRestoresOriginal() {
        for rc in ["export A=1\n", "export A=1", "", "x\n\n\ny\n"] {
            let installed = ServerIntegration.installing(body, into: rc)
            let removed = ServerIntegration.removing(from: installed)
            let expected = rc.isEmpty ? "" : (rc.hasSuffix("\n") ? rc : rc + "\n")
            #expect(removed == expected, "rc=\(rc.debugDescription)")
            #expect(!ServerIntegration.hasBlock(removed))
        }
        #expect(ServerIntegration.removing(from: "plain\n") == "plain\n")
    }

    @Test func tmuxBlockOptions() {
        let all = ServerIntegration.tmuxBlock()
        #expect(all.contains("set -g set-titles on"))
        #expect(all.contains("osc7"))
        #expect(all.contains("extended-keys on") && all.contains("focus-events on"))
        let minimal = ServerIntegration.tmuxBlock(.init(extendedKeys: false, focusEvents: false))
        #expect(!minimal.contains("extended-keys") && !minimal.contains("focus-events"))
    }
}

/// Runs the generated scripts in real shells and checks the escape sequences they print.
@Suite struct ShellScriptTests {
    func run(_ shell: String, _ args: [String], _ script: String, in dir: URL) throws -> String {
        let file = dir.appendingPathComponent("integration")
        try ServerIntegration.script(for: shell.hasSuffix("zsh") ? .zsh : .bash).write(to: file, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = args + ["-c", "CARTERM_INTEGRATION_TEST=1; . '\(file.path)'; \(script)"]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "LANG": "en_US.UTF-8"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("si-\(UUID().uuidString)")
        let sub = d.appendingPathComponent("a b/中文 %")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        return d
    }

    @Test(arguments: [("/bin/bash", ["--norc", "--noprofile"], "__carterm_prompt; false; __carterm_prompt"),
                      ("/bin/zsh", ["-f"], "__carterm_precmd; __carterm_preexec; false; __carterm_precmd")])
    func emitsOSC7AndOSC133(shell: String, args: [String], calls: String) throws {
        let dir = try tempDir()
        // Logical path, as the shell's $PWD keeps it (/var is a symlink to /private/var).
        let logical = dir.appendingPathComponent("a b/中文 %").path
        let out = try run(shell, args, "cd '\(logical)'; \(calls)", in: dir)
        let encoded = logical.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._~-"))!
        #expect(out.contains("\u{1b}]7;file://localhost\(encoded)\u{1b}\\"), "\(out.debugDescription)")
        #expect(out.contains("\u{1b}]133;A\u{07}"))
        // The first prompt does not report a finished command; the second reports status 1.
        #expect(out.components(separatedBy: "\u{1b}]133;D;").count == 2)
        #expect(out.contains("\u{1b}]133;D;1\u{07}"))
    }

    @Test func sourcingTwiceIsHarmless() throws {
        let dir = try tempDir()
        let out = try run("/bin/bash", ["--norc"], ". '\(dir.path)/integration'; echo \"$PROMPT_COMMAND\"", in: dir)
        #expect(out.components(separatedBy: "__carterm_prompt").count == 2)
    }
}

@Suite struct ShellHistoryTests {
    @Test func bashWithTimestampsAndDuplicates() {
        let h = "ls\n#1700000000\ncd /tmp\nls\n  \ngit status\n"
        #expect(ShellHistory.parse(h) == ["git status", "ls", "cd /tmp"])
    }

    @Test func zshExtendedWithContinuation() {
        let h = ": 1700000000:0;echo a\n: 1700000001:0;for i in 1 2; do\\\necho $i\\\ndone\n: 1700000002:0;echo a\n"
        #expect(ShellHistory.parse(h) == ["echo a", "for i in 1 2; do\necho $i\ndone"])
    }

    @Test func limit() {
        let h = (0..<50).map { "cmd\($0)" }.joined(separator: "\n")
        #expect(ShellHistory.parse(h, limit: 3) == ["cmd49", "cmd48", "cmd47"])
    }
}
