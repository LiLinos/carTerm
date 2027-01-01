import Foundation
import SSHControl

/// This Mac's machines and those of the user's network of services, alike (technical-design.md
/// §23.14 第 3 步). The services keep one list between them (`Service/src/machines.rs`): this
/// Mac says its own to its own service, and is told what it is to be. What concerns only this
/// Mac, such as the files of its keys and how a terminal looks, neither goes nor comes.
public enum SharedMachines {
    /// Where a machine is. Of one of ~/.ssh/config that stands there, and is changed only there.
    static let address = ["hostName", "user", "port", "proxyJump"]
    /// What this Mac has a setting for, of what all services have of a machine.
    static let settings = address + ["alternates", "color", "tmuxSession", "remoteCommand", "remoteLang", "keepsPrograms", "bookmarks"]
    /// Whose ~/.ssh/config has it.
    public static let owner = "from"
    /// The ids of the service that keeps a machine's tabs, and of the one that runs on it.
    static let keeper = "keeper", service = "serviceId"

    /// A machine as this Mac was last told (`told`), and what its own settings made of it then
    /// (`mine`; nil: not looked at since). For as long as they make the same of it, this Mac
    /// says what it was told: two that write one thing in two ways do not change it for ever,
    /// and what this Mac has no setting for stays as it is.
    public struct Echo: Equatable, Sendable {
        public var told: JSON.Object, mine: JSON.Object?
        public init(told: JSON.Object, mine: JSON.Object? = nil) { (self.told, self.mine) = (told, mine) }
    }

    public struct Here: Sendable {
        /// What this Mac is called, and the id of its own service.
        public var mac: String, me: String?
        /// Its hosts.json, as `SettingsValues` writes it.
        public var hosts: JSON.Object
        /// All of its machines, and which of them are of ~/.ssh/config.
        public var all: Set<String>, aliases: Set<String>
        /// How another machine gets to those that it can get to.
        public var ways: [String: SSHHandover]
        public var echo: [String: Echo]
        /// The ids of the services that run on its machines, and of those that keep the tabs of
        /// others.
        public var services: [String: String], keepers: [String: String]
        /// Machines of the network that this Mac does not take.
        public var refused: Set<String>
        public init(mac: String, me: String? = nil, hosts: JSON.Object, all: Set<String>, aliases: Set<String>, ways: [String: SSHHandover], echo: [String: Echo] = [:],
                    services: [String: String] = [:], keepers: [String: String] = [:], refused: Set<String> = []) {
            (self.mac, self.me, self.hosts, self.all, self.aliases, self.ways, self.echo) = (mac, me, hosts, all, aliases, ways, echo)
            (self.services, self.keepers, self.refused) = (services, keepers, refused)
        }
    }

    /// This Mac's list as the others are to have it. `fixed`: the names that are taken here and
    /// stay as they are, those of its own ssh config among them. `hold`: those that it says
    /// nothing of, which are as they were for the others.
    public struct Said: Equatable, Sendable {
        public var list = JSON.Object()
        public var fixed: [String] = [], hold: [String] = []
        /// The list is gone as a whole: nobody has deleted the machines one by one.
        public var lost = false
        /// As its service is asked (`Ask::Machines`).
        public var json: JSON {
            .object(.init([("list", .object(list)), ("fixed", .array(fixed.map(JSON.string))), ("hold", .array(hold.map(JSON.string))), ("lost", lost ? .bool(true) : nil)]))
        }
    }

