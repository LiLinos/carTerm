import Darwin
import Foundation
import SSHControl

/// Which of a host's addresses this connection takes (technical-design.md §5.12).
public enum AddressChooser {
    /// What `ssh -G` says of the host's own address and how it is reached.
    public struct Host: Equatable, Sendable {
        public var hostname: String
        public var port: Int
        /// Through a jump host or a proxy: the Mac cannot try the addresses itself.
        public var indirect: Bool

        public init(hostname: String, port: Int = 22, indirect: Bool = false) {
            self.hostname = hostname
            self.port = port
            self.indirect = indirect
        }

        public init?(_ c: SSHEffectiveConfig) {
            guard let h = c.hostname, !h.isEmpty else { return nil }
            self.init(hostname: h, port: c.port ?? 22, indirect: c.proxyJump != nil || c.proxyCommand != nil)
        }
    }

    /// The addresses in the order they are preferred: the host's own, then the alternates
    /// (an alternate without a port takes the host's).
    public static func candidates(_ host: Host, alternates: [HostAddress]) -> [HostAddress] {
        var list = [HostAddress(host: host.hostname, port: host.port)]
        for a in alternates {
            let c = HostAddress(host: a.host, port: a.port ?? host.port)
            if !list.contains(c) { list.append(c) }
        }
        return list
    }

    /// The route for candidate `i` (0: the host's own way, nothing added).
    public static func route(_ i: Int, of list: [HostAddress], host: Host, timeout: Int? = nil) -> HostRoute? {
        guard i > 0, i < list.count else { return timeout.map { HostRoute(connectTimeout: $0) } }
        let a = list[i]
        return HostRoute(address: HostAddress(host: a.host, port: a.port == host.port ? nil : a.port),
                         hostKeyAlias: HostRoute.knownHostsName(host: host.hostname, port: host.port),
                         connectTimeout: timeout)
    }

    /// The first candidate, in order, that answers: probes all at once and returns as soon as
    /// every earlier one has failed; nil when none answers within `timeout`.
    public static func firstReachable(_ list: [HostAddress], timeout: Duration = .seconds(1),
                                      probe: @escaping @Sendable (HostAddress, Duration) async -> Bool = tcpReachable) async -> Int? {
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (i, a) in list.enumerated() { group.addTask { (i, await probe(a, timeout)) } }
            // A name that takes long to resolve does not hold the connection up: past the
            // timeout, what has not answered counts as not reachable.
            group.addTask { try? await Task.sleep(for: timeout + .milliseconds(200)); return (-1, false) }
            var answers = [Bool?](repeating: nil, count: list.count)
            for await (i, ok) in group {
                if i < 0 {
                    group.cancelAll()
                    return answers.firstIndex { $0 == true }
                }
                answers[i] = ok
                // The best still possible: the first one not known to have failed.
                if let first = answers.firstIndex(where: { $0 != false }), answers[first] == true {
                    group.cancelAll()
                    return first
                }
            }
            return nil
        }
    }

    /// A TCP connection to the address opens within `timeout` (nothing is sent).
    @Sendable public static func tcpReachable(_ a: HostAddress, _ timeout: Duration) async -> Bool {
        await Task.detached { connects(a.host, a.port ?? 22, ms: Int32(timeout.components.seconds * 1000 + timeout.components.attoseconds / 1_000_000_000_000_000)) }.value
    }

    static func connects(_ host: String, _ port: Int, ms: Int32) -> Bool {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return false }
        defer { freeaddrinfo(first) }
        let deadline = Date().addingTimeInterval(Double(ms) / 1000)
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let ai = p {
            defer { p = ai.pointee.ai_next }
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            if connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 { return true }
            guard errno == EINPROGRESS else { continue }
            let left = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, left) == 1 else { continue }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
            if err == 0 { return true }
        }
        return false
    }

    /// The terminal's ssh gave up (status 255) before the connection was made, and this is
    /// what it printed: worth the next address? Yes for a network failure, and yes when it
    /// said nothing at all — with ControlPersist, ssh's own complaints while connecting (and a
    /// jump host's) go nowhere. No once anything about logging in was shown: a password
    /// asked for, refused, a host key — another address would not help.
    public static func worthNextAddress(_ output: String) -> Bool {
        if showsLogin(output) { return false }
        return isNetworkFailure(output) || output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The server was reached and it came to logging in: a password or passphrase asked
    /// for, a login refused, a host key in question.
    public static func showsLogin(_ output: String) -> Bool {
        let t = output.lowercased()
        return ["password", "passphrase", "permission denied", "host key", "authentication", "verification code", "denied"]
            .contains { t.contains($0) }
    }

    /// Words ssh prints when it never reached the server, as opposed to being refused by it
    /// (a password, a key): the next address is worth trying (§5.12, through a jump host).
    public static func isNetworkFailure(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["connection refused", "timed out", "no route to host", "host is down", "network is unreachable", "network is down",
                "could not resolve hostname", "open failed", "stdio forwarding failed", "connection closed by", "connection reset",
                "kex_exchange_identification"].contains { t.contains($0) }
            && !t.contains("permission denied") && !t.contains("host key verification failed")
    }
}
