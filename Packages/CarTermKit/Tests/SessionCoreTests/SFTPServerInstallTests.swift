import Foundation
import Testing
import SFTPKit
@testable import SSHControl
@testable import SessionCore

/// A server without sshd's SFTP subsystem or without `sftp-server` (technical-design.md §6.5).
@Suite struct SFTPServerInstallTests {
    /// `/bin/sh -c SCRIPT` here, as the server would run it.
    func sh(_ script: String) -> ProcessTransport { ProcessTransport(executable: "/bin/sh", arguments: ["-c", script]) }

    @Test func theScriptRunsTheFirstServerItFinds() async throws {
        // This Mac's sftp-server is in the list: the script hands over to it and SFTP works.
        #expect(SSHCommandLine.sftpServerPaths.contains("/usr/libexec/sftp-server"))
        let c = try await SFTPClient.connect(sh(SSHCommandLine.sftpServerScript()))
        #expect(c.serverVersion == 3)
        #expect(try await c.realpath("/") == "/")
        c.close()
        // Found by PATH when not in the list.
        let viaPath = try await SFTPClient.connect(ProcessTransport(executable: "/bin/sh", arguments: [
            "-c", "PATH=/usr/libexec:$PATH; " + SSHCommandLine.sftpServerScript(paths: ["/nonexistent/sftp-server"]),
        ]))
        #expect(viaPath.serverVersion == 3)
        viaPath.close()
    }

    @Test func withoutAServerTheScriptSaysSo() async throws {
        let t = sh("PATH=/nonexistent; " + SSHCommandLine.sftpServerScript(paths: ["/nonexistent/a", "/nonexistent/b c"]))
        await #expect(throws: (any Error).self) { try await SFTPClient.connect(t) }
        #expect(await SFTPChannel.exitStatus(of: t.process) == 127)
        try await Task.sleep(for: .milliseconds(100))
        #expect(t.stderrText.contains(SSHCommandLine.noSFTPServerMarker))
    }

    @Test func theScriptIsOneLineForAnyLoginShell() {
        let script = SSHCommandLine.sftpServerScript()
        #expect(!script.contains("\n") && !script.contains("!"))
        #expect(SSHCommandLine.sftpServerCommand == "exec /bin/sh -c " + SSHCommandLine.shellQuote(script))
        #expect(!SFTPServerInstall.probeScript.contains("\n") && !SFTPServerInstall.probeScript.contains("!"))
    }

