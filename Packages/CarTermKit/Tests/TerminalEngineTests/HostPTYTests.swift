import Foundation
import Testing
@testable import TerminalEngine

@Suite struct HostLaunchTests {
    let user = HostLaunch.User(name: "alice", home: "/Users/alice", shell: "/bin/zsh")

    @Test func loginShellLikeLibghostty() {
        #expect(HostLaunch.argv(command: nil, user: user, hushLogin: false)
            == ["/usr/bin/login", "-flp", "alice", "/bin/bash", "--noprofile", "--norc", "-c", "exec -l /bin/zsh"])
        #expect(HostLaunch.argv(command: "/usr/bin/ssh -t -- nas", user: user, hushLogin: true)
            == ["/usr/bin/login", "-q", "-flp", "alice", "/bin/bash", "--noprofile", "--norc", "-c", "exec -l /usr/bin/ssh -t -- nas"])
    }

    @Test func environment() {
        let base = ["PATH": "/usr/bin", "ZDOTDIR": "/Users/alice/.config/zsh", "TERM": "dumb"]
        let local = HostLaunch.environment(base: base, command: nil, user: user, version: "1.3", integrationDir: "/R/si",
                                           extra: ["CARTERM_AGENT_SOCKET": "/s"])
        #expect(local["TERM"] == "xterm-256color")
        #expect(local["COLORTERM"] == "truecolor")
        #expect(local["TERM_PROGRAM"] == "ghostty")
        #expect(local["TERM_PROGRAM_VERSION"] == "1.3")
        #expect(local["ZDOTDIR"] == "/R/si/zsh")
        #expect(local["GHOSTTY_ZSH_ZDOTDIR"] == "/Users/alice/.config/zsh")
        #expect(local["CARTERM_AGENT_SOCKET"] == "/s")
        // A command (ssh) or another shell gets no zsh integration.
        let remote = HostLaunch.environment(base: base, command: "ssh nas", user: user, version: "1.3", integrationDir: "/R/si", extra: [:])
        #expect(remote["ZDOTDIR"] == "/Users/alice/.config/zsh")
        #expect(remote["GHOSTTY_ZSH_ZDOTDIR"] == nil)
        let bash = HostLaunch.environment(base: [:], command: nil, user: .init(name: "a", home: "/h", shell: "/bin/bash"),
                                          version: "1", integrationDir: "/R/si", extra: [:])
        #expect(bash["ZDOTDIR"] == nil)
        // Integration off (no resources dir).
        #expect(HostLaunch.environment(base: [:], command: nil, user: user, version: "1", integrationDir: nil, extra: [:])["ZDOTDIR"] == nil)
    }
}

@Suite struct HostPTYTests {
    final class Collected: @unchecked Sendable {
        let lock = NSLock()
        var data = Data()
        var exit: Int32?
    }

    func run(_ script: String, input: String? = nil) async -> (String, Int32?) {
        let c = Collected()
        guard let pty = HostPTY.spawn(argv: ["/bin/sh", "-c", script], environment: ["PATH": "/usr/bin:/bin"],
                                      cwd: "/tmp", cols: 101, rows: 33) else { return ("spawn failed", nil) }
        pty.start(output: { b in c.lock.withLock { c.data.append(contentsOf: b) } },
                  exit: { code, _ in c.lock.withLock { c.exit = code } })
        if let input { pty.write(Data(input.utf8)) }
        for _ in 0..<200 {
            if c.lock.withLock({ c.exit != nil }) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return c.lock.withLock { (String(decoding: c.data, as: UTF8.self), c.exit) }
    }

    @Test func outputSizeCwdAndExitCode() async {
        let (out, code) = await run("printf 'hi\\n'; stty size; pwd; exit 3")
        #expect(out.contains("hi"))
        #expect(out.contains("33 101"))
        #expect(out.contains("/tmp") || out.contains("/private/tmp"))
        #expect(code == 3)
    }

    @Test func inputReachesTheChild() async {
        let (out, code) = await run("read line; echo got:$line", input: "abc\n")
        #expect(out.contains("got:abc"))
        #expect(code == 0)
    }

    @Test func killedChildReports128PlusSignal() async {
        let (_, code) = await run("kill -TERM $$")
        #expect(code == Int32(143))   // 128 + SIGTERM
    }
}
