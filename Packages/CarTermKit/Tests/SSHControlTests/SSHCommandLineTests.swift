import Foundation
import Testing
@testable import SSHControl

@Suite struct SSHTargetTests {
    @Test(arguments: ["debian_NAS", "debian-vm-nat", "user@host.example", "10.0.0.1", "[fe80::1]", "a+b%c"])
    func accepts(_ s: String) throws {
        #expect(try SSHTarget(s).value == s)
    }

    @Test func rejectsLeadingDash() {
        #expect(throws: SSHTarget.ValidationError.leadingDash) { try SSHTarget("-oProxyCommand=x") }
    }

    @Test(arguments: ["a b", "a;b", "a'b", "a$b", "a\nb", "a`b"])
    func rejectsShellAndSpace(_ s: String) {
        #expect(throws: SSHTarget.ValidationError.self) { try SSHTarget(s) }
    }

    @Test func rejectsEmpty() {
        #expect(throws: SSHTarget.ValidationError.empty) { try SSHTarget("") }
    }
}

@Suite struct SSHCommandLineTests {
    let t = try! SSHTarget("debian_NAS")
    let cp = "/Users/me/.carterm/cm/%C"

    @Test func terminalArguments() {
        let args = SSHCommandLine.terminalArguments(t, controlPath: cp, options: .init())
        #expect(args == [
            "-o", "ControlMaster=auto", "-o", "ControlPath=/Users/me/.carterm/cm/%C",
            "-o", "ControlPersist=600", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
            "-o", "SetEnv=LANG=C.UTF-8", "-t", "--", "debian_NAS",
        ])
    }

    @Test func terminalWithRemoteCommandAndNoLang() {
        let args = SSHCommandLine.terminalArguments(
            t, controlPath: cp, options: .init(remoteLang: nil, remoteCommand: "  tmux new -A -s main "))
        #expect(!args.contains { $0.hasPrefix("SetEnv") })
        #expect(args.suffix(3) == ["--", "debian_NAS", "tmux new -A -s main"])
        // carTerm's own command: a RemoteCommand in the user's config must not clash with it.
        #expect(args.contains("RemoteCommand=none"))
        #expect(!SSHCommandLine.terminalArguments(t, controlPath: cp, options: .init()).contains("RemoteCommand=none"))
    }

    @Test func terminalCommandIsSingleQuotedCommandWithoutExec() {
        let cmd = SSHCommandLine.terminalCommand(
            t, controlPath: "/Users/my name/.carterm/cm/%C", options: .init(remoteCommand: "tmux new -A -s 'it''s'"))
        #expect(cmd.hasPrefix("/usr/bin/ssh -o ControlMaster=auto -o 'ControlPath=/Users/my name/.carterm/cm/%C'"))
        #expect(!cmd.hasPrefix("exec"))
        #expect(cmd.hasSuffix(#"-- debian_NAS 'tmux new -A -s '\''it'\'''\''s'\'''"#))
    }

    @Test func sftpArgumentsAreMuxOnly() {
        #expect(SSHCommandLine.sftpArguments(t, controlPath: cp) == [
            "-o", "ControlMaster=no", "-o", "ControlPath=/Users/me/.carterm/cm/%C",
            "-o", "BatchMode=yes", "-o", "ForwardX11=no", "-o", "ForwardAgent=no",
            "-o", "ClearAllForwardings=yes", "-o", "ProxyCommand=/usr/bin/false",
            "-o", "RemoteCommand=none", "-o", "RequestTTY=no", "-o", "PermitLocalCommand=no",
            "-s", "--", "debian_NAS", "sftp",
        ])
    }

    /// The user's config sets a RemoteCommand (log in straight into tmux, say): ssh refuses
    /// any command or subsystem next to it, unless the command line says none (§5.1).
    @Test func aRemoteCommandInTheConfigDoesNotStopBackgroundCommands() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-rc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cfg = dir.appendingPathComponent("config")
        try "Host rc\n  HostName 127.0.0.1\n  Port 1\n  RemoteCommand tmux new -A -s main\n  RequestTTY yes\n".write(to: cfg, atomically: true, encoding: .utf8)
        let target = try SSHTarget("rc", options: ["-F", cfg.path])
        func stderr(_ args: [String]) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: SSHCommandLine.sshPath)
            p.arguments = args
            let err = Pipe()
            p.standardError = err
            p.standardOutput = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            try p.run()
            let d = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: d, as: UTF8.self)
        }
        let clash = "Cannot execute command-line and remote command"
        // Without the options: the clash (what made SFTP end with nothing but EOF).
        #expect(try stderr(["-F", cfg.path, "-o", "ProxyCommand=/usr/bin/false", "-s", "rc", "sftp"]).contains(clash))
        // With them, ssh goes on to connect (and fails there: no master, no server).
        for args in [SSHCommandLine.sftpArguments(target, controlPath: "/tmp/ct-%C"),
                     SSHCommandLine.sftpArguments(target, controlPath: "/tmp/ct-%C", direct: true),
                     SSHCommandLine.execArguments(target, controlPath: "/tmp/ct-%C", command: "true"),
                     SSHCommandLine.rsyncShellArguments(target, controlPath: "/tmp/ct-%C", separate: false) + ["true"]] {
            #expect(try !stderr(args).contains(clash))
        }
    }

    @Test func separateTransferConnection() {
        #expect(SSHCommandLine.transferControlPath(from: "/Users/me/.carterm/cm/%C") == "/Users/me/.carterm/cm/x-%C")
        let a = SSHCommandLine.separateSFTPArguments(t, controlPath: cp)
        #expect(a.contains("ControlPath=/Users/me/.carterm/cm/x-%C"))
        #expect(a.contains("BatchMode=yes") && a.contains("ControlMaster=auto"))
        #expect(!a.contains { $0.hasPrefix("ProxyCommand") })
        #expect(a.suffix(4) == ["-s", "--", "debian_NAS", "sftp"])
    }

    @Test func controlArguments() {
        #expect(SSHCommandLine.controlArguments(t, controlPath: cp, .check)
            == ["-o", "ControlPath=/Users/me/.carterm/cm/%C", "-O", "check", "--", "debian_NAS"])
        #expect(SSHCommandLine.controlArguments(t, controlPath: cp, .exit).contains("exit"))
    }

    @Test func shellQuote() {
        #expect(SSHCommandLine.shellQuote("a'b") == #"'a'\''b'"#)
        #expect(SSHCommandLine.shellQuoteIfNeeded("ControlMaster=auto") == "ControlMaster=auto")
        #expect(SSHCommandLine.shellQuoteIfNeeded("a b") == "'a b'")
        #expect(SSHCommandLine.shellQuoteIfNeeded("%C") == "'%C'")
        #expect(SSHCommandLine.shellQuoteIfNeeded("") == "''")
    }
}

