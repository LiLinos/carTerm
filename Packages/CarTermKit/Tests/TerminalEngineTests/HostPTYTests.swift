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

    /// What a program writes line by line arrives line by line, for the colouring (§4.8): the
    /// kernel alone hands it on in pieces of a few bytes.
    @Test func outputComesInWholeLines() async {
        final class Chunks: @unchecked Sendable { let lock = NSLock(); var all: [Data] = []; var done = false }
        let c = Chunks()
        let script = "i=0; while [ $i -lt 600 ]; do echo \"line $i of what a program has to say\"; i=$((i+1)); done"
        guard let pty = HostPTY.spawn(argv: ["/bin/sh", "-c", script], environment: [:], cwd: "/", cols: 80, rows: 24) else {
            Issue.record("spawn failed"); return
        }
        pty.start(output: { b in c.lock.withLock { c.all.append(Data(b)) } }, exit: { _, _ in c.lock.withLock { c.done = true } })
        for _ in 0..<500 where !c.lock.withLock({ c.done }) { try? await Task.sleep(for: .milliseconds(10)) }
        let chunks = c.lock.withLock { c.all }
        // macOS writes the return of a line twice where its buffer fills up right behind it and
        // the reader is late; on a screen that makes no difference.
        #expect(String(decoding: chunks.reduce(Data(), +), as: UTF8.self).replacingOccurrences(of: "\r\r\n", with: "\r\n")
            == (0..<600).map { "line \($0) of what a program has to say\r\n" }.joined())
        let cut = chunks.filter { $0.last != 0x0A }.count
        // A read goes on for 2 ms at most (§4.7): while the program writes for longer than that,
        // one can end inside a line. Some of the 600, where the kernel alone cuts nearly all.
        #expect(cut <= 20, "\(cut) of \(chunks.count) reads end inside a line")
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

    /// As ssh and sudo ask for a password.
    @Test func aPasswordIsBeingAskedFor() async {
        guard let pty = HostPTY.spawn(argv: ["/bin/sh", "-c", "read a; stty -echo; read b; stty raw; sleep 5"], environment: ["PATH": "/usr/bin:/bin"],
                                      cwd: "/tmp", cols: 80, rows: 24) else { Issue.record("spawn failed"); return }
        pty.start(output: { _ in }, exit: { _, _ in })
        defer { pty.terminate() }
        func becomes(_ v: Bool) async -> Bool {
            for _ in 0..<200 where pty.readsSecret != v { try? await Task.sleep(for: .milliseconds(10)) }
            return pty.readsSecret == v
        }
        #expect(!pty.readsSecret)
        pty.write(Data("x\n".utf8))
        #expect(await becomes(true))
        pty.write(Data("secret\n".utf8))
        #expect(await becomes(false))
    }

    @Test func killedChildReports128PlusSignal() async {
        let (_, code) = await run("kill -TERM $$")
        #expect(code == Int32(143))   // 128 + SIGTERM
    }
}