    /// A name that a service can have (`own::is_name`).
    static func isName(_ n: String) -> Bool {
        !n.isEmpty && !n.hasPrefix("-") && n.unicodeScalars.allSatisfy { ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) || "._-@:%+".unicodeScalars.contains($0) }
    }
    /// A machine on the way, as the service writes one (`machines::way`).
    private static func hop(_ h: SSHProxy.Hop) -> String { SSHProxy.Hop(user: h.user, host: h.host, port: h.port.flatMap { $0 == 22 ? nil : $0 }).spec }
    /// Nothing where ssh has its own, and nothing that says nothing: as the service writes it.
    private static func tidy(_ e: JSON.Object) -> JSON.Object {
        var e = e
        for k in e.keys {
            switch e[k] {
            case .null?, .bool(false)?: e[k] = nil
            case .string("")? where k != "remoteLang": e[k] = nil
            case .array(let a)? where a.isEmpty: e[k] = nil
            case .number(22)? where k == "port": e[k] = nil
            default: break
            }
        }
        return e
    }

    /// What this Mac's own settings make of one of its machines, for the others. nil: nothing
    /// that they could use, or nothing that can be found out just now.
    static func made(_ n: String, _ here: Here) -> JSON.Object? {
        let said = here.hosts.object(n) ?? .init()
        // Only this Mac gets there: through a proxy of its own, or by the page of its service.
        guard isName(n), !n.hasPrefix(ContainerRef.namePrefix), said["proxy"] == nil, said["service"] == nil, let w = here.ways[n] else { return nil }
        var e = JSON.Object()
        for k in settings where !address.contains(k) { e[k] = said[k] }
        // Where ssh goes, whoever logs in named: the others have another user, and no such config.
        e["hostName"] = .string(w.host)
        e["user"] = w.user.map(JSON.string)
        e["port"] = .number(Double(w.port))
        // Those on the way as addresses: a name may be another machine elsewhere.
        if !w.jumps.isEmpty { e["proxyJump"] = .string(w.jumps.map(hop).joined(separator: ",")) }
        if here.aliases.contains(n) { e[owner] = .string(here.mac) }
        e[service] = here.services[n].map(JSON.string)
        e[keeper] = here.keepers[n].map(JSON.string)
        return tidy(e)
    }

    public static func said(_ here: Here) -> Said {
        var out = Said()
        for n in here.all.sorted() where n != SettingsStore.localBookmarksKey && n != SettingsValues.thisMac {
            let isAlias = here.aliases.contains(n)
            guard var e = made(n, here) else {
                out.fixed.append(n)
                out.hold.append(n)
                continue
            }
            if let echo = here.echo[n] {
                let mine = echo.mine ?? e
                for k in Set(e.keys + mine.keys + echo.told.keys) where e[k] == mine[k] && !(isAlias && (address.contains(k) || k == owner)) { e[k] = echo.told[k] }
            }
            out.list[n] = .object(e)
            if isAlias { out.fixed.append(n) }
        }
        out.hold += here.refused.filter { !here.all.contains($0) }.sorted()
        return out
    }

    /// The machines that this Mac was told of, with what its settings make of each now.
    public static func echo(_ told: [String: JSON.Object], _ here: Here) -> [String: Echo] {
        var out: [String: Echo] = [:]
        for (n, t) in told { if let mine = made(n, here) { out[n] = .init(told: t, mine: mine) } }
        return out
    }

    public struct Ask: Equatable, Sendable {
        public var name: String
        /// nil: it is not red any more.
        public var runs: String?
    }
    public struct Result: Sendable {
        /// This Mac's hosts.json as it is to be.
        public var hosts: JSON.Object
        /// What it was told of each machine that it has now, for `Echo`.
        public var told: [String: JSON.Object] = [:]
        /// Called otherwise from now on, before anything else.
        public var renamed: [(was: String, now: String)] = []
        /// Machines that this Mac did not have, and those that are gone.
        public var new: [String] = [], gone: [String] = []
        /// What is not taken over without asking: a machine that is no longer red, and what runs
        /// when it is connected.
        public var asks: [Ask] = []
        /// Who keeps the tabs of a machine from now on, by the id of its service; "": whoever
        /// opens them. Only where that is another than this Mac said.
        public var keepers: [String: String] = [:]
        /// The services that run on the machines, by their ids.
        public var services: [String: String] = [:]
        /// Machines of the network that this Mac does not take.
        public var refused: Set<String> = []
    }

    /// `told`: the list as this Mac's service says it is to be, and what is called otherwise
    /// from now on. `said`: what this Mac said of its own. `keeps`: what would be asked stays as
    /// it is here, and so becomes what the others have.
    public static func take(_ told: JSON.Object, renamed: [(String, String)], _ here: Here, said: Said, keeps: Bool = false) -> Result {
        var out = Result(hosts: here.hosts)
        var all = here.all
        // All at once: one may take the name that another had. Only to names that are free
        // here, or become so by this.
        var moved = renamed.filter { was, now in said.list[was] != nil && !here.aliases.contains(was) && (try? SSHTarget(now)) != nil }
        while let i = moved.firstIndex(where: { r in all.contains(r.1) && !moved.contains { $0.0 == r.1 } }) { moved.remove(at: i) }
        let parts = moved.map { was, _ in out.hosts[was] }
        for (was, _) in moved { out.hosts[was] = nil; all.remove(was) }
        for ((_, now), entry) in zip(moved, parts) { out.hosts[now] = entry; all.insert(now) }
        out.renamed = moved.map { ($0.0, $0.1) }
        // Those that go through one of them by its name.
        if !moved.isEmpty {
            for n in out.hosts.keys {
                guard var o = out.hosts.object(n), case .string(let j)? = o["proxyJump"] else { continue }
                let hops = j.split(separator: ",", omittingEmptySubsequences: false).map { h in moved.first { $0.0 == h }?.1 ?? String(h) }.joined(separator: ",")
                if hops != j { o["proxyJump"] = .string(hops); out.hosts[n] = .object(o) }
            }
        }
        /// What this Mac said of that one: under the name that it had.
        func before(_ name: String) -> JSON.Object? {
            if let m = moved.first(where: { $0.1 == name }) { return said.list.object(m.0) }
            return moved.contains { $0.0 == name } ? nil : said.list.object(name)
        }
        for name in told.keys.sorted() {
            guard let m = told.object(name) else { continue }
            let had = before(name)
            if had == nil {
                // What this Mac has under that name and says nothing of is as it is.
                if all.contains(name) { continue }
                // One that only its own machine gets to, one that cannot be called so here,
                // and this Mac itself as another one gets to it.
                guard case .string(let h)? = m["hostName"], m["proxyJump"] != nil || !SSHHandover.isLoopback(h), (try? SSHTarget(name)) != nil, !name.hasPrefix(ContainerRef.namePrefix), name != SettingsValues.thisMac,
                      here.me == nil || m[service] != here.me.map(JSON.string) else {
                    out.refused.insert(name)
                    continue
                }
                out.new.append(name)
            }
            if case .string(let id)? = m[service] { out.services[name] = id }
            if m[keeper] != had?[keeper] { out.keepers[name] = { if case .string(let k)? = m[keeper] { k } else { "" } }() }
            var echo = m
            if m != had {
                var asked: [String: Ask] = [:]
                if let had {
                    if had["color"] == .string("red"), m["color"] != had["color"] { asked["color"] = .init(name: name, runs: nil) }
                    for k in ["remoteCommand", "tmuxSession"] where m[k] != had[k] { if case .string(let s)? = m[k] { asked[k] = .init(name: name, runs: k == "tmuxSession" ? "tmux: \(s)" : s) } }
                    if !keeps { out.asks += asked.sorted { $0.key < $1.key }.map(\.value) }
                }
                var o = out.hosts.object(name) ?? .init()
                let isAlias = here.aliases.contains(name)
                for k in settings where m[k] != had?[k] {
                    // An address is changed where it stands, and a machine stays one.
                    if isAlias && address.contains(k) || k == "hostName" && m[k] == nil { continue }
                    if keeps, asked[k] != nil { echo[k] = had?[k]; continue }
                    o[k] = m[k]
                }
                out.hosts[name] = o.isEmpty ? nil : .object(o)
            }
            out.told[name] = echo
        }
        // Deleted elsewhere: what the others had of this Mac's and have no more. One of the ssh
        // config here is there for as long as that has it.
        for name in said.list.keys where told[name] == nil && here.echo[name] != nil && !renamed.contains(where: { $0.0 == name }) && !here.aliases.contains(name) {
            out.hosts[name] = nil
            out.gone.append(name)
        }
        return out
    }
}

