import Foundation
import Testing
@testable import SSHControl
@testable import SessionCore

/// Jobs that outlive the connection, and the line about a machine (technical-design.md §14.9),
/// run on this Mac: as on a Mac server, and with a stand-in for `setsid` as on Linux.
@Suite struct AgentJobsTests {
    /// A home of its own; `setsid`: whether the machine has it.
    private func home(setsid: Bool) throws -> URL {
        let h = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-jobs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: h.appendingPathComponent("bin"), withIntermediateDirectories: true)
        // The login shell's profile sets the PATH anew.
        try "export PATH=\"$HOME/bin:/usr/bin:/bin\"\n".write(to: h.appendingPathComponent(".bash_profile"), atomically: true, encoding: .utf8)
        if setsid {
            let f = h.appendingPathComponent("bin/setsid")
            try "#!/usr/bin/perl\nuse POSIX; POSIX::setsid(); exec @ARGV;\n".write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        }
        return h
    }

    private func run(_ script: String, _ home: URL, timeout: TimeInterval = 30) async -> TimedProcess.Result {
        await TimedProcess.run("/bin/sh", ["-c", AgentFiles.remoteCommand(script, cwd: nil)], timeout: timeout,
                               environment: ["HOME": home.path, "PATH": "\(home.path)/bin:/usr/bin:/bin"], holdInput: true)
    }

    private func report(_ name: String, _ command: String?, cwd: String? = nil, wait: Int = 20, _ home: URL, timeout: TimeInterval = 30) async throws -> AgentJobs.Report {
        let r = await run(AgentJobs.script(name, command: command, cwd: cwd, wait: wait), home, timeout: timeout)
        return try #require(AgentJobs.parse(r.stdout), "\(r)")
    }

    @Test func names() {
        for good in ["train-1", "a", "build_2.x", String(repeating: "a", count: 64)] { #expect(AgentJobs.isName(good), "\(good)") }
        for bad in ["", ".", "..", "-n", "a/b", "a b", "a;b", "$x", "任务", String(repeating: "a", count: 65)] { #expect(!AgentJobs.isName(bad), "\(bad)") }
    }

    @Test(arguments: [true, false]) func aJobRunsOnceAndKeepsItsResult(setsid: Bool) async throws {
        let h = try home(setsid: setsid)
        defer { try? FileManager.default.removeItem(at: h) }
        let work = "echo \"it's $PWD\"; echo err >&2; echo x >> ~/count; exit 3\n"
        let r = try await report("one", work, cwd: "~/bin", h)
        #expect(r.state == .ended(3) && r.new)
        #expect(r.output.contains("it's ") && r.output.contains("/bin\nerr\n"), "\(r.output)")
        // The same call again: its result, not a second run.
        let again = try await report("one", work, cwd: "~/bin", h)
        #expect(again.state == .ended(3) && !again.new && again.output == r.output)
        #expect(try String(contentsOf: h.appendingPathComponent("count"), encoding: .utf8) == "x\n")
        #expect(AgentJobs.text(again, name: "one", host: "pc").contains("It was started earlier"))
        // Another command under that name starts nothing.
        let other = try await report("one", "touch ~/never", h)
        #expect(other.state == .other(command: "cd -- ~/'bin' || exit; " + work.trimmingCharacters(in: .newlines)), "\(other.state)")
        #expect(!FileManager.default.fileExists(atPath: h.appendingPathComponent("never").path))
        // Without a command: only waits.
        #expect(try await report("one", nil, h).state == .ended(3))
        #expect(try await report("two", nil, h).state == .none)
        // Nothing runs where the directory is missing.
        let lost = try await report("lost", "touch ~/never; touch ~/never2", cwd: "~/no such", h)
        #expect(lost.state != .ended(0) && !FileManager.default.fileExists(atPath: h.appendingPathComponent("never2").path))
    }

    @Test(arguments: [true, false]) func aJobGoesOnWithoutItsCaller(setsid: Bool) async throws {
        let h = try home(setsid: setsid)
        defer { try? FileManager.default.removeItem(at: h) }
        // The connection closes while the call waits: that wait ends, the job does not.
        let cut = await run(AgentJobs.script("long", command: "echo begun; sleep 5; echo finished", cwd: nil, wait: 60), h, timeout: 2)
        #expect(cut.timedOut && AgentJobs.parse(cut.stdout) == nil)
        let still = try await report("long", nil, wait: 0, h)
        #expect(still.state == .running && still.output == "begun\n" && still.pid > 1, "\(still)")
        #expect(AgentJobs.text(still, name: "long", host: "pc").contains("still running"))
        let done = try await report("long", "echo begun; sleep 5; echo finished", h)
        #expect(done.state == .ended(0) && !done.new && done.output == "begun\nfinished\n", "\(done)")
        #expect((5...8).contains(done.seconds), "\(done.seconds)")
    }

    @Test(arguments: [true, false]) func stoppingReachesAllOfAJob(setsid: Bool) async throws {
        let h = try home(setsid: setsid)
        defer { try? FileManager.default.removeItem(at: h) }
        let first = try await report("busy", "(trap '' TERM; while :; do date >> ~/ticks; sleep 0.2; done) & sleep 60; touch ~/later", wait: 1, h)
        #expect(first.state == .running)
        let r = await run(AgentJobs.stopScript("busy"), h)
        #expect(r.status == 0 && r.stderr.isEmpty, "\(r)")
        let ticks = try Data(contentsOf: h.appendingPathComponent("ticks")).count
        #expect(try await report("busy", nil, h).state == .stopped)
        #expect(try Data(contentsOf: h.appendingPathComponent("ticks")).count == ticks)
        #expect(!FileManager.default.fileExists(atPath: h.appendingPathComponent("later").path))
        // Killed from outside: said as it is.
        let k = try await report("killed", "sleep 60", wait: 0, h)
        kill(-pid_t(k.pid), SIGKILL)
        #expect(try await report("killed", nil, h).state == .gone)
    }

    @Test func twoCallsStartOneJobAndLongOutputIsCut() async throws {
        let h = try home(setsid: true)
        defer { try? FileManager.default.removeItem(at: h) }
        let work = "echo x >> ~/count; seq 1 40000; sleep 1"
        async let a = report("both", work, h)
        async let b = report("both", work, h)
        let r = try await [a, b]
        #expect(r.allSatisfy { $0.state == .ended(0) } && r.filter(\.new).count == 1, "\(r.map(\.state))")
        #expect(try String(contentsOf: h.appendingPathComponent("count"), encoding: .utf8) == "x\n")
        #expect(r[0].output.hasPrefix("1\n2\n") && r[0].output.hasSuffix("\n40000\n") && r[0].output.contains("bytes omitted") && r[0].output.utf8.count < 66_000)
        // Old results make room when a new job starts.
        let old = h.appendingPathComponent(".cache/carterm/jobs/both")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-40 * 86_400)], ofItemAtPath: old.appendingPathComponent("status").path)
        #expect(try await report("next", "true", h).state == .ended(0))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: h.appendingPathComponent(".cache/carterm/jobs/next").path))
    }

    @Test func aLoginGreetingIsSkipped() {
        #expect(AgentJobs.parse("Welcome!\n@carterm-job 0 1 42 7 3\n/h/.cache/carterm/jobs/a\nok\n")
            == .init(state: .ended(0), new: true, pid: 42, seconds: 7, folder: "/h/.cache/carterm/jobs/a", output: "ok\n"))
        #expect(AgentJobs.parse("nothing of it") == nil && AgentJobs.parse("@carterm-job what 1 2 3 4\nx") == nil)
    }
}