    @Test func directCommandLines() throws {
        let t = try SSHTarget("box"), cp = "/tmp/cm/%C"
        let subsystem = SSHCommandLine.sftpArguments(t, controlPath: cp)
        let direct = SSHCommandLine.sftpArguments(t, controlPath: cp, direct: true)
        // Same connection options; -T and the command instead of -s and "sftp".
        #expect(Array(direct.dropLast(4)) == Array(subsystem.dropLast(4)))
        #expect(direct.suffix(4) == ["-T", "--", "box", SSHCommandLine.sftpServerCommand])
        let separate = SSHCommandLine.separateSFTPArguments(t, controlPath: cp, direct: true)
        #expect(separate.contains("ControlMaster=auto") && separate.suffix(4) == ["-T", "--", "box", SSHCommandLine.sftpServerCommand])
        // The invocation names the master's socket literally (§5.1 跳板机与 %C).
        #expect(SSHCommandLine.sftp(t, controlPath: cp, direct: true).arguments
            == SSHCommandLine.sftpArguments(t, controlPath: MasterSocket.path(for: t, pattern: cp), direct: true))
    }

    @Test func probeOutputIsRead() {
        let out = "id=ubuntu\nlike=debian\nuid=1000\nsudo=1\npm=apt-get\npm=apt-get\n"
        #expect(SFTPServerInstall.parse(out) == .init(os: "ubuntu", like: ["debian"], root: false, sudo: true, managers: ["apt-get"]))
        let wrt = SFTPServerInstall.parse("id=openwrt\nlike=lede openwrt\nopenwrt=1\nuid=0\npm=opkg\n")
        #expect(wrt.openWrt && wrt.root && wrt.like == ["lede", "openwrt"])
        // The probe script runs here (macOS: no os-release, no package manager it knows).
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", SFTPServerInstall.probeScript]
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(SFTPServerInstall.parse(text).root == (getuid() == 0) && text.contains("uid="))
    }

    @Test func plans() {
        typealias P = SFTPServerInstall.Probe
        func plan(_ p: P) -> String? { SFTPServerInstall.plan(p)?.command }
        #expect(plan(P(os: "debian", sudo: true, managers: ["apt-get"]))
            == "sudo apt-get update && sudo apt-get install -y openssh-sftp-server")
        #expect(plan(P(os: "alpine", root: true, managers: ["apk"])) == "apk add openssh-sftp-server")
        #expect(SFTPServerInstall.plan(P(os: "alpine", root: true, managers: ["apk"]))?.privilege == .root)
        // OpenWrt: opkg, even with another manager about.
        #expect(plan(P(os: "openwrt", openWrt: true, root: true, managers: ["apk", "opkg"])) == "opkg update && opkg install openssh-sftp-server")
        // Neither root nor sudo: su asks for root's password.
        #expect(plan(P(os: "fedora", managers: ["dnf", "yum"])) == "su -c 'dnf install -y openssh-server'")
        #expect(plan(P(managers: ["zypper"], )) == "su -c 'zypper --non-interactive install openssh-server'")
        #expect(plan(P(root: true, managers: ["pacman"])) == "pacman -S --needed --noconfirm openssh")
        // Entware on a NAS.
        #expect(plan(P(sudo: true, managers: ["/opt/bin/opkg"])) == "sudo /opt/bin/opkg update && sudo /opt/bin/opkg install openssh-sftp-server")
        // Nothing to install with.
        #expect(SFTPServerInstall.plan(P(os: "busybox", root: true, managers: [])) == nil)
    }

    @Test func aFailedChannelSaysWhy() async throws {
        // What ssh prints when the server refuses another session on the connection.
        let t = sh("echo 'mux_client_request_session: session request failed: Session open refused by peer' >&2; exit 255")
        await #expect(throws: (any Error).self) { try await SFTPClient.connect(t) }
        let a = await SFTPChannel.attempt(t)
        #expect(a.status == 255 && a.words == "mux_client_request_session: session request failed: Session open refused by peer")
        let f = SFTPChannel.Failed(subsystem: a, direct: a)
        #expect(f.hint?.contains("MaxSessions") == true)
        // The same words from both attempts: said once.
        #expect(f.description.split(separator: "\n").count == 2 && f.description.hasSuffix("ssh 的原话：mux_client_request_session: session request failed: Session open refused by peer"))
        // Nothing said, ended at once: the shell or a forced command answered instead.
        let quiet = SFTPChannel.Failed(subsystem: .init(said: "", status: 0), direct: .init(said: "\n", status: 0))
        #expect(quiet.hint?.contains("~/.bashrc") == true && quiet.description.contains("退出码 0"))
        // No master to go through, said or not.
        #expect(SFTPChannel.Failed(subsystem: .init(said: "Connection closed by UNKNOWN port 65535\r\n", status: 255), direct: nil).hint?.contains("ControlMaster") == true)
        #expect(SFTPChannel.Failed(subsystem: .init(said: "", status: 255), direct: .init(said: "", status: 255)).hint?.contains("255") == true)
        // Words carTerm does not know: shown as they are, the last two lines, without a hint.
        let other = SFTPChannel.Failed(subsystem: .init(said: "subsystem request failed on channel 0\n", status: 255),
                                       direct: .init(said: "line 1\nline 2\nzsh: command not found: foo\n", status: 1))
        #expect(other.hint == nil)
        #expect(other.description == "SFTP 子系统：subsystem request failed on channel 0\n直接运行 sftp-server：line 2 zsh: command not found: foo")
        #expect(SFTPChannel.Attempt(said: String(repeating: "x", count: 400), status: 1).words.count == 161)
        #expect(SFTPChannel.Attempt(said: "refused by peer\r\n", status: 255).words == "refused by peer")
    }

    @Test func aTabShowsTheCommandAndHowItWent() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", TabCommand.runner("(echo out; exit 2)", shown: "apk add x", done: "ok", failed: "failed")]
        let out = Pipe()
        p.standardOutput = out
        p.standardInput = FileHandle.nullDevice
        try? p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(text.contains("$ apk add x") && text.contains("out") && text.contains("failed (2)"))
    }
}