extension SharedMachines {
    /// What a service answers about the network's machines (`machines::asked`).
    public struct Answer: Sendable {
        /// All that it has of them, for another service; nil: it is in no network.
        public var state: Data?
        /// What it calls each machine itself, by which one it is (`born`).
        public var names: [String: String] = [:]
        /// Which machines these are now, as `LinkedNet.machines` says it.
        public var at: String?
        /// What the list of whoever asked is to be, with what is called otherwise from now on,
        /// which machine each is, and which answer this is. nil: nothing was said.
        public var list: JSON.Object?
        public var renamed: [(String, String)] = []
        public var borns: [String: String] = [:]
        public var mark: String?

        public init?(_ answer: Data) {
            guard case .object(let o)? = try? JSONText(String(decoding: answer, as: UTF8.self)).value, o["t"] == .string("machines") else { return nil }
            func texts(_ k: String) -> [String: String] {
                var out: [String: String] = [:]
                if let m = o.object(k) { for n in m.keys { if case .string(let s)? = m[n] { out[n] = s } } }
                return out
            }
            if let s = o["state"], s != .null { state = Data(s.flat.utf8) }
            (names, borns, list) = (texts("names"), texts("borns"), o.object("list"))
            if case .string(let s)? = o["at"] { at = s }
            if case .string(let s)? = o["mark"] { mark = s }
            if case .array(let all)? = o["renamed"] {
                renamed = all.compactMap { if case .array(let p) = $0, p.count == 2, case .string(let a) = p[0], case .string(let b) = p[1] { (a, b) } else { nil } }
            }
        }
    }

