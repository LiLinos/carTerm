import Foundation
import Testing
@testable import WebRemote

// Classes around the values under test: `#expect` cannot call what changes a value.
private final class Requests {
    var p = HTTPParser()
    func append(_ d: Data) { p.append(d) }
    func next() throws -> HTTPRequest? { try p.next() }
    func rest() -> Data { p.rest() }
}
private final class Frames {
    var p = WebSocket.Parser()
    func append(_ d: Data) { p.append(d) }
    func next() throws -> WebSocket.Message? { try p.next() }
}
private final class Link {
    var l = Downlink()
    func next(now: Double) -> Downlink.Step { l.next(now: now) }
    func began() -> Int { l.began() }
    func pictureReady(_ g: Int, bytes: Int, brief: Bool, now: Double) -> Bool { l.pictureReady(g, bytes: bytes, brief: brief, now: now) }
    func pictureFailed(_ g: Int, now: Double) { l.pictureFailed(g, now: now) }
    func confirmed(_ n: Int, now: Double = 10) { l.confirmed(n, now: now) }
    var window: Int { l.window }
    func add(_ d: Data, _ g: Int, now: Double) { l.add(d, g, now: now) }
    func resized(now: Double) { l.resized(now: now) }
}

/// technical-design.md §21.5, §21.6.
@Suite struct WebProtocolTests {
    private func parse(_ s: String) throws -> HTTPRequest? { let p = Requests(); p.append(Data(s.utf8)); return try p.next() }

    @Test func requests() throws {
        let p = Requests()
        p.append(Data("GET /a%20b?x=1 HTTP/1.1\r\nHost: mac.example.ts.net\r\nCook".utf8))
        #expect(try p.next() == nil)
        p.append(Data("ie: a=1; carterm=abc\r\n\r\nPOST /api/pair HTTP/1.1\r\nContent-Length: 4\r\n\r\n{\"".utf8))
        let first = try #require(try p.next())
        #expect(first.method == "GET" && first.path == "/a b" && first.headers["host"] == "mac.example.ts.net" && first.cookie("carterm") == "abc" && first.cookie("b") == nil)
        #expect(try p.next() == nil)
        p.append(Data("}1rest".utf8))
        #expect(try p.next()?.body == Data("{\"}1".utf8))
        #expect(p.rest() == Data("rest".utf8))
    }

    /// Times, numbers and commands beside the lines (§22.10): only for a page that asks.
    @Test func marks() throws {
        #expect(try JSONDecoder().decode(WebMarks.self, from: Data(#"{"commands":[]}"#.utf8)) == WebMarks(commands: [], waiting: nil))
        let run = WebMarks.Command(id: 7, back: 3, text: "$ ls /a", code: nil, secs: nil, above: 1, runs: true)
        let m = WebMarks(times: [[3, 2, 1_700_000_000]], last: [2, 40], commands: [run], waiting: nil)
        #expect(String(decoding: WebReply.screen(stream: 1, columns: 80, rows: 24, more: false, colors: nil, marks: m).json, as: UTF8.self)
            == #"{"cols":80,"marks":{"commands":[{"above":1,"back":3,"id":7,"runs":true,"text":"$ ls /a"}],"last":[2,40],"times":[[3,2,1700000000]]},"more":false,"rows":24,"stream":1,"t":"screen"}"#)
        #expect(String(decoding: WebReply.screen(stream: 1, columns: 80, rows: 24, more: false, colors: nil).json, as: UTF8.self)
            == #"{"cols":80,"more":false,"rows":24,"stream":1,"t":"screen"}"#)
        let done = WebMarks.Command(id: 7, back: 3, text: "$ ls /a", code: 1, secs: 0.5, above: nil, runs: nil)
        #expect(String(decoding: WebReply.commands(stream: 2, WebMarks(commands: [done], waiting: 2)).json, as: UTF8.self)
            == #"{"commands":[{"back":3,"code":1,"id":7,"secs":0.5,"text":"$ ls /a"}],"stream":2,"t":"commands","waiting":2}"#)
    }

