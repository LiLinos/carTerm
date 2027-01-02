import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import WebRemote

/// This Mac's part in the network of services (technical-design.md §23.14 第 2 步). Its own
/// service is told which one it is and what carTerm keeps; it says who is in the network, what
/// the others keep, and which tab another one has taken over. The services that this Mac has
/// joined are let in, or let this Mac in. And a tab goes from one of them to another (换手).
@MainActor
final class Linked {
    static let shared = Linked()
    static let didChange = Notification.Name("CarTermLinkedDidChange")
    private static var defaults: UserDefaults { Hub.defaults }

    /// As this Mac's own service said last; nil: it has not been asked, there is nothing to ask for.
    private(set) var net: LinkedNet? {
        didSet {
            // How long ago something was heard counts from here.
            netAt = Date()
            guard net != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
            // How the services are drawn is theirs to say: the signs are drawn anew.
            let shapes = { (n: LinkedNet?) in n?.services.map { [$0.id, $0.shape ?? ""] } ?? [] }
            if shapes(net) != shapes(oldValue) { NotificationCenter.default.post(name: SettingsStore.hostSettingsDidChange, object: nil) }
        }
    }
    private var netAt = Date()
    /// The shape that a service of the network says it is drawn with (§23.14): this Mac's own
    /// (`Machines.mac`), one that this Mac uses, or one on a machine here that it does not use.
    /// nil: in no network, or it has said none.
    func shape(of key: String) -> HostMark.Shape? {
        guard let net, let id = id(of: key) ?? LinkedMachines.shared.service(on: key) else { return nil }
        return Self.shape(net.service(id))
    }
    static func shape(_ m: LinkedNet.Member?) -> HostMark.Shape? { m?.shape.flatMap { s in HostMark.Shape.allCases.first { "\($0)" == s } } }
    /// The services of the machines here, by the machines' names: as each said when it was asked.
    private var ids: [String: String] = (defaults.dictionary(forKey: "linkedIDs") as? [String: String]) ?? [:] {
        didSet { if ids != oldValue { Self.defaults.set(ids, forKey: "linkedIDs") } }
    }
    /// Those that the user has taken out of the network: they are not let in again by themselves.
    private var out = Set(defaults.stringArray(forKey: "linkedOut") ?? []) {
        didSet { if out != oldValue { Self.defaults.set(out.sorted(), forKey: "linkedOut") } }
    }
    /// Why one of them is not in one network with this Mac, in words for the user.
    private(set) var trouble: [String: String] = [:] { didSet { if trouble != oldValue { NotificationCenter.default.post(name: Self.didChange, object: nil) } } }

    // MARK: This Mac's own service

    private var line: ServiceWebLine?, opens = 0, isOpening = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    /// The list that this Mac's service said last had other services in it. They are shown, and
    /// can be removed, also when this Mac uses none of them and gives out no page (§23.14 图 3).
    private var hadOthers = defaults.bool(forKey: "linkedOthers") {
        didSet { if hadOthers != oldValue { Self.defaults.set(hadOthers, forKey: "linkedOthers") } }
    }
    /// There is a network to speak of: a service that this Mac uses, the page for devices, or
    /// other services in its own service's list.
    private var isWanted: Bool { !Hub.shared.isAlone || WebAccess.shared.isOn || hadOthers }

