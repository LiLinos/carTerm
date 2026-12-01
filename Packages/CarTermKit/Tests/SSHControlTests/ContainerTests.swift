import Foundation
import Testing
@testable import SSHControl

@Suite struct ContainerTests {
    func sh(_ script: String) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-n", "-c", script]
        try p.run(); p.waitUntilExit()
        return p.terminationStatus
    }

    @Test func namesFollowDockerRules() throws {
        #expect(throws: Never.self) { try ContainerRef(name: "xv6") }
        #expect(throws: Never.self) { try ContainerRef(name: "friendly_bohr", context: "orbstack", user: "vscode") }
        for bad in ["", "-x", "a b", "a;b", "a/b", "_x"] {
            #expect(throws: ContainerRef.ValidationError.self) { try ContainerRef(name: bad) }
        }
        #expect(throws: ContainerRef.ValidationError.self) { try ContainerRef(name: "x", user: "-u") }
        #expect(throws: ContainerRef.ValidationError.self) { try ContainerRef(name: "x", context: "a b") }
    }

    @Test func targetCarriesTheContainer() throws {
        let t = SSHTarget(container: try ContainerRef(name: "xv6"))
        #expect(t.value == "docker:xv6")
        #expect(t.isContainer)
        #expect(try SSHTarget("docker_NAS").isContainer == false)
        #expect(t != (try SSHTarget("docker:xv6")))
    }

    @Test func invocationsUseDocker() throws {
        let c = try ContainerRef(name: "xv6", context: "orbstack", user: "dev")
        let t = SSHTarget(container: c)
        let e = SSHCommandLine.exec(t, controlPath: "/x/%C", command: "uptime")
        #expect(e.arguments == ["--context", "orbstack", "exec", "-i", "-u", "dev", "xv6", "sh", "-c", "uptime"])
        #expect(e.executable.hasSuffix("/docker"))
        #expect(SSHCommandLine.check(t, controlPath: "").arguments == ["--context", "orbstack", "container", "inspect", "-f", "{{.State.Running}}", "xv6"])
        #expect(SSHCommandLine.closeMaster(t, controlPath: "") == nil)
        #expect(SSHCommandLine.sftp(t, controlPath: "").arguments.prefix(7) == ["--context", "orbstack", "exec", "-i", "-u", "dev", "xv6"])
        // SSH targets are unchanged.
        let s = try SSHTarget("h")
        #expect(SSHCommandLine.exec(s, controlPath: "/x/%C", command: "uptime")
                == Invocation("/usr/bin/ssh", SSHCommandLine.execArguments(s, controlPath: MasterSocket.path(for: s, pattern: "/x/%C"), command: "uptime")))
    }

    @Test func checkNeedsTrueForContainers() throws {
        let t = SSHTarget(container: try ContainerRef(name: "xv6"))
        #expect(SSHCommandLine.checkSucceeded(t, SSHRunResult(status: 0, stdout: "true\n")))
        #expect(!SSHCommandLine.checkSucceeded(t, SSHRunResult(status: 0, stdout: "false\n")))
        #expect(!SSHCommandLine.checkSucceeded(t, SSHRunResult(status: 1)))
        #expect(SSHCommandLine.checkSucceeded(try SSHTarget("h"), SSHRunResult(status: 0)))
    }

    @Test func scriptsAreValidShell() throws {
        let c = try ContainerRef(name: "xv6", user: "dev")
        #expect(try sh(Docker.shellScript) == 0)
        #expect(try sh(Docker.sftpServerScript) == 0)
        let term = Docker.terminalScript(c, environment: [("LANG", "C.UTF-8"), ("LC_CARTERM_SESSION", "ab-12")])
        #expect(try sh(term) == 0)
        #expect(term.contains(" start xv6 >/dev/null && "))
        #expect(term.contains("exec -it -e LANG=C.UTF-8 -e LC_CARTERM_SESSION=ab-12 -u dev xv6 sh -c "))
        let tmux = Docker.terminalScript(c, environment: [], command: "tmux new -A -s main")
        #expect(tmux.hasSuffix("xv6 sh -c 'tmux new -A -s main'"))
    }

    @Test func parsesTheList() {
        let meta = #"[{"postCreateCommand":"x"},{"remoteUser":"vscode"}]"#
        let out = "xv6\texited\tubuntu:24.04\t\t\nfriendly_bohr\trunning\tvsc-cs336-86a1\t/Users/a/cs336\t\(meta)\nbad name\trunning\timg\t\t\n"
        let l = Docker.parseList(out, context: "orbstack")
        #expect(l.map(\.ref.name) == ["friendly_bohr", "xv6"])
        #expect(l[0].running && !l[1].running)
        #expect(l[0].ref.user == "vscode" && l[1].ref.user == nil)
        #expect(l[0].ref.context == "orbstack")
        #expect(l[1].image == "ubuntu:24.04")
        #expect(l[1].summary == "ubuntu:24.04")
        #expect(l[0].summary == "开发容器 cs336")
    }

    @Test func eventsAreFilteredToListChanges() {
        let a = Docker.eventsInvocation(context: "orbstack").arguments
        #expect(a.prefix(5) == ["--context", "orbstack", "events", "--filter", "type=container"])
        #expect(a.contains("event=create") && a.contains("event=destroy") && a.contains("event=die"))
        #expect(!a.contains { $0.contains("exec") })
    }

    @Test func remoteUserFromMetadata() {
        #expect(Docker.remoteUser(fromMetadata: #"[{"containerUser":"a"},{"remoteUser":"b"}]"#) == "b")
        #expect(Docker.remoteUser(fromMetadata: #"[{"containerUser":"a"}]"#) == "a")
        #expect(Docker.remoteUser(fromMetadata: #"{"remoteUser":"root"}"#) == "root")
        #expect(Docker.remoteUser(fromMetadata: "") == nil)
        #expect(Docker.remoteUser(fromMetadata: #"[{"remoteUser":"a b"}]"#) == nil)
    }
}
