import Foundation
import SSHControl
import Testing
import TestSupport
@testable import SessionCore

/// Programs that servers keep (technical-design.md §23.7).
@Suite struct ServerServiceTests {
    private func run(_ command: ServerService.Said, home: String) -> (status: Int32, out: String) { run(command.line, home: home) }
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
        let h = testFolder.path + "/carterm-there-\(UUID().uuidString)"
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
        #expect(run(ServerService.shell(id: "ab-1", again: true, to: "box", command: "ls"), home: there).out == "shell|ab-1|again|to|box|run|ls|[]\n")
        for h in [try home(nil), try home("#!/bin/sh\nexit 126\n")] {
            #expect(run(ServerService.shell(id: "ab-1", again: true), home: h).out == "-l\n")
            #expect(run(ServerService.shell(id: "ab-1", again: false, command: command), home: h).out == "-c \(command)\n")
            // Never a shell of the wrong machine.
            #expect(run(ServerService.shell(id: "ab-1", again: false, to: "box"), home: h) == (255, "carterm-service: not here\n"))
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

    /// Packed as `ServerPrograms` does; in place of the one before.
    @Test func putsThePageThere() async throws {
        let h = try home(nil), at = h + "/.carterm/page/"
        for version in ["1", "2"] {
            _ = run("mkdir -p \"$HOME/in/web\" && echo \(version) > \"$HOME/in/web/index.html\" && tar -czf \"$HOME/p.gz\" -C \"$HOME/in\" web", home: h)
            let r = await ProcessSSHRunner(environment: ["HOME": h, "PATH": "/usr/bin:/bin"], input: URL(fileURLWithPath: h + "/p.gz"))
                .run(Invocation("/bin/sh", ["-c", ServerService.putPage(version: "v" + version)]))
            #expect(r.status == 0 && (try? String(contentsOfFile: at + "web/index.html", encoding: .utf8)) == version + "\n")
            #expect(ServerService.parse(run(ServerService.probe, home: h).out)?.page == "v" + version)
        }
    }

    @Test func plans() throws {
        let list = #"[{"id":"a","title":"","program":"vim","directory":"/","started":3,"shown":true,"ended":false}]"#
        var f = try #require(ServerService.parse("system Linux\nmachine x86_64\nshell /bin/bash\nbuild b1\nversion 0.16.0\nends b true\nterminals \(list)\n"))
        #expect(f.endsAll && f.terminals.first?.program == "vim")
        #expect(ServerService.plan(f, build: "b1", version: "0.16.0") == .ready)
        #expect(ServerService.plan(f, build: "b2", version: "0.16.0") == .install("x86_64"))
        // A newer carTerm of another Mac put it there.
        f.version = "0.16.10"
        #expect(ServerService.plan(f, build: "b2", version: "0.16.9") == .ready)
        (f.build, f.version, f.machine) = ("", "", "aarch64")
        #expect(ServerService.plan(f, build: "b2", version: "0.16.9") == .install("aarch64"))
        f.machine = "riscv64"
        guard case .unsupported = ServerService.plan(f, build: "b", version: "1") else { Issue.record("riscv64"); return }
        f.system = "Darwin"
        guard case .unsupported = ServerService.plan(f, build: "b", version: "1") else { Issue.record("Darwin"); return }
        #expect(ServerService.parse("") == nil)
    }

    @Test func parseTerminalsIsLenientAndReadsExtendedFields() throws {
        let json = """
        [
          {"id":"t1","title":"build","program":"make","directory":"/src","started":100,"shown":true,"ended":false,"host":"gpu","state":"blocked","words":"permission","detail":"Allow rm?","progress":40,"waitingSince":1234,"named":true,"readOnly":true,"hangs":"kept","times":3},
          {"bad":123},
          {"id":"t2","started":200}
        ]
        """
        let parsed = try #require(ServerService.parseTerminals(json))
        #expect(parsed.count == 2)
        #expect(parsed[0].id == "t1" && parsed[0].state == "blocked" && parsed[0].words == "permission")
        #expect(parsed[0].detail == "Allow rm?" && parsed[0].progress == 40 && parsed[0].waitingSince == 1234)
        #expect(parsed[0].named == true && parsed[0].readOnly == true && parsed[0].hangs == "kept" && parsed[0].times == 3)
        #expect(parsed[1].id == "t2" && parsed[1].title == "" && parsed[1].shown == false)
        #expect(ServerService.watch.words == ["watch"])
        #expect(ServerService.rename("t1", to: "my tab").words == ["rename", "t1", "my tab"])
        #expect(ServerService.seen("t1").words == ["seen", "t1"])
        #expect(ServerService.loosen("t1").words == ["loosen", "t1"])
    }

    @Test func whichTabs() throws {
        var s = HostSettings()
        let t = try SSHTarget("web")
        func runs(kept: Bool) -> String { TerminalLaunch(target: t, controlPath: "/tmp/x", settings: s, sessionMarker: "m-1", kept: kept).command }
        #expect(runs(kept: true).contains("carterm-service") && runs(kept: true).contains("RemoteCommand=none"))
        #expect(!runs(kept: false).contains("carterm-service"))
        s.remoteCommand = "tmux new -A -s main"
        #expect(runs(kept: true).contains("carterm-service"))
        s.remoteCommand = "tmux -CC new -A -s main"
        #expect(!runs(kept: true).contains("carterm-service"))
    }

    /// Kept by another machine: this Mac logs in to both, unless it has done so.
    @Test func throughAnotherMachine() throws {
        let hub = try SSHTarget("nas"), t = try SSHTarget("web", options: ["-o", "Port=2222"])
        func runs(_ loggedIn: Bool) -> [Substring] {
            TerminalLaunch(target: t, controlPath: "/tmp/x", settings: HostSettings(), exitStatusFile: "/tmp/s", sessionMarker: "m-1", by: hub, loggedIn: loggedIn).command.split(separator: ";")
        }
        let both = runs(false)
        #expect(both[0].contains("Port=2222 -- web true") && both[0].contains("ConnectTimeout=5") && !both[0].contains("carterm-service"))
        #expect(both[1].contains("-- nas ") && both[1].contains("carterm-service") && !both[1].contains("Port=2222"))
        #expect(runs(true)[0].contains("-- nas "))
        // The machine's own program holds its terminals: the keeper comes to the terminal
        // through it, under the same id, and without it logs in as ever.
        var held = HostSettings()
        held.keepsPrograms = true
        let through = TerminalLaunch(target: t, controlPath: "/tmp/x", settings: held, sessionMarker: "m-1", again: true, by: hub, there: "web", loggedIn: true).command
        #expect(through.contains("-- nas ") && through.contains("shell m-1 again to web run "))
        #expect(through.components(separatedBy: "shell m-1 again").count == 3 && through.contains("exec \"${SHELL:-/bin/sh}\" -l"))
        let plain = TerminalLaunch(target: t, controlPath: "/tmp/x", settings: HostSettings(), sessionMarker: "m-1", again: true, by: hub, there: "web", loggedIn: true).command
        #expect(plain.components(separatedBy: "shell m-1 again").count == 2 && !plain.contains(" run "))
        // Attaching to an existing remote tab skips blocking pre-login to X (§25.5).
        let fastAttach = TerminalLaunch(target: t, controlPath: "/tmp/x", settings: HostSettings(), exitStatusFile: "/tmp/s", sessionMarker: "m-1", again: true, by: hub, there: "web", loggedIn: false).command.split(separator: ";")
        #expect(fastAttach[0].contains("-- nas ") && !fastAttach[0].contains("Port=2222 -- web true"))
    }
}