    @Test func requestsThatAreNone() {
        for s in ["GET / HTTP/1.0\r\n\r\n", "GET  HTTP/1.1\r\n\r\n", "GET http://x/ HTTP/1.1\r\n\r\n", "GET / HTTP/1.1\r\nno colon\r\n\r\n", "GET / HTTP/1.1\r\nA: 1\r\n folded\r\n\r\n",
                  "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n",
                  "POST / HTTP/1.1\r\nContent-Length: 5000\r\n\r\n", "GET /" + String(repeating: "x", count: 17000)] {
            #expect(throws: HTTPParser.Failure.self) { try parse(s) }
        }
    }

    /// The example of RFC 6455 §1.3 and those of §5.7.
    @Test func socketFrames() throws {
        #expect(WebSocket.accept("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        #expect(WebSocket.data(WebSocket.text(Data("Hello".utf8))) == Data([0x81, 5, 0x48, 0x65, 0x6C, 0x6C, 0x6F]))
        #expect(WebSocket.data(WebSocket.binary(Data(count: 256))).prefix(4) == Data([0x82, 126, 1, 0]))
        #expect(WebSocket.data(WebSocket.binary(Data(count: 65536))).prefix(10) == Data([0x82, 127, 0, 0, 0, 0, 0, 1, 0, 0]))
        let hello: [UInt8] = [0x81, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58]
        let p = Frames()
        for b in hello.dropLast() { p.append(Data([b])); #expect(try p.next() == nil) }
        p.append(Data(hello.suffix(1)) + Data([0x89, 0x80, 1, 2, 3, 4]))
        #expect(try p.next() == .text("Hello"))
        #expect(try p.next() == .ping(Data()))
        // In two parts, a ping between them.
        p.append(Data([0x01, 0x82, 0, 0, 0, 0, 0x61, 0x62, 0x89, 0x80, 0, 0, 0, 0, 0x80, 0x81, 0, 0, 0, 0, 0x63]))
        #expect(try p.next() == .ping(Data()))
        #expect(try p.next() == .text("abc"))
        #expect(try p.next() == nil)
    }

    /// RFC 7692 §7.2.3: the examples, both ways.
    @Test func packedMessages() throws {
        for (offer, taken) in [("permessage-deflate", true), ("permessage-deflate; client_max_window_bits", true), ("x-webkit-deflate-frame, permessage-deflate; client_max_window_bits=12", true),
                               ("", false), ("permessage-deflate; server_max_window_bits=10", false), ("permessage-deflate; server_no_context_takeover", false),
                               ("permessage-deflate; server_max_window_bits=10, permessage-deflate", true)] { #expect(Packer.agrees(to: offer) == taken, "\(offer)") }
        let hello = Data([0xF2, 0x48, 0xCD, 0xC9, 0xC9, 0x07, 0x00]), packer = try #require(Packer())
        #expect(Packer.unpack(hello, limit: 5) == Data("Hello".utf8) && Packer.unpack(hello, limit: 4) == nil)
        #expect(packer.pack(Data("Hello".utf8)) == hello)
        #expect(packer.pack(Data("Hello".utf8)) == Data([0xF2, 0x00, 0x11, 0x00, 0x00]))
        // Longer than a piece, exactly a piece, and what does not get smaller.
        var g = SystemRandomNumberGenerator()
        for d in [Data(repeating: 65, count: 100_000), Data(count: 16 << 10), Data((0..<70_000).map { _ in UInt8.random(in: 0...255, using: &g) })] {
            #expect(Packer.unpack(try #require(Packer()).pack(d), limit: 1 << 20) == d)
        }
        #expect(Packer.unpack(Data([0xFF, 0xFF, 0xFF]), limit: 100) == nil)
        // Short ones and packed ones go as they are.
        let long = Data(repeating: 0x61, count: 200)
        #expect(WebSocket.data(WebSocket.text(long), packer).first == 0xC1 && WebSocket.data(WebSocket.text(long), packer).count < 20)
        #expect(WebSocket.data(WebSocket.text(Data("abc".utf8)), packer) == Data([0x81, 3, 0x61, 0x62, 0x63]) && WebSocket.data(WebSocket.binary(long, isPacked: true), packer).count == 204)
        // From the browser, in one part and in two; not when it was not agreed on.
        let p = Frames()
        p.p.unpacks = true
        p.append(Data([0xC1, 0x87, 0, 0, 0, 0]) + hello + Data([0x41, 0x83, 0, 0, 0, 0]) + hello.prefix(3) + Data([0x80, 0x84, 0, 0, 0, 0]) + hello.dropFirst(3))
        #expect(try p.next() == .text("Hello") && p.next() == .text("Hello"))
        for bytes: [UInt8] in [[0xC9, 0x80, 0, 0, 0, 0], [0xC0, 0x80, 0, 0, 0, 0], [0xA1, 0x80, 0, 0, 0, 0], [0xC1, 0x81, 0, 0, 0, 0, 0xFF]] {
            let q = Frames()
            q.p.unpacks = true
            q.append(Data(bytes))
            #expect(throws: WebSocket.Failure.self) { try q.next() }
        }
    }

    @Test func socketFramesThatAreNone() {
        for bytes: [UInt8] in [[0x81, 5, 0x48], [0xC1, 0x80, 0, 0, 0, 0], [0x80, 0x80, 0, 0, 0, 0], [0x83, 0x80, 0, 0, 0, 0], [0x09, 0x80, 0, 0, 0, 0], [0x89, 0xFE, 1, 0, 0, 0, 0, 0],
                               [0x82, 0xFF, 0, 0, 0, 0, 0, 0x20, 0, 0], [0x82, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0], [0x81, 0x81, 0, 0, 0, 0, 0xFF]] {
            let p = Frames()
            p.append(Data(bytes))
            #expect(throws: WebSocket.Failure.self) { try p.next() }
        }
    }

    @Test func whatAPhoneAsks() {
        let id = UUID()
        #expect(WebRequest(#"{"t":"open","stream":3,"tab":"\#(id)","fit":true,"cols":50,"rows":40}"#) == .open(stream: 3, tab: id, lines: 2000, grid: .init(50, 40)))
        #expect(WebRequest(#"{"t":"open","stream":3,"tab":"\#(id)","lines":-4}"#) == .open(stream: 3, tab: id, lines: 0))
        #expect(WebRequest(#"{"t":"open","stream":4,"tab":"\#(id)","beside":true}"#) == .open(stream: 4, tab: id, lines: 2000, beside: true))
        #expect(WebRequest(#"{"t":"close"}"#) == .close() && WebRequest(#"{"t":"close","stream":4}"#) == .close(stream: 4))
        #expect(WebRequest(#"{"t":"ack","stream":3,"bytes":12}"#) == .confirmed(stream: 3, bytes: 12))
        #expect(WebRequest(#"{"t":"ping","n":7}"#) == .ping(7))
        for s in ["", "[]", #"{"t":"open"}"#, #"{"t":"open","stream":300,"tab":"\#(id)"}"#, #"{"t":"ack","stream":3,"bytes":-1}"#, #"{"t":"type","text":"rm"}"#] {
            #expect(WebRequest(s) == nil)
        }
    }

    /// A tab opened on a device goes by what that has room for (§22.5).
    @Test func roomOnADevice() {
        #expect(WebRequest(#"{"t":"new","host":"nas","cols":54,"rows":52}"#) == .new(host: "nas", grid: .init(54, 52)))
        #expect(WebRequest(#"{"t":"size","stream":3,"cols":120,"rows":21}"#) == .size(stream: 3, grid: .init(120, 21)!))
        for s in [#""cols":19,"rows":21"#, #""cols":120,"rows":4"#, #""cols":501,"rows":21"#, #""cols":120"#] {
            #expect(WebRequest("{\"t\":\"size\",\"stream\":3,\(s)}") == nil && WebRequest("{\"t\":\"new\",\(s)}") == .new(host: nil))
        }
        #expect(WebRequest(#"{"t":"wheel","stream":3,"lines":-5000,"col":4,"row":9}"#) == .wheel(stream: 3, lines: -200, column: 4, row: 9))
        #expect(WebRequest(#"{"t":"wheel","stream":3,"lines":0,"col":4,"row":9}"#) == nil && WebRequest(#"{"t":"click","stream":3,"col":4}"#) == nil)
        #expect(WebRequest(#"{"t":"click","stream":3,"col":4,"row":9}"#) == .click(stream: 3, column: 4, row: 9))
    }

    @Test func whatAPhoneTypes() {
        let id = UUID()
        #expect(WebRequest(#"{"t":"text","stream":3,"n":5,"text":"ls 中文","enter":true}"#) == .text(stream: 3, n: 5, text: "ls 中文", enter: true))
        // Nothing that ends the paste, moves the cursor or rings.
        #expect(WebRequest(#"{"t":"text","stream":3,"n":5,"text":"a\r\nb\rc\td\u001b[201~\u0007\u007f\u009b"}"#) == .text(stream: 3, n: 5, text: "a\nb\nc\td[201~", enter: false))
        #expect(WebRequest(#"{"t":"text","stream":3,"n":5,"text":"\u001b"}"#) == nil && WebRequest(#"{"t":"text","n":5,"text":"a"}"#) == nil)
        #expect(WebRequest(#"{"t":"key","stream":3,"key":"ctrl+c"}"#) == .key(stream: 3, name: "ctrl+c"))
        #expect(WebRequest(#"{"t":"new"}"#) == .new(host: nil) && WebRequest(#"{"t":"new","host":"nas"}"#) == .new(host: "nas"))
        #expect(WebRequest(#"{"t":"new","like":"\#(id)","cols":54,"rows":52}"#) == .new(host: nil, grid: .init(54, 52), like: id) && WebRequest(#"{"t":"new","like":"x"}"#) == nil)
        #expect(WebRequest(#"{"t":"rename","tab":"\#(id)","name":"训练"}"#) == .rename(tab: id, name: "训练"))
        #expect(WebRequest(#"{"t":"shut","tab":"\#(id)"}"#) == .shut(tab: id) && WebRequest(#"{"t":"reconnect","tab":"\#(id)"}"#) == .reconnect(tab: id))
        #expect(WebRequest(#"{"t":"detach","tab":"\#(id)"}"#) == .detach(tab: id) && WebRequest(#"{"t":"detach"}"#) == nil)
        #expect(WebRequest(#"{"t":"picture","n":3,"tab":"\#(id)","at":{"rows":["a","see x.png"],"index":1,"row":7,"column":5,"columns":80}}"#)
            == .picture(n: 3, tab: id, at: .init(rows: ["a", "see x.png"], index: 1, row: 7, column: 5, columns: 80)))
        #expect(WebRequest(#"{"t":"picture","n":3,"tab":"\#(id)","at":{"rows":["a"],"index":1,"row":7,"column":5,"columns":80}}"#) == nil)
        #expect(String(decoding: WebReply.picture(3, "abc").json, as: UTF8.self) == #"{"n":3,"name":"abc","t":"picture"}"#)
        #expect(WebRequest(#"{"t":"shut"}"#) == nil && WebRequest(#"{"t":"rename","tab":"x"}"#) == nil)
    }

    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000); var saved = Data() }

    @Test func pairing() throws {
        let c = Clock()
        let devices = WebDevices(saved: nil, now: { c.now }, save: { c.saved = $0 })
        func pair(_ s: String) -> WebDevices.Refusal? { if case .failure(let r) = devices.pair(s, name: "x") { r } else { nil } }
        #expect(pair("000000") == WebDevices.Refusal.none)
        let code = devices.showCode()
        #expect(code.digits.count == 6)
        let wrong = code.digits == "111111" ? "222222" : "111111"
        #expect(pair(wrong) == .wrong && pair("") == .wrong)
        guard case .success(let (secret, d)) = devices.pair(code.digits, name: "iPhone\n") else { Issue.record("not paired"); return }
        #expect(d.name == "iPhone" && secret.count == 64)
        // Once only.
        #expect(pair(code.digits) == WebDevices.Refusal.none && devices.shownCode == nil)
        #expect(devices.device(with: secret)?.id == d.id && devices.device(with: secret.uppercased()) == nil && devices.device(with: nil) == nil && devices.device(with: "") == nil)
        #expect(!String(decoding: c.saved, as: UTF8.self).contains(secret))
        // The next launch.
        let again = WebDevices(saved: c.saved, save: { c.saved = $0 })
        #expect(again.device(with: secret)?.id == d.id)
        again.remove(d.id)
        #expect(again.device(with: secret) == nil && WebDevices(saved: c.saved, save: { _ in }).all.isEmpty)
        // Too often, too late, taken back.
        var next = devices.showCode()
        for _ in 0..<WebDevices.tries { _ = pair(next.digits == "111111" ? "222222" : "111111") }
        #expect(pair(next.digits) == WebDevices.Refusal.none)
        next = devices.showCode()
        c.now += WebDevices.validFor + 1
        #expect(devices.shownCode == nil && pair(next.digits) == WebDevices.Refusal.none)
        next = devices.showCode()
        devices.hideCode()
        #expect(pair(next.digits) == WebDevices.Refusal.none)
    }
}

