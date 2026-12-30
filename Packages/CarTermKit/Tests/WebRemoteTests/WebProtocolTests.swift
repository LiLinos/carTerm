import Foundation
import Testing
@testable import WebRemote

@Suite struct WebProtocolTests {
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

    @Test func whatIsAskedAboutARepository() {
        #expect(WebRequest(#"{"t":"git","n":4,"host":"web-02","path":"/srv/shop","do":"look","args":["","60",""],"tag":"ab"}"#)
            == .git(n: 4, host: "web-02", WebGitAsked(path: "/srv/shop", do: "look", args: ["", "60", ""]), tag: "ab"))
        let push = WebGitAsked(path: "/srv/shop", do: "push", args: ["done", "failed"], title: "↑ push")
        #expect(WebRequest(#"{"t":"new","cols":80,"rows":24,"git":{"path":"/srv/shop","do":"push","args":["done","failed"],"title":"↑ push"}}"#) == .new(host: nil, grid: .init(80, 24), git: push))
        // What runs in a tab is no question, what is a question gets no tab, and nothing else is either.
        for s in [#"{"t":"git","n":4,"path":"/","do":"push"}"#, #"{"t":"git","n":4,"path":"/","do":"gc"}"#, #"{"t":"git","path":"/","do":"look"}"#,
                  #"{"t":"new","cols":80,"rows":24,"git":{"path":"/","do":"stage"}}"#, #"{"t":"new","cols":80,"rows":24,"git":{"path":"/","do":"rebase"}}"#] {
            #expect(WebRequest(s) == nil, "\(s)")
        }
    }

    @Test func whatIsAskedAboutPorts() {
        #expect(WebRequest(#"{"t":"ports","n":4,"host":"web-02","tag":"ab"}"#) == .ports(n: 4, host: "web-02", tag: "ab"))
        #expect(WebRequest(#"{"t":"port","n":4,"to":"localhost:5173","do":"open","path":"/x"}"#) == .port(n: 4, host: nil, to: "localhost:5173", path: "/x"))
        // To close one is the service's, which has it.
        for s in [#"{"t":"port","n":4,"to":"localhost:5173","do":"stop"}"#, #"{"t":"port","n":4,"do":"open"}"#, #"{"t":"ports"}"#] { #expect(WebRequest(s) == nil, "\(s)") }
        var s = WebSaid(4, status: 0, out: "x")
        s.t = "ports"; s.tag = "1"
        #expect(String(decoding: WebReply.said(s).json, as: UTF8.self) == #"{"n":4,"out":"x","status":0,"t":"ports","tag":"1"}"#)
        #expect(String(decoding: WebReply.answer("port", 4, ["why": .string("red")]).json, as: UTF8.self) == #"{"n":4,"t":"port","why":"red"}"#)
    }

    @Test func whatAPhoneAsks() {
        let id = UUID()
        #expect(WebRequest(#"{"t":"open","stream":3,"tab":"\#(id)","fit":true,"cols":50,"rows":40}"#) == .open(stream: 3, tab: id, lines: 2000, grid: .init(50, 40)))
        #expect(WebRequest(#"{"t":"open","stream":3,"tab":"\#(id)","lines":-4}"#) == .open(stream: 3, tab: id, lines: 0))
        #expect(WebRequest(#"{"t":"open","stream":4,"tab":"\#(id)","beside":true}"#) == .open(stream: 4, tab: id, lines: 2000, beside: true))
        #expect(WebRequest(#"{"t":"close"}"#) == .close() && WebRequest(#"{"t":"close","stream":4}"#) == .close(stream: 4))
        for s in ["", "[]", #"{"t":"open"}"#, #"{"t":"open","stream":300,"tab":"\#(id)"}"#, #"{"t":"ack","stream":3,"bytes":1}"#, #"{"t":"type","text":"rm"}"#] {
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
        #expect(WebRequest(#"{"t":"file","n":3,"tab":"\#(id)","at":{"rows":["a","see x.png"],"index":1,"row":7,"column":5,"columns":80}}"#)
            == .file(n: 3, .init(tab: id, at: .init(rows: ["a", "see x.png"], index: 1, row: 7, column: 5, columns: 80))))
        #expect(WebRequest(#"{"t":"file","n":3,"tab":"\#(id)","at":{"rows":["a"],"index":1,"row":7,"column":5,"columns":80}}"#) == nil)
        #expect(WebRequest(#"{"t":"shut"}"#) == nil && WebRequest(#"{"t":"rename","tab":"x"}"#) == nil)
    }
}
