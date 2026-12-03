import Foundation
import Testing
@testable import SessionCore
import SSHControl

/// Login shells other than sh (§5.1) and busybox (§7.1), against the throwaway server of
/// `Scripts/dev/sftp-test-server.sh` (its demo user's shell is fish; grep is busybox's).
/// Runs only with CARTERM_E2E_SSH=<the ssh_config it wrote>; otherwise passes at once.
@Suite struct LoginShellE2ETests {
    let cfg = ProcessInfo.processInfo.environment["CARTERM_E2E_SSH"]

    func ssh(_ host: String, _ command: String, tty: Bool = false, input: String = "", env: [String: String] = [:]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-F", cfg!, "-o", "BatchMode=yes"] + (env.isEmpty ? [] : ["-o", "SendEnv=LC_CARTERM_SESSION"]) + [tty ? "-tt" : "-T", host, command]
        var e = ProcessInfo.processInfo.environment; env.forEach { e[$0] = $1 }; p.environment = e
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o; p.standardError = o
        try p.run()
        i.fileHandleForWriting.write(Data(input.utf8)); try? i.fileHandleForWriting.close()
        p.waitUntilExit()
        return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @Test func fishUser() async throws {
        guard cfg != nil else { return }
        // Quoting read back by fish; the old quoting for comparison.
        for s in ["it's", #"a\b"#, #"a\\b"#, #"\'"#, #"${SHELL:-/bin/sh} -l"#, "two\nlines"] {
            let now = try ssh("sftptest-demo", "printf '%s' " + SSHCommandLine.portableQuote(s))
            let before = try ssh("sftptest-demo", "printf '%s' " + SSHCommandLine.shellQuote(s))
            print("E2E quote \(s.debugDescription): now \(now == s ? "same" : "CHANGED " + now.debugDescription); before \(before == s ? "same" : "changed to " + before.debugDescription)")
            #expect(now == s)
        }
        // A tab opened in a directory.
        let start = try ssh("sftptest-demo", ShellStart.command(in: "/tmp", container: false), input: "pwd; echo $SHELL; exit\n")
        print("E2E start dir now: \(start.trimmingCharacters(in: .whitespacesAndNewlines).debugDescription)")
        let old = try ssh("sftptest-demo", #"cd -- '/tmp' || printf '%s\n' 'x' >&2; exec "${SHELL:-/bin/sh}" -l"#, input: "pwd; exit\n")
        print("E2E start dir before: \(old.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160).debugDescription)")
        #expect(start.contains("/tmp") && start.contains("fish"))
        // tmux's shell after it.
        let after = try ssh("sftptest-demo", "true; " + TmuxLaunch.shellAfter, input: "echo after-$SHELL; exit\n")
        #expect(after.contains("after-/usr/bin/fish"), "\(after)")
        // An editor tab ($VISUAL is cat in the user's fish config).
        let ed = try ssh("sftptest-demo", RemoteEditor.command(for: "/tmp/hello.txt"), tty: true)
        print("E2E editor now: \(ed.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200).debugDescription)")
        #expect(ed.contains("hello from the test server"))
        let edPlain = try ssh("sftptest-demo", RemoteEditor.command(for: "/tmp/hello.txt", conveniences: false), tty: true)
        #expect(edPlain.contains("hello from the test server"), "\(edPlain)")
        // run_command with backslashes.
        // As carTerm runs it: the input held open (closing it is the cancel, §14.5a).
        let r = await TimedProcess.run("/usr/bin/ssh", ["-F", cfg!, "-T", "sftptest-demo", AgentFiles.remoteCommand(#"printf '%s' 'x\\y'"#, cwd: nil)],
                                       timeout: 20, holdInput: true)
        let run = r.stdout
        print("E2E run_command backslashes: \(run.debugDescription)")
        #expect(run.hasSuffix(#"x\\y"#))
    }

    @Test func busyboxProbe() async throws {
        guard cfg != nil else { return }
        let marker = UUID().uuidString
        let held = Process()
        held.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        held.arguments = ["-F", cfg!, "-tt", "-o", "SendEnv=LC_CARTERM_SESSION", "sftptest-root", "cd /tmp && exec sleep 15"]
        var e = ProcessInfo.processInfo.environment; e["LC_CARTERM_SESSION"] = marker; held.environment = e
        held.standardInput = Pipe(); held.standardOutput = FileHandle.nullDevice; held.standardError = FileHandle.nullDevice
        try held.run()
        defer { held.terminate() }
        try await Task.sleep(for: .seconds(2))
        let out = try ssh("sftptest-root", SSHCommandLine.shCommand(DirectoryProbe.script(marker: marker)))
        print("E2E probe on busybox: \(out.debugDescription)")
        #expect(DirectoryProbe.parse(out)?.path == "/tmp")
    }
}