@Suite struct DisplayTextTests {
    @Test func oneLineOfAMultiLineCommand() {
        let heredoc = "cat > /tmp/a.txt <<'EOF'\nfirst\nsecond\nEOF"
        #expect(DisplayText.oneLine(heredoc) == "cat > /tmp/a.txt <<'EOF' ⏎…")
        #expect(DisplayText.oneLine("\n\n   make   test\t-j8  \n") == "make test -j8")
        #expect(DisplayText.oneLine("npm test") == "npm test")
        #expect(DisplayText.oneLine("") == "" && DisplayText.oneLine("\n \n") == "")
        // Cut to the room there is, the mark of more lines included.
        let long = String(repeating: "x", count: 60) + "\nmore"
        let cut = DisplayText.oneLine(long, limit: 48)
        #expect(cut.count == 48 && cut.hasSuffix("…") && !cut.contains("\n"))
        #expect(DisplayText.oneLine("short\nmore", limit: 48) == "short ⏎…")
    }

    /// What a program runs, not the way there.
    @Test func aCommandWithoutItsWayThere() {
        for start in ["cd /srv/a-long/path && ", "cd /srv/a-long/path; ", "cd /srv/a-long/path\n", "cd -- '/srv/with space' && ", "cd \"$HOME/x y\" &&\n  ",
                      "cd /srv/with\\ space && ", "cd ~/p || exit 1\n", "set -euo pipefail\ncd ~/p\n", "  cd a && cd b && "] {
            #expect(DisplayText.command(start + "make -j8 test") == "make -j8 test", "\(start)")
        }
        // Nothing else is taken away, and there is always something to see.
        for whole in ["cd /srv", "cdrecord x && y", "cd /a & make", "cd /a | cat", "echo cd /a && make", "set x y"] {
            #expect(DisplayText.command(whole) == whole)
        }
        #expect(DisplayText.command("cd /a &&\n") == "cd /a &&")
        #expect(DisplayText.command("cd /srv/x && make\ncd ..", limit: 48) == "make ⏎…")
    }
}

/// Editing with sudo (technical-design.md §6.4 用 sudo 编辑): the editor script hands the
/// editor it worked out to sudoedit. Run here with a stand-in sudoedit that does what the
/// real one does: copy, run SUDO_EDITOR on the copy, copy back.
@Suite struct SudoEditTests {
    struct Bench {
        let dir: URL
        init() throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-sudoedit-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("tmp"), withIntermediateDirectories: true)
            // sudoedit: SUDO_EDITOR split at spaces, the copy's path appended.
            try tool("sudoedit", """
                #!/bin/sh
                [ "$1" = -- ] && shift
                c="$TMPDIR/copy.$$"; cp "$1" "$c"
                echo "SUDO_EDITOR=$SUDO_EDITOR" >> "\(dir.path)/log"
                $SUDO_EDITOR "$c" || exit $?
                cp "$c" "$1"; rm -f "$c"
                """)
            // An editor that records its words and appends a line to the file it gets.
            try tool("fake-editor", """
                #!/bin/sh
                for a in "$@"; do printf '[%s]' "$a" >> "\(dir.path)/log"; done; echo >> "\(dir.path)/log"
                for a in "$@"; do f=$a; done
                echo "edited" >> "$f"
                """)
        }
        func tool(_ name: String, _ text: String) throws {
            let u = dir.appendingPathComponent("bin/\(name)")
            try text.write(to: u, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        }
        func run(editor: String, mode: String, extras: String = "extras", file: String) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", RemoteEditor.editorScript, "carterm", file, mode, extras, "0"]
            p.environment = ["PATH": dir.path + "/bin:/usr/bin:/bin", "EDITOR": editor, "TMPDIR": dir.path + "/tmp", "HOME": dir.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        var log: String { (try? String(contentsOf: dir.appendingPathComponent("log"), encoding: .utf8)) ?? "" }
        var leftovers: [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir.path + "/tmp")) ?? [] }
    }

    @Test func theUsersEditorRunsOnSudoeditsCopy() throws {
        let b = try Bench()
        defer { try? FileManager.default.removeItem(at: b.dir) }
        let file = b.dir.appendingPathComponent("nginx.conf")
        try "server {}\n".write(to: file, atomically: true, encoding: .utf8)
        // An editor with words of its own, one with a space and a quote in it.
        let editor = b.dir.path + "/bin/fake-editor --flag \"it's a b\""
        #expect(try b.run(editor: editor, mode: "sudo", file: file.path) == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "server {}\nedited\n")
        // sudoedit got a wrapper; the wrapper gave the editor its words and the copy.
        #expect(b.log.contains("SUDO_EDITOR=" + b.dir.path + "/tmp/carterm-edit."))
        #expect(b.log.contains("[--flag][it's a b][" + b.dir.path + "/tmp/copy."))
        // The wrapper's temp dir is gone.
        #expect(b.leftovers.isEmpty)
        // Without sudo the same editor edits the file itself, as before.
        #expect(try b.run(editor: editor, mode: "rw", file: file.path) == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "server {}\nedited\nedited\n")
        #expect(b.log.contains("[--flag][it's a b][" + file.path + "]"))
        // sudoedit failing (no sudo, wrong password): its status, and nothing left behind.
        try b.tool("sudoedit", "#!/bin/sh\necho 'sudo: a password is required' >&2\nexit 1\n")
        #expect(try b.run(editor: editor, mode: "sudo", file: file.path) == 1)
        #expect(b.leftovers.isEmpty)
    }

    @Test func nanosTemporarySettingsReachSudoeditsCopy() throws {
        let b = try Bench()
        defer { try? FileManager.default.removeItem(at: b.dir) }
        // A nano that knows --rcfile and --linenumbers, and records its words and its rcfile.
        try b.tool("nano", """
            #!/bin/sh
            case "$1" in --help) echo "--rcfile --linenumbers"; exit 0 ;; esac
            for a in "$@"; do printf '[%s]' "$a" >> "\(b.dir.path)/log"; case $a in --rcfile=*) cat "${a#--rcfile=}" >> "\(b.dir.path)/log" ;; esac; done
            echo >> "\(b.dir.path)/log"
            for a in "$@"; do f=$a; done
            echo "edited" >> "$f"
            """)
        let file = b.dir.appendingPathComponent("sshd_config")
        try "Port 22\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(try b.run(editor: "nano", mode: "sudo", file: file.path) == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "Port 22\nedited\n")
        // The rcfile still existed when nano ran on the copy, after `--`; then all was removed.
        #expect(b.log.contains("set linenumbers"))
        #expect(b.log.contains("[--][" + b.dir.path + "/tmp/copy."))
        #expect(b.leftovers.isEmpty)
    }

    @Test func theCommandSaysSudo() {
        let c = RemoteEditor.command(for: "/etc/hosts", sudo: true)
        #expect(c.contains("CARTERM_EDIT_2=sudo CARTERM_EDIT_3=extras CARTERM_EDIT_4=0"))
        // Without the conveniences too: sudo still goes through the script.
        #expect(RemoteEditor.command(for: "/etc/hosts", conveniences: false, sudo: true).contains("CARTERM_EDIT_2=sudo CARTERM_EDIT_3=plain"))
        #expect(RemoteEditor.command(for: "/etc/hosts").contains("CARTERM_EDIT_2=rw CARTERM_EDIT_3=extras"))
    }
}

