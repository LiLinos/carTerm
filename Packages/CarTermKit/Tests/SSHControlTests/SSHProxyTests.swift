import Foundation
import Testing
@testable import SSHControl

@Suite struct SSHProxyTests {
    @Test func ncCommands() {
        #expect(SSHProxy(.socks5, "127.0.0.1:7890").command == "/usr/bin/nc -X 5 -x 127.0.0.1:7890 %h %p")
        #expect(SSHProxy(.socks4, "gw.lan").command == "/usr/bin/nc -X 4 -x gw.lan %h %p")
        #expect(SSHProxy(.http, "proxy.corp.com:8080").command == "/usr/bin/nc -X connect -x proxy.corp.com:8080 %h %p")
        #expect(SSHProxy(.http, "[::1]:3128").command == "/usr/bin/nc -X connect -x '[::1]:3128' %h %p")
        #expect(SSHProxy(.command, "cloudflared access ssh --hostname %h").command == "cloudflared access ssh --hostname %h")
    }

    @Test func addresses() {
        for ok in ["127.0.0.1:7890", "proxy.corp.com", "my_proxy-1.lan:65535", "[::1]:1080", "[fe80::1]"] {
            #expect(SSHProxy.address(ok) != nil, "\(ok)")
        }
        for bad in ["", ":80", "host:", "host:0", "host:70000", "a:b:c", "host name", "h;rm", "[::1", "[::1]x", "user@host:1"] {
            #expect(SSHProxy.address(bad) == nil, "\(bad)")
        }
        #expect(throws: SSHProxy.Problem.badAddress) { try SSHProxy(.socks5, "x:y").validate() }
        #expect(throws: SSHProxy.Problem.badCommand) { try SSHProxy(.command, "  ").validate() }
        #expect(throws: SSHProxy.Problem.badCommand) { try SSHProxy(.command, "a\nb").validate() }
    }