    /// In an order in which each takes a name that nobody has any more. Where they go round in
    /// a ring, one of them steps aside first, to a name that nothing can have.
    public static func inOrder(_ renamed: [(was: String, now: String)]) -> [(was: String, now: String)] {
        var left = renamed, out: [(was: String, now: String)] = []
        while !left.isEmpty {
            if let i = left.firstIndex(where: { r in !left.contains { $0.was == r.now } }) {
                out.append(left.remove(at: i))
            } else {
                let r = left.removeFirst(), aside = "\u{0}" + r.was
                out.append((r.was, aside))
                left.append((aside, r.now))
            }
        }
        return out
    }

    /// The settings with that taken over. What cannot be so here stays as it was, and a new one
    /// of that kind is not taken.
    public static func adopted(_ r: inout Result, _ here: Here, _ values: SettingsValues, home: String, known: SettingsValues.Known) -> SettingsValues {
        var v = values
        _ = v.read(hosts: r.hosts, home: home, known: known)
        let has = Set(v.savedHosts.map(\.name)).union(here.aliases)
        let lost = r.told.keys.filter { !has.contains($0) }
        guard !lost.isEmpty else { return v.following(r) }
        for n in lost {
            r.hosts[n] = here.hosts[r.renamed.first { $0.now == n }?.was ?? n]
            guard r.hosts[n] == nil else { continue }
            r.refused.insert(n)
            r.told[n] = nil
            r.new.removeAll { $0 == n }
        }
        v = values
        _ = v.read(hosts: r.hosts, home: home, known: known)
        return v.following(r)
    }
}

private extension SettingsValues {
    /// The triggers go by the names as well (§17.2).
    func following(_ r: SharedMachines.Result) -> SettingsValues {
        var v = self
        guard let was = triggers else { return v }
        let names = Dictionary(r.renamed.map { ($0.was, $0.now) }) { a, _ in a }, gone = Set(r.gone)
        v.triggers = was.map { t in var t = t; t.rename { $0.filter { !gone.contains($0) }.map { names[$0] ?? $0 } }; return t }
        return v
    }
}

extension JSON.Object {
    public func object(_ k: String) -> JSON.Object? { if case .object(let o)? = self[k] { o } else { nil } }
}
