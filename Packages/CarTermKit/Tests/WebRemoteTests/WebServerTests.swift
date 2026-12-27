import Foundation
import Network
import Testing
@testable import WebRemote

/// The server as a browser meets it, on this Mac only.
@Suite(.serialized) struct WebServerTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [String] = [], _peer: WebServer.Peer?
        func add(_ e: WebServer.Event) {
            lock.withLock {
                switch e {
                case .connected(let p): _events.append("connected"); _peer = p
                case .request(_, let r): _events.append("\(r)")
                case .disconnected: _events.append("disconnected")
                case .paired(let d): _events.append("paired \(d.name)")
                }
            }
        }
        var events: [String] { lock.withLock { _events } }
        var peer: WebServer.Peer? { lock.withLock { _peer } }
        func wait(_ n: Int) async { for _ in 0..<400 where events.count < n { try? await Task.sleep(for: .milliseconds(5)) } }
    }

    private func server(_ log: Log) async throws -> (WebServer, String) {
        let s = WebServer(devices: WebDevices(saved: nil, save: { _ in }), language: { "zh" },
                          files: { $0 == "/" ? WebFile(data: Data("<!doctype html>".utf8), type: "text/html; charset=utf-8") : nil },
                          pictures: { $0 == "abc" ? WebFile(data: Data("PNG".utf8), type: "image/png") : nil }, event: { log.add($0) })
        let port = try await s.start(port: 0)
        s.serve(under: ["mac.example.ts.net"])
        return (s, "127.0.0.1:\(port)")
    }

    private func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }

    private func ask(_ address: String, _ path: String, _ headers: [String: String] = [:], post: String? = nil) async throws -> (Int, String, HTTPURLResponse) {
        var r = URLRequest(url: URL(string: "http://\(address)\(path)")!)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let post { r.httpMethod = "POST"; r.httpBody = Data(post.utf8) }
        let (d, a) = try await session().data(for: r)
        let h = a as! HTTPURLResponse
        return (h.statusCode, String(decoding: d, as: UTF8.self), h)
    }

    @Test func thePageAndPairing() async throws {
        let log = Log()
        let (s, a) = try await server(log)
        defer { s.stop() }
        let page = try await ask(a, "/")
        #expect(page.0 == 200 && page.1 == "<!doctype html>")
        #expect(page.2.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("default-src 'none'") == true)
        let tag = try #require(page.2.value(forHTTPHeaderField: "ETag"))
        #expect(try await ask(a, "/", ["If-None-Match": tag]).0 == 304)
        #expect(try await ask(a, "/../secret").0 == 404)
        // Under another site's name.
        #expect(try await ask(a, "/", ["Host": "evil.example"]).0 == 403)
        #expect(try await ask(a, "/", ["Host": "mac.example.ts.net"]).0 == 200)
        #expect(try await ask(a, "/api/session").1 == #"{"lang":"zh","paired":false}"#)

        let code = s.devices.showCode().digits, own = ["Origin": "http://\(a)"]
        // Another page's request, right code or not.
        #expect(try await ask(a, "/api/pair", ["Origin": "https://evil.example"], post: #"{"code":"\#(code)"}"#).0 == 403)
        #expect(try await ask(a, "/api/pair", post: #"{"code":"\#(code)"}"#).0 == 403)
        #expect(s.devices.shownCode != nil)
        let wrong = try await ask(a, "/api/pair", own, post: #"{"code":"x"}"#)
        #expect(wrong.0 == 403 && wrong.1 == #"{"error":"wrong"}"#)
        let paired = try await ask(a, "/api/pair", own, post: #"{"code":"\#(code)","name":"iPhone"}"#)
        #expect(paired.0 == 200)
        let cookie = try #require(paired.2.value(forHTTPHeaderField: "Set-Cookie"))
        // What a terminal shows is for paired devices.
        let allowed = ["Cookie": String(cookie.prefix { $0 != ";" })]
        #expect(try await ask(a, "/api/picture/abc").0 == 401)
        let picture = try await ask(a, "/api/picture/abc", allowed)
        #expect(picture.0 == 200 && picture.1 == "PNG" && picture.2.value(forHTTPHeaderField: "Content-Type") == "image/png")
        #expect(try await ask(a, "/api/picture/abd", allowed).0 == 404)
        #expect(cookie.contains("HttpOnly") && cookie.contains("SameSite=Strict") && !cookie.contains("Secure"))
        let mine = String(cookie.prefix { $0 != ";" })
        #expect(try await ask(a, "/api/session", ["Cookie": mine]).1 == #"{"lang":"zh","paired":true}"#)
        #expect(log.events == ["paired iPhone"])
        // Through Tailscale the browser speaks https.
        let c2 = s.devices.showCode().digits
        let remote = try await ask(a, "/api/pair", ["Host": "mac.example.ts.net", "Origin": "https://mac.example.ts.net"], post: #"{"code":"\#(c2)"}"#)
        #expect(remote.2.value(forHTTPHeaderField: "Set-Cookie")?.contains("Secure") == true)
    }

    private func socket(_ a: String, _ headers: [String: String]) -> URLSessionWebSocketTask {
        var r = URLRequest(url: URL(string: "ws://\(a)/ws")!)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let t = session().webSocketTask(with: r)
        t.resume()
        return t
    }

    @Test func aPairedPhoneTalks() async throws {
        let log = Log()
        let (s, a) = try await server(log)
        defer { s.stop() }
        guard case .success(let (secret, device)) = s.devices.pair(s.devices.showCode().digits, name: "iPad") else { Issue.record("not paired"); return }
        let cookie = "carterm=" + secret
        // Not paired; and a page of another site in the browser of one that is.
        for h in [["Origin": "http://\(a)"], ["Origin": "http://\(a)", "Cookie": "carterm=0"], ["Origin": "https://evil.example", "Cookie": cookie], ["Cookie": cookie]] {
            await #expect(throws: (any Error).self) { try await self.socket(a, h).receive() }
        }
        #expect(log.events.isEmpty)
        let t = socket(a, ["Origin": "http://\(a)", "Cookie": cookie])
        try await t.send(.string(#"{"t":"ping","n":3}"#))
        await log.wait(2)
        #expect(log.events == ["connected", "ping(3)"])
        let p = try #require(log.peer)
        p.send(.pong(3))
        p.send(frame: WebSocket.binary(Data(count: 70_000)))
        guard case .string(let pong) = try await t.receive(), case .data(let d) = try await t.receive() else { Issue.record("no answer"); return }
        #expect(pong == #"{"n":3,"t":"pong"}"# && d.count == 70_000)
        // Taken off the list: cut off at once.
        s.remove(device: device.id)
        await log.wait(3)
        #expect(log.events.last == "disconnected")
        await #expect(throws: (any Error).self) { try await self.socket(a, ["Origin": "http://\(a)", "Cookie": cookie]).receive() }
    }

    /// Nobody on the network can reach it, whatever address this Mac has there.
    @Test func onlyThisMac() async throws {
        let (s, a) = try await server(Log())
        defer { s.stop() }
        let port = a.split(separator: ":")[1]
        var list: UnsafeMutablePointer<ifaddrs>?
        getifaddrs(&list)
        defer { freeifaddrs(list) }
        var tried = 0, p = list
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let sa = i.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &name, 256, nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            guard host != "127.0.0.1" else { continue }
            tried += 1
            var r = URLRequest(url: URL(string: "http://\(host):\(port)/")!)
            r.timeoutInterval = 2
            await #expect(throws: (any Error).self) { try await self.session().data(for: r) }
        }
        // Without a network there is nothing to try.
        _ = tried
    }
}
