import Foundation
import Testing
@testable import SessionCore

/// §23.14 第 2 步: the network as the service tells it.
@Suite struct LinkedNetTests {
    /// As `mesh::told` writes it.
    static let said = #"""
    {"t":"members","key":"ecdsa-sha2-nistp256 AAAAmac","id":"11111111-1111-4111-8111-111111111111","name":"MacBook Pro","standing":"member",
     "services":[{"key":"ecdsa-sha2-nistp256 AAAAmac","id":"11111111-1111-4111-8111-111111111111","name":"MacBook Pro","service":true,"by":"","mark":"circle #c5c4c1 #403e3a"},
                 {"key":"ecdsa-sha2-nistp256 AAAAnas","id":"22222222-2222-4222-8222-222222222222","name":"nas","service":true,"by":"11111111-1111-4111-8111-111111111111","url":"https://nas.example.ts.net","mark":"square #35ca68 #15803d","system":"linux"}],
     "devices":[{"key":"ecdsa-sha2-nistp256 AAAAphone","id":"33333333-3333-4333-8333-333333333333","name":"iPhone","service":false,"by":"22222222-2222-4222-8222-222222222222"}],
     "known":{"22222222-2222-4222-8222-222222222222":{"ago":3,"version":"0.22.0","here":true,"tabs":[
        {"id":"3f2504e0-4f89-41d3-9a0c-0305e82c3301","title":"nightly","place":"build-box","host":"build-box","hangs":"tmux","times":2,"entry":{"hostName":"10.0.0.7","port":2222,"tmuxSession":"work"}},
        {"id":"3f2504e0-4f89-41d3-9a0c-0305e82c3302","title":"tail -f /var/log/nginx/access.log","host":"web-prod","hangs":"ssh"},
        {"id":"3f2504e0-4f89-41d3-9a0c-0305e82c3303","title":"~","hangs":"here"}]}},
     "handed":[{"tab":"3f2504e0-4f89-41d3-9a0c-0305e82c3309","to":"22222222-2222-4222-8222-222222222222"}]}
    """#

    @Test func whoIsIn() throws {
        let n = try #require(LinkedNet(Data(Self.said.utf8)))
        #expect(n.isMember && n.id == "11111111-1111-4111-8111-111111111111")
        #expect(n.services.map(\.name) == ["MacBook Pro", "nas"])
        #expect(n.others.map(\.name) == ["nas"])
        #expect(n.service("22222222-2222-4222-8222-222222222222")?.url == "https://nas.example.ts.net")
        #expect(n.services[0].url == nil)
        // Each says how it is drawn: its shape is the same on every screen (§23.14).
        #expect(n.services.map(\.shape) == ["circle", "square"] && n.devices.allSatisfy { $0.shape == nil })
        #expect(n.devices(by: "22222222-2222-4222-8222-222222222222").map(\.name) == ["iPhone"])
        #expect(n.devices(by: n.id!).isEmpty)
        #expect(n.handed == [.init(tab: "3f2504e0-4f89-41d3-9a0c-0305e82c3309", to: "22222222-2222-4222-8222-222222222222")])
        // One that has let nobody in says little.
        let alone = try #require(LinkedNet(Data(#"{"t":"members","key":null,"id":null,"standing":"alone","services":[],"devices":[]}"#.utf8)))
        #expect(!alone.isMember && alone.services.isEmpty && alone.known.isEmpty && alone.handed.isEmpty)
        #expect(LinkedNet(Data("{".utf8)) == nil)
    }

    @Test func whatTheOthersKeep() throws {
        let n = try #require(LinkedNet(Data(Self.said.utf8)))
        let k = try #require(n.known["22222222-2222-4222-8222-222222222222"])
        #expect(k.here && k.tabs.count == 3)
        #expect(k.tabs[0].entry == .init(hostName: "10.0.0.7", port: 2222, tmuxSession: "work"))
        let g = LinkedNet.groups(k.tabs)
        #expect(g.own.map(\.title) == ["~"])
        #expect(g.goOn.map(\.title) == ["nightly"])
        #expect(g.again.map(\.title) == ["tail -f /var/log/nginx/access.log"])
        // Whoever takes one over counts on from the largest number that anybody has said.
        #expect(n.times(after: "3F2504E0-4F89-41D3-9A0C-0305E82C3301", mine: 0) == 3)
        #expect(n.times(after: "3f2504e0-4f89-41d3-9a0c-0305e82c3302", mine: 0) == 1)
        #expect(n.times(after: "3f2504e0-4f89-41d3-9a0c-0305e82c33ff", mine: 4) == 5)
    }

    /// How long ago a service was heard is said with it, and is another number each time: it
    /// makes no other network of it, so nothing is drawn anew for it.
    @Test func howLongAgoOneWasHeard() throws {
        let n = try #require(LinkedNet(Data(Self.said.utf8)))
        #expect(n.known("22222222-2222-4222-8222-222222222222")?.ago == 3)
        // Ids are compared as they are written by either side.
        #expect(n.known("22222222-2222-4222-8222-222222222222".uppercased())?.tabs.count == 3)
        #expect(n.known("44444444-4444-4444-8444-444444444444") == nil)
        let later = try #require(LinkedNet(Data(Self.said.replacingOccurrences(of: #""ago":3"#, with: #""ago":2592000"#).utf8)))
        #expect(later.known("22222222-2222-4222-8222-222222222222")?.ago == 2_592_000 && later == n)
        let gone = try #require(LinkedNet(Data(Self.said.replacingOccurrences(of: #""here":true"#, with: #""here":false"#).utf8)))
        #expect(gone != n)
    }

    @Test func whereAProgramHangs() {
        #expect(LinkedNet.Hangs(local: true, tmux: true, kept: true) == .here)
        #expect(LinkedNet.Hangs(local: false, tmux: true, kept: false) == .tmux)
        #expect(LinkedNet.Hangs(local: false, tmux: false, kept: true) == .kept)
        // The machine's own program has what tmux runs in as well.
        #expect(LinkedNet.Hangs(local: false, tmux: true, kept: true) == .kept)
        #expect(LinkedNet.Hangs(local: false, tmux: false, kept: false) == .ssh)
        #expect(LinkedNet.Hangs.tmux.goesOn && LinkedNet.Hangs.kept.goesOn && !LinkedNet.Hangs.ssh.goesOn && !LinkedNet.Hangs.here.goesOn)
    }

    @Test func howTwoBecomeOneNetwork() throws {
        func net(_ key: String, _ standing: String, _ others: [String] = []) throws -> LinkedNet {
            let all = ([key] + others).map { #"{"key":"\#($0)","id":"i-\#($0)","name":"\#($0)","service":true,"by":""}"# }.joined(separator: ",")
            return try #require(LinkedNet(Data(#"{"key":"\#(key)","id":"i-\#(key)","standing":"\#(standing)","services":[\#(standing == "member" ? all : "")],"devices":[]}"#.utf8)))
        }
        // Neither has anybody, or only this Mac has: it lets the other in.
        #expect(try LinkedAsk.way(mine: net("mac", "alone"), theirs: net("nas", "alone")) == .admitHere)
        #expect(try LinkedAsk.way(mine: net("mac", "member", ["pc"]), theirs: net("nas", "alone")) == .admitHere)
        // One that has only its devices comes with them.
        #expect(try LinkedAsk.way(mine: net("mac", "member"), theirs: net("nas", "member")) == .admitHere)
        // The other has services already and this Mac none: that one lets this Mac in.
        #expect(try LinkedAsk.way(mine: net("mac", "alone"), theirs: net("nas", "member", ["mini"])) == .admitThere)
        #expect(try LinkedAsk.way(mine: net("mac", "member"), theirs: net("nas", "member", ["mini"])) == .admitThere)
        // Both have others: one is taken out of its network first.
        #expect(try LinkedAsk.way(mine: net("mac", "member", ["pc"]), theirs: net("nas", "member", ["mini"])) == .linked)
        // They are one already.
        #expect(try LinkedAsk.way(mine: net("mac", "member", ["nas"]), theirs: net("nas", "member", ["mac"])) == .same)
        // One of them has taken the other away since: as two that do not know each other.
        #expect(try LinkedAsk.way(mine: net("mac", "member", ["nas"]), theirs: net("nas", "alone")) == .admitHere)
        let join = try #require(try JSONSerialization.jsonObject(with: LinkedAsk.join(records: Data(#"[{"what":"found","by":"k","sig":"s"}]"#.utf8))) as? [String: Any])
        #expect(join["t"] as? String == "join" && (join["records"] as? [Any])?.count == 1)
    }

    @Test func whichTabsHaveMoved() throws {
        let (mac, nas, pc) = ("11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222", "44444444-4444-4444-8444-444444444444")
        func net(_ known: String, handed: String = "[]") throws -> LinkedNet {
            try #require(LinkedNet(Data(#"{"standing":"member","id":"\#(mac)","services":[],"devices":[],"known":\#(known),"handed":\#(handed)}"#.utf8)))
        }
        let one = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"
        // What this Mac keeps goes when its own service says that another one has it.
        var n = try net(#"{"\#(nas)":{"here":true,"tabs":[{"id":"\#(one)","title":"t","times":1}]}}"#, handed: #"[{"tab":"\#(one)","to":"\#(nas)"}]"#)
        #expect(n.moves([.init(id: one.uppercased(), keeper: nil, times: 0)]) == [.init(id: one.uppercased(), to: nas, times: 1)])
        // Not by what the others keep alone: this Mac may have taken it back since.
        n = try net(#"{"\#(nas)":{"here":true,"tabs":[{"id":"\#(one)","title":"t","times":1}]}}"#)
        #expect(n.moves([.init(id: one, keeper: nil, times: 2)]).isEmpty)
        // One that a service keeps follows to another that has taken it over since.
        n = try net(#"{"\#(nas)":{"here":true,"tabs":[{"id":"\#(one)","title":"t","times":1}]},"\#(pc)":{"here":true,"tabs":[{"id":"\#(one)","title":"t","times":2}]}}"#)
        #expect(n.moves([.init(id: one, keeper: nas, times: 1)]) == [.init(id: one, to: pc, times: 2)])
        #expect(n.moves([.init(id: one, keeper: pc, times: 2)]).isEmpty)
        // Both took it at the same time: the larger id has it, here as between the two.
        n = try net(#"{"\#(nas)":{"here":true,"tabs":[{"id":"\#(one)","title":"t","times":2}]},"\#(pc)":{"here":true,"tabs":[{"id":"\#(one)","title":"t","times":2}]}}"#)
        #expect(n.moves([.init(id: one, keeper: nas, times: 2)]) == [.init(id: one, to: pc, times: 2)])
        #expect(n.moves([.init(id: one, keeper: pc, times: 2)]).isEmpty)
        // The one that kept it is away and says nothing new; another has it now.
        n = try net(#"{"\#(nas)":{"here":false,"tabs":[{"id":"\#(one)","title":"t"}]},"\#(pc)":{"here":true,"tabs":[{"id":"\#(one)","title":"t","times":1}]}}"#)
        #expect(n.moves([.init(id: one, keeper: nas, times: 0)]) == [.init(id: one, to: pc, times: 1)])
        // A tab that was never handed on stays, whoever else says its id without a number.
        n = try net(#"{"\#(pc)":{"here":true,"tabs":[{"id":"\#(one)","title":"t"}]}}"#)
        #expect(n.moves([.init(id: one, keeper: nas, times: 0)]).isEmpty)
        #expect(n.moves([.init(id: "3f2504e0-4f89-41d3-9a0c-0305e82c33aa", keeper: nas, times: 0)]).isEmpty)
    }

    @Test func whatIsSaidToTheService() throws {
        func object(_ d: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any]) }
        let me = try object(LinkedAsk.me(id: "A", name: "MacBook Pro", mark: "circle #c5c4c1 #403e3a", version: "0.22.0"))
        #expect(me["t"] as? String == "me" && me["name"] as? String == "MacBook Pro" && me["mark"] as? String == "circle #c5c4c1 #403e3a")
        #expect(try object(LinkedAsk.members(watch: true))["watch"] as? Bool == true)
        let all = try object(LinkedAsk.members(watch: false, records: true))
        #expect(all["records"] as? Bool == true && all["watch"] as? Bool == false)
        let tab = LinkedNet.Tab(id: "3f2504e0-4f89-41d3-9a0c-0305e82c3301", title: "nightly", host: "build-box", hangs: .tmux, times: 1, entry: .init(hostName: "10.0.0.7", tmuxSession: "work"))
        let keeps = try object(LinkedAsk.keeps([tab]))
        let first = try #require((keeps["tabs"] as? [[String: Any]])?.first)
        #expect(first["hangs"] as? String == "tmux" && first["times"] as? Int == 1 && (first["entry"] as? [String: Any])?["tmuxSession"] as? String == "work")
        // What is not known is not said: the service has its own word for that.
        #expect(first["place"] == nil && (first["entry"] as? [String: Any])?["port"] == nil)
        // The folder of its shell goes along, for the new login of whoever takes it.
        var there = tab
        there.cwd = "/srv/shop/api"
        let take = try object(LinkedAsk.take(there, from: "11111111-1111-4111-8111-111111111111", text: "from the Mac"))
        #expect(take["tab"] as? String == tab.id && take["from"] as? String == "11111111-1111-4111-8111-111111111111" && (take["its"] as? [String: Any])?["host"] as? String == "build-box")
        #expect((take["its"] as? [String: Any])?["cwd"] as? String == "/srv/shop/api")
        #expect(take["t"] == nil)
        let asks = try object(LinkedAsk.admit(key: "k2", service: true, id: "B", name: "nas"))
        let anew = try object(LinkedAsk.admit(key: "k2", service: true, id: "B", name: "nas", again: true))
        #expect(asks["again"] as? Bool == false && anew["again"] as? Bool == true)
        let admitted = Data(#"{"t":"members","standing":"member","services":[],"devices":[],"records":[{"what":"found","by":"k","sig":"s"},{"what":"add","key":"k2","by":"k","sig":"s2"}]}"#.utf8)
        let records = try #require(LinkedNet.records(in: admitted))
        #expect((try JSONSerialization.jsonObject(with: records) as? [[String: Any]])?.count == 2)
        #expect(LinkedNet.records(in: Data(Self.said.utf8)) == nil)
        #expect(LinkedAsk.failure(Data(#"{"t":"failed","why":"no key"}"#.utf8)) == "no key")
        #expect(LinkedAsk.failure(admitted) == nil && LinkedAsk.failure(nil) != nil)
    }

    @Test func lenientTabDecodingAndNamedPreservation() throws {
        // A malformed sibling tab or an unexpected optional field type must not drop the whole list (§25.5).
        let raw = Data(#"{"standing":"member","id":"A","services":[],"devices":[],"known":{"B":{"here":true,"tabs":[{"bad":1},{"id":"11111111-1111-4111-8111-111111111111","title":"work","hangs":"unknown_future","times":"bad","named":true,"readOnly":true}]}}}"#.utf8)
        let n = try #require(LinkedNet(raw))
        let tabs = try #require(n.known("B")?.tabs)
        #expect(tabs.count == 1)
        #expect(tabs[0].id == "11111111-1111-4111-8111-111111111111")
        #expect(tabs[0].title == "work" && tabs[0].named == true && tabs[0].readOnly == true)
        #expect(tabs[0].hangs == nil && tabs[0].times == nil)
    }
}
