import Foundation
import SSHControl

/// The machines that the one with the service knows and those of this Mac, alike
/// (technical-design.md §23.12): both have a hosts.json (§16.4), and what was changed in either
/// since they agreed last is changed in the other. What concerns only this Mac, such as the files
/// of its keys, neither goes nor comes.
public enum SharedMachines {
    static let look = ["color", "theme", "font"], address = ["hostName", "user", "port", "proxyJump"]
    static let keys = address + ["alternates"] + look + ["tmuxSession", "remoteCommand", "remoteLang", "keepsPrograms", "bookmarks", owner]
    /// Whose ~/.ssh/config has it: only there its address can be changed.
    static let owner = "from"

    /// What both said when they last agreed, in the names there.
    public struct Agreed: Equatable, Sendable, Codable {
        public internal(set) var hosts = JSON.Object()
        /// From the name here to the one there, where they differ.
        public internal(set) var names: [String: String] = [:]

        public init() {}
        private enum CodingKeys: String, CodingKey { case hosts, names }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            names = try c.decode([String: String].self, forKey: .names)
            if case .object(let o)? = try? JSONText(c.decode(String.self, forKey: .hosts)).value { hosts = o }
        }
        public func encode(to e: Encoder) throws {
            var c = e.container(keyedBy: CodingKeys.self)
            try c.encode(JSON.object(hosts).flat, forKey: .hosts)
            try c.encode(names, forKey: .names)
        }
        /// Those that this Mac would not have: not agreed on.
        public mutating func leaveOut(_ here: [String]) { for n in here { hosts[names.removeValue(forKey: n) ?? n] = nil } }
    }

    public struct Here: Sendable {
        /// What this Mac is called, and the one with the service here.
        public var mac: String, hub: String
        /// Its hosts.json, as `SettingsValues` writes it.
        public var hosts: JSON.Object
        /// All of its machines, and which of them are of ~/.ssh/config.
        public var all: Set<String>, aliases: Set<String>
        /// How the other one gets to those that it can get to.
        public var ways: [String: SSHHandover]
        /// The theme and font that come from a profile.
        public var looks: [String: JSON.Object]
        public init(mac: String, hub: String, hosts: JSON.Object, all: Set<String>, aliases: Set<String>, ways: [String: SSHHandover], looks: [String: JSON.Object]) {
            (self.mac, self.hub, self.hosts, self.all, self.aliases, self.ways, self.looks) = (mac, hub, hosts, all, aliases, ways, looks)
        }
    }

    public struct There: Sendable {
        /// What it calls itself, and who logs in from there where an entry names nobody.
        public var name: String, user: String
        /// Its hosts.json, and the machines of its own ~/.ssh/config with where they lead.
        public var hosts: JSON.Object, aliases: JSON.Object
        public init(name: String, user: String, hosts: JSON.Object, aliases: JSON.Object) { (self.name, self.user, self.hosts, self.aliases) = (name, user, hosts, aliases) }
    }

    public struct Result: Sendable {
        public var agreed: Agreed
        /// The two hosts.json as they are to be.
        public var here: JSON.Object, there: JSON.Object
        /// Machines that this Mac did not have, by their names here.
        public var new: [String] = []
        /// What is not taken over without asking: a machine that is no longer red, and what runs
        /// when it is connected.
        public var asks: [Ask] = []
    }
    public struct Ask: Equatable, Sendable {
        public var name: String
        /// nil: it is not red any more.
        public var runs: String?
    }

    /// `agreed`: nil the first time, and when there is no file there any more: then nobody has
    /// deleted all machines one by one. `themes`: those that this Mac knows. `keeps`: what would be asked stays as it is here, and
    /// becomes so there.
    public static func bring(_ here: Here, _ there: There, agreed: Agreed?, themes: Set<String>, keeps: Bool = false) -> Result {
        var names = agreed?.names ?? [:]
        names[here.hub] = here.hub == there.name ? nil : there.name
        let theirs = seen(there, themes)
        let base = agreed?.hosts
        let mine = own(here, theirs, base, &names)
        var back = Dictionary(names.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })

        var merged = base.map { JSON.Object.merge(base: $0, mine: mine, theirs: theirs) } ?? .join(mine: mine, theirs: theirs)
        var out = Result(agreed: .init(), here: here.hosts, there: there.hosts)
        for n in Set(mine.keys + theirs.keys).sorted() where n != there.name {
            // An address is changed where it is written down.
            let isMine = here.aliases.contains(back[n] ?? n) && mine.object(n) != nil, isTheirs = there.aliases[n] != nil && there.hosts.object(n)?["hostName"] == nil
            if isMine, merged[n] == nil { merged[n] = mine[n] }
            guard var m = merged.object(n), isMine || isTheirs, let said = isMine ? mine.object(n) : theirs.object(n) else { continue }
            for k in address { m[k] = said[k] }
            merged[n] = .object(m)
        }
        for n in merged.keys {
            guard var m = merged.object(n), let had = mine.object(n) else { continue }
            var asked: [String: Ask] = [:]
            if had["color"] == .string("red"), m["color"] != had["color"] { asked["color"] = .init(name: back[n] ?? n, runs: nil) }
            for k in ["remoteCommand", "tmuxSession"] where m[k] != had[k] { if case .string(let s)? = m[k] { asked[k] = .init(name: back[n] ?? n, runs: k == "tmuxSession" ? "tmux: \(s)" : s) } }
            guard keeps else { out.asks += asked.sorted { $0.key < $1.key }.map(\.value); continue }
            for k in asked.keys { m[k] = had[k] }
            merged[n] = .object(m)
        }

        // There: what it says only of itself, such as who logs in, is not written down.
        for n in Set(theirs.keys + merged.keys).sorted() where merged[n] != theirs[n] {
            let isTheirs = there.aliases[n] != nil && there.hosts.object(n)?["hostName"] == nil
            guard let m = merged.object(n) else { if !isTheirs { out.there[n] = nil }; continue }
            var o = there.hosts.object(n) ?? .init()
            let before = theirs.object(n) ?? .init()
            for k in keys where m[k] != before[k] && !(isTheirs && (address + [owner]).contains(k)) { o[k] = m[k] }
            out.there[n] = o.isEmpty ? nil : .object(o)
        }

        // Here: first what the new ones are called.
        for n in merged.keys where n != there.name && mine[n] == nil {
            guard case .string(let h)? = merged.object(n)?["hostName"], !SSHHandover.isLoopback(h) else { merged[n] = nil; continue }
            let name = here.all.contains(n) ? free("\(n)@\(there.name)", here.all) : n
            if name != n { names[name] = n }
            out.new.append(name)
        }
        back = Dictionary(names.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        for n in merged.keys {
            guard let m = merged.object(n) else { continue }
            let name = back[n] ?? n, had = mine.object(n) ?? .init()
            var o = out.here.object(name) ?? .init()
            for k in n == there.name ? look : keys where k != owner && m[k] != had[k] && !(address.contains(k) && here.aliases.contains(name)) {
                o[k] = m[k]
                if k == "proxyJump", case .string(let j)? = m[k] { o[k] = .string(jumps(j) { back[$0] ?? $0 }) }
            }
            out.here[name] = o.isEmpty ? nil : .object(o)
        }
        for n in mine.keys where merged[n] == nil && theirs[n] == nil && n != there.name && !here.aliases.contains(back[n] ?? n) { out.here[back[n] ?? n] = nil }
        // One of its own ssh config that this Mac has deleted: it stays there, and away from here.
        if let base { for n in base.keys where mine[n] == nil && merged[n] == nil && there.aliases[n] != nil { merged[n] = theirs[n] } }
        out.agreed.hosts = merged
        out.agreed.names = names.filter { k, v in k == here.hub || merged[v] != nil }
        return out
    }

    /// As this Mac would write it down there; `names`: another machine of that name is there.
    private static func own(_ here: Here, _ theirs: JSON.Object, _ base: JSON.Object?, _ names: inout [String: String]) -> JSON.Object {
        var out: [(name: String, entry: JSON.Object, isNew: Bool)] = []
        for n in here.all.sorted() where !n.hasPrefix(ContainerRef.namePrefix) && n != SettingsValues.thisMac {
            var e = JSON.Object(), said = here.hosts.object(n) ?? .init()
            for (k, v) in (here.looks[n]).map({ o in o.keys.map { ($0, o[$0]) } }) ?? [] where said[k] == nil { said[k] = v }
            if n == here.hub {
                for k in look { e[k] = said[k] }
                out.append((names[n] ?? n, e, false))
                continue
            }
            guard let w = here.ways[n] else {
                // Not to be found out just now, or not to be reached from there: as it was.
                if let b = base?.object(names[n] ?? n) { out.append((names[n] ?? n, b, false)) }
                continue
            }
            for k in keys where !address.contains(k) { e[k] = said[k] }
            // As it is written down here, if it is.
            e["hostName"] = said["hostName"] ?? .string(w.host)
            e["user"] = said["user"] ?? w.user.map(JSON.string)
            e["port"] = w.port == 22 ? nil : .number(Double(w.port))
            if !w.jumps.isEmpty {
                var j = w.jumps.map { SSHProxy.Hop(user: $0.user, host: $0.host, port: $0.port == 22 ? nil : $0.port).spec }.joined(separator: ",")
                if case .string(let s)? = said["proxyJump"], let hops = SSHProxy.hops(s), hops.allSatisfy({ here.ways[$0.spec] != nil || $0.user != nil && $0.host != here.hub && !here.all.contains($0.host) }) { j = s }
                e["proxyJump"] = .string(j)
            }
            if names[n] == nil, base?[n] == nil, let t = theirs.object(n), address.dropLast().contains(where: { t[$0] != e[$0] }) {
                names[n] = free("\(n)@\(short(here.mac))", Set(theirs.keys).union(here.all))
            }
            let its = names[n] ?? n
            e[owner] = base?.object(its)?[owner] ?? theirs.object(its)?[owner] ?? (here.aliases.contains(n) ? .string(here.mac) : nil)
            out.append((its, e, true))
        }
        // What all of them are called is known only now.
        return .init(out.map { n, e, isNew in
            var e = e
            if isNew, case .string(let j)? = e["proxyJump"] { e["proxyJump"] = .string(jumps(j) { names[$0] ?? $0 }) }
            return (n, .object(e))
        })
    }

    /// What is there, with what goes without saying there: who logs in, and where the machines
    /// of its own ssh config lead.
    private static func seen(_ there: There, _ themes: Set<String>) -> JSON.Object {
        var out = JSON.Object()
        for n in there.hosts.keys + there.aliases.keys.filter({ there.hosts[$0] == nil }) where !n.contains(" ") && !n.hasPrefix(ContainerRef.namePrefix) {
            let said = there.hosts.object(n) ?? .init()
            if there.hosts[n] != nil, there.hosts.object(n) == nil { continue }
            var e = JSON.Object()
            for k in keys { e[k] = said[k] }
            if case .string(let t)? = e["theme"], !themes.contains(t) { e["theme"] = nil }
            if n == there.name { for k in keys where !look.contains(k) { e[k] = nil }; out[n] = .object(e); continue }
            if e["hostName"] == nil {
                guard let its = there.aliases.object(n) else { continue }
                for k in address { e[k] = its[k] }
                e[owner] = .string(there.name)
            }
            // Only this Mac's proxies are known here, and it gets nowhere through them.
            if said["proxy"] != nil { continue }
            if e["user"] == nil, !there.user.isEmpty { e["user"] = .string(there.user) }
            if e["port"] == .number(22) { e["port"] = nil }
            if case .string(let j)? = e["proxyJump"], let hops = SSHProxy.hops(j) {
                e["proxyJump"] = .string(hops.map { h in
                    var h = h
                    if h.user == nil, there.hosts[h.spec] == nil, there.aliases[h.spec] == nil, !there.user.isEmpty { h.user = there.user }
                    return h.spec
                }.joined(separator: ","))
            }
            out[n] = .object(e)
        }
        return out
    }

    /// Those on the way that go by a name go by the one that `name` says.
    private static func jumps(_ j: String, _ name: (String) -> String) -> String { j.split(separator: ",").map { name(String($0)) }.joined(separator: ",") }
    /// As a part of a name (`SSHTarget`).
    private static func short(_ mac: String) -> String {
        let s = mac.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
        return s.isEmpty ? "mac" : s
    }
    private static func free(_ name: String, _ used: Set<String>) -> String {
        var n = name, i = 2
        while used.contains(n) { n = "\(name)-\(i)"; i += 1 }
        return n
    }
}

extension JSON.Object {
    public func object(_ k: String) -> JSON.Object? { if case .object(let o)? = self[k] { o } else { nil } }
}
