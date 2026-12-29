import Darwin
import Foundation
import Testing
@testable import SSHControl
@testable import SessionCore

/// A host's alternate addresses (technical-design.md §5.12).
@Suite struct AddressChooserTests {
    @Test func addressesAreRead() {
        #expect(HostAddress("192.168.1.20") == HostAddress(host: "192.168.1.20"))
        #expect(HostAddress("nas.example.com:2222") == HostAddress(host: "nas.example.com", port: 2222))
        #expect(HostAddress("[fd00::5]:22") == HostAddress(host: "fd00::5", port: 22))
        #expect(HostAddress("fd00::5") == HostAddress(host: "fd00::5"))
        #expect(HostAddress("[fd00::5]")?.description == "[fd00::5]")
        for bad in ["", "-oProxyCommand=x", "a b", "host:0", "host:70000", "host:x", "[fd00::5", "h;rm", "主机"] {
            #expect(HostAddress(bad) == nil, "\(bad)")
        }
        let l = HostAddress.parseList("192.168.1.20, 100.101.102.103  nas:2222，bad;one\n192.168.1.20")
        #expect(l.addresses.map(\.description) == ["192.168.1.20", "100.101.102.103", "nas:2222"])
        #expect(l.invalid == ["bad;one"])
    }

    @Test func routesBecomeOptionsOnEveryCommand() throws {
        let host = AddressChooser.Host(hostname: "nas.lan", port: 22)
        let list = AddressChooser.candidates(host, alternates: [HostAddress(host: "100.1.2.3"), HostAddress(host: "nas.lan"),
                                                                 HostAddress(host: "vpn.example.com", port: 2222)])
        #expect(list.map(\.description) == ["nas.lan:22", "100.1.2.3:22", "vpn.example.com:2222"])
        // The host's own address: nothing added (or only a timeout, when trying one by one).
        #expect(AddressChooser.route(0, of: list, host: host) == nil)
        #expect(AddressChooser.route(0, of: list, host: host, timeout: 5)?.options == ["-o", "ConnectTimeout=5"])
        // An alternate: its address, its key checked as the host's own.
        #expect(AddressChooser.route(1, of: list, host: host)?.options == ["-o", "HostName=100.1.2.3", "-o", "HostKeyAlias=nas.lan"])
        #expect(AddressChooser.route(2, of: list, host: host)?.options
            == ["-o", "HostName=vpn.example.com", "-o", "Port=2222", "-o", "HostKeyAlias=nas.lan"])
        // Off port 22 the key is known as [host]:port.
        let odd = AddressChooser.Host(hostname: "box", port: 2200)
        #expect(AddressChooser.route(1, of: AddressChooser.candidates(odd, alternates: [HostAddress(host: "10.0.0.9")]), host: odd)?.options
            == ["-o", "HostName=10.0.0.9", "-o", "HostKeyAlias=[box]:2200"])
        // Every ssh command for the host carries the route, until it is cleared.
        let t = try SSHTarget("route-test-host")
        HostRoutes.set(AddressChooser.route(1, of: list, host: host), for: t)
        #expect(t.destination == ["-o", "HostName=100.1.2.3", "-o", "HostKeyAlias=nas.lan", "--", "route-test-host"])
        #expect(SSHCommandLine.controlArguments(t, controlPath: "/cp/%C", .check).contains("HostName=100.1.2.3"))
        #expect(SSHCommandLine.terminalArguments(t, controlPath: "/cp/%C", options: .init()).contains("HostName=100.1.2.3"))
        HostRoutes.set(nil, for: t)
        #expect(t.destination == ["--", "route-test-host"])
        // A connection made in carTerm brings its own address: ssh takes the first it is given.
        let saved = try SSHTarget("route-test-saved", options: ["-o", "HostName=nas.lan", "-o", "User=me"])
        HostRoutes.set(AddressChooser.route(1, of: list, host: host), for: saved)
        #expect(saved.destination == ["-o", "HostName=100.1.2.3", "-o", "HostKeyAlias=nas.lan", "-o", "HostName=nas.lan", "-o", "User=me", "--", "route-test-saved"])
        HostRoutes.set(nil, for: saved)
    }

    @Test func theFirstThatAnswersInOrderIsChosen() async {
        let list = ["a", "b", "c"].map { HostAddress(host: $0) }
        func fake(_ answers: [String: (Bool, Int)]) -> @Sendable (HostAddress, Duration) async -> Bool {
            { a, _ in
                let (ok, ms) = answers[a.host] ?? (false, 0)
                try? await Task.sleep(for: .milliseconds(ms))
                return ok
            }
        }
        // The host's own address answers: chosen, without waiting for the others. (c takes
        // 20 s; the bound is loose so a busy machine running the whole suite cannot fail it.)
        let start = ContinuousClock.now
        #expect(await AddressChooser.firstReachable(list, probe: fake(["a": (true, 10), "b": (true, 5), "c": (false, 20_000)])) == 0)
        #expect(ContinuousClock.now - start < .seconds(10))
        // It does not: the next in order that does, even if a later one answered first.
        #expect(await AddressChooser.firstReachable(list, probe: fake(["a": (false, 50), "b": (true, 100), "c": (true, 1)])) == 1)
        // None answers.
        #expect(await AddressChooser.firstReachable(list, probe: fake([:])) == nil)
        // One hangs past the timeout: counted as not reachable, the answer comes in time.
        let t0 = ContinuousClock.now
        #expect(await AddressChooser.firstReachable(list, timeout: .milliseconds(300), probe: fake(["a": (true, 5000), "c": (true, 10)])) == 2)
        #expect(ContinuousClock.now - t0 < .seconds(2))
    }

    @Test func tcpProbe() async throws {
        // A port listening here, and one that is not.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 4)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        #expect(await AddressChooser.tcpReachable(HostAddress(host: "127.0.0.1", port: port), .seconds(1)))
        #expect(await !AddressChooser.tcpReachable(HostAddress(host: "127.0.0.1", port: 1), .seconds(1)))
        #expect(await !AddressChooser.tcpReachable(HostAddress(host: "name.invalid", port: 22), .seconds(1)))
    }

    @Test func networkFailuresAreTold() {
        #expect(AddressChooser.isNetworkFailure("ssh: connect to host 10.0.0.9 port 22: Connection refused"))
        #expect(AddressChooser.isNetworkFailure("ssh: connect to host nas port 22: Operation timed out"))
        #expect(AddressChooser.isNetworkFailure("channel 0: open failed: connect failed: No route to host\nstdio forwarding failed"))
        #expect(AddressChooser.isNetworkFailure("ssh: Could not resolve hostname nas.lan: nodename nor servname provided"))
        // Through a jump host with a quiet LogLevel, this is all ssh says.
        #expect(AddressChooser.isNetworkFailure("stdio forwarding failed"))
        #expect(!AddressChooser.isNetworkFailure("me@nas: Permission denied (publickey,password)."))
        #expect(!AddressChooser.isNetworkFailure("Host key verification failed.\nConnection closed by 10.0.0.9 port 22"))
        // What the terminal showed when ssh gave up: silence (ControlPersist swallows it) or a
        // network failure means the next address; anything about logging in does not.
        #expect(AddressChooser.worthNextAddress(""))
        #expect(AddressChooser.worthNextAddress("\n  \n"))
        #expect(AddressChooser.worthNextAddress("ssh: connect to host 10.0.0.9 port 22: Operation timed out"))
        #expect(!AddressChooser.worthNextAddress("me@nas's password: \nPermission denied, please try again."))
        #expect(!AddressChooser.worthNextAddress("Enter passphrase for key '/Users/me/.ssh/id_ed25519':"))
        #expect(!AddressChooser.worthNextAddress("Host key verification failed."))
        // Right after a wake the local network may say this (§5.3: such a try is repeated).
        #expect(AddressChooser.isNetworkFailure("ssh: connect to host 192.168.1.20 port 22: Host is down"))
        #expect(AddressChooser.isNetworkFailure("ssh: connect to host nas port 22: Network is down"))
        // A try that got as far as the login is not repeated by itself.
        #expect(AddressChooser.showsLogin("me@nas's password: \nConnection closed by 10.0.0.9 port 22"))
        #expect(AddressChooser.showsLogin("me@nas: Permission denied (publickey,password)."))
        #expect(!AddressChooser.showsLogin("ssh: connect to host nas port 22: Host is down"))
        #expect(!AddressChooser.showsLogin(""))
    }
}

