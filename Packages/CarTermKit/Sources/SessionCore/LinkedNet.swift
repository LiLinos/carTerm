import Foundation

/// The network of services as this Mac's own service tells it (technical-design.md §23.14 第 2
/// 步; `Service/src/link.rs`, `mesh.rs`): who is in it, what each of the others keeps, and which
/// of this Mac's tabs another one has taken over.
public struct LinkedNet: Decodable, Equatable, Sendable {
    public struct Member: Decodable, Equatable, Sendable {
        /// Its public key, as OpenSSH writes it.
        public var key: String
        public var id: String, name: String
        public var service: Bool
        /// The id of the service that let it in; empty: the first.
        public var by: String
        /// Where its page is; none: it gives none out, devices do not reach it.
        public var url: String?
        public var system: String?
        /// How a service says it is drawn: "shape colour colour-by-day".
        public var mark: String?
        /// Its shape is its own, the same on every screen (§23.14); the colours are each screen's.
        public var shape: String? { mark?.split(separator: " ").first.map(String.init) }
    }

    /// Where a tab's program hangs, which says what another keeper gets of it.
    public enum Hangs: String, Codable, Sendable {
        /// On the keeper's own machine: it ends with that.
        case here
        /// In tmux on its machine, or held by that machine's own program ("断线后程序继续运行"):
        /// it goes on, whoever keeps the tab.
        case tmux, kept
        /// On the keeper's login: another keeper logs in anew.
        case ssh

        /// `local`: the tab is of the keeper's own machine. As the service has it (`own.rs`).
        public init(local: Bool, tmux: Bool, kept: Bool) { self = local ? .here : kept ? .kept : tmux ? .tmux : .ssh }
        public var goesOn: Bool { self == .tmux || self == .kept }
    }

    /// The way to a tab's machine, for a service that does not have it in its list.
    public struct Entry: Codable, Equatable, Sendable {
        public var hostName: String?, user: String?, port: Int?, proxyJump: String?
        public var tmuxSession: String?, remoteCommand: String?, remoteLang: String?
        public var keepsPrograms: Bool?
        public init(hostName: String? = nil, user: String? = nil, port: Int? = nil, proxyJump: String? = nil, tmuxSession: String? = nil, remoteCommand: String? = nil, remoteLang: String? = nil, keepsPrograms: Bool? = nil) {
            (self.hostName, self.user, self.port, self.proxyJump) = (hostName, user, port, proxyJump)
            (self.tmuxSession, self.remoteCommand, self.remoteLang, self.keepsPrograms) = (tmuxSession, remoteCommand, remoteLang, keepsPrograms)
        }
    }

    public struct Tab: Codable, Equatable, Sendable {
        /// The id of its terminal, the same with every keeper.
        public var id: String
        public var title: String
        /// Its machine, by the name that the keeper has for it; none: the keeper's own.
        public var host: String?
        public var hangs: Hangs?
        /// How often it has changed hands: of two that say they keep it, the larger number counts.
        public var times: Int?
        public var entry: Entry?
        /// Where it is: a folder, or what the machine says.
        public var place: String?
        /// The folder its shell is in, for a new login by the one that takes it over.
        public var cwd: String?
        /// The user gave it this name themselves (kept across handovers, §25.5).
        public var named: Bool?
        public var readOnly: Bool?
        private enum CodingKeys: String, CodingKey { case id, title, host, hangs, times, entry, place, cwd, named, readOnly }
        public init(id: String, title: String, host: String? = nil, hangs: Hangs? = nil, times: Int? = nil, entry: Entry? = nil, named: Bool? = nil, readOnly: Bool? = nil) {
            (self.id, self.title, self.host, self.hangs, self.times, self.entry, self.named, self.readOnly) = (id, title, host, hangs, times, entry, named, readOnly)
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
            host = try? c.decodeIfPresent(String.self, forKey: .host)
            hangs = try? c.decodeIfPresent(Hangs.self, forKey: .hangs)
            times = try? c.decodeIfPresent(Int.self, forKey: .times)
            entry = try? c.decodeIfPresent(Entry.self, forKey: .entry)
            place = try? c.decodeIfPresent(String.self, forKey: .place)
            cwd = try? c.decodeIfPresent(String.self, forKey: .cwd)
            named = try? c.decodeIfPresent(Bool.self, forKey: .named)
            readOnly = try? c.decodeIfPresent(Bool.self, forKey: .readOnly)
        }
    }

    private struct LossyTab: Decodable {
        var value: Tab?
        init(from decoder: Decoder) { value = try? Tab(from: decoder) }
    }