    /// At launch, and whenever there is a reason for it. With carTerm alone on one Mac nothing
    /// is started and nothing is asked.
    func start() {
        guard isWanted, line == nil, !isOpening, let service = KeptPrograms.shared.service else { return }
        isOpening = true
        opens += 1
        let n = opens, me = me
        Task {
            let l = await Task.detached { () -> ServiceWebLine? in
                _ = service.asks(me)
                return service.standingLine(LinkedAsk.members(watch: true), received: { d in Task { @MainActor in Linked.shared.heard(d, n) } },
                                            over: { Task { @MainActor in Linked.shared.lost(n) } })
            }.value
            isOpening = false
            // Over before it was there.
            guard n == opens, let l else { l?.close(); return retry() }
            line = l
            said = nil
            tellKeeps()
        }
        if timer == nil {
            let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { Linked.shared.tick() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            for name in [Palette.didChange, SettingsStore.hostSettingsDidChange] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Linked.shared.tellMe() } })
            }
        }
    }
    private var me: Data { LinkedAsk.me(id: WebAccess.shared.macID, name: DemoMode.localName, mark: WebAccess.shared.ownMark, version: ServerPrograms.version) }
    private var toldMe: Data?
    /// What this Mac is called or how it is drawn may be another.
    private func tellMe() {
        let me = me
        guard line != nil, me != toldMe else { return }
        toldMe = me
        Task { _ = await asked(me) }
    }

    private func lost(_ n: Int) {
        guard n == opens else { return }
        line?.close()
        line = nil
        opens += 1
        retry()
    }
    /// The service was replaced by a newer one, or ended with nobody on it: again in a moment.
    private func retry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { Linked.shared.start() } }
    }

    func asked(_ question: Data) async -> Data? {
        guard let service = KeptPrograms.shared.service else { return nil }
        return await Task.detached { service.asks(question) }.value
    }

    #if DEBUG
    func forgetOutForTests(_ key: String) { out.remove(key) }
    private var isGiven = false
    /// As if this Mac's service had said so, for pictures of what goes with a network; nil:
    /// what it really says again.
    func setForTests(_ said: Data?, ids: [String: String] = [:]) {
        isGiven = said != nil
        self.ids = ids
        net = said.flatMap(LinkedNet.init)
    }
    #endif

    private func heard(_ d: Data, _ n: Int) {
        #if DEBUG
        if isGiven { return }
        #endif
        guard n == opens || isOpening, let new = LinkedNet(d) else { return }
        // This Mac gives out its page at another address than before, or has begun to: the
        // services that are connected hear of it (`carry`).
        let address = { (n: LinkedNet) in n.id.flatMap { n.service($0)?.url } ?? "" }
        let isMoved = net.map { address($0) != address(new) } == true && !address(new).isEmpty
        net = new
        hadOthers = new.isMember && !new.others.isEmpty
        follow()
        if isMoved { ServerPrograms.shared.linkAgain(Array(ids.keys)) }
        // The machines of the network are others than this Mac last took, or it has not looked
        // since it runs (`LinkedMachines`).
        if new.isMember, new.machines != nil, new.machines != LinkedMachines.shared.at || !LinkedMachines.shared.hasLooked { LinkedMachines.shared.look() }
    }

    // MARK: What this Mac keeps

    private var said: [LinkedNet.Tab]?
    private static var sessions: [SessionViewController] { (NSApp.delegate as? AppDelegate)?.everySession ?? [] }

    /// The tabs that carTerm keeps itself, as the others are to know them.
    private var kept: [LinkedNet.Tab] {
        Self.sessions.filter { $0.keptBy == Machines.mac && $0.tmuxPaneOf == nil }.compactMap { s in
            guard let hangs = s.hangs else { return nil }
            let red = s.target.map { AgentService.shared.isProduction($0) } == true
            var t = LinkedNet.Tab(id: s.id.uuidString.lowercased(), title: s.plainTitle, host: hangs == .here ? nil : s.target?.value, hangs: hangs, times: s.handovers,
                                  named: s.givenName != nil ? true : nil, readOnly: red ? true : nil)
            if hangs != .here, let name = s.target?.value { t.entry = entry(name) }
            return t
        }
    }
    /// The way to a machine, for a service that does not have it in its list.
    private func entry(_ name: String) -> LinkedNet.Entry? {
        let ctx = AppContext.shared, s = ctx.settings.hostSettings(for: name)
        var e = LinkedNet.Entry(tmuxSession: s.tmuxSession, remoteCommand: s.remoteCommand, remoteLang: s.remoteLang, keepsPrograms: s.keepsPrograms ? true : nil)
        if let h = ctx.savedHost(named: name) { (e.hostName, e.user, e.port, e.proxyJump) = (h.hostName, h.user, h.port, h.proxyJump) }
        return e
    }
    private func tick() {
        guard line != nil else { return start() }
        tellKeeps()
    }
    /// Said when it is another list than the last time.
    func tellKeeps() {
        let now = kept
        guard line != nil, now != said else { return }
        said = now
        Task { if LinkedAsk.failure(await asked(LinkedAsk.keeps(now))) != nil { said = nil } }
    }

    // MARK: Who is in it

    /// The id of the service on that machine, by its key in the list.
    func id(of key: String) -> String? { key == Machines.mac ? net?.id ?? WebAccess.shared.macID : ids[key] }
    /// The machine here whose service has that id; nil: one that this Mac has no way to.
    func key(of id: String) -> String? {
        if id.caseInsensitiveCompare(net?.id ?? WebAccess.shared.macID) == .orderedSame { return Machines.mac }
        return ids.first { $0.value.caseInsensitiveCompare(id) == .orderedSame && Hub.shared.has(Machines.target($0.key)) }?.key
    }
    /// What a service is called: by its machine here, else as it calls itself.
    func name(of id: String) -> String { key(of: id).map(Machines.name) ?? net?.service(id)?.name ?? L("另一个后台") }
    /// It is in one network with this Mac's own service.
    func isMember(_ key: String) -> Bool {
        guard let net, net.isMember, let id = id(of: key) else { return false }
        return net.service(id) != nil
    }
    /// The user has taken it out, and it stays out.
    func isOut(_ key: String) -> Bool { out.contains(key) }

    // MARK: Those of the list that this Mac does not use

    /// The services of the network that this Mac has no line to (§23.14 图 3): they are listed
    /// all the same, so that one which never comes back can be removed.
    var others: [LinkedNet.Member] {
        guard let net, net.isMember else { return [] }
        return net.others.filter { key(of: $0.id) == nil }
    }
    /// Nothing of a network to show: this Mac uses no other service, and its own is in a list
    /// with no other.
    var isSingle: Bool { Hub.shared.isAlone && others.isEmpty }
    /// The key of such a one in a list where it has no machine: not a name that a machine can have.
    static func key(other m: LinkedNet.Member) -> String { "\u{2}" + m.id.lowercased() }
    func other(key: String) -> LinkedNet.Member? { key.hasPrefix("\u{2}") ? others.first { Self.key(other: $0) == key } : nil }
    /// The service on that machine is one of the network's, and this Mac does not use it.
    func unused(on machine: String) -> LinkedNet.Member? {
        guard machine != Machines.mac, let id = LinkedMachines.shared.service(on: machine) else { return nil }
        return others.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }
    /// Whether it is there, as this Mac's own service knows, which has a line to those that
    /// give out a page. nil: it gives none out, nobody here knows.
    func isThere(_ m: LinkedNet.Member) -> Bool? { m.url?.isEmpty == false ? net?.known(m.id)?.here ?? false : nil }
    /// Since when it has not been there; nil: it is there, or this Mac's service has not heard it since it runs.
    func awaySince(_ m: LinkedNet.Member) -> Date? {
        guard isThere(m) == false, let ago = net?.known(m.id)?.ago else { return nil }
        return netAt.addingTimeInterval(-Double(ago))
    }
    /// How many tabs it keeps, as this Mac's service heard it last; nil: never, since it runs.
    func kept(by m: LinkedNet.Member) -> Int? { net?.known(m.id)?.tabs.count }
    /// Takes one that this Mac does not use out of the network, for good. `along`: with the
    /// devices that it has let in. Why not; nil: done.
    func takeOut(_ m: LinkedNet.Member, along: Bool) async -> String? {
        LinkedAsk.failure(await asked(LinkedAsk.expel(key: m.key, keep: along ? [] : (net?.devices(by: m.id) ?? []).map(\.key))))
    }
    /// Phones, tablets and browsers that were paired with any of the services.
    var devices: [LinkedNet.Member] { net?.isMember == true ? net!.devices : [] }
    func devices(by key: String) -> [LinkedNet.Member] { id(of: key).flatMap { net?.devices(by: $0) } ?? [] }

    /// Pages have what that tab shows from the service that keeps it, which gives out a page
    /// of its own: this Mac's page leaves it out.
    func isShownThere(_ s: SessionViewController) -> Bool {
        let k = s.keptBy
        guard k != Machines.mac, let net, net.isMember, let id = ids[k] else { return false }
        return net.service(id)?.url?.isEmpty == false
    }

    func renamed(_ old: String, _ new: String) {
        if let i = ids.removeValue(forKey: old) { ids[new] = i }
        if out.remove(old) != nil { out.insert(new) }
        if let t = trouble.removeValue(forKey: old) { trouble[new] = t }
    }

    /// The service on `t`, which this Mac uses, and this Mac's own are one network from now on:
    /// the one that has others already lets the other one in (`LinkedAsk.way`). Asked whenever
    /// it is connected; nothing happens where they are one already.
    /// `again`: the user wants it in, also when it was taken out before.
    func link(_ t: SSHTarget, again: Bool = false) async {
        if again { out.remove(t.value) }
        guard Hub.shared.has(t), !out.contains(t.value), KeptPrograms.shared.service != nil else { return }
        start()
        let name = t.value
        let there = await ServerPrograms.shared.run(ServerService.link, on: t)
        guard there.status == 0, let theirs = LinkedNet(Self.lastLine(there.stdout)), let key = theirs.key, let id = theirs.id else {
            // One of before this version knows no such word: it is as it was.
            if !there.stderr.contains("unknown words") { appLog.error("link \(name, privacy: .public): \(ServerPrograms.last(there.stderr) ?? "no answer", privacy: .public)") }
            return
        }
        ids[name] = id
        // Told who it is with the same question: it may have been started a moment ago.
        guard let mine = await asked(me).flatMap(LinkedNet.init), let myKey = mine.key, let myID = mine.id else {
            appLog.error("link \(name, privacy: .public): this Mac's service does not say who it is")
            // Once more in a moment; after that when the machine is connected the next time.
            if retried.insert(name).inserted {
                try? await Task.sleep(for: .seconds(3))
                await link(t, again: again)
            }
            return
        }
        retried.remove(name)
        switch LinkedAsk.way(mine: mine, theirs: theirs) {
        case .same:
            trouble[name] = nil
            await carry(to: t)
        case .linked: trouble[name] = L("它已经和别的后台连在一起。先在那边把它移除，再添加到这里。")
        case .admitHere:
            // The one on that machine was set up anew: its key of before is nobody's any more.
            let stale = mine.services.filter { $0.key != key && $0.id.caseInsensitiveCompare(id) == .orderedSame }
            for old in stale { _ = await asked(LinkedAsk.expel(key: old.key, keep: mine.devices(by: old.id).map(\.key))) }
            let answer = await asked(LinkedAsk.admit(key: key, service: true, id: id, name: name, again: again || !stale.isEmpty))
            guard let records = answer.flatMap(LinkedNet.records) else {
                appLog.error("link \(name, privacy: .public): not let in here, \(LinkedAsk.failure(answer) ?? "no records", privacy: .public)")
                return failed(name, LinkedAsk.failure(answer))
            }
            let r = await ServerPrograms.shared.run(ServerService.linkJoin, on: t, saying: records)
            if r.status == 0 { trouble[name] = nil } else { failed(name, ServerPrograms.last(r.stderr)) }
            await take(r)
        case .admitThere:
            let r = await ServerPrograms.shared.run(ServerService.linkAdmit, on: t, saying: LinkedAsk.admit(key: myKey, service: true, id: myID, name: DemoMode.localName, again: again))
            guard r.status == 0, let records = LinkedNet.records(in: Self.lastLine(r.stdout)) else { return failed(name, ServerPrograms.last(r.stderr)) }
            let why = LinkedAsk.failure(await asked(LinkedAsk.join(records: records)))
            if let why { failed(name, why) } else { trouble[name] = nil }
        }
        appLog.info("link \(name, privacy: .public): \(self.trouble[name] ?? "one network", privacy: .public)")
        // One network: its machines and this Mac's are one list (`LinkedMachines`).
        if trouble[name] == nil { await LinkedMachines.shared.meet(t) }
    }
    private var retried: Set<String> = []
    /// The two hear each other's records by way of carTerm. Where a service is, is in what it
    /// says of itself, and that goes over the line between the two: one that opened its page
    /// after it was added, and one that connects to nobody itself (Windows), is found by this.
    private func carry(to t: SSHTarget) async {
        guard let mine = await asked(LinkedAsk.members(watch: false, records: true)).flatMap(LinkedNet.records) else { return }
        await take(await ServerPrograms.shared.run(ServerService.linkJoin, on: t, saying: mine))
    }
    /// What a service answered to `link join`: its records, for this Mac's own.
    private func take(_ answer: SSHRunResult) async {
        guard answer.status == 0, let theirs = LinkedNet.records(in: Self.lastLine(answer.stdout)) else { return }
        _ = await asked(LinkedAsk.join(records: theirs))
    }
    private func failed(_ name: String, _ why: String?) {
        // Taken out on another machine: it stays out until the user lets it in here.
        if why?.hasSuffix("taken out") == true {
            out.insert(name)
            trouble[name] = L("它已被移除，现在独立运行。")
            return
        }
        trouble[name] = why == "linked" ? L("它已经和别的后台连在一起。先在那边把它移除，再添加到这里。") : L("没有和这台 Mac 的后台连成一片：\(why ?? L("没有回答"))")
    }
    private static func lastLine(_ s: String) -> Data { Data((s.split(separator: "\n").last ?? "").utf8) }

    /// Takes the service of that machine out of the network, for good: it is by itself from then
    /// on. `keeping`: the devices that it has let in and that stay. Why not; nil: done.
    func takeOut(_ key: String, keeping: [LinkedNet.Member]) async -> String? {
        guard let id = ids[key], let m = net?.service(id) else { out.insert(key); return nil }
        let why = LinkedAsk.failure(await asked(LinkedAsk.expel(key: m.key, keep: keeping.map(\.key))))
        if why == nil { out.insert(key); ids[key] = nil; trouble[key] = nil }
        return why
    }
    /// The user wants it in again.
    func letIn(_ key: String) async {
        out.remove(key)
        trouble[key] = nil
        if let t = Machines.target(key) { await link(t, again: true) }
    }
    /// All that was on that machine has been taken away, its key with it: it is no member any
    /// more. What it has let in stays.
    func gone(_ key: String) async {
        guard let id = ids[key], let m = net?.service(id) else {
            return appLog.info("link \(key, privacy: .public): gone, and not in the list here (its id \(self.ids[key] == nil ? "is not known" : "is known", privacy: .public), \(self.net?.services.count ?? -1, privacy: .public) services)")
        }
        if let why = LinkedAsk.failure(await asked(LinkedAsk.expel(key: m.key, keep: devices(by: key).map(\.key)))) {
            appLog.error("link \(key, privacy: .public): gone, but not taken out of the list: \(why, privacy: .public)")
        }
        (ids[key], trouble[key]) = (nil, nil)
    }
    /// A device is not to get in anywhere any more.
    func remove(device id: UUID) {
        guard let m = net?.devices.first(where: { $0.id.caseInsensitiveCompare(id.uuidString) == .orderedSame }) else { return }
        Task { _ = await asked(LinkedAsk.expel(key: m.key, keep: [])) }
    }
    func remove(_ device: LinkedNet.Member) async -> String? { LinkedAsk.failure(await asked(LinkedAsk.expel(key: device.key, keep: []))) }

    /// A phone, a tablet or a browser that gets in: one of the network's list, or one that was
    /// paired with this Mac before devices had keys and has not opened the page since.
    struct Device: Equatable {
        var id: String, name: String
        /// The machine here whose service has let it in; nil: this Mac, or one unknown here.
        var by: String?
        /// What the service that has let it in is called, where it is another than this Mac's
        /// and still of the network.
        var from: String?
        var member: LinkedNet.Member?
    }
    var everyDevice: [Device] {
        let own = WebAccess.shared.devices.map { (id: $0.id.uuidString.lowercased(), name: $0.name) }
        var all = devices.map { m in
            let by = key(of: m.by).flatMap { $0 == Machines.mac ? nil : $0 }
            return Device(id: m.id.lowercased(), name: own.first { $0.id == m.id.lowercased() }?.name ?? m.name, by: by,
                          from: by.map(Machines.name) ?? (key(of: m.by) == nil ? net?.service(m.by)?.name : nil), member: m)
        }
        let seen = Set(all.map(\.id))
        all += own.filter { !seen.contains($0.id) }.map { Device(id: $0.id, name: $0.name) }
        return all
    }
    /// Nowhere any more: with this Mac, and with the others by its key.
    func remove(_ d: Device) {
        if let own = WebAccess.shared.devices.first(where: { $0.id.uuidString.lowercased() == d.id }) { WebAccess.shared.remove(own) }
        else if let m = d.member { Task { _ = await remove(m) } }
    }

    // MARK: From one to another (换手)

    /// The tabs that another service has taken over since are shown from that one.
    private func follow() {
        guard let net else { return }
        let all = Self.sessions.filter { $0.tmuxPaneOf == nil && !$0.isTmux }
        let shown = all.map { s in LinkedNet.Shown(id: s.id.uuidString.lowercased(), keeper: s.keptBy == Machines.mac ? nil : ids[s.keptBy] ?? "?", times: s.handovers) }
        for m in net.moves(shown) {
            guard let s = all.first(where: { $0.id.uuidString.lowercased() == m.id }), !moving.contains(s.id) else { continue }
            if let k = key(of: m.to), let t = Machines.target(k) { s.handed(to: t, times: m.times) } else if key(of: m.to) != Machines.mac { s.handedAway(to: name(of: m.to), times: m.times) }
        }
        tellKeeps()
    }
    /// Those that this Mac is just handing on itself.
    private var moving: Set<UUID> = []

    /// Who could have a tab instead of the one that keeps it: this Mac, and the services that
    /// are there. One that has no key for the tab's machine yet asks for the password in the tab.
    func takers(for s: SessionViewController) -> [String] {
        guard s.canBeHanded else { return [] }
        let now = s.keptBy
        return Machines.services.filter { k in
            guard k != now else { return false }
            if k == Machines.mac { return true }
            guard let t = Machines.target(k) else { return false }
            return HubWatch.shared.away(t) == nil
        }
    }
    /// The one that the bar of a tab offers while its keeper is away: another service that gets
    /// to the tab's machine by itself, which is there when this Mac is not; else this Mac.
    func taker(for s: SessionViewController) -> String? {
        guard let machine = s.target?.value else { return nil }
        let all = takers(for: s)
        return all.first { $0 != Machines.mac && HubLogins.shared.isReady(machine, on: $0) } ?? (all.contains(Machines.mac) ? Machines.mac : all.first)
    }

    /// The tab goes to another keeper: `key`, a service's machine or this Mac. A new login is
    /// asked about first, as on the page.
    func hand(_ s: SessionViewController, to key: String, in w: NSWindow?) {
        guard s.canBeHanded, s.keptBy != key else { return }
        let go = { Task { if let why = await self.hand(s, to: key), let w = w ?? NSApp.mainWindow { HubMove.tell(L("\(Machines.name(key)) 没有接过去"), why, in: w) } } }
        guard s.hangs == .ssh, s.isRunning, let w = w ?? NSApp.mainWindow else { _ = go(); return }
        HubMove.ask(L("在 \(Machines.name(key)) 上重新打开“\(s.plainTitle)”？"), [L("正在运行的程序不会跟过去。")], L("重新打开"), in: w) { _ = go() }
    }
    /// Why not, in words; nil: done.
    func hand(_ s: SessionViewController, to key: String) async -> String? {
        guard s.canBeHanded, let machine = s.target else { return L("这个标签页只能留在保管它的那台机器上。") }
        let from = s.keptBy, tab = s.id.uuidString.lowercased()
        guard from != key, !moving.contains(s.id) else { return nil }
        let times = net?.times(after: tab, mine: s.handovers) ?? s.handovers + 1
        moving.insert(s.id)
        defer { moving.remove(s.id) }
        // A new login begins where the shell is now: asked while the one before still answers,
        // since nothing here may be following the folder (the files panel is hidden).
        var folder: String?
        if s.hangs == .ssh { folder = await s.directoryNow() ?? s.currentDirectory }
        guard !s.isClosed else { return nil }
        if key == Machines.mac {
            s.takeOver(times: times, in: folder)
        } else {
            guard let to = Machines.target(key), Hub.shared.has(to) else { return L("它上面没有后台。") }
            guard await Hub.reach(to) else { return L("现在连不上它。") }
            var its = LinkedNet.Tab(id: tab, title: s.plainTitle, host: HubLogins.shared.name(of: machine.value, on: to), hangs: s.hangs, times: s.handovers, entry: entry(machine.value), named: s.givenName != nil ? true : nil)
            its.cwd = folder
            let (why, opened) = await take(its, from: from, at: to, machine)
            if let why { return why }
            guard !s.isClosed else { return nil }
            s.handed(to: to, times: times, opened: opened, in: folder)
        }
        letGo(s.id, by: from, now: key)
        return nil
    }
    /// One of the tabs in the sheet (图 3): one that carTerm shows, or one that it only knows of.
    func hand(_ i: HubHandSheet.Item, from hub: String, to key: String) async -> String? {
        if let s = i.session { return await hand(s, to: key) }
        guard let k = i.known, let name = i.machine, let machine = Machines.target(name), let id = UUID(uuidString: i.id) else { return L("这个标签页只能留在保管它的那台机器上。") }
        if key == Machines.mac {
            // Shown here from now on, in the window in front.
            guard let w = (NSApp.delegate as? AppDelegate)?.windowToOpenIn() else { return L("没有回答") }
            let s = w.take(machine, id: id, times: net?.times(after: i.id, mine: k.times ?? 0) ?? (k.times ?? 0) + 1)
            if k.named == true { s.takeName(k.title) }
        } else {
            guard let to = Machines.target(key), Hub.shared.has(to) else { return L("它上面没有后台。") }
            guard await Hub.reach(to) else { return L("现在连不上它。") }
            var its = k
            its.host = HubLogins.shared.name(of: name, on: to)
            if its.entry == nil { its.entry = entry(name) }
            let (why, opened) = await take(its, from: hub, at: to, machine)
            if let why { return why }
            // It has no list of tabs of its own: shown here, and it holds the terminal.
            if !opened {
                guard let w = (NSApp.delegate as? AppDelegate)?.windowToOpenIn() else { return L("没有回答") }
                let s = w.take(machine, id: id, times: net?.times(after: i.id, mine: k.times ?? 0) ?? (k.times ?? 0) + 1, keeper: to)
                if k.named == true { s.takeName(k.title) }
            }
        }
        letGo(id, by: hub, now: key)
        return nil
    }
    /// The service on `to` opens the tab under its id (`carterm-service link take`). `why`:
    /// why not, in words. `opened` false without a reason: it gives out no page and so has no
    /// list of tabs; carTerm opens the terminal through it, as it does with a new tab.
    private func take(_ its: LinkedNet.Tab, from: String, at to: SSHTarget, _ machine: SSHTarget) async -> (why: String?, opened: Bool) {
        let words = L("以上是 \(Machines.name(from)) 保管时的画面，以下由 \(Machines.name(to.value)) 重新登录。")
        let r = await ServerPrograms.shared.run(ServerService.linkTake, on: to, saying: LinkedAsk.take(its, from: id(of: from) ?? "", text: words))
        guard r.status != 0 else { return (nil, true) }
        let why = ServerPrograms.last(r.stderr) ?? ""
        if why.hasSuffix("no list") { return (nil, false) }
        return (why.hasSuffix("host") ? L("它登录不了 \(machine.value)。") : why.hasSuffix("here") ? L("这个标签页只能留在保管它的那台机器上。") : why.isEmpty ? L("没有回答") : why, false)
    }
    /// Whoever had it lets go when it hears of the new one; one that this Mac reaches is told
    /// now, and one that is away when it is back.
    private func letGo(_ id: UUID, by from: String, now key: String) {
        if from != Machines.mac, from != key, Machines.target(from) != nil { ServerPrograms.shared.end(id, on: from) }
        said = nil
        tellKeeps()
    }

    /// A page asks this Mac to take a tab over from the service with the id `from` (§23.14):
    /// one that carTerm shows already goes on in its window; else it is one of the device's.
    /// Why not, as the page knows it (`none`, `host`, `here`); nil: done.
    func adopt(_ id: UUID, from: String, _ its: WebRequest.Taken, grid: TerminalGrid?) -> String? {
        if let s = Self.sessions.first(where: { $0.id == id }) {
            guard s.canBeHanded else { return "here" }
            if s.keptBy != Machines.mac { Task { _ = await hand(s, to: Machines.mac) } }
            return nil
        }
        guard let there = its.host, ["tmux", "kept", "ssh"].contains(its.hangs) else { return "here" }
        // By its name here, where the other one calls it otherwise.
        let name = key(of: from).flatMap(Machines.target).map { HubLogins.shared.name(here: there, on: $0) } ?? there
        guard AppContext.shared.hostAliases().contains(name), let machine = Machines.target(name), machine.page == nil, !machine.isContainer,
              !AgentService.shared.isProduction(machine), let app = NSApp.delegate as? AppDelegate else { return "host" }
        let times = net?.times(after: id.uuidString.lowercased(), mine: its.times ?? 0) ?? (its.times ?? 0) + 1
        if let grid {
            let s = DeviceTabs.shared.take(machine, id: id, times: times, grid)
            if its.named == true { s.takeName(its.title) }
        } else {
            let s = app.windowToOpenIn().take(machine, id: id, times: times)
            if its.named == true { s.takeName(its.title) }
        }
        if let k = key(of: from) { letGo(id, by: k, now: Machines.mac) } else { said = nil; tellKeeps() }
        return nil
    }
}