/// technical-design.md §21.3: what is sent when, and what is left out.
@Suite struct DownlinkTests {
    private func bytes(_ n: Int) -> Data { Data(repeating: 0x61, count: n) }

    /// Output that never ends over a line of `rate` bytes a second and `trip` seconds there and
    /// back: how late the phone sees things once that has settled, and how much of the line is used.
    private func pour(rate: Double, trip: Double) -> (late: Double, used: Double, window: Int) {
        let l = Link()
        var line: [(bytes: Int, at: Double, sent: Double)] = [], free = 0.0, late = 0.0, sent = 0, g = 0, brief = false
        var t = 0.0
        while t < 30 {
            line.removeAll { if $0.at <= t { l.confirmed($0.bytes, now: t); if t > 10 { late = max(late, t - $0.sent) }; return true }; return false }
            func put(_ n: Int) { free = max(free, t) + Double(n) / rate; line.append((n, free + trip, t)); if t > 10 { sent += n } }
            if g > 0 { l.add(bytes(3000), g, now: t) }
            while true {
                switch l.next(now: t) {
                case .send(let d): put(d.count); continue
                case .picture(let b): g = l.began(); brief = b; if l.pictureReady(g, bytes: 3000, brief: brief, now: t) { put(3000) }; continue
                case .wait: break
                }
                break
            }
            t += 0.004
        }
        return (late, Double(sent) / 20 / rate, l.window)
    }

