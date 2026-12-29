import Foundation
import SSHControl
import Testing
@testable import SessionCore

/// Programs that servers keep (technical-design.md §23.7).
@Suite struct ServerServiceTests {
    private func run(_ command: String, home: String, marker: String = "x") -> (status: Int32, out: String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "SHELL": "/bin/echo", "LC_CARTERM_SESSION": marker]
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try? p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
    private func home(_ program: String?) throws -> String {
        let h = NSTemporaryDirectory() + "carterm-there-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: h + "/.carterm/bin", withIntermediateDirectories: true)
        try "".write(toFile: h + "/.hushlogin", atomically: true, encoding: .utf8)
        if let program {
            try program.write(toFile: h + "/.carterm/bin/carterm-service", atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h + "/.carterm/bin/carterm-service")
        }
        return h
    }

    /// The tab's command arrives whole, whatever is in it; without the program, or with one that
    /// does not run there, the usual shell comes.
    @Test func shellGoesThroughTheProgramOrWithoutIt() throws {
        let there = try home("#!/bin/sh\n[ \"$1\" = --build ] && exit 0\nprintf '%s|' \"$@\"; echo \"[$LC_CARTERM_SESSION]\"\n")
        let command = "cd '/a b' && echo \"it's $HOME\""
        #expect(run(ServerService.shell(id: "ab-1", again: false), home: there).out == "shell|ab-1|[]\n")
        #expect(run(ServerService.shell(id: "ab-1", again: true, command: command), home: there).out == "shell|ab-1|again|run|\(command)|[]\n")
        for h in [try home(nil), try home("#!/bin/sh\nexit 126\n")] {
            #expect(run(ServerService.shell(id: "ab-1", again: true), home: h).out == "-l\n")
            #expect(run(ServerService.shell(id: "ab-1", again: false, command: command), home: h).out == "-c \(command)\n")
        }
    }

    @Test func putsItThereOnlyWhenItRuns() async throws {
        let h = try home(nil), d = h + "/.carterm/bin/"
        func pack(_ text: String) throws -> URL {
            let u = URL(fileURLWithPath: h + "/p")
            try text.write(to: u, atomically: true, encoding: .utf8)
            _ = run("gzip -f \"$HOME/p\"", home: h)
            return URL(fileURLWithPath: h + "/p.gz")
        }
        func install(_ u: URL) async -> SSHRunResult {
            await ProcessSSHRunner(environment: ["HOME": h, "PATH": "/usr/bin:/bin"], input: u)
                .run(Invocation("/bin/sh", ["-c", ServerService.install(build: "b1", version: "1.2")]))
        }
        #expect(try await install(pack("#!/bin/sh\necho other\n")).status == 1)
        #expect(!FileManager.default.fileExists(atPath: d + "carterm-service"))
        #expect(try await install(pack("#!/bin/sh\n[ \"$1\" = --build ] && echo b1\n[ \"$1\" = update ] && exit 0\nexit 0\n")).status == 0)
        #expect(try String(contentsOfFile: d + "version", encoding: .utf8) == "1.2\n")
        let f = try #require(ServerService.parse(run(ServerService.probe, home: h).out))
        #expect(f.build == "b1" && f.version == "1.2" && f.shell == "/bin/echo")
    }

    @Test func plans() throws {
        let list = #"[{"id":"a","title":"","program":"vim","directory":"/","started":3,"shown":true,"ended":false}]"#
        var f = try #require(ServerService.parse("system Linux\nmachine x86_64\nshell /bin/bash\nbuild b1\nversion 0.16.0\nends b true\nterminals \(list)\n"))
        #expect(f.endsAll && f.terminals.first?.program == "vim")
        #expect(ServerService.plan(f, build: "b1", version: "0.16.0") == .ready)
        #expect(ServerService.plan(f, build: "b2", version: "0.16.0") == .install("carterm-service-x86_64"))
        // A newer carTerm of another Mac put it there.
        f.version = "0.16.10"
        #expect(ServerService.plan(f, build: "b2", version: "0.16.9") == .ready)
        (f.build, f.version, f.machine) = ("", "", "aarch64")
        #expect(ServerService.plan(f, build: "b2", version: "0.16.9") == .install("carterm-service-aarch64"))
        f.machine = "riscv64"
        guard case .unsupported = ServerService.plan(f, build: "b", version: "1") else { Issue.record("riscv64"); return }
        f.system = "Darwin"
        guard case .unsupported = ServerService.plan(f, build: "b", version: "1") else { Issue.record("Darwin"); return }
        #expect(ServerService.parse("") == nil)
    }

    @Test func whichTabs() throws {
        var s = HostSettings()
        let t = try SSHTarget("web")
        #expect(!TerminalLaunch.isKept(t, s))
        s.keepsRunning = true
        #expect(TerminalLaunch.isKept(t, s))
        s.remoteCommand = "tmux new -A -s main"
        #expect(TerminalLaunch.isKept(t, s))
        s.remoteCommand = "tmux -CC new -A -s main"
        #expect(!TerminalLaunch.isKept(t, s))
        s.remoteCommand = nil
        let l = TerminalLaunch(target: t, controlPath: "/tmp/x", settings: s, sessionMarker: "m-1")
        #expect(l.command.contains("shell") && l.command.contains("RemoteCommand=none"))
        s.keepsRunning = false
        #expect(!TerminalLaunch(target: t, controlPath: "/tmp/x", settings: s, sessionMarker: "m-1").command.contains("carterm-service"))
    }
}