    public struct Known: Decodable, Equatable, Sendable {
        public var tabs: [Tab]
        /// It answers on a line of its own to this Mac's service.
        public var here: Bool
        /// How many seconds before this was said it was heard last. Another number each time,
        /// which makes nothing else of it different.
        public var ago: Int?
        /// Which carTerm it is of; nil: one of before 0.22 does not say.
        public var version: String?
        private enum CodingKeys: String, CodingKey { case tabs, here, ago, version }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tabs = ((try? c.decode([LossyTab].self, forKey: .tabs)) ?? []).compactMap(\.value)
            here = (try? c.decodeIfPresent(Bool.self, forKey: .here)) ?? false
            ago = try? c.decodeIfPresent(Int.self, forKey: .ago)
            version = try? c.decodeIfPresent(String.self, forKey: .version)
        }
        public static func == (a: Known, b: Known) -> Bool { a.tabs == b.tabs && a.here == b.here && a.version == b.version }
    }
    public struct Handed: Decodable, Equatable, Sendable { public var tab: String, to: String }

    /// This Mac's own: its key, and what it is known by. None: it has not been told who it is.
    public var key: String?, id: String?
    /// "alone": it has let nobody in yet. "removed": it was taken away, and is by itself.
    public var standing: String
    public var services: [Member], devices: [Member]
    /// By the ids of the services.
    public var known: [String: Known]
    public var handed: [Handed]
    /// Which machines the network has, in a few letters: another when they are others
    /// (`SharedMachines`). None: a service of before that.
    public var machines: String?

    private enum CodingKeys: String, CodingKey { case key, id, standing, services, devices, known, handed, machines }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        standing = try c.decodeIfPresent(String.self, forKey: .standing) ?? "alone"
        services = try c.decodeIfPresent([Member].self, forKey: .services) ?? []
        devices = try c.decodeIfPresent([Member].self, forKey: .devices) ?? []
        known = try c.decodeIfPresent([String: Known].self, forKey: .known) ?? [:]
        handed = try c.decodeIfPresent([Handed].self, forKey: .handed) ?? []
        machines = try c.decodeIfPresent(String.self, forKey: .machines)
    }
    public init?(_ message: Data) {
        guard let n = try? JSONDecoder().decode(LinkedNet.self, from: message) else { return nil }
        self = n
    }

    public var isMember: Bool { standing == "member" }
    /// The other services of the network: not this Mac's own.
    public var others: [Member] { services.filter { $0.id != id } }
    public func service(_ id: String) -> Member? { services.first { $0.id.caseInsensitiveCompare(id) == .orderedSame } }
    /// What this Mac's own service has heard of the one with that id; nil: nothing, since it started.
    public func known(_ id: String) -> Known? { known[id] ?? known.first { $0.key.caseInsensitiveCompare(id) == .orderedSame }?.value }
    /// The devices that the service with that id has let in.
    public func devices(by id: String) -> [Member] { devices.filter { $0.by.caseInsensitiveCompare(id) == .orderedSame } }

    /// The records of an answer that has them (`admit`), as they go to the one that was let in.
    public static func records(in answer: Data) -> Data? {
        guard let o = try? JSONSerialization.jsonObject(with: answer) as? [String: Any], let r = o["records"] as? [Any], !r.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: r)
    }

    /// The tabs of one keeper as the sheet for handing them on lists them (图 3): its own
    /// terminals, which stay with it; those whose programs go on with another keeper; and those
    /// that another keeper opens anew.
    public static func groups(_ tabs: [Tab]) -> (own: [Tab], goOn: [Tab], again: [Tab]) {
        (tabs.filter { $0.host == nil || $0.hangs == .here }, tabs.filter { $0.host != nil && $0.hangs?.goesOn == true }, tabs.filter { $0.host != nil && $0.hangs != .here && $0.hangs?.goesOn != true })
    }

    /// How often a tab has changed hands once another one takes it: more than anybody has said.
    public func times(after tab: String, mine: Int) -> Int {
        (known.values.flatMap(\.tabs).filter { $0.id.caseInsensitiveCompare(tab) == .orderedSame }.compactMap(\.times) + [mine]).max()! + 1
    }

    /// A tab that carTerm shows: who keeps it as carTerm has it (the id of a service; nil: this
    /// Mac itself), and how often it has changed hands.
    public struct Shown: Equatable, Sendable {
        public var id: String, keeper: String?, times: Int
        public init(id: String, keeper: String?, times: Int) { (self.id, self.keeper, self.times) = (id, keeper, times) }
    }
    /// A tab that is another service's now, and how often it has changed hands with that.
    public struct Move: Equatable, Sendable { public var id: String, to: String, times: Int }
    /// Those of `shown` that another service has taken over since: it says that it keeps the
    /// tab, and has more right to it than who carTerm has it with. As between services
    /// (`mesh.rs`): the larger number of hands, then the larger id. What this Mac keeps itself
    /// goes when its own service says so (`handed`), which knows this Mac's id.
    public func moves(_ shown: [Shown]) -> [Move] {
        func claims(_ tab: String) -> [(service: String, times: Int)] {
            known.compactMap { id, k in k.tabs.first { $0.id.caseInsensitiveCompare(tab) == .orderedSame }.map { (id, $0.times ?? 0) } }
        }
        return shown.compactMap { s in
            let all = claims(s.id)
            guard let keeper = s.keeper else {
                guard let h = handed.first(where: { $0.tab.caseInsensitiveCompare(s.id) == .orderedSame }) else { return nil }
                return Move(id: s.id, to: h.to, times: all.first { $0.service == h.to }?.times ?? s.times + 1)
            }
            // What its keeper says counts for it, where that says anything.
            let has = max(s.times, all.first { $0.service == keeper }?.times ?? 0)
            guard let best = all.filter({ $0.service != keeper && $0.times > 0 && ($0.times > has || $0.times == has && $0.service > keeper) }).max(by: { ($0.times, $0.service) < ($1.times, $1.service) }) else { return nil }
            return Move(id: s.id, to: best.service, times: best.times)
        }
    }
}