    @Test func hops() {
        #expect(SSHProxy.hops("bastion") == [.init(host: "bastion")])
        #expect(SSHProxy.hops("ops@jump.lan:2200,[::1]:22,me@[fe80::2]") == [
            .init(user: "ops", host: "jump.lan", port: 2200), .init(host: "::1", port: 22),
            .init(user: "me", host: "fe80::2"),
        ])
        #expect(SSHProxy.hops("a,,b") == nil)
        #expect(SSHProxy.hops("@h") == nil)
        #expect(SSHProxy.hops("h:x") == nil)
        #expect(SSHProxy.hops("ops@jump.lan:2200,[::1]:22")?.map(\.spec).joined(separator: ",") == "ops@jump.lan:2200,[::1]:22")
    }

    @Test func throughJumpHosts() {
        let p = SSHProxy(.socks5, "127.0.0.1:7890")
        #expect(p.proxyCommand(jumps: []) == p.command)
        // One jump: ssh reaches the bastion through nc; %% survives the outer ssh's expansion.
        #expect(p.proxyCommand(jumps: [.init(user: "ops", host: "bastion", port: 2200)])
            == "/usr/bin/ssh -o 'ProxyCommand=/usr/bin/nc -X 5 -x 127.0.0.1:7890 %%h %%p' -l ops -p 2200 -W '[%h]:%p' bastion")
        // Two jumps: the first level's % is doubled again and its quotes escaped.
        #expect(p.proxyCommand(jumps: [.init(host: "j1"), .init(host: "j2")])
            == #"/usr/bin/ssh -o 'ProxyCommand=/usr/bin/ssh -o '\''ProxyCommand=/usr/bin/nc -X 5 -x 127.0.0.1:7890 %%%%h %%%%p'\'' -W '\''[%%h]:%%p'\'' j1' -W '[%h]:%p' j2"#)
    }

    @Test func parsesItsOwnCommandsBack() {
        let jumps: [SSHProxy.Hop] = [.init(user: "ops", host: "j1", port: 2200), .init(host: "j2"), .init(host: "::1", port: 22)]
        for p in [SSHProxy(.socks5, "127.0.0.1:7890"), SSHProxy(.http, "proxy:8080"), SSHProxy(.socks4, "[::1]:1080"),
                  SSHProxy(.command, "cloudflared access ssh --hostname %h")] {
            for n in 0...jumps.count {
                let r = SSHProxy.parse(p.proxyCommand(jumps: Array(jumps.prefix(n))))
                #expect(r.proxy == p)
                #expect(r.jumps == Array(jumps.prefix(n)))
            }
        }
        #expect(SSHProxy.parse("nc -x 10.0.0.1:1080 %h %p").proxy == SSHProxy(.socks5, "10.0.0.1:1080"))
        #expect(SSHProxy.parse("/opt/homebrew/bin/nc -x p:1 -X connect %h %p").proxy == SSHProxy(.http, "p:1"))
        #expect(SSHProxy.parse("nc -X 5 -x p:1 -w 5 %h %p").proxy?.kind == .command)
        #expect(SSHProxy.parse("ssh -W %h:%p bastion").proxy == SSHProxy(.command, "ssh -W %h:%p bastion"))
        // Jump hosts alone, one with a key of its own.
        let keyed: [SSHProxy.Hop] = [.init(user: "ops", host: "bastion", port: 2200, identityFile: "/Users/a/My Keys/k"), .init(host: "j2")]
        let r = SSHProxy.parse(SSHProxy.chain(proxy: nil, jumps: keyed)!)
        #expect(r.proxy == nil)
        #expect(r.jumps == keyed)
    }

    @Test func chainsWithoutAProxy() {
        #expect(SSHProxy.chain(proxy: nil, jumps: []) == nil)
        #expect(SSHProxy.chain(proxy: nil, jumps: [.init(user: "ops", host: "bastion.example.com", port: 2200, identityFile: "~/.ssh/id_ops")])
            == "/usr/bin/ssh -l ops -p 2200 -o 'IdentityFile=~/.ssh/id_ops' -o IdentitiesOnly=yes -W '[%h]:%p' bastion.example.com")
    }

    @Test func bareCommandNames() {
        #expect(SSHProxy(.command, "cloudflared access ssh --hostname %h").bareCommandName == "cloudflared")
        #expect(SSHProxy(.command, "/opt/homebrew/bin/cloudflared access ssh").bareCommandName == nil)
        #expect(SSHProxy(.socks5, "h:1").bareCommandName == nil)
    }
}

@Suite struct SavedHostProxyTests {
    @Test func proxyCommandReplacesProxyJump() throws {
        let socks = SSHProxy(.socks5, "127.0.0.1:7890")
        let direct = try SavedHost(name: "vps", hostName: "my-vps.example", proxy: socks).target()
        #expect(direct.options == ["-o", "HostName=my-vps.example", "-o", "ProxyCommand=/usr/bin/nc -X 5 -x 127.0.0.1:7890 %h %p"])
        let viaJump = try SavedHost(name: "db", hostName: "db-01", proxyJump: "bastion", proxy: socks).target()
        #expect(!viaJump.options.contains { $0.hasPrefix("ProxyJump") })
        #expect(viaJump.options.last == "ProxyCommand=" + socks.proxyCommand(jumps: [.init(host: "bastion")]))
        // SFTP and remote commands still use the master only: their /usr/bin/false comes first.
        let sftp = SSHCommandLine.sftpArguments(viaJump, controlPath: "/cp/%C")
        let first = try #require(sftp.first { $0.hasPrefix("ProxyCommand=") })
        #expect(first == "ProxyCommand=/usr/bin/false")
    }

