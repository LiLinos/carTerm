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
        case "nas": c.hostname = "192.168.1.5"; c.user = "linos"
        case "behind": c.hostname = "10.9.0.2"; c.proxyJump = "nas"
        case "socks": c.hostname = "far"; c.proxyCommand = "/usr/bin/nc -X 5 -x 127.0.0.1:7890 %h %p"
        case "vm": c.hostname = "127.0.0.1"; c.port = 2222
        case "vm behind": c.hostname = "127.0.0.1"; c.proxyJump = "gate"
        default: c.hostname = c.hostname ?? name
        }
        return c
    }
    private func make(_ name: String, _ options: [String] = [], hub: String? = nil) async throws -> SSHHandover? {
        await .make(try SSHTarget(name, options: options), lang: "C.UTF-8", hub: hub.flatMap { Self.config([$0]) }) { Self.config($0) }
    }

    @Test func ways() async throws {
        let plain = try #require(try await make("box"))
        #expect([plain.host, plain.user, plain.keyName] == ["box", "me", "box"] && plain.jumps.isEmpty)
        // Names of the user's config mean nothing on another machine.
        let inner = try #require(try await make("inner"))
        #expect(inner.jumps.map(\.spec) == ["door@gate.example.org:2222"])
        #expect(inner.keyNames == ["10.0.0.5", "[gate.example.org]:2222"] && inner.through == [["--", "gate"]])
        #expect(try await make("deep")?.jumps.map(\.spec) == ["door@gate.example.org:2222", "me@10.0.0.5:22", "x@10.0.1.1:22"])
        // The way that carTerm builds for connections saved in it.
        let chain = try #require(SSHProxy.chain(proxy: nil, jumps: [.init(user: "a", host: "h1", identityFile: "/k 1"), .init(host: "gate")]))
        #expect(try await make("saved", ["-o", "HostName=h3", "-o", "ProxyCommand=\(chain)"])?.jumps.map(\.spec) == ["a@h1:22", "door@gate.example.org:2222"])
    }

    @Test func fromTheMachineItself() async throws {
        #expect(try await make("behind")?.jumps.map(\.spec) == ["linos@192.168.1.5:22"])
        #expect(try await make("behind", hub: "nas")?.jumps.isEmpty == true)
        #expect(try await make("inner", hub: "nas")?.jumps.count == 1)
    }

    @Test func onlyFromThisMac() async throws {
        for n in ["socks", "vm"] { #expect(try await make(n) == nil) }
        #expect(try await SSHHandover.make(SSHTarget(container: ContainerRef(name: "db")), lang: nil, hub: nil) { Self.config($0) } == nil)
    }

    @Test func theFile() async throws {
        let all = [try #require(try await make("inner")), try #require(try await make("box"))]
        let text = SSHHandover.config(all)
        #expect(text.contains("\nHost inner\n  HostName 10.0.0.5\n  Port 22\n  HostKeyAlias 10.0.0.5\n  User me\n  ProxyJump door@gate.example.org:2222\n  SetEnv LANG=C.UTF-8\n  ControlPath \"{}/m-"))
        // The same names, other addresses: never the connection of before.
        let path = { (s: String) in s.split(separator: "\n").filter { $0.contains("ControlPath") } }
        #expect(Set(path(text)).count == 2)
        #expect(path(SSHHandover.config([all[1].at(HostAddress("100.64.0.9")!)])) != path(SSHHandover.config([all[1]])))
        // ssh reads it as it is meant.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try text.replacingOccurrences(of: "{}", with: dir.path).write(to: file, atomically: true, encoding: .utf8)
        let r = await ProcessSSHRunner().run(["-F", file.path, "-G", "--", "inner"])
        let c = SSHEffectiveConfig(sshGOutput: r.stdout)
        #expect(r.status == 0 && c.hostname == "10.0.0.5" && c.proxyJump == "door@gate.example.org:2222" && c.identityFiles == ["\(dir.path)/key"])
    }

    @Test func knownKeys() {
        #expect(SSHHandover.known("# Host box found: line 3\n|1|abc=|def= ssh-ed25519 AAAA\nbox ssh-rsa BBBB\n") == ["|1|abc=|def= ssh-ed25519 AAAA", "box ssh-rsa BBBB"])
    }
}