/// What carTerm says to its own service about the network. Each is one line of JSON.
public enum LinkedAsk {
    private static func data(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
    /// Which one this Mac's service is: its id, its name, how it is drawn ("shape colour light"),
    /// and which carTerm it is of.
    public static func me(id: String, name: String, mark: String, version: String) -> Data { data(["t": "me", "id": id, "name": name, "mark": mark, "version": version]) }
    /// Who is in; `watch`: again on that line whenever something is another. `records`: with
    /// all records, which carTerm takes to a service that this one has no line with.
    public static func members(watch: Bool, records: Bool = false) -> Data { data(["t": "members", "watch": watch, "records": records]) }
    /// The tabs that carTerm keeps itself.
    public static func keeps(_ tabs: [LinkedNet.Tab]) -> Data {
        let list = (try? JSONEncoder().encode(tabs)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        return data(["t": "keeps", "tabs": list])
    }
    /// Lets a service or a device in; the answer has all records. `again`: the user says so; one
    /// that was taken away does not come back by itself (it answers "taken out").
    public static func admit(key: String, service: Bool, id: String, name: String, again: Bool = false) -> Data {
        data(["t": "admit", "key": key, "service": service, "id": id, "name": name, "again": again])
    }
    /// How two services become one network, by what each says of itself (`link.rs` `join`):
    /// one that has others already lets in one that has none; where both have others, the user
    /// takes one of them out first.
    public enum Way: Equatable, Sendable { case same, admitThere, admitHere, linked }
    public static func way(mine: LinkedNet, theirs: LinkedNet) -> Way {
        guard let a = mine.key, let b = theirs.key else { return .admitHere }
        if mine.isMember, theirs.isMember, mine.services.contains(where: { $0.key == b }), theirs.services.contains(where: { $0.key == a }) { return .same }
        let (has, have) = (mine.isMember && mine.services.contains { $0.key != a }, theirs.isMember && theirs.services.contains { $0.key != b })
        return has && have ? .linked : have ? .admitThere : .admitHere
    }
    /// Another service has let this one in: with its records from now on (`LinkedNet.records`).
    public static func join(records: Data) -> Data {
        data(["t": "join", "records": (try? JSONSerialization.jsonObject(with: records)) ?? []])
    }
    /// Takes a member away for good; `keep`: the keys of those it has let in that stay.
    public static func expel(key: String, keep: [String]) -> Data { data(["t": "expel", "key": key, "keep": keep]) }
    /// What a service is told that takes a tab over (`carterm-service link take`).
    public static func take(_ tab: LinkedNet.Tab, from: String, text: String) -> Data {
        let its = (try? JSONEncoder().encode(tab)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
        return data(["tab": tab.id, "from": from, "its": its, "text": text])
    }
    /// The network's machines (`Service/src/machines.rs`). `said`: this Mac's own list, and
    /// `seen`: which answer that list is like; `renamed`: what is called otherwise here since.
    /// `theirs`: the items of another service, which carTerm carries where the two have no line.
    public static func machines(said: SharedMachines.Said? = nil, seen: String? = nil, renamed: [(String, String)] = [], theirs: Data? = nil) -> Data {
        var o = JSON.Object([("t", .string("machines")), ("said", said?.json), ("seen", seen.map(JSON.string))])
        if !renamed.isEmpty { o["renamed"] = .array(renamed.map { .array([.string($0.0), .string($0.1)]) }) }
        if let theirs, let t = try? JSONText(String(decoding: theirs, as: UTF8.self)).value, t != .null { o["theirs"] = t }
        return Data(JSON.object(o).flat.utf8)
    }
    /// Why it said no; nil: it did not.
    public static func failure(_ answer: Data?) -> String? {
        guard let answer, let o = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else { return "no answer" }
        return o["t"] as? String == "failed" ? o["why"] as? String ?? "?" : nil
    }
}