    /// A slow line is not filled with what would be late, a fast one is not held back.
    @Test func latency() {
        for (rate, trip) in [(20_000.0, 0.15), (60_000, 0.12), (60_000, 0.03), (150_000, 0.3)] {
            let r = pour(rate: rate, trip: trip)
            #expect(r.late < trip + 0.8 && r.used > 0.4, "\(rate) \(trip): \(r)")
        }
        let fast = pour(rate: 5_000_000, trip: 0.03)
        #expect(fast.late < 0.1 && fast.window == 128 << 10, "\(fast)")
    }

    /// A link whose first picture (1000 bytes) is on the phone.
    private func open(at t: Double = 10) -> (Link, Int) {
        let l = Link()
        #expect(l.next(now: t) == .picture(brief: false))
        let g = l.began()
        #expect(l.next(now: t) == .wait(nil))
        #expect(l.pictureReady(g, bytes: 1000, brief: false, now: t))
        l.confirmed(1000)
        return (l, g)
    }

    @Test func outputGoesAtOnceAndThenInBatches() {
        let (l, g) = open()
        #expect(l.next(now: 11) == .wait(nil))
        l.add(Data("a".utf8), g, now: 11)
        #expect(l.next(now: 11) == .send(Data("a".utf8)))
        l.add(Data("b".utf8), g, now: 11.01)
        guard case .wait(let s?) = l.next(now: 11.01) else { Issue.record("no wait"); return }
        #expect(abs(s - (1.0 / 30 - 0.01)) < 0.001)
        l.add(Data("c".utf8), g, now: 11.02)
        #expect(l.next(now: 11.04) == .send(Data("bc".utf8)))
    }