@Suite struct ControlPathTests {
    @Test func shortHomeUsesDotCarterm() {
        #expect(ControlPath.directory(home: "/Users/africarlee", uid: 501) == "/Users/africarlee/.carterm/cm")
    }

    @Test func longHomeFallsBackToTmp() {
        let home = "/Users/" + String(repeating: "x", count: 40)
        #expect(ControlPath.directory(home: home, uid: 501) == "/tmp/carterm-501")
    }

    @Test func limitIsExact() {
        // dir + 58 reserved bytes must fit in 103.
        let fits = "/" + String(repeating: "a", count: 45 - "/.carterm/cm".count - 1)
        #expect(ControlPath.directory(home: fits, uid: 1).hasSuffix("/.carterm/cm"))
        #expect(ControlPath.directory(home: fits + "a", uid: 1) == "/tmp/carterm-1")
    }
}

@Suite struct ChildEnvironmentTests {
    @Test func removesAllLC() {
        let env = ["LANG": "en_AU.UTF-8", "LC_CTYPE": "UTF-8", "LC_TERMINAL": "iTerm2", "PATH": "/bin", "XLC_X": "1"]
        #expect(ChildEnvironment.variablesToRemove(from: env) == ["LC_CTYPE", "LC_TERMINAL"])
    }

    @Test func terminalVariables() {
        #expect(ChildEnvironment.terminalVariables(remoteLang: "C.UTF-8") == ["LANG": "C.UTF-8"])
        #expect(ChildEnvironment.terminalVariables(remoteLang: nil).isEmpty)
    }
}
