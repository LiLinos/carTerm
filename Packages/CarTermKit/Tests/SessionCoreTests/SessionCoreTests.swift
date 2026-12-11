import Foundation
import SSHControl
import Testing
@testable import SessionCore

@Suite struct SettingsStoreTests {
    func store() -> SettingsStore {
        let d = InMemoryDefaults()
        return SettingsStore(defaults: d)
    }

    @Test func savedHostsAddEditRenameRemove() {
        let s = store()
        let a = SavedHost(name: "a", hostName: "10.0.0.1", user: "root")
        let b = SavedHost(name: "b", hostName: "10.0.0.2", port: 2222)
        s.saveHost(a)
        s.saveHost(b)
        #expect(s.savedHosts == [a, b])

        var a2 = a
        a2.port = 2200
        s.saveHost(a2)                       // edit in place keeps the position
        #expect(s.savedHosts == [a2, b])

        s.setHostSettings(HostSettings(color: .red), for: "a")
        s.toggleBookmark("/srv", for: "a")
        var renamed = a2
        renamed.name = "web"
        s.saveHost(renamed, replacing: "a")  // rename carries settings and bookmarks
        #expect(s.savedHosts == [renamed, b])
        #expect(s.hostSettings(for: "web").color == .red)
        #expect(s.hostSettings(for: "a") == HostSettings())
        #expect(s.bookmarks(for: "web") == ["/srv"])
        #expect(s.bookmarks(for: "a").isEmpty)

        s.removeHost(named: "web")
        #expect(s.savedHosts == [b])
        #expect(s.hostSettings(for: "web") == HostSettings())
        #expect(s.bookmarks(for: "web").isEmpty)
    }

    @Test func preferencesRoundTrip() {
        let s = store()
        #expect(s.preferences == AppPreferences())
        var p = AppPreferences()
        p.fontFamily = "SF Mono"; p.fontSize = 15; p.themeID = "dracula"; p.optionAsAlt = "left"
        s.preferences = p
        #expect(s.preferences == p)
    }

    @Test func olderStoredPreferencesGetNewDefaults() throws {
        let old = #"{"fontSize":15,"themeID":"dracula","optionAsAlt":"left","closeTabOnCleanExit":false}"#
        let p = try JSONDecoder().decode(AppPreferences.self, from: Data(old.utf8))
        #expect(p.fontSize == 15 && p.themeID == "dracula" && !p.closeTabOnCleanExit)
        #expect(p.copyOnSelect && p.rightClickPaste)
    }

    @Test func hostSettingsPerAlias() {
        let s = store()
        #expect(s.hostSettings(for: "a") == HostSettings())
        s.setHostSettings(HostSettings(remoteCommand: "tmux new -A -s main", remoteLang: "en_AU.UTF-8"), for: "a")
        #expect(s.hostSettings(for: "a").remoteCommand == "tmux new -A -s main")
        #expect(s.hostSettings(for: "b") == HostSettings())
        s.setHostSettings(HostSettings(), for: "a")
        #expect(s.hostSettings(for: "a") == HostSettings())
    }

