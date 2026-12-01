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
}
