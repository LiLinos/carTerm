import Testing
@testable import SSHControl

@Suite struct PortForwardTests {
    @Test func specsBindLoopbackOnly() {
        #expect(PortForward.local(8080, 3000).spec == "127.0.0.1:8080:localhost:3000")
        #expect(PortForward(kind: .remote, listenPort: 9000, host: "localhost", hostPort: 5173).spec == "9000:localhost:5173")
        #expect(PortForward(kind: .dynamic, listenPort: 1080).spec == "127.0.0.1:1080")
        #expect(PortForward.local(5432, to: "100.95.104.32", 5432).spec == "127.0.0.1:5432:100.95.104.32:5432")
        #expect(PortForward.local(8080, to: "::1", 80).spec == "127.0.0.1:8080:[::1]:80")
    }

    @Test func forwardAndCancelGoThroughTheMaster() throws {
        let t = try SSHTarget("nas")
        let f = PortForward.local(8384, 8384)
        #expect(SSHCommandLine.forwardArguments(t, controlPath: "/cp/%C", .forward, f) ==
                ["-o", "ControlPath=/cp/%C", "-O", "forward", "-L", "127.0.0.1:8384:localhost:8384", "--", "nas"])
        #expect(SSHCommandLine.forwardArguments(t, controlPath: "/cp/%C", .cancel, PortForward(kind: .dynamic, listenPort: 1080)) ==
                ["-o", "ControlPath=/cp/%C", "-O", "cancel", "-D", "127.0.0.1:1080", "--", "nas"])
    }

    /// For the service, which puts in what is to be done and where to (§22.12).
    @Test func aSocketThatLeadsToAProgram() throws {
        let l = try #require(SSHCommandLine.lead(try SSHTarget("nas"), controlPath: "/cp/%C", "forward", "/d/door-1:localhost:5173"))
        #expect(l.executable == SSHCommandLine.sshPath && l.arguments == ["-o", "ControlPath=/cp/%C", "-O", "forward", "-L", "/d/door-1:localhost:5173", "--", "nas"])
    }

    @Test func validation() {
        #expect(PortForward.local(8080, 3000).isValid)
        #expect(!PortForward.local(0, 3000).isValid)
        #expect(!PortForward.local(8080, 70000).isValid)
        #expect(!PortForward.local(8080, to: "a b", 80).isValid)
        #expect(!PortForward.local(8080, to: "x;rm", 80).isValid)
        #expect(!PortForward.local(8080, to: "", 80).isValid)
        #expect(PortForward(kind: .dynamic, listenPort: 1080, host: "", hostPort: 0).isValid)
    }
}