    @Test func hostColorRoundTripAndOlderSettings() throws {
        let s = store()
        var h = s.hostSettings(for: "prod")
        h.color = .red
        s.setHostSettings(h, for: "prod")
        #expect(s.hostSettings(for: "prod").color == .red)
        #expect(s.hostSettings(for: "other").color == nil)
        // Settings stored before colours existed still decode.
        let old = try JSONDecoder().decode(HostSettings.self, from: Data(#"{"remoteCommand":"tmux"}"#.utf8))
        #expect(old.remoteCommand == "tmux" && old.color == nil)
        #expect(AppPreferences().pasteProtection == "unsafe")
    }

    @Test func quickCommandsRoundTrip() {
        let s = store()
        #expect(s.quickCommands.isEmpty)
        let a = QuickCommand(name: "磁盘", command: "df -h")
        let b = QuickCommand(name: "日志", command: "journalctl -fu nginx", pressReturn: false)
        s.quickCommands = [a, b]
        #expect(s.quickCommands == [a, b])
        s.quickCommands = [b]
        #expect(s.quickCommands.map(\.name) == ["日志"])
    }

    @Test func bookmarksPerHost() {
        let s = store()
        #expect(s.toggleBookmark("/srv", for: "nas"))
        #expect(s.toggleBookmark("/var/log", for: "nas"))
        #expect(s.toggleBookmark("/Users/me", for: SettingsStore.localBookmarksKey))
        #expect(s.bookmarks(for: "nas") == ["/srv", "/var/log"])
        #expect(s.bookmarks(for: "other").isEmpty)
        #expect(!s.toggleBookmark("/srv", for: "nas"))
        #expect(s.bookmarks(for: "nas") == ["/var/log"])
        #expect(s.bookmarks(for: SettingsStore.localBookmarksKey) == ["/Users/me"])
    }
}

@Suite struct TerminalLaunchTests {
    @Test func defaultLaunch() throws {
        let l = TerminalLaunch(target: try SSHTarget("debian_NAS"), controlPath: "/x/%C", settings: HostSettings())
        #expect(l.command.contains("-o SetEnv=LANG=C.UTF-8"))
        #expect(l.command.hasSuffix("-t -- debian_NAS"))
        #expect(l.environment == ["LANG": "C.UTF-8"])
    }

    @Test func tmuxAndNoLang() throws {
        let l = TerminalLaunch(target: try SSHTarget("h"), controlPath: "/x/%C",
                               settings: HostSettings(remoteCommand: "tmux new -A -s main", remoteLang: "  "))
        #expect(!l.command.contains("SetEnv"))
        #expect(l.command.hasSuffix("-- h 'tmux new -A -s main'"))
        #expect(l.environment.isEmpty)
    }
}

@Suite struct ExitStatusTests {
    @Test func wrapperIsSingleShCommand() throws {
        let l = TerminalLaunch(target: try SSHTarget("h"), controlPath: "/x/%C", settings: HostSettings(),
                               exitStatusFile: "/tmp/it's/exit")
        #expect(l.command.hasPrefix("/bin/sh -c '"))
        #expect(!l.command.hasPrefix("exec"))
        #expect(l.exitStatusFile == "/tmp/it's/exit")
    }

    /// Runs the generated wrapper for real (with `true`/`false` standing in for ssh's
    /// status) to check quoting end to end.
    @Test(arguments: [(Int32(0), SessionEnd.clean), (255, .connectionLost), (3, .remoteFailure(3))])
    func wrapperRecordsStatus(status: Int32, end: SessionEnd) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ct \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("exit's").path
        let script = "sh -c 'exit \(status)'; echo $? > \(SSHCommandLine.shellQuote(file))"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try p.run(); p.waitUntilExit()
        #expect(SessionEnd(status: TerminalLaunch.consumeExitStatus(at: file)) == end)
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(SessionEnd(status: TerminalLaunch.consumeExitStatus(at: file)) == .unknown)
    }
}

@MainActor @Suite struct HostRegistryTests {
    struct OKRunner: SSHRunner {
        func run(_ arguments: [String]) async -> SSHRunResult {
            SSHRunResult(status: 0, stdout: "user u\nhostname h.example\nport 2200\n")
        }
    }

    @Test func sharesConnectionPerHostAndCountsTabs() async throws {
        let r = HostRegistry(controlPath: "/x/%C", runner: OKRunner())
        let t = try SSHTarget("h")
        #expect(r.connection(for: t) === r.connection(for: t))
        r.tabOpened(t); r.tabOpened(t)
        #expect(r.tabClosed(t) == 1)
        #expect(r.tabClosed(t) == 0)
        #expect(await r.effectiveConfig(for: t)?.summary == "u@h.example:2200")
    }
}

@Suite struct RemoteEditorTests {
    /// Runs the command with /bin/sh as the remote shell and a fake editor that echoes its
    /// argument, for paths with spaces, quotes and $.
    @Test(arguments: ["/tmp/a b.txt", "/tmp/it's $HOME `x`.txt", "/tmp/中文.md"])
    func passesPathVerbatim(path: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let editor = dir.appendingPathComponent("fake editor").path
        try "#!/bin/sh\nprintf %s \"$1\"\n".write(toFile: editor, atomically: true, encoding: .utf8)
        chmod(editor, 0o755)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", RemoteEditor.command(for: path)]
        p.environment = ["SHELL": "/bin/sh", "EDITOR": editor, "HOME": dir.path, "ENV": "", "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let got = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(got == path)
    }
}

@Suite struct DirectoryProbeTests {
    @Test func markerTravelsWithSendEnv() throws {
        let l = TerminalLaunch(target: try SSHTarget("h"), controlPath: "/x/%C", settings: HostSettings(),
                               sessionMarker: "0a1b2c3d-0000-4000-8000-123456789abc")
        // LANG with SetEnv; the marker from the ssh's own environment with SendEnv (§7.6).
        #expect(l.command.contains("-o SetEnv=LANG=C.UTF-8"))
        #expect(l.command.contains("-o SendEnv=LC_CARTERM_SESSION"))
        #expect(!l.command.contains("LC_CARTERM_SESSION=0a1b"))
        #expect(l.environment["LC_CARTERM_SESSION"] == "0a1b2c3d-0000-4000-8000-123456789abc")
    }