    /// What was printed while the picture was taken follows it; what belongs to another does not.
    @Test func nothingIsLostBesideThePicture() {
        let l = Link()
        let old = l.began(), g = l.began()
        l.add(Data("old".utf8), old, now: 1)
        l.add(Data("new".utf8), g, now: 1)
        #expect(l.next(now: 1) == .wait(nil))
        #expect(!l.pictureReady(old, bytes: 10, brief: false, now: 1))
        #expect(l.pictureReady(g, bytes: 10, brief: false, now: 1))
        #expect(l.next(now: 1.1) == .send(Data("new".utf8)))
    }

    @Test func aPhoneThatDoesNotKeepUp() {
        let (l, g) = open()
        l.add(bytes(60_000), g, now: 11)
        #expect(l.next(now: 11) == .send(bytes(60_000)))
        l.add(bytes(60_000), g, now: 11.5)
        #expect(l.next(now: 11.5) == .send(bytes(6536)))
        // 64 kB unconfirmed: the rest waits, and then is left out.
        l.add(bytes(60_000), g, now: 12)
        #expect(l.next(now: 12) == .wait(nil))
        l.add(bytes(60_000), g, now: 12.1)
        #expect(l.next(now: 13) == .wait(nil))
        l.confirmed(66536)
        #expect(l.next(now: 13) == .picture(brief: false))
    }

