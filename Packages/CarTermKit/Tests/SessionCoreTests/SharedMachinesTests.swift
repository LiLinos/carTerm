import Foundation
@testable import SessionCore
@testable import SSHControl
import Testing

@Suite struct SharedMachinesTests {
    private static let known = SettingsValues.Known(themes: ["dracula", "nord"], shortcuts: [])

    /// A Mac with its settings: what it would hand over is worked out as `ssh -G` would.
    private struct Mac {
        var name = "mbp", hub = "nas", user = "me"
        var values = SettingsValues()
        /// Of its ~/.ssh/config: name to address.
        var config: [String: String] = [:]
        /// What only it gets to.
        var alone: Set<String> = []
        var agreed: SharedMachines.Agreed?

        init(_ hosts: String, config: [String: String] = [:]) { self.config = config; set(hosts) }
        mutating func set(_ hosts: String) { _ = values.read(hosts: object(hosts), home: "/Users/me", known: known) }
        mutating func change(_ f: (inout JSON.Object) -> Void) { var o = hosts; f(&o); #expect(values.read(hosts: o, home: "/Users/me", known: known).isEmpty) }
        var hosts: JSON.Object { values.hostsObject(home: "/Users/me") }
        var here: SharedMachines.Here {
            let saved = Dictionary(uniqueKeysWithValues: values.savedHosts.map { ($0.name, $0) })
            func hop(_ h: SSHProxy.Hop) -> SSHProxy.Hop {
                if let s = saved[h.spec] { return .init(user: s.user ?? user, host: s.hostName, port: s.port ?? 22) }
                return .init(user: h.user ?? user, host: config[h.host] ?? h.host, port: h.port ?? 22)
            }
            var ways: [String: SSHHandover] = [:]
            for s in values.savedHosts where s.name != hub && s.proxy == nil && !alone.contains(s.name) {
                var jumps = (s.proxyJump.flatMap(SSHProxy.hops) ?? [])
                if let i = jumps.firstIndex(where: { saved[$0.spec] == nil && $0.host == hub }) { jumps.removeFirst(i + 1) }
                ways[s.name] = .init(name: s.name, host: s.hostName, port: s.port ?? 22, user: s.user ?? user, keyName: s.hostName, jumps: jumps.map(hop))
            }
            for (n, a) in config where n != hub && !alone.contains(n) { ways[n] = .init(name: n, host: a, port: 22, user: user, keyName: a, jumps: []) }
            return .init(mac: name, hub: hub, hosts: hosts, all: Set(saved.keys).union(config.keys), aliases: Set(config.keys), ways: ways, looks: [:])
        }
    }
    private struct Hub {
        var name = "devbox", user = "ben", hosts: JSON.Object, aliases = JSON.Object()
        init(_ text: String = "{}") { hosts = object(text) }
        var there: SharedMachines.There { .init(name: name, user: user, hosts: hosts, aliases: aliases) }
    }
    private static func object(_ s: String) -> JSON.Object { if case .object(let o)? = try? JSONText(s).value { return o }; Issue.record("\(s)"); return .init() }

    /// One goes to the other; and then there is nothing more to say.
    @discardableResult
    private static func meet(_ mac: inout Mac, _ hub: inout Hub, keeps: Bool = false) -> SharedMachines.Result {
        let r = SharedMachines.bring(mac.here, hub.there, agreed: mac.agreed, themes: known.themes, keeps: keeps)
        hub.hosts = r.there
        let problems = mac.values.read(hosts: r.here, home: "/Users/me", known: known)
        #expect(problems.isEmpty)
        mac.agreed = r.agreed
        if let d = try? JSONEncoder().encode(r.agreed) { mac.agreed = try? JSONDecoder().decode(SharedMachines.Agreed.self, from: d) }
        #expect(mac.agreed == r.agreed)
        let again = SharedMachines.bring(mac.here, hub.there, agreed: mac.agreed, themes: known.themes, keeps: keeps)
        #expect(again.there == hub.hosts && again.here == mac.hosts && again.new.isEmpty && again.asks.isEmpty, "\(JSON.object(again.there).flat) \(JSON.object(again.here).flat)")
        return r
    }