@Suite struct HostFactsTests {
    @Test func aLineForLinuxAndForAContainer() {
        let l = HostFacts.line(host: "gpu", """
            motd = hello
            os=Ubuntu 24.04.1 LTS
            wsl=1
            cpus=32
            mem=65771520
            memfree=41943040
            memlimit=9223372036854771712
            arch=x86_64
            user=ada
            home=/home/ada
            disk=1055762868 220200960
            nvidia=/usr/lib/wsl/lib/nvidia-smi
            gpu=NVIDIA GeForce RTX 4090, 24564, 1210
            gpu=NVIDIA GeForce RTX 4090, 24564, 1210
            has=git
            has=tmux
            no=docker
            conda=/home/ada/miniconda3/bin/conda
            """)
        #expect(l == "(Your first command on gpu. The machine: Ubuntu 24.04.1 LTS in WSL, x86_64; 32 CPUs; 63 GB memory, 40 GB free; "
            + "GPU 2× NVIDIA GeForce RTX 4090 24 GB, 1.2 GB used; 210 GB of 1.0 TB free in /home/ada; user ada. On the PATH: git tmux. Not there: docker. "
            + "conda is /home/ada/miniconda3/bin/conda. nvidia-smi is /usr/lib/wsl/lib/nvidia-smi.)", "\(l ?? "nil")")
        #expect(HostFacts.line(host: "box", "os=Debian\nmem=65771520\nmemlimit=4294967296")?.contains("4.0 GB memory (a container's limit)") == true)
        #expect(HostFacts.line(host: "x", "sh: syntax error") == nil)
        #expect(HostFacts.line(host: "pc", "os=Windows (build 26300), commands run in Git's bash\narch=x86_64\nhome=/c/Users/me\nhas=git")?
            .hasPrefix("(Your first command on pc. The machine: Windows (build 26300), commands run in Git's bash, x86_64.") == true)
    }

    @Test func theScriptRunsHere() async throws {
        for shell in ["/bin/sh", "/bin/dash", "/bin/bash"] {
            let r = await TimedProcess.run(shell, ["-c", HostFacts.script], timeout: 10)
            let l = try #require(HostFacts.line(host: "mac", r.stdout))
            #expect(r.status == 0 && r.stderr.isEmpty, "\(r)")
            #expect(l.contains("macOS ") && l.contains("arm64") && l.contains(" CPUs; ") && l.contains("free in /Users") && l.contains(" git"), "\(l)")
        }
    }
}
