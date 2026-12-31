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
        #expect(out.contains("\u{1b}]133;A;carterm=\(shell.hasSuffix("zsh") ? "click" : "keys")\u{07}"))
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

/// What a click on the command line does (§13 点击移动光标), in a zsh on a terminal of its
/// own: the script for servers, and the one local tabs get.
@Suite struct ClickedCommandLineTests {
    @Test(arguments: [true, false]) func movesByCharacters(server: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("click-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("integration"), out = dir.appendingPathComponent("out")
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        try (server ? ServerIntegration.script(for: .zsh)
             : String(contentsOf: root.appendingPathComponent("App/Resources/ghostty/shell-integration/zsh/carterm-integration"), encoding: .utf8))
            .write(to: file, atomically: true, encoding: .utf8)
        let line = ">>out print -r -- abc 你好 def"
        let typed = [
            "PS1='> '; . \(file.path)\r",
            line + "\u{1B}[7502;0;3;0~X\r",
            line + "\u{1B}[7502;0;6;0~X\r",
            // Beyond the end; above the first line, which is not meant for the command.
            line + "\u{1B}[7502;0;6;0~\u{1B}[7502;1;99;0~X\r",
            line + "\u{1B}[7502;0;40;2~X\r",
            // The first of two lines (⌃V makes the line end a part of the command).
            ">>out print one\u{16}\n>>out print two\u{1B}[7502;0;19;1~X\r",
        ]
        try Data(typed.joined(separator: "\0").utf8).write(to: dir.appendingPathComponent("typed"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.currentDirectoryURL = dir
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "LANG": "en_US.UTF-8", "TERM": "xterm-256color"]
        p.arguments = ["-f", "-c", """
        zmodload zsh/zpty; : > out
        zpty -b z /bin/zsh -f -i
        for keys in "${(@0)$(< typed)}"; do
          zpty -wn z "$keys"
          # Until the next prompt is there: before that the terminal itself takes some keys.
          shown=
          repeat 200; do
            while zpty -rt z part; do shown+=$part; done
            [[ $shown == *'133;B'* ]] && break
            sleep 0.02
          done
        done
        """]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let printed = try String(contentsOf: out, encoding: .utf8)
        #expect(printed == """
        abc 你好 Xdef
        abc X你好 def
        abc 你好 defX
        abc 你好 defX
        Xone
        two

        """)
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

    @Test func powerShell() {
        let h = "Get-ChildItem C:\\Windows\r\nif ($x) {`\r\n  git status`\r\n}\r\n#123\r\necho 你好\r\nGet-ChildItem C:\\Windows\r\n"  // l10n: ignore
        #expect(ShellHistory.parsePowerShell(h) == ["Get-ChildItem C:\\Windows", "echo 你好", "#123", "if ($x) {\n  git status\n}"])  // l10n: ignore
    }
}