/// run_command's remote command (technical-design.md §14.5a).
@Suite struct AgentCommandTests {
    func run(_ remote: String, home: URL, shell: String = "/bin/sh") throws -> String {
        // As sshd does: the user's login shell gets the command line with -c; its input stays
        // open (closed once it is done) as carTerm keeps it.
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        let p = Process()
        p.standardInput = input
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-c", remote]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": shell]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    @Test func aLoginShellsProfileApplies() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-login-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("my dir"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        // What a login shell reads (bash reads ~/.bash_profile first when there is one).
        for f in [".profile", ".bash_profile"] {
            try "export PATH=\"$PATH:/opt/carterm-marker\"\n".write(to: home.appendingPathComponent(f), atomically: true, encoding: .utf8)
        }
        // As carTerm runs it: the input a pipe held open until the command is done.
        let out = try run(AgentFiles.remoteCommand(#"echo "$PATH"; pwd; echo "it's"; printf '%s\n' "$0""#, cwd: "~/my dir"), home: home)
        #expect(out.contains("/opt/carterm-marker"))
        #expect(out.contains("/my dir\n") && out.contains("it's\n") && out.contains("bash"))
        // An absolute directory, quoted.
        #expect(AgentFiles.remoteCommand("ls", cwd: "/srv/it's").hasSuffix(" sh " + SSHCommandLine.portableQuote("cd -- " + SSHCommandLine.shellQuote("/srv/it's") + " || exit; ls")))
        #expect(AgentFiles.remoteCommand("ls", cwd: nil).hasSuffix(" sh 'ls'"))
    }

    /// Nothing runs in the home directory in place of the one asked for (§14.9).
    @Test func aMissingDirectoryStopsTheWholeCommand() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-cwd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("work"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for bad in ["echo ran; echo ran", "echo ran\necho ran", "echo ran || echo ran", "sleep 0 &\necho ran"] {
            #expect(!(try run(AgentFiles.remoteCommand(bad, cwd: "~/gone"), home: home)).contains("ran"), "\(bad)")
        }
        // With the first line in the background, the rest runs there too.
        #expect(try run(AgentFiles.remoteCommand("sleep 0 &\npwd", cwd: "~/work"), home: home).hasSuffix("/work\n"))
    }

    @Test func closingItsInputStopsTheCommand() async throws {
        let home = FileManager.default.temporaryDirectory
        // A long command, its input closed after a moment: stopped then, not at its end.
        let started = Date()
        let r = await TimedProcess.run("/bin/sh", ["-c", AgentFiles.remoteCommand("sleep 20; echo late", cwd: nil)], timeout: 1,
                                       environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"], holdInput: true)
        #expect(Date().timeIntervalSince(started) < 4, "\(Date().timeIntervalSince(started))")
        #expect(!r.stdout.contains("late"), "\(r.stdout)")
        #expect(r.timedOut, "status \(r.status) out \(r.stdout) err \(r.stderr)")
        #expect(!r.stderr.contains("Terminated"), "\(r.stderr)")
        // A short one keeps its output, error output and status.
        let ok = await TimedProcess.run("/bin/sh", ["-c", AgentFiles.remoteCommand("echo out; echo err >&2; exit 7", cwd: nil)], timeout: 10,
                                        environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"], holdInput: true)
        #expect(ok.status == 7 && ok.stdout == "out\n" && ok.stderr.contains("err") && !ok.timedOut)
    }
}

/// Remote commands go through the user's login shell (§5.1): whichever it is, it must read
/// carTerm's quoting back unchanged. fish is not on this Mac (checked on the test server).
@Suite struct PortableQuoteTests {
    func echo(_ shell: String, _ s: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-c", "printf '%s' " + SSHCommandLine.portableQuote(s)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @Test func everyShellReadsItBack() throws {
        let samples = ["plain", "it's", #"a\b"#, #"a\\b"#, #"\'"#, "'", "\\", "''", #"x"y $HOME `id` $(id) *"#,
                       #"${SHELL:-/bin/sh} -l"#, "tab\tend", "中文 路径", ""]
        for sh in ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash", "/bin/csh", "/bin/tcsh"] where FileManager.default.isExecutableFile(atPath: sh) {
            for s in samples { #expect(try echo(sh, s) == s, "\(sh): \(s)") }
        }
        for sh in ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash"] {
            #expect(try echo(sh, "two\nlines\\") == "two\nlines\\", "\(sh)")
        }
        #expect(SSHCommandLine.portableQuote("plain words") == "'plain words'")
    }

    @Test func promptsThatWaitForTheUser() {
        for l in ["africar@192.168.8.234's password: ", "Enter passphrase for key '/Users/me/.ssh/id_ed25519': ",
                  "Are you sure you want to continue connecting (yes/no/[fingerprint])? ", "(me@host) Verification code:",
                  "Passcode or option (1-3): ", "Password:"] {
            #expect(AgentFiles.waitsForInput(l), "\(l)")
        }
        for l in ["ssh: connect to host 192.168.8.234 port 2222: Operation timed out", "Last login: Tue Dec  2 18:23:56 2026 from 100.1.2.3",
                  "africar@LinosPC:~$", "Permission denied (publickey).", "Warning: Permanently added 'x' (ED25519) to the list of known hosts.",
                  "Shopping list: ping"] {
            #expect(!AgentFiles.waitsForInput(l), "\(l)")
        }
    }

    @Test func theProbeNeedsNoGNUGrep() {
        let s = DirectoryProbe.script(marker: "0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0")
        #expect(s.contains(#"grep -lsF -- "$m""#) && !s.contains("grep -z") && !s.contains("grep -lz"))
    }

    /// A tab's connection: through a jump host the next address when one cannot be reached,
    /// until the connection is made or ssh was asked for a password.
    @MainActor @Test func aConnectionTriesOneAfterAnother() async throws {
        let t = try SSHTarget("route-choice-host"), others = [HostAddress(host: "10.0.0.2"), HostAddress(host: "10.0.0.3")]
        defer { HostRoutes.set(nil, for: t) }
        func config(_ extra: String = "") -> SSHEffectiveConfig { SSHEffectiveConfig(sshGOutput: "hostname nas.lan\nport 22\n" + extra) }
        // Seen from here: the first that answers, and nothing to go on with.
        let r = RouteChoice(target: t)
        #expect(await r.choose(others, config: { config() }, firstReachable: { _ in 2 }))
        #expect(r.index == 2 && !r.inOrder && !r.hasNext(after: 255))
        #expect(HostRoutes.route(for: t)?.options == ["-o", "HostName=10.0.0.3", "-o", "HostKeyAlias=nas.lan"])
        // None answers: the host's own way.
        #expect(await r.choose(others, config: { config() }, firstReachable: { _ in nil }))
        #expect(r.index == 0 && HostRoutes.route(for: t) == nil)
        // Through a jump host: nothing is probed.
        #expect(await r.choose(others, config: { config("proxyjump gate\n") }, firstReachable: { _ in Issue.record("probed"); return nil }))
        #expect(r.index == 0 && r.inOrder && HostRoutes.route(for: t)?.options == ["-o", "ConnectTimeout=5"])
        #expect(r.hasNext(after: 255) && !r.hasNext(after: 1) && !r.hasNext(after: nil))
        #expect(!r.goOn(after: "me@nas.lan's password: ") && r.index == 0)
        #expect(r.goOn(after: "ssh: connect to host nas.lan port 22: Connection refused") && r.index == 1)
        #expect(HostRoutes.route(for: t)?.options == ["-o", "HostName=10.0.0.2", "-o", "HostKeyAlias=nas.lan", "-o", "ConnectTimeout=5"])
        r.isSettled = true
        #expect(!r.hasNext(after: 255))
        // The next connection begins anew; what cannot be told is left to ssh.
        #expect(await !r.choose(others, config: { nil }) && !r.isSettled && HostRoutes.route(for: t) == nil)
    }
}