    @Test func terminalCommandKeepsTheProxyCommandWhole() throws {
        // The terminal's command line goes through a shell once more (§5.1): its words must
        // come out exactly as the arguments, nested quotes and all.
        let t = try SavedHost(name: "db", hostName: "db-01", proxyJump: "ops@j1:2200,j2",
                              proxy: SSHProxy(.socks5, "127.0.0.1:7890")).target()
        let args = SSHCommandLine.terminalArguments(t, controlPath: "/cp/%C", options: .init())
        let line = SSHCommandLine.terminalCommand(t, controlPath: "/cp/%C", options: .init())
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "printf '%s\\0' " + line.dropFirst((SSHCommandLine.sshPath + " ").count)]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let words = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(words == args)
    }

    @Test func validation() {
        func problem(_ h: SavedHost) -> SavedHost.Problem? {
            do { try h.normalized.validate(); return nil } catch { return error }
        }
        #expect(problem(SavedHost(hostName: "h", proxy: SSHProxy(.http, "proxy:80:80"))) == .badProxy)
        #expect(problem(SavedHost(hostName: "h", proxy: SSHProxy(.command, "a\nb"))) == .badProxyCommand)
        #expect(problem(SavedHost(hostName: "h", proxyJump: "a,,b", proxy: SSHProxy(.socks5, "p:1"))) == .badProxyJump)
        #expect(problem(SavedHost(hostName: "h", proxyJump: "ops@j:22", proxy: SSHProxy(.socks5, "p:1"))) == nil)
        // A blank proxy value is no proxy.
        #expect(SavedHost(hostName: "h", proxy: SSHProxy(.http, "  ")).normalized.proxy == nil)
        #expect(SavedHost(hostName: "h", proxy: SSHProxy(.socks5, " p:1 ")).normalized.proxy == SSHProxy(.socks5, "p:1"))
    }

    @Test func oldSettingsStillDecode() throws {
        let old = #"{"name":"web","hostName":"10.0.0.5","user":"root","port":2222}"#
        let h = try JSONDecoder().decode(SavedHost.self, from: Data(old.utf8))
        #expect(h == SavedHost(name: "web", hostName: "10.0.0.5", user: "root", port: 2222))
        let new = SavedHost(name: "web", hostName: "h", proxy: SSHProxy(.socks5, "127.0.0.1:7890"))
        #expect(try JSONDecoder().decode(SavedHost.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func pastedCommandsWithProxies() {
        #expect(QuickConnect.parse(#"ssh -o ProxyCommand="nc -X connect -x proxy.corp.com:8080 %h %p" me@my-vps"#)
            == SavedHost(hostName: "my-vps", user: "me", proxy: SSHProxy(.http, "proxy.corp.com:8080")))
        #expect(QuickConnect.parse(#"ssh -o "ProxyCommand cloudflared access ssh --hostname %h" app.example.com"#)
            == SavedHost(hostName: "app.example.com", proxy: SSHProxy(.command, "cloudflared access ssh --hostname %h")))
        let p = SSHProxy(.socks5, "127.0.0.1:7890")
        let line = "ssh -o " + SSHCommandLine.shellQuote("ProxyCommand=" + p.proxyCommand(jumps: [.init(user: "ops", host: "bastion")])) + " db-01"
        #expect(QuickConnect.parse(line) == SavedHost(hostName: "db-01", proxyJump: "ops@bastion", proxy: p))
        #expect(QuickConnect.parse("ssh -o ProxyCommand=none h") == SavedHost(hostName: "h"))
    }

    @Test func savedConnectionsAsJumpHosts() throws {
        let bastion = SavedHost(name: "bastion", hostName: "bastion.example.com", user: "ops", port: 2200, identityFile: "~/.ssh/id_ops")
        let hop = bastion.asHop
        let saved = [bastion]
        func command(_ h: SavedHost) throws -> String? {
            try h.target(savedHosts: saved).options.first { $0.hasPrefix("ProxyCommand=") }.map { String($0.dropFirst(13)) }
        }
        // By name: the route becomes a ProxyCommand that carries the bastion's key.
        #expect(try command(SavedHost(name: "db", hostName: "db-01", proxyJump: "bastion")) == SSHProxy.chain(proxy: nil, jumps: [hop]))
        // Host part matches; user and port written in the entry win.
        var override = hop
        override.user = "root"; override.port = 22
        #expect(try command(SavedHost(name: "db", hostName: "db-01", proxyJump: "root@bastion:22,10.0.0.5"))
            == SSHProxy.chain(proxy: nil, jumps: [override, .init(host: "10.0.0.5")]))
        // A default name (user@host:port) as a whole.
        let byDefault = SavedHost(hostName: "gw.example.com", user: "me", port: 2222).normalized
        #expect(byDefault.name == "me@gw.example.com:2222")
        #expect(try SavedHost(name: "db", hostName: "db-01", proxyJump: "me@gw.example.com:2222").target(savedHosts: [byDefault]).options.last
            == "ProxyCommand=" + SSHProxy.chain(proxy: nil, jumps: [byDefault.asHop])!)
        // No saved connection among the jumps: plain ProxyJump as before.
        #expect(try SavedHost(name: "db", hostName: "db-01", proxyJump: "ops@other:22").target(savedHosts: saved).options.suffix(2)
            == ["-o", "ProxyJump=ops@other:22"])
    }

    @Test func firstJumpHostLendsItsRoute() throws {
        let socks = SSHProxy(.socks5, "127.0.0.1:7890")
        let outer = SavedHost(name: "outer", hostName: "outer.example.com", proxy: socks)
        let inner = SavedHost(name: "inner", hostName: "10.0.0.5", user: "admin", proxyJump: "outer")
        let saved = [outer, inner]
        func last(_ h: SavedHost) throws -> String { try h.target(savedHosts: saved).options.last ?? "" }
        // proxy → outer → inner → db
        #expect(try last(SavedHost(name: "db", hostName: "db-01", proxyJump: "inner"))
            == "ProxyCommand=" + SSHProxy.chain(proxy: socks, jumps: [outer.asHop, inner.asHop])!)
        // A proxy of its own wins: it goes straight to the first jump host.
        let http = SSHProxy(.http, "proxy:8080")
        #expect(try last(SavedHost(name: "db", hostName: "db-01", proxyJump: "inner", proxy: http))
            == "ProxyCommand=" + SSHProxy.chain(proxy: http, jumps: [inner.asHop])!)
        // Only the first jump host lends its route.
        #expect(try last(SavedHost(name: "db", hostName: "db-01", proxyJump: "10.0.0.9,inner"))
            == "ProxyCommand=" + SSHProxy.chain(proxy: nil, jumps: [.init(host: "10.0.0.9"), inner.asHop])!)
    }

    @Test func jumpLoops() {
        func problem(_ h: SavedHost, _ saved: [SavedHost]) -> SavedHost.Problem? {
            do { try h.validate(savedHosts: saved); return nil } catch { return error }
        }
        #expect(problem(SavedHost(name: "a", hostName: "a.lan", proxyJump: "a"), []) == .jumpLoop)
        let b = SavedHost(name: "b", hostName: "b.lan", proxyJump: "a")
        #expect(problem(SavedHost(name: "a", hostName: "a.lan", proxyJump: "b"), [b]) == .jumpLoop)
        // Editing `a` to drop the loop: the edited version is what counts.
        let oldA = SavedHost(name: "a", hostName: "a.lan", proxyJump: "b")
        #expect(problem(SavedHost(name: "a", hostName: "a.lan"), [oldA, b]) == nil)
        #expect(problem(SavedHost(name: "c", hostName: "c.lan", proxyJump: "b"), [SavedHost(name: "a", hostName: "a.lan"), b]) == nil)
    }

    @Test func renamesFollow() {
        let h = SavedHost(name: "db", hostName: "db-01", proxyJump: "bastion,bastion2,ops@bastion")
        #expect(h.renamingJump(from: "bastion", to: "edge").proxyJump == "edge,bastion2,ops@bastion")
    }

    @Test func summaries() {
        let socks = SSHProxy(.socks5, "127.0.0.1:7890")
        #expect(SSHEffectiveConfig(hostname: "db-01", user: "pg", port: 22,
                                   proxyCommand: socks.proxyCommand(jumps: [.init(host: "bastion")])).summary
            == "pg@db-01 via bastion · SOCKS5 代理 127.0.0.1:7890")
        #expect(SSHEffectiveConfig(hostname: "h", proxyCommand: "cloudflared access ssh --hostname %h").summary == "h · 代理命令")
        #expect(SSHEffectiveConfig(sshGOutput: "hostname h\nproxycommand nc -X 4 -x gw:1080 %h %p\n").proxyCommand
            == "nc -X 4 -x gw:1080 %h %p")
    }
}