    @Test func scriptIsValidShell() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-n", "-c", DirectoryProbe.script(marker: UUID().uuidString.lowercased())]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    /// On a Mac with no sshd above it there is no terminal to find, and none is marked.
    @Test func aMacWithoutSshdFindsNoTerminal() throws {
        func status(_ tty: String?) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", DirectoryProbe.script(marker: "abc", tty: tty)]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            return p.terminationStatus
        }
        // Running these tests over ssh, the first would mark that session's terminals.
        guard ProcessInfo.processInfo.environment["SSH_CONNECTION"] == nil else { return }
        #expect(try status(nil) == 4)
        #expect(try status("ttys999") == 4)
    }

    @Test func theTerminalMarkIsTakenOutOfTheOutput() {
        func take(_ s: String) -> (name: String, rest: Data)? { Data(s.utf8).withUnsafeBytes { TerminalMark.take($0) } }
        let mark = "\u{1B}]6973;carterm-tty=ttys012\u{07}"
        let alone = take(mark)
        #expect(alone?.name == "ttys012" && alone?.rest.isEmpty == true)
        let amid = take("% ls\r\n" + mark + "a  b\u{1B}[0m")
        #expect(amid?.name == "ttys012" && amid.map { String(decoding: $0.rest, as: UTF8.self) } == "% ls\r\na  b\u{1B}[0m")
        #expect(take("no mark \u{1B}]0;title\u{07}") == nil)
        #expect(take("\u{1B}]6973;carterm-tty=ttys0") == nil)                          // cut off
        #expect(take("\u{1B}]6973;carterm-tty=ttys0'; rm -rf x\u{07}") == nil)         // not a name
        #expect(take("") == nil)
    }
}

@Suite struct MoveAndLocalEditorTests {
    func sh(_ script: String, env: [String: String] = [:]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        p.environment = ["PATH": "/usr/bin:/bin"].merging(env) { $1 }
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        return (p.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    @Test func moveCommandHandlesAwkwardNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mv-\(UUID().uuidString)")
        let a = dir.appendingPathComponent("it's a $file"), b = dir.appendingPathComponent("中文 dest")
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: a)
        let (st, _) = try sh(RemoteEditor.moveCommand(from: a.path, to: b.appendingPathComponent(a.lastPathComponent).path))
        #expect(st == 0)
        #expect(FileManager.default.fileExists(atPath: b.appendingPathComponent("it's a $file").path))
        #expect(!FileManager.default.fileExists(atPath: a.path))
    }

    @Test func localEditorCommandWorksUnderExecL() throws {
        // libghostty runs `bash -c "exec -l <command>"`; emulate that with a fake editor.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("le-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let editor = dir.appendingPathComponent("ed").path
        try "#!/bin/sh\nprintf %s \"$1\"\n".write(toFile: editor, atomically: true, encoding: .utf8)
        chmod(editor, 0o755)
        let cmd = RemoteEditor.localCommand(for: "/tmp/a 'b'.txt")
        #expect(!cmd.hasPrefix("exec"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["--noprofile", "--norc", "-c", "exec -l \(cmd)"]
        p.environment = ["PATH": "/usr/bin:/bin", "SHELL": "/bin/sh", "EDITOR": editor, "HOME": dir.path, "ENV": ""]
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "/tmp/a 'b'.txt")
    }
}