/// The directory probe with the server load sample riding along (technical-design.md §7.1
/// 按需查询, §5.8): one command; run here with /bin/sh where /proc is faked by what is not there.
@Suite struct ProbeWithSampleTests {
    func sh(_ script: String) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try? p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    @Test func bothPartsKeepTheirOwnExitStatus() {
        let marker = "0f1e2d3c-4b5a-6978-8a9b-acbdcedf0011"
        // Without a sample: the probe as before.
        #expect(DirectoryProbe.script(marker: marker, sampleDir: nil) == DirectoryProbe.script(marker: marker))
        // On this Mac: the probe does not know the terminal (none here), the sample works.
        let (status, out) = sh(DirectoryProbe.script(marker: marker, tty: "ttys999", sampleDir: "\"$HOME\""))
        #expect(status == 4)
        let split = DirectoryProbe.split(status: status, stdout: out)
        #expect(split.result == nil && split.sample?.status == 0)
    }

    @Test func aCombinedOutputIsSplit() {
        let sample = "@load\n0.10 0.20 0.30 1/100 42\n@cpu\ncpu  10 0 10 80 0 0 0 0 0 0\n"
        let out = "/srv/app\tvim\t4242\tvim\u{1F}a.txt\n@@carterm-sample\n" + sample + "@@carterm-sample-end 0\n"
        let s = DirectoryProbe.split(status: 0, stdout: out)
        #expect(s.result?.path == "/srv/app" && s.result?.command == "vim" && s.result?.pid == 4242)
        #expect(s.sample?.status == 0 && ServerSample.parse(s.sample?.output ?? "")?.load.first == 0.10)
        // The probe found nothing (status 3) but the sample is there.
        let none = DirectoryProbe.split(status: 3, stdout: "@@carterm-sample\n" + sample + "@@carterm-sample-end 0\n")
        #expect(none.result == nil && none.sample?.status == 0)
        // No sample asked for: the probe alone, as before.
        #expect(DirectoryProbe.split(status: 0, stdout: "/home/me\tbash\t1\t\n").result?.path == "/home/me")
    }
}
