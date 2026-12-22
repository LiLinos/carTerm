import Foundation
import SSHControl
import Testing
@testable import SessionCore

/// Records ssh invocations; `-O forward` fails for listed specs, `-O check` always passes.
final class ForwardRunner: SSHRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    var failing: Set<String> = []
    var listenOutput = ""

    func run(_ a: [String]) async -> SSHRunResult {
        lock.withLock {
            _calls.append(a)
            if let i = a.firstIndex(of: "-O"), a[i + 1] == "forward", failing.contains(a[i + 3]) {
                return SSHRunResult(status: 255, stderr: "mux_client_forward: forwarding request failed: Port forwarding failed")
            }
            if a.contains(where: { $0.contains("ss -Hltnp") }) { return SSHRunResult(status: 0, stdout: listenOutput) }
            return SSHRunResult(status: 0)
        }
    }

    var calls: [[String]] { lock.withLock { _calls } }
    var forwardOps: [String] {
        calls.compactMap { a in a.firstIndex(of: "-O").flatMap { i in a[i + 1] == "check" ? nil : "\(a[i + 1]) \(a[i + 3])" } }
    }
}

@MainActor @Suite struct PortForwardsTests {
    func make(_ runner: ForwardRunner, saved: [SavedForward] = []) throws -> (PortForwards, HostConnection, SettingsStore) {
        let d = InMemoryDefaults()
        let store = SettingsStore(defaults: d)
        if !saved.isEmpty { store.setHostSettings(HostSettings(forwards: saved), for: "nas") }
        var timing = HostConnection.Timing()
        timing.keepaliveInterval = .seconds(60)
        let conn = HostConnection(target: try SSHTarget("nas"), controlPath: "/cp/%C", runner: runner, timing: timing)
        let pf = PortForwards(target: try SSHTarget("nas"), controlPath: "/cp/%C", runner: runner, store: store, connection: conn)
        pf.isLocalPortFree = { $0 != 9999 }
        return (pf, conn, store)
    }

    func settle() async { for _ in 0..<20 { await Task.yield(); try? await Task.sleep(for: .milliseconds(2)) } }

    @Test func startNeedsAConnection() async throws {
        let r = ForwardRunner()
        let (pf, _, _) = try make(r)
        let err = await pf.add(.local(8080, 3000))
        #expect(err != nil && pf.items.first?.state == .failed("未连接"))
        #expect(r.forwardOps.isEmpty)
    }

    @Test func startStopAndSavedList() async throws {
        let r = ForwardRunner()
        let (pf, conn, store) = try make(r)
        conn.send(.checkSucceeded)
        #expect(await pf.add(.local(8080, 3000)) == nil)
        #expect(pf.items.map(\.state) == [.running] && pf.runningCount == 1)
        #expect(store.hostSettings(for: "nas").forwards == [SavedForward(.local(8080, 3000))])
        await pf.stop(.local(8080, 3000))
        #expect(pf.items.map(\.state) == [.stopped])
        #expect(r.forwardOps == ["forward 127.0.0.1:8080:localhost:3000", "cancel 127.0.0.1:8080:localhost:3000"])
        await pf.remove(.local(8080, 3000))
        #expect(pf.items.isEmpty && store.hostSettings(for: "nas").forwards.isEmpty)
    }

    @Test func busyLocalPortIsRefusedLocally() async throws {
        let r = ForwardRunner()
        let (pf, conn, _) = try make(r)
        conn.send(.checkSucceeded)
        let err = await pf.add(.local(9999, 3000))
        #expect(err == "本机端口 9999 已被占用")
        #expect(r.forwardOps.isEmpty)
        // A remote forward's listening port is on the server: no local check.
        #expect(await pf.add(PortForward(kind: .remote, listenPort: 9999, host: "localhost", hostPort: 22)) == nil)
    }

    /// The master outlived carTerm and has the forwarding still: its port is taken, by it.
    @Test func runningOnesAreTakenOver() async throws {
        let runner = ForwardRunner(), f = PortForward.local(8080, 80)
        let (p, conn, _) = try make(runner, saved: [SavedForward(f, autoStart: true)])
        p.isLocalPortFree = { _ in false }
        p.running = [f]
        conn.send(.terminalStarted)
        for _ in 0..<100 where !p.isConnected { await settle() }
        await settle()
        #expect(p.items.map(\.state) == [.running])
        #expect(p.running == [f])
    }

    @Test func sshFailureIsReported() async throws {
        let r = ForwardRunner()
        r.failing = ["127.0.0.1:8080:localhost:3000"]
        let (pf, conn, _) = try make(r)
        conn.send(.checkSucceeded)
        let err = await pf.add(.local(8080, 3000))
        #expect(err?.contains("forwarding request failed") == true)
        if case .failed = pf.items.first?.state {} else { Issue.record("expected failed") }
    }

