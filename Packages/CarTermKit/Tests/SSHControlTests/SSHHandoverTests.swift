import Foundation
@testable import SSHControl
import Testing

@Suite struct SSHHandoverTests {
    /// A user's config, as `ssh -G` answers.
    private static func config(_ args: [String]) -> SSHEffectiveConfig? {
        var c = SSHEffectiveConfig(user: "me", port: 22)
        for (k, v) in zip(args, args.dropFirst()) {
            if k == "-l" { c.user = v }
            if k == "-p" { c.port = Int(v) }
            if k == "-o", let eq = v.firstIndex(of: "=") {
                let x = String(v[v.index(after: eq)...])
                switch v[..<eq] { case "HostName": c.hostname = x; case "User": c.user = x; case "Port": c.port = Int(x); case "ProxyCommand": c.proxyCommand = x; case "ProxyJump": c.proxyJump = x; default: break }
            }
        }
        let name = args.last!
        switch name {
        case "gate": c.hostname = "gate.example.org"; c.user = "door"; c.port = 2222
        case "inner": c.hostname = "10.0.0.5"; c.proxyJump = "gate"
        case "deep": c.hostname = "10.0.1.9"; c.proxyJump = "inner,x@10.0.1.1"
        case "nas": c.hostname = "10.0.4.5"; c.user = "demo"
        case "behind": c.hostname = "10.9.0.2"; c.proxyJump = "nas"
        case "socks": c.hostname = "far"; c.proxyCommand = "/usr/bin/nc -X 5 -x 127.0.0.1:7890 %h %p"
        case "vm": c.hostname = "127.0.0.1"; c.port = 2222
        case "vm behind": c.hostname = "127.0.0.1"; c.proxyJump = "gate"
        default: c.hostname = c.hostname ?? name
        }
        return c
    }
    private func make(_ name: String, _ options: [String] = [], hub: String? = nil) async throws -> SSHHandover? {
        await .make(try SSHTarget(name, options: options), hub: hub.flatMap { Self.config([$0]) }) { Self.config($0) }
    }

    @Test func ways() async throws {
        let plain = try #require(try await make("box"))
        #expect([plain.host, plain.user, plain.keyName] == ["box", "me", "box"] && plain.jumps.isEmpty)
        // Names of the user's config mean nothing on another machine.
        let inner = try #require(try await make("inner"))
        #expect(inner.jumps.map(\.spec) == ["door@gate.example.org:2222"])
        #expect(inner.keyNames == ["10.0.0.5": "10.0.0.5", "[gate.example.org]:2222": "[gate.example.org]:2222"] && inner.through == [["--", "gate"]])
        #expect(try await make("deep")?.jumps.map(\.spec) == ["door@gate.example.org:2222", "me@10.0.0.5:22", "x@10.0.1.1:22"])
        // The way that carTerm builds for connections saved in it.
        let chain = try #require(SSHProxy.chain(proxy: nil, jumps: [.init(user: "a", host: "h1", identityFile: "/k 1"), .init(host: "gate")]))
        #expect(try await make("saved", ["-o", "HostName=h3", "-o", "ProxyCommand=\(chain)"])?.jumps.map(\.spec) == ["a@h1:22", "door@gate.example.org:2222"])
    }

    @Test func fromTheMachineItself() async throws {
        #expect(try await make("behind")?.jumps.map(\.spec) == ["demo@10.0.4.5:22"])
        #expect(try await make("behind", hub: "nas")?.jumps.isEmpty == true)
        #expect(try await make("inner", hub: "nas")?.jumps.count == 1)
    }

    @Test func onlyFromThisMac() async throws {
        for n in ["socks", "vm"] { #expect(try await make(n) == nil) }
        #expect(try await SSHHandover.make(SSHTarget(container: ContainerRef(name: "db")), hub: nil) { Self.config($0) } == nil)
    }

    @Test func knownKeys() {
        #expect(SSHHandover.known("# Host box found: line 3\n|1|abc=|def= ssh-ed25519 AAAA\nbox ssh-rsa BBBB\n", "box", as: "box") == ["|1|abc=|def= ssh-ed25519 AAAA", "box ssh-rsa BBBB"])
        // Known here by a name that the user's config gives it.
        #expect(SSHHandover.known("# Host x found: line 3\n@cert-authority x ssh-rsa A c\nx ssh-rsa B\n", "x", as: "[10.0.0.5]:2222") == ["@cert-authority [10.0.0.5]:2222 ssh-rsa A c", "[10.0.0.5]:2222 ssh-rsa B"])
    }
}
