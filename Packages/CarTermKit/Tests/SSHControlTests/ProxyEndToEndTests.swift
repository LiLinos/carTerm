import Foundation
import Testing
@testable import SSHControl

/// Real ssh, shell and nc through real proxies (technical-design.md §5.10). Needs the
/// throwaway sshd and proxies that Scripts/dev/proxy-e2e.sh starts; skipped otherwise.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CARTERM_PROXY_E2E"] != nil))
struct ProxyEndToEndTests {
    let env = ProcessInfo.processInfo.environment
    var dir: String { env["CARTERM_PROXY_E2E"] ?? "" }
    /// `/usr/bin/ssh -F <test config>`: its own key and known_hosts, never ~/.ssh.
    var ssh: String { dir + "/ssh-t" }
    let sshdPort = 22422
    let proxies: [(SSHProxy.Kind, Int)] = [(.http, 23128), (.socks5, 21080), (.socks4, 21081)]

    func run(_ proxyCommand: String, shell: String) throws -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ssh)
        p.arguments = ["-o", "HostName=127.0.0.1", "-o", "Port=\(sshdPort)", "-o", "User=\(NSUserName())",
                       "-o", "ConnectTimeout=10", "-o", "ProxyCommand=\(proxyCommand)", "--", "e2e", "echo ok"]
        var e = env
        e["SHELL"] = shell
        p.environment = e
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let r = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (p.terminationStatus, o, r)
    }

    func lastProxyLogLine() -> String {
        let log = (try? String(contentsOfFile: dir + "/proxy.log", encoding: .utf8)) ?? ""
        return log.split(separator: "\n").last.map(String.init) ?? ""
    }

    /// The first jump host is `localhost` and the second `127.0.0.1`, so the proxy log shows
    /// which hop the proxy carried.
    var hops: [SSHProxy.Hop] {
        [.init(user: NSUserName(), host: "localhost", port: sshdPort), .init(host: "127.0.0.1", port: sshdPort)]
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash", "/bin/sh"])
    func proxiesAndJumpHosts(shell: String) throws {
        for (kind, port) in proxies {
            let proxy = SSHProxy(kind, "127.0.0.1:\(port)")
            for n in 0...2 {
                let r = try run(proxy.proxyCommand(jumps: Array(hops.prefix(n)), ssh: ssh), shell: shell)
                #expect(r.status == 0 && r.out == "ok\n", "\(kind) jumps=\(n) \(shell): \(r.err)")
                // SOCKS4 has no host names: nc resolves localhost first.
                let first = n == 0 ? "127.0.0.1:\(sshdPort)" : (kind == .socks4 ? "127.0.0.1:\(sshdPort)" : "localhost:\(sshdPort)")
                #expect(lastProxyLogLine() == "\(kind == .http ? "http" : kind.rawValue) \(first)", "\(kind) jumps=\(n)")
            }
        }
    }

    @Test func customCommandThroughTwoJumps() throws {
        let proxy = SSHProxy(.command, "/usr/bin/nc -X 5 -x 127.0.0.1:21080 %h %p")
        let r = try run(proxy.proxyCommand(jumps: hops, ssh: ssh), shell: "/bin/zsh")
        #expect(r.status == 0 && r.out == "ok\n", "\(r.err)")
        #expect(lastProxyLogLine() == "socks5 localhost:\(sshdPort)")
    }

    @Test func jumpHostWithItsOwnKey() throws {
        // A jump host saved in carTerm brings its key; the path has a space (§5.10).
        let key = dir + "/hop keys/k"
        let hop = SSHProxy.Hop(user: NSUserName(), host: "localhost", port: sshdPort, identityFile: key)
        let r = try run(try #require(SSHProxy.chain(proxy: nil, jumps: [hop], ssh: ssh)), shell: "/bin/zsh")
        #expect(r.status == 0 && r.out == "ok\n", "\(r.err)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-lf", key + ".pub"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let fingerprint = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ")[1]
        let log = (try? String(contentsOfFile: dir + "/sshd.log", encoding: .utf8)) ?? ""
        #expect(log.contains("Accepted publickey") && log.contains(fingerprint), "the hop did not log in with its own key")
    }

    @Test func savedHostOptionsWork() throws {
        // No jump hosts: the options SavedHost generates, as they are.
        let h = SavedHost(name: "e2e", hostName: "127.0.0.1", user: NSUserName(), port: sshdPort,
                          proxy: SSHProxy(.socks5, "127.0.0.1:21080"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ssh)
        p.arguments = try h.target().destination + ["echo ok"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "ok\n")
    }

    @Test func sshGReportsTheCommandForTheSummary() throws {
        let proxy = SSHProxy(.http, "127.0.0.1:23128")
        let cmd = proxy.proxyCommand(jumps: [.init(user: "ops", host: "bastion", port: 2200)])
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-F", "/dev/null", "-G", "-o", "HostName=db-01", "-o", "User=pg", "-o", "ProxyCommand=\(cmd)", "--", "db"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let c = SSHEffectiveConfig(sshGOutput: String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        #expect(c.summary == "pg@db-01 via ops@bastion:2200 · HTTP 代理 127.0.0.1:23128")
    }
}