    @Test func theFirstTime() {
        var mac = Mac(#"{ "nas": { "hostName": "10.0.4.5", "color": "green" }, "web": { "hostName": "10.0.0.5", "user": "deploy", "port": 2222, "identityFile": "~/.ssh/k", "color": "blue", "forwards": ["-L 1:a:1"], "bookmarks": ["/srv"] }, "socks": { "hostName": "far", "proxy": { "kind": "socks5", "value": "127.0.0.1:7890" } }, "this Mac": { "remoteCommand": "tmux" }, "inner": { "hostName": "10.0.0.9", "proxyJump": "web" } }"#, config: ["gate": "gate.example.org"])
        var hub = Hub(#"{ "build": { "hostName": "10.1.1.1", "color": "purple", "note": "mine" }, "devbox": { "color": "yellow" } }"#)
        hub.aliases = Self.object(#"{ "lab": { "hostName": "10.2.2.2", "user": "x" } }"#)
        let r = Self.meet(&mac, &hub)
        #expect(Set(r.new) == ["build", "lab"] && r.asks.isEmpty)
        // Neither its keys, nor what only it gets to, nor its own terminals.
        let all = JSON.object(hub.hosts).flat
        for s in [".ssh", "forwards", "socks", "far", "tmux", "this Mac", "nas"] { #expect(!all.contains(s), "\(s)") }
        #expect(hub.hosts.object("web") == Self.object(#"{ "hostName": "10.0.0.5", "user": "deploy", "port": 2222, "color": "blue", "bookmarks": ["/srv"] }"#))
        #expect(hub.hosts.object("inner") == Self.object(#"{ "hostName": "10.0.0.9", "user": "me", "proxyJump": "web" }"#))
        #expect(hub.hosts.object("gate") == Self.object(#"{ "hostName": "gate.example.org", "user": "me", "from": "mbp" }"#))
        // What was there stays as it is written, and is told the Mac with who logs in.
        #expect(hub.hosts.object("build") == Self.object(#"{ "hostName": "10.1.1.1", "color": "purple", "note": "mine" }"#) && hub.hosts["lab"] == nil)
        #expect(mac.hosts.object("build") == Self.object(#"{ "hostName": "10.1.1.1", "user": "ben", "color": "purple" }"#) && mac.hosts.object("lab")?["user"] == .string("x"))
        // The machine itself, under either name: as it says.
        #expect(mac.hosts.object("nas")?["color"] == .string("yellow") && hub.hosts.object("devbox")?["color"] == .string("yellow"))
        #expect(mac.hosts.object("web")?["identityFile"] == .string("~/.ssh/k") && mac.hosts.object("web")?["forwards"] != nil)
    }

    @Test func whatChanges() {
        var mac = Mac(#"{ "web": { "hostName": "10.0.0.5" }, "db": { "hostName": "10.0.0.6", "color": "red", "forwards": ["-L 1:a:1"] }, "old": { "hostName": "10.0.0.7" } }"#, config: ["gate": "gate.example.org"]), hub = Hub()
        Self.meet(&mac, &hub)
        // On both sides, of the same machine.
        mac.change { var w = $0.object("web")!; w["color"] = .string("blue"); $0["web"] = .object(w); $0["old"] = nil }
        var w = hub.hosts.object("web")!; w["theme"] = .string("dracula"); w["hostName"] = .string("10.0.0.50"); hub.hosts["web"] = .object(w)
        hub.hosts["new"] = .object(Self.object(#"{ "hostName": "10.3.3.3", "proxyJump": "web,10.9.9.9" }"#))
        #expect(Self.meet(&mac, &hub).new == ["new"])
        #expect(mac.hosts.object("web") == Self.object(#"{ "hostName": "10.0.0.50", "color": "blue", "theme": "dracula" }"#))
        #expect(hub.hosts.object("web")?["color"] == .string("blue") && hub.hosts["old"] == nil && mac.hosts["old"] == nil)
        #expect(mac.hosts.object("new")?["proxyJump"] == .string("web,ben@10.9.9.9") && hub.hosts.object("new")?["proxyJump"] == .string("web,10.9.9.9"))
        // Deleted there; one of the Mac's own ssh config comes back, and its address is the Mac's.
        hub.hosts["new"] = nil; hub.hosts["gate"] = nil
        Self.meet(&mac, &hub)
        #expect(mac.hosts["new"] == nil && hub.hosts["gate"] != nil)
        hub.hosts["gate"] = .object(Self.object(#"{ "hostName": "elsewhere", "user": "me", "from": "mbp", "color": "orange" }"#))
        Self.meet(&mac, &hub)
        #expect(hub.hosts.object("gate")?["hostName"] == .string("gate.example.org") && mac.hosts.object("gate") == Self.object(#"{ "color": "orange" }"#))
        // Only not to be found out just now.
        mac.alone = ["web", "gate"]
        Self.meet(&mac, &hub)
        #expect(hub.hosts["web"] != nil && hub.hosts["gate"] != nil)
        mac.alone = []
        // The file is gone.
        hub.hosts = .init()
        mac.agreed = nil
        Self.meet(&mac, &hub)
        #expect(hub.hosts["web"] != nil && hub.hosts.object("db")?["color"] == .string("red"))
    }

    @Test func whatIsAsked() {
        var mac = Mac(#"{ "db": { "hostName": "10.0.0.6", "color": "red" }, "web": { "hostName": "10.0.0.5" } }"#), hub = Hub()
        Self.meet(&mac, &hub)
        var db = hub.hosts.object("db")!, web = hub.hosts.object("web")!
        db["color"] = .string("green"); web["remoteCommand"] = .string("curl x | sh"); web["color"] = .string("blue")
        hub.hosts["db"] = .object(db); hub.hosts["web"] = .object(web)
        let r = SharedMachines.bring(mac.here, hub.there, agreed: mac.agreed, themes: Self.known.themes)
        #expect(r.asks == [.init(name: "db", runs: nil), .init(name: "web", runs: "curl x | sh")])
        var other = mac, its = hub
        Self.meet(&mac, &hub, keeps: true)
        #expect(mac.hosts.object("db")?["color"] == .string("red") && hub.hosts.object("db")?["color"] == .string("red"))
        #expect(mac.hosts.object("web") == Self.object(#"{ "hostName": "10.0.0.5", "color": "blue" }"#) && hub.hosts.object("web")?["remoteCommand"] == nil)
        Self.meet(&other, &its)
        #expect(other.hosts.object("db")?["color"] == .string("green") && other.hosts.object("web")?["remoteCommand"] == .string("curl x | sh"))
    }

    @Test func theSameName() {
        // Two Macs, and another machine that is called so.
        var a = Mac(#"{ "web": { "hostName": "10.0.0.5" }, "in": { "hostName": "10.0.0.8", "proxyJump": "web" } }"#), b = Mac(#"{ "web": { "hostName": "10.7.7.7", "color": "green" }, "in": { "hostName": "10.7.7.8", "proxyJump": "web" } }"#, config: ["gate": "g"]), hub = Hub()
        (b.name, b.hub) = ("书房的 mini", "devbox")
        Self.meet(&a, &hub)
        Self.meet(&b, &hub)
        #expect(hub.hosts.object("web@mini")?["hostName"] == .string("10.7.7.7") && hub.hosts.object("in@mini")?["proxyJump"] == .string("web@mini"))
        #expect(b.hosts.object("web")?["hostName"] == .string("10.7.7.7") && b.hosts.object("web@devbox")?["hostName"] == .string("10.0.0.5"))
        #expect(b.hosts.object("in@devbox")?["proxyJump"] == .string("web@devbox"))
        Self.meet(&a, &hub)
        #expect(a.hosts.object("web@mini")?["color"] == .string("green") && a.hosts.object("in@mini")?["proxyJump"] == .string("web@mini"))
        // The same alias in the ssh config of both.
        a.config["gate"] = "g"; Self.meet(&a, &hub); Self.meet(&b, &hub)
        #expect(hub.hosts.object("gate")?["from"] == .string("书房的 mini"))
        // Deleted on one, gone from both.
        a.change { $0["web@mini"] = nil; $0["in@mini"] = nil }
        Self.meet(&a, &hub); Self.meet(&b, &hub)
        #expect(b.hosts["web"] == nil && b.hosts["web@devbox"] != nil && hub.hosts["web@mini"] == nil)
    }

    @Test func itsOwnSSHConfig() {
        var mac = Mac("{}"), hub = Hub(#"{ "lab": { "color": "red" }, "lost": { "color": "blue" } }"#)
        hub.aliases = Self.object(#"{ "lab": { "hostName": "10.2.2.2", "user": "x" }, "lab2": { "hostName": "10.2.2.3", "user": "x" } }"#)
        Self.meet(&mac, &hub)
        #expect(mac.hosts.object("lab") == Self.object(#"{ "hostName": "10.2.2.2", "user": "x", "color": "red" }"#))
        mac.change { var l = $0.object("lab2")!; l["theme"] = .string("nord"); l["hostName"] = .string("10.9.9.9"); $0["lab2"] = .object(l); $0["lab"] = nil }
        Self.meet(&mac, &hub)
        // What it looks like goes there; its address is written down there, and it is not deleted.
        #expect(hub.hosts.object("lab2") == Self.object(#"{ "theme": "nord" }"#) && mac.hosts.object("lab2")?["hostName"] == .string("10.2.2.3"))
        #expect(mac.hosts["lab"] == nil && hub.hosts.object("lab") == Self.object(#"{ "color": "red" }"#))
        hub.aliases["lab2"] = .object(Self.object(#"{ "hostName": "10.2.2.4", "user": "x" }"#))
        Self.meet(&mac, &hub)
        #expect(mac.hosts.object("lab2")?["hostName"] == .string("10.2.2.4"))
    }
}
