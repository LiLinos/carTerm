import CryptoKit
import Foundation
import TerminalEngine
import Testing
import TestSupport
@testable import WebRemote

private let program = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path + "/../../../../build/service/carterm-service"

/// The page as a browser meets it, on this Mac only: the service as `make service` built it,
/// and carTerm behind it (technical-design.md §23.8). Not run where there is none.
@Suite(.serialized, .enabled(if: access(program, X_OK) == 0)) final class WebServerTests: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = [], _peers: [WebRelay.Peer] = [], _port: UInt16 = 0, _devices: [WebDevice] = []
    private var _streams: [UInt8: WebStream] = [:], _addresses: [WebAddress] = []
    private var line: ServiceWebLine?, relay: WebRelay!
    private let page = testFolder.path + "/page\(UInt32.random(in: 0 ... .max))"

    init() async throws {
        try FileManager.default.createDirectory(atPath: page + "/web/lib", withIntermediateDirectories: true)
        try Data("<!doctype html>".utf8).write(to: URL(fileURLWithPath: page + "/web/index.html"))
        try Data("secret".utf8).write(to: URL(fileURLWithPath: page + "/secret"))
        let service = try #require(ProgramService(program: program, path: page + "/s"))
        relay = WebRelay(send: { [unowned self] isBytes, d in let l = lock.withLock { line }; if isBytes { l?.send(bytes: d) } else { l?.send(d) } },
                         picture: { $0 == "abc" ? ("image/png", Data("PNG".utf8)) : nil }, event: { [unowned self] in add($0) })
        let first = WebRelay.Settings(page: page, lang: "zh", devices: [], tailscale: nil, awake: false).data
        // What comes before the line is there says nothing that is answered.
        let l = service.webLine(first, received: { [weak self] in self?.relay.received($0) }, over: { [weak self] in self?.note("over") })
        lock.withLock { line = l }
        for _ in 0..<400 where lock.withLock({ _port }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(port != 0)
    }
    deinit {
        line?.close()
        try? FileManager.default.removeItem(atPath: page)
    }

    private func note(_ s: String) { lock.withLock { _events.append(s) } }
    private func add(_ e: WebRelay.Event) {
        lock.withLock {
            switch e {
            case .ready(let p): _port = p
            case .devices(let d): _devices = d
            case .address(let a): _addresses.append(a)
            case .broken(let s): _events.append("broken \(s)")
            case .used: _events.append("used")
            case .peer(let p, let here):
                if !_peers.contains(where: { $0 === p }) { _peers.append(p) }
                _events.append(here ? "here" : "away")
            case .request(_, let r): _events.append("\(r)")
            case .gone: _events.append("gone")
            }
        }
    }
    private var events: [String] { lock.withLock { _events } }
    private var peers: [WebRelay.Peer] { lock.withLock { _peers } }
    private var port: UInt16 { lock.withLock { _port } }
    private var address: String { "127.0.0.1:\(port)" }
    private func wait(_ n: Int) async { for _ in 0..<400 where events.count < n { try? await Task.sleep(for: .milliseconds(5)) } }

    /// Sees that it is sent elsewhere, and does not go.
    private final class Stays: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }
    private func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }
    private func ask(_ path: String, _ headers: [String: String] = [:], post: String? = nil) async throws -> (Int, String, HTTPURLResponse) {
        var r = URLRequest(url: URL(string: "http://\(address)\(path)")!)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let post { r.httpMethod = "POST"; r.httpBody = Data(post.utf8) }
        let (d, a) = try await session().data(for: r, delegate: Stays())
        let h = a as! HTTPURLResponse
        return (h.statusCode, String(decoding: d, as: UTF8.self), h)
    }
    private func pair(_ digits: String = "123456", name: String = "iPhone") async throws -> String {
        relay.show("123456")
        try await Task.sleep(for: .milliseconds(20))
        let a = try await ask("/api/pair", ["Origin": "http://\(address)"], post: #"{"code":"\#(digits)","name":"\#(name)"}"#)
        #expect(a.0 == 200)
        // Those that were paired here before still come with a cookie.
        return "carterm=" + (try next(of: a.1, "key"))
    }

    @Test func thePageAndPairing() async throws {
        let page = try await ask("/")
        #expect(page.0 == 200 && page.1 == "<!doctype html>")
        #expect(page.2.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("default-src 'none'") == true)
        let tag = try #require(page.2.value(forHTTPHeaderField: "ETag"))
        #expect(try await ask("/", ["If-None-Match": tag]).0 == 304)
        for p in ["/../secret", "/%2e%2e/secret", "/web/index.html", "/lib/../../secret", "//secret"] { #expect(try await ask(p).0 == 404) }
        // Under another site's name.
        #expect(try await ask("/", ["Host": "evil.example"]).0 == 403)
        #expect(try await ask("/api/session").1 == #"{"lang":"zh","paired":false}"#)

        relay.show("123456")
        let own = ["Origin": "http://\(address)"], right = #"{"code":"123456","name":"iPhone"}"#
        // Another page's request, right code or not.
        #expect(try await ask("/api/pair", ["Origin": "https://evil.example"], post: right).0 == 403)
        #expect(try await ask("/api/pair", post: right).0 == 403)
        let wrong = try await ask("/api/pair", own, post: #"{"code":"x"}"#)
        #expect(wrong.0 == 403 && wrong.1 == #"{"error":"wrong"}"#)
        #expect(events.isEmpty)
        let paired = try await ask("/api/pair", own, post: right)
        #expect(paired.0 == 200)
        // At `localhost` a cookie would go to whatever other users serve on other ports (§23.12).
        #expect(paired.2.value(forHTTPHeaderField: "Set-Cookie") == nil)
        await wait(1)
        #expect(events == ["used"] && lock.withLock { _devices }.map(\.name) == ["iPhone"])
        #expect(try await ask("/api/pair", own, post: right).1 == #"{"error":"none"}"#)
        // What a terminal shows is for paired devices.
        let allowed = ["Authorization": "Bearer " + (try next(of: paired.1, "key"))]
        #expect(try await ask("/api/picture/abc").0 == 401)
        let picture = try await ask("/api/picture/abc", allowed)
        #expect(picture.0 == 200 && picture.1 == "PNG" && picture.2.value(forHTTPHeaderField: "Content-Type") == "image/png")
        #expect(try await ask("/api/picture/abd", allowed).0 == 404)
        #expect(try await ask("/api/session", allowed).1 == #"{"lang":"zh","paired":true}"#)
    }

    /// The page is another machine's (§23.11): its devices come with the secret that they have
    /// made for this Mac, and nobody else.
    @Test func devicesOfAnotherMachine() async throws {
        let secret = "7f", d = WebDevice(id: UUID(), name: "iPhone", hash: Data(SHA256.hash(data: Data(secret.utf8))), paired: .now, seen: .now)
        relay.set(.init(page: page, lang: "zh", devices: [d], tailscale: nil, awake: false, hub: URL(string: "https://nas.example.ts.net")!))
        while try await !ask("/api/session").1.contains("moved") { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try await ask("/api/session").1 == #"{"lang":"zh","moved":"https://nas.example.ts.net","paired":false}"#)
        #expect(try await ask("/api/session", ["Authorization": "Bearer \(secret)"]).1.contains(#""paired":true"#))
        let old = try await ask("/")
        #expect(old.0 == 302 && old.2.value(forHTTPHeaderField: "Location") == "https://nas.example.ts.net")
        #expect(try await ask("/app.js").0 == 404)
        relay.show("123456")
        #expect(try await ask("/api/pair", ["Origin": "http://\(address)"], post: #"{"code":"123456","name":"x"}"#).0 == 405)
        let t = session().webSocketTask(with: URL(string: "ws://\(address)/ws")!, protocols: ["carterm", secret])
        t.resume()
        try await t.send(.string(#"{"t":"ping","n":3}"#))
        while try await !next(t).contains("pong") {}
    }

    private func socket(_ headers: [String: String], _ query: String = "") -> URLSessionWebSocketTask {
        var r = URLRequest(url: URL(string: "ws://\(address)/ws\(query)")!)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let t = session().webSocketTask(with: r)
        t.resume()
        return t
    }
    /// Text, or the bytes after their kind and stream.
    private func next(_ t: URLSessionWebSocketTask) async throws -> String {
        switch try await t.receive() {
        case .string(let s): s
        case .data(let d): "\(d[d.startIndex])" + String(decoding: d.dropFirst(2), as: UTF8.self)
        @unknown default: ""
        }
    }

    @Test func aPairedPhoneTalks() async throws {
        let cookie = try await pair(), origin = "http://\(address)"
        // Not paired; and a page of another site in the browser of one that is.
        for h in [["Origin": origin], ["Origin": origin, "Cookie": "carterm=0"], ["Origin": "https://evil.example", "Cookie": cookie], ["Cookie": cookie]] {
            await #expect(throws: (any Error).self) { try await self.socket(h).receive() }
        }
        let t = socket(["Origin": origin, "Cookie": cookie]), id = UUID()
        #expect(try await next(t).hasPrefix(#"{"opens":[],"peer":""#))
        // Which ports are open for paired devices (§22.12).
        #expect(try await next(t).hasPrefix(#"{"list":[],"served":["#))
        // Who is in the network (§23.14): nobody but this one.
        #expect(try await next(t).contains(#""services":[],"standing":"alone","t":"members""#))
        try await t.send(.string(#"{"t":"ping","n":3}"#))
        #expect(try await next(t) == #"{"n":3,"t":"pong"}"#)
        try await t.send(.string(#"{"t":"open","stream":7,"tab":"\#(id)"}"#))
        await wait(3)
        #expect(events.dropFirst() == ["here", "\(WebRequest.open(stream: 7, tab: id, lines: 2000))"])
        // The picture first, then what was printed since it was taken.
        let p = try #require(peers.first)
        let s = p.stream(7) { [unowned self] _, g, brief in
            let s = lock.withLock { _streams[7]! }
            s.output(Data("before".utf8), g - 1)
            s.output(Data("after".utf8), g)
            s.ready(g, Data("picture".utf8), brief: brief, first: Data("{}".utf8))
        }
        lock.withLock { _streams[7] = s }
        #expect(try await [next(t), next(t), next(t)] == ["{}", "1picture", "0after"])
        p.send(.typed(3, true))
        #expect(try await next(t) == #"{"n":3,"ok":true,"t":"typed"}"#)
        // Taken off the list: cut off at once.
        relay.remove(p.device)
        await wait(4)
        #expect(events.last == "gone" && lock.withLock { _devices }.isEmpty)
        await #expect(throws: (any Error).self) { try await self.socket(["Origin": origin, "Cookie": cookie]).receive() }
    }

    /// The connection breaks: the page goes on where it was, and gets what it missed.
    @Test func aPhoneThatComesBack() async throws {
        let h = ["Origin": "http://\(address)", "Cookie": try await pair()]
        var t = socket(h)
        let token = try next(of: await next(t), "peer")
        await wait(2)
        let p = try #require(peers.first)
        #expect(try await next(t).contains(#""t":"doors""#))
        #expect(try await next(t).contains(#""t":"members""#))
        p.send(.typed(1, true))
        #expect(try await next(t).contains(#""n":1"#))
        t.cancel()
        await wait(3)
        #expect(events.last == "away")
        p.send(.typed(2, true))
        p.send(.typed(3, true))
        // It has the first three only.
        t = socket(h, "?peer=\(token)&got=3")
        #expect(try await next(t).contains(#""resumed":true"#))
        #expect(try await [next(t), next(t)].map { $0.prefix(6) } == [#"{"n":2"#, #"{"n":3"#])
        await wait(4)
        #expect(events.last == "here" && peers.count == 1)
        // Of one that is not known, or of another device.
        for q in ["?peer=x&got=1", "?peer=\(token)&got=9"] { #expect(try await next(socket(h, q)).contains(#""resumed":false"#)) }
        let other = ["Origin": "http://\(address)", "Cookie": try await pair(name: "iPad")]
        #expect(try await next(socket(other, "?peer=\(token)&got=1")).contains(#""resumed":false"#))
        try await t.send(.string(#"{"t":"bye"}"#))
        for _ in 0..<400 where !events.contains("gone") { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await next(socket(h, "?peer=\(token)&got=3")).contains(#""resumed":false"#))
    }
    private func next(of s: String, _ key: String) throws -> String {
        try #require((try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])?[key] as? String)
    }

    /// Nobody on the network can reach it, whatever address this Mac has there.
    @Test func onlyThisMac() async throws {
        var list: UnsafeMutablePointer<ifaddrs>?
        getifaddrs(&list)
        defer { freeifaddrs(list) }
        var p = list
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let sa = i.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &name, 256, nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            guard host != "127.0.0.1" else { continue }
            var r = URLRequest(url: URL(string: "http://\(host):\(port)/")!)
            r.timeoutInterval = 2
            await #expect(throws: (any Error).self) { try await self.session().data(for: r) }
        }
    }

    /// It is to go on without carTerm (§23.8): it answers by itself, and a carTerm that comes
    /// learns what happened.
    @Test func itGoesOnAlone() async throws {
        let colors = WebColors(terminal: .init(background: "#000000", text: "#ffffff", cursor: "#ffffff", selection: "#333333", ansi: [], others: [:]), ui: [:], dark: true)
        func launch(_ argv: [String]) -> WebAway.Launch { .init(argv: argv, env: ["ID": WebAway.sample], cwd: "/usr", status: page + "/exit/" + WebAway.sample) }
        let red = WebHost(name: "red", detail: "", mark: .init(shape: "circle", color: "#ff0000"), readOnly: true), host = WebHost(name: "box", detail: "me@box", mark: .init(shape: "circle", color: "#00ff00"), readOnly: nil)
        let h = ["Origin": "http://\(address)", "Cookie": try await pair()], file = page + "/s.json"
        let kit = WebAway(mac: "Mac", tabs: [], hosts: [.init(web: red, colors: nil, look: nil, reach: [], sftp: [], launch: nil), .init(web: host, colors: nil, look: nil, reach: [], sftp: [], launch: launch(["/bin/sh", "-c", "echo hello $ID; read x; echo 255 > \(page)/exit/$ID"]))],
                           shell: launch(["/bin/sh"]), env: ["PATH": "/usr/bin:/bin", "PS1": "% "], colors: colors, look: .init(foreground: [255, 255, 255], background: [0, 0, 0], dark: true, name: "x"), words: ["here": "本机", "lost": "已断开"],
                           rules: .init(on: true, full: true, pattern: "(hel+o)", groups: ["info"], names: "^d (.*)", entries: ["info": 57, "warn": 55, "success": 56]))
        relay.away(kit)
        for _ in 0..<400 where access(file, F_OK) != 0 { try await Task.sleep(for: .milliseconds(5)) }
        // Its file says who may connect, and how programs are started.
        #expect(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)
        line?.close()
        await wait(2)
        let t = socket(h)
        func until(_ s: String) async throws -> String {
            for _ in 0..<200 { let m = try await next(t); if m.contains(s) { return m } }
            return ""
        }
        #expect(try await until(#""t":"tabs""#).contains(#""name":"box""#))
        func say(_ s: String) async throws { try await t.send(.string(s)) }
        try await say(#"{"t":"new","cols":60,"rows":20}"#)
        let shell = try next(of: await until("opened"), "tab")
        try await say(#"{"t":"open","stream":1,"tab":"\#(shell)"}"#)
        #expect(try await until(#""t":"screen""#).contains(#""cols":60"#))
        try await say(#"{"t":"text","stream":1,"n":5,"text":"cd /usr/share; echo in-$PWD-$((40+2))","enter":true}"#)
        #expect(try await until("in-/usr/share-42") != "")
        // A host tagged red is only to be looked at.
        try await say(#"{"t":"new","host":"red"}"#)
        try await say(#"{"t":"new","host":"box"}"#)
        let box = try next(of: await until("opened"), "tab")
        try await say(#"{"t":"open","stream":2,"tab":"\#(box)"}"#)
        #expect(try await until("hello").contains("\u{1B}[38;5;57mhello\u{1B}[39m \(box.lowercased())"))
        try await say(#"{"t":"key","stream":2,"key":"enter"}"#)
        #expect(try await until("broken").contains(#""over":true"#))
        try await say(#"{"t":"reconnect","tab":"\#(box)"}"#)
        #expect(try await until("hello") != "")
        try await say(#"{"t":"rename","tab":"\#(shell)","name":"mine"}"#)
        #expect(try await until("mine") != "")
        // A carTerm that comes.
        let service = try #require(ProgramService(program: program, path: page + "/s")), left = service.left(), away = left.away
        #expect(Set(left.ids.map(\.uuidString)) == [shell, box] && away.shut.isEmpty)
        #expect(away.tabs.map(\.new) == [true, true] && away.tabs.map(\.name) == ["mine", nil] && away.tabs.map(\.host) == [nil, "box"] && away.tabs[0].grid == [60, 20])
        try await say(#"{"t":"shut","tab":"\#(box)"}"#)
        #expect(try await until("tabs") != "")
        // Switched off: it ends with the last program.
        let again = service.webLine(WebRelay.Settings(page: page, lang: "zh", devices: [], tailscale: nil, awake: false).data, received: { _ in }, over: {})
        again?.send(Data(#"{"t":"away","kit":null}"#.utf8))
        for _ in 0..<400 where access(file, F_OK) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(access(file, F_OK) != 0)
        service.end(left.ids)
        again?.close()
        for _ in 0..<800 where access(page + "/s", F_OK) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(access(page + "/s", F_OK) != 0)
    }

    /// Tailscale lets go of the page, as it does when the Mac changes to another Wi-Fi: it is
    /// there again soon. And what the service starts can be told to end (§21.5).
    @Test func theWayComesBack() async throws {
        let tailscale = page + "/tailscale"
        try Data("""
        #!/bin/sh
        case "$1 $2" in
        "status --json") echo '{"BackendState":"Running","Self":{"DNSName":"m."},"CertDomains":["m"]}';;
        "serve status") echo '{}';;
        *) echo x >> '\(page)/times'; echo '|-- proxy'
           sleep 9 & p=$!; kill $p; wait $p; echo $? > '\(page)/ended'
           [ $(wc -l < '\(page)/times') -gt 1 ] && exec sleep 30
           sleep 3.2;;
        esac
        """.utf8).write(to: URL(fileURLWithPath: tailscale))
        chmod(tailscale, 0o700)
        relay.set(WebRelay.Settings(page: page, lang: "zh", devices: [], tailscale: tailscale, awake: false))
        let ready = WebAddress.ready(try #require(URL(string: "https://m")))
        for _ in 0..<1000 where lock.withLock({ _addresses.count(where: { $0 == ready }) }) < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(lock.withLock { Array(_addresses.drop { $0 != ready }) } == [ready, .looking, ready])
        #expect(try String(contentsOfFile: page + "/ended", encoding: .utf8) == "143\n")
    }

    /// The service has no program to look after: it goes when carTerm does.
    @Test func itEndsWithCarTerm() async throws {
        let a = address
        line?.close()
        for _ in 0..<600 where access(page + "/s", F_OK) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(access(page + "/s", F_OK) != 0)
        await #expect(throws: (any Error).self) { try await self.session().data(from: URL(string: "http://\(a)/")!) }
    }
}