    /// While output keeps pouring: the screen once a second, and everything once it rests.
    @Test func aFlood() {
        var (l, g) = open()
        l.add(bytes(200_000), g, now: 10.1)
        guard case .wait(let s?) = l.next(now: 10.1) else { Issue.record("no wait"); return }
        #expect(abs(s - 0.15) < 0.001)
        l.add(bytes(1000), g, now: 10.95)
        guard case .wait = l.next(now: 10.95) else { Issue.record("too early"); return }
        l.add(bytes(1000), g, now: 11.01)
        #expect(l.next(now: 11.01) == .picture(brief: true))
        g = l.began()
        #expect(l.pictureReady(g, bytes: 5000, brief: true, now: 11.02))
        l.confirmed(5000)
        guard case .wait(let r?) = l.next(now: 11.02) else { Issue.record("no wait"); return }
        #expect(r > 0.1)
        #expect(l.next(now: 11.2) == .picture(brief: false))
        g = l.began()
        #expect(l.pictureReady(g, bytes: 5000, brief: false, now: 11.2))
        #expect(l.next(now: 12) == .wait(nil))
    }

    /// Never more than so much on average, however fast the phone is.
    @Test func theRate() {
        var (l, g) = open()
        var sent = 0, t = 11.0
        while t < 21 {
            l.add(bytes(3000), g, now: t)
            switch l.next(now: t) {
            case .send(let d): sent += d.count; l.confirmed(d.count)
            case .picture(let brief): g = l.began(); #expect(l.pictureReady(g, bytes: 5000, brief: brief, now: t)); sent += 5000; l.confirmed(5000)
            case .wait: break
            }
            t += 0.005
        }
        #expect(sent > 1_500_000 && sent < 2_300_000, "\(sent)")
    }

    @Test func anotherGrid() {
        var (l, g) = open()
        l.resized(now: 11)
        l.add(Data("cut for the old one".utf8), g, now: 11)
        l.resized(now: 11.1)
        guard case .wait(let s?) = l.next(now: 11.1) else { Issue.record("no wait"); return }
        #expect(abs(s - 0.15) < 0.001)
        #expect(l.next(now: 11.3) == .picture(brief: false))
        g = l.began()
        // Again, while that one is being taken.
        l.resized(now: 11.31)
        #expect(!l.pictureReady(g, bytes: 10, brief: false, now: 11.32))
        #expect(l.next(now: 11.5) == .picture(brief: false))
        g = l.began()
        l.pictureFailed(g, now: 11.5)
        #expect(l.next(now: 11.7) == .picture(brief: false))
    }
}

@Suite struct WebStreamTests {
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [WebFrame] = []
        func add(_ f: WebFrame) { lock.withLock { frames.append(f) } }
        /// Text, or the bytes after kind and stream.
        var all: [String] {
            lock.withLock { frames.map { f in
                f.opcode == 1 ? String(decoding: f.payload, as: UTF8.self) : "\(f.payload.first ?? 9)" + String(decoding: f.payload.dropFirst(2), as: UTF8.self)
            } }
        }
    }

    @Test func thePictureComesFirst() async throws {
        let wire = Wire(), q = DispatchQueue(label: "test")
        nonisolated(unsafe) var stream: WebStream!
        stream = WebStream(number: 7, queue: q, send: { wire.add($0) }, picture: { g, brief in
            q.async {
                stream.output(Data("after".utf8), g)
                stream.ready(g, Data("picture".utf8), brief: brief, first: Data("{}".utf8))
            }
        })
        stream.start()
        for _ in 0..<200 where wire.all.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(wire.all == ["{}", "1picture", "0after"])
        stream.stop()
        stream.output(Data("x".utf8), 1)
        try await Task.sleep(for: .milliseconds(60))
        #expect(wire.all.count == 3)
    }
}
