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
        // The host's own address answers: chosen, without waiting for the others.
        let start = ContinuousClock.now
        #expect(await AddressChooser.firstReachable(list, probe: fake(["a": (true, 10), "b": (true, 5), "c": (false, 900)])) == 0)
        #expect(ContinuousClock.now - start < .milliseconds(500))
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
    }
}
