import Testing
@testable import SSHControl

@Suite struct QuickConnectTests {
    @Test func plainForms() {
        #expect(QuickConnect.parse("root@10.0.0.5") == SavedHost(hostName: "10.0.0.5", user: "root"))
        #expect(QuickConnect.parse("example.com") == SavedHost(hostName: "example.com"))
        #expect(QuickConnect.parse("  dev@box.lan:2222 ") == SavedHost(hostName: "box.lan", user: "dev", port: 2222))
        #expect(QuickConnect.parse("ssh://dev@box.lan:2200/") == SavedHost(hostName: "box.lan", user: "dev", port: 2200))
    }

    @Test func ipv6() {
        #expect(QuickConnect.parse("me@[fe80::1%en0]:2222") == SavedHost(hostName: "fe80::1%en0", user: "me", port: 2222))
        #expect(QuickConnect.parse("fe80::1") == SavedHost(hostName: "fe80::1"))
        #expect(QuickConnect.parse("[::1]") == SavedHost(hostName: "::1"))
    }

    @Test func sshCommandLines() {
        #expect(QuickConnect.parse("ssh -p 2222 -i ~/.ssh/id_work -J bastion user@db.internal")
            == SavedHost(hostName: "db.internal", user: "user", port: 2222, identityFile: "~/.ssh/id_work", proxyJump: "bastion"))
        #expect(QuickConnect.parse("/usr/bin/ssh -t -A -p2201 -l admin host.example uptime")
            == SavedHost(hostName: "host.example", user: "admin", port: 2201))
        #expect(QuickConnect.parse(#"ssh -i "/Users/a/My Keys/k" -o Port=2022 -o "User bob" -L 8080:localhost:80 srv"#)
            == SavedHost(hostName: "srv", user: "bob", port: 2022, identityFile: "/Users/a/My Keys/k"))
        #expect(QuickConnect.parse("ssh -- host") == SavedHost(hostName: "host"))
    }

    @Test func rejectsGarbage() {
        #expect(QuickConnect.parse("") == nil)
        #expect(QuickConnect.parse("ssh -p") == nil)
        #expect(QuickConnect.parse("ssh -p abc host") == nil)
        #expect(QuickConnect.parse("host:notaport") == nil)
        #expect(QuickConnect.parse("ssh -v") == nil)
    }
}

@Suite struct SavedHostTests {
    @Test func normalizedFillsName() {
        let h = SavedHost(name: " ", hostName: " box ", user: "", port: 2222, identityFile: " ", proxyJump: nil).normalized
        #expect(h == SavedHost(name: "box:2222", hostName: "box", port: 2222))
        #expect(SavedHost(hostName: "h", user: "u", port: 22).normalized.name == "u@h")
        #expect(SavedHost(hostName: "::1", user: "u").normalized.name == "u@[::1]")
    }