    @Test func reconnectRestoresRunningAndAutoStart() async throws {
        let r = ForwardRunner()
        let auto = SavedForward(.local(5432, 5432), autoStart: true)
        let (pf, conn, _) = try make(r, saved: [auto, SavedForward(.local(8081, 81))])
        conn.send(.checkSucceeded)                       // ready: auto-start applies
        await settle()
        #expect(r.forwardOps == ["forward 127.0.0.1:5432:localhost:5432"])
        _ = await pf.start(.local(8081, 81))
        conn.send(.checkFailed)                          // master gone
        #expect(pf.items.map(\.state) == [.stopped, .stopped])
        conn.send(.checkSucceeded)                       // back
        await settle()
        #expect(pf.items.map(\.state) == [.running, .running])
        #expect(r.forwardOps.suffix(2) == ["forward 127.0.0.1:5432:localhost:5432", "forward 127.0.0.1:8081:localhost:81"])
        // A stopped one stays stopped after a reconnect.
        await pf.stop(.local(8081, 81))
        conn.send(.checkFailed); conn.send(.checkSucceeded)
        await settle()
        #expect(pf.items.map(\.state) == [.running, .stopped])
    }

    @Test func listenersAndSuggestions() async throws {
        let r = ForwardRunner()
        r.listenOutput = "LISTEN 0 511 [::]:3000 [::]:* users:((\"node\",pid=9,fd=20))\nLISTEN 0 128 0.0.0.0:22 0.0.0.0:*\n"
        let (pf, conn, _) = try make(r)
        #expect(await pf.listeners() == .failure(.notConnected))
        conn.send(.checkSucceeded)
        let l = try #require(try? await pf.listeners().get())
        #expect(l.map(\.port) == [22, 3000])
        #expect(pf.suggestedForward(for: l[1]) == .local(3000, 3000))
        #expect(pf.suggestedForward(for: l[0]) == .local(8022, 22))   // privileged → +8000
        pf.isLocalPortFree = { $0 != 3000 }
        #expect(pf.suggestedForward(for: l[1]) == .local(3001, 3000))
    }

    @Test func localPortCheckWorks() throws {
        // Bind a real socket, then the check must see the port as busy.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        #expect(ok)
        let port = Int(UInt16(bigEndian: addr.sin_port))
        #expect(!PortForwards.localPortFree(port))
    }

    /// A port taken on ::1 only (Node's `localhost`) is not free either: the browser opening
    /// `localhost:port` would reach that, not a forward on 127.0.0.1.
    @Test func aPortTakenOnIPv6LoopbackIsNotFree() throws {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = 0
        addr.sin6_addr = in6addr_loopback
        var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        try #require(ok)
        #expect(!PortForwards.localPortFree(Int(UInt16(bigEndian: addr.sin6_port))))
    }

    /// ⌘ 点击服务器上的本机网址 (§5.7).
    @Test func aLoopbackURLGetsAForward() async throws {
        let r = ForwardRunner()
        let (pf, conn, store) = try make(r, saved: [SavedForward(.local(9999, 8888)), SavedForward(.local(7000, to: "10.0.0.5", 7000))])
        #expect(await pf.localPort(reaching: 3000) == .failure(.init(message: "未连接到 nas")))
        conn.send(.checkSucceeded)
        await settle()
        // New: same port; saved like one added by hand, not auto-started.
        #expect(await pf.localPort(reaching: 3000) == .success(3000))
        #expect(store.hostSettings(for: "nas").forwards.last == SavedForward(.local(3000, 3000)))
        // Running already: reused, nothing more sent.
        let sent = r.forwardOps.count
        #expect(await pf.localPort(reaching: 3000) == .success(3000))
        #expect(r.forwardOps.count == sent)
        // Stopped: started again.
        await pf.stop(.local(3000, 3000))
        #expect(await pf.localPort(reaching: 3000) == .success(3000))
        #expect(pf.items.first { $0.forward == .local(3000, 3000) }?.state == .running)
        // A saved one whose local port is taken here: a new one beside it. One to another
        // host on the same port is not the server's own.
        #expect(await pf.localPort(reaching: 8888) == .success(8888))
        #expect(await pf.localPort(reaching: 7000) == .success(7001))
        #expect(await pf.localPort(reaching: 80) == .success(8080))
    }
}

@Suite struct LoopbackURLTests {
    @Test func theServersOwnAddresses() {
        #expect(LoopbackURL.remotePort("http://localhost:5173/") == 5173)
        #expect(LoopbackURL.remotePort("http://127.0.0.1:8888/lab?token=abc") == 8888)
        #expect(LoopbackURL.remotePort("http://0.0.0.0:6006") == 6006)
        #expect(LoopbackURL.remotePort("http://[::1]:3000/x") == 3000)
        #expect(LoopbackURL.remotePort("https://LOCALHOST/") == 443)
        #expect(LoopbackURL.remotePort("ws://localhost/socket") == 80)
        #expect(LoopbackURL.remotePort("http://example.com:3000/") == nil)
        #expect(LoopbackURL.remotePort("http://10.0.0.5:3000/") == nil)
        #expect(LoopbackURL.remotePort("ftp://localhost:21/") == nil)
        #expect(LoopbackURL.remotePort("file:///tmp/x") == nil)
    }

    @Test func openedThroughThisMac() {
        #expect(LoopbackURL.throughLocal("http://127.0.0.1:8888/lab?token=abc#cell", port: 8889)?.absoluteString
                == "http://localhost:8889/lab?token=abc#cell")
        #expect(LoopbackURL.throughLocal("http://[::1]:3000/x", port: 3000)?.absoluteString == "http://localhost:3000/x")
        #expect(LoopbackURL.throughLocal("https://localhost/", port: 8443)?.absoluteString == "https://localhost:8443/")
    }
}