    @Test func validation() {
        func problem(_ h: SavedHost) -> SavedHost.Problem? {
            do { try h.normalized.validate(); return nil } catch { return error }
        }
        #expect(problem(SavedHost(hostName: "")) == .missingHost)
        #expect(problem(SavedHost(hostName: "a b")) == .badHost)
        #expect(problem(SavedHost(hostName: "h;rm")) == .badHost)
        #expect(problem(SavedHost(hostName: "h", user: "a b")) == .badUser)
        #expect(problem(SavedHost(hostName: "h", port: 0)) == .badPort)
        #expect(problem(SavedHost(hostName: "h", port: 70000)) == .badPort)
        #expect(problem(SavedHost(hostName: "h", identityFile: "/k\"x")) == .badIdentityFile)
        #expect(problem(SavedHost(hostName: "h", proxyJump: "a b")) == .badProxyJump)
        #expect(problem(SavedHost(name: "-oProxyCommand=x", hostName: "h")) == .badName)
        #expect(problem(SavedHost(name: "my box", hostName: "h")) == .badName)
        #expect(problem(SavedHost(hostName: "fe80::1%en0", user: "me", port: 2222, identityFile: "~/My Keys/k",
                                  proxyJump: "j@bastion:2200,other")) == nil)
    }

    @Test func optionsGoBeforeTheDoubleDash() throws {
        let t = try SavedHost(name: "web", hostName: "[::1]", user: "root", port: 2222,
                              identityFile: "/Users/a/My Keys/k", proxyJump: "bastion").target()
        #expect(t.value == "web")
        #expect(t.destination == [
            "-o", "HostName=::1", "-o", "User=root", "-o", "Port=2222",
            "-o", "IdentityFile=\"/Users/a/My Keys/k\"", "-o", "IdentitiesOnly=yes",
            "-o", "ProxyJump=bastion", "--", "web",
        ])
        let cp = "/cp/%C"
        let all = [
            SSHCommandLine.terminalArguments(t, controlPath: cp, options: .init()),
            SSHCommandLine.sftpArguments(t, controlPath: cp),
            SSHCommandLine.separateSFTPArguments(t, controlPath: cp),
            SSHCommandLine.execArguments(t, controlPath: cp, command: "true"),
            SSHCommandLine.controlArguments(t, controlPath: cp, .check),
            SSHCommandLine.forwardArguments(t, controlPath: cp, .forward, PortForward.local(8080, 80)),
        ]
        for args in all {
            let dash = try #require(args.firstIndex(of: "--"))
            #expect(args[dash + 1] == "web")
            #expect(args[..<dash].contains("HostName=::1"))
            #expect(args[..<dash].contains("ProxyJump=bastion"))
        }
    }

    /// ssh:// links: what a web page or a program wrote (§13 与系统配合).
    @Test func sshLinks() {
        #expect(SSHLink.parse("ssh://deploy@web.example.com:2222") == SavedHost(name: "deploy@web.example.com:2222", hostName: "web.example.com", user: "deploy", port: 2222))
        #expect(SSHLink.parse("SSH://nas/")?.name == "nas")
        #expect(SSHLink.parse("ssh://me;fingerprint=ab:cd@nas")?.user == "me")
        #expect(SSHLink.parse("ssh://me:secret@nas")?.name == "me@nas")
        #expect(SSHLink.parse("ssh://[fe80::1]:22")?.hostName == "[fe80::1]")
        for s in ["ssh://git@github.com/a/b.git", "ssh://-oProxyCommand=open%20x/", "ssh://a%20b", "ssh://a$(id)", "ssh://x%0ay@h", "ssh://", "http://nas", "nas", "ssh:nas"] {
            #expect(SSHLink.parse(s) == nil, "\(s)")
        }
    }

    @Test func sshLinksToTheUsersOwnHosts() throws {
        let saved = [SavedHost(name: "生产", hostName: "10.0.0.8", user: "deploy", port: 2222), SavedHost(name: "web", hostName: "web.example.com")]
        func known(_ s: String) throws -> String? { SSHLink.known(try #require(SSHLink.parse(s)), saved: saved, aliases: ["nas", "web"]) }
        #expect(try known("ssh://nas") == "nas")
        #expect(try known("ssh://deploy@10.0.0.8:2222") == "生产")
        #expect(try known("ssh://10.0.0.8:2222") == "生产")
        #expect(try known("ssh://root@10.0.0.8:2222") == nil)
        #expect(try known("ssh://deploy@10.0.0.8") == nil)
        #expect(try known("ssh://WEB.example.com:22") == "web")
        #expect(try known("ssh://me@nas") == nil)
    }

    @Test func configAliasesKeepTheirCommandLines() throws {
        let t = try SSHTarget("debian_NAS")
        #expect(t.options.isEmpty)
        #expect(SSHCommandLine.controlArguments(t, controlPath: "/cp/%C", .check)
            == ["-o", "ControlPath=/cp/%C", "-O", "check", "--", "debian_NAS"])
    }
}
