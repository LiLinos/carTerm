import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// This Mac's machines as one list with those of the network of services (technical-design.md
/// §23.14 第 3 步). The services keep the list alike between them; this Mac says its own to its
/// own service and takes what that says it is to be (`SharedMachines`). carTerm also carries
/// what its own service and each of the others have to the other: some have no line between
/// them, and each says what it calls the machines itself.
@MainActor
final class LinkedMachines {
    static let shared = LinkedMachines()
    private var context: AppContext { .shared }
    private static let home = DemoMode.home ?? NSHomeDirectory()
    private static let themes = Set([TerminalTheme.automaticID] + TerminalTheme.builtIn.map(\.id))

    // MARK: What is kept from one run to the next

    private struct Kept: Codable, Equatable {
        /// A `SharedMachines.Echo`, as text. `hosts`: the machine's entry here when it was
        /// taken, for as long as what the settings make of it is not known.
        struct Told: Codable, Equatable {
            var told: String
            var mine: String? = nil
            var hosts: String? = nil
        }
        /// Which answer this Mac's list is like.
        var seen: String?
        /// Which machines the network had then (`LinkedNet.machines`).
        var at: String?
        var echo: [String: Told] = [:]
        var refused: [String] = []
        /// Which machine of the network each of this Mac's is.
        var borns: [String: String] = [:]
        /// What each service that this Mac uses calls them, by that.
        var names: [String: [String: String]] = [:]
        /// Called otherwise here since its service last heard of them.
        var renamed: [[String]] = []
        /// The services that run on the machines, as the network has it.
        var services: [String: String] = [:]
    }
    private var kept: Kept = Hub.defaults.data(forKey: "linkedMachines").flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? .init() {
        didSet {
            guard kept != oldValue else { return }
            Hub.defaults.set(try? JSONEncoder().encode(kept), forKey: "linkedMachines")
            // Which machines run a service of the network shows in the list of machines.
            if kept.services != oldValue.services { NotificationCenter.default.post(name: Linked.didChange, object: nil) }
        }
    }
    /// The names that a service of before this version had for them, as this Mac and it agreed.
    private lazy var before: [String: [String: String]] = {
        struct Agreed: Decodable { struct Machines: Decodable { var names: [String: String] }; var machines: Machines }
        return (Hub.defaults.data(forKey: "serviceAgreed").flatMap { try? JSONDecoder().decode([String: Agreed].self, from: $0) } ?? [:]).mapValues(\.machines.names)
    }()

    private static func object(_ s: String?) -> JSON.Object? { s.flatMap { if case .object(let o)? = try? JSONText($0).value { o } else { nil } } }
    private static func text(_ o: JSON.Object) -> String { JSON.object(o).flat }

    /// The id of the service that runs on a machine, as the network says: also of one that this
    /// Mac does not use.
    func service(on machine: String) -> String? { kept.services[machine] }
    #if DEBUG
    /// As if the network had said which machines run a service, for pictures.
    func setServicesForTests(_ s: [String: String]) -> [String: String] { defer { kept.services = s }; return kept.services }
    #endif
    /// The machines that the others have as well.
    var shared: [String] { kept.echo.keys.sorted() }
    /// The machine in whose ~/.ssh/config one of them stands, where that is another one than this
    /// Mac: where it is, is changed there.
    func owner(of machine: String) -> String? {
        guard case .string(let o)? = Self.object(kept.echo[machine]?.told)?[SharedMachines.owner], o != DemoMode.localName else { return nil }
        return o
    }

    /// What the service on `hub` calls one of this Mac's machines.
    func name(of machine: String, on hub: SSHTarget) -> String {
        guard let its = kept.names[hub.value] else { return before[hub.value]?[machine] ?? machine }
        return kept.borns[machine].flatMap { its[$0] } ?? machine
    }
    /// What this Mac calls the one that is called so there.
    func name(here there: String, on hub: SSHTarget) -> String {
        guard let its = kept.names[hub.value] else { return before[hub.value]?.first { $0.value == there }?.key ?? there }
        guard let born = its.first(where: { $0.value == there })?.key else { return there }
        return kept.borns.first { $0.value == born }?.key ?? there
    }

    /// The machine goes by another name here. What the user calls otherwise is said to the
    /// service before anything else: it is the same machine.
    func renamed(_ old: String, _ new: String) {
        var k = kept
        if let e = k.echo.removeValue(forKey: old) { k.echo[new] = e }
        if let b = k.borns.removeValue(forKey: old) { k.borns[new] = b }
        if let s = k.services.removeValue(forKey: old) { k.services[new] = s }
        if let n = k.names.removeValue(forKey: old) { k.names[new] = n }
        if !isTaking { k.renamed.append([old, new]) }
        kept = k
        if let n = before.removeValue(forKey: old) { before[new] = n }
        for hub in before.keys { if let n = before[hub]?.removeValue(forKey: old) { before[hub]?[new] = n } }
        if let c = carried.removeValue(forKey: old) { carried[new] = c }
        if !isTaking { lookSoon() }
    }
    /// This Mac does without the service on that machine.
    func forget(_ hub: String) {
        kept.names[hub] = nil
        (before[hub], carried[hub]) = (nil, nil)
    }

    // MARK: This Mac's list and the network's

    private var atWork: Task<Void, Never>?
    private var isAsked = false, isTaking = false, isSure = false
    private var soon: DispatchWorkItem?
    /// Which machines the network had when this Mac last looked.
    var at: String? { kept.at }
    private(set) var hasLooked = false
    private var isMember: Bool { isSure || Linked.shared.net?.isMember == true }

    /// Each as the other has it now. One look at a time; asked meanwhile, once more after it.
    func look() {
        soon?.cancel()
        soon = nil
        guard atWork == nil else { isAsked = true; return }
        atWork = Task {
            repeat {
                isAsked = false
                await bring()
            } while isAsked
            atWork = nil
        }
    }
    /// Something was set here: said in a moment, when the user is done.
    func lookSoon() {
        guard !isTaking, isMember else { return }
        soon?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { LinkedMachines.shared.look() } }
        soon = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }
    /// Until both are alike. `sure`: this Mac's service is in a network, whatever it has said
    /// so far.
    func looked(sure: Bool = false) async {
        if sure { isSure = true }
        look()
        while let atWork { await atWork.value }
    }

    private func here() async -> SharedMachines.Here {
        let store = context.settings, saved = Set(store.savedHosts.map(\.name))
        let names = context.hostAliases().filter { !$0.hasPrefix(ContainerRef.namePrefix) }
        var ways: [String: SSHHandover] = [:]
        // A few at a time: each asks ssh what it makes of the name.
        await withTaskGroup(of: (String, SSHHandover?).self) { g in
            var left = names.compactMap { n in context.target(for: n).flatMap { $0.isSSH ? (n, $0) : nil } }[...]
            func next() { if let (n, t) = left.popFirst() { g.addTask { (n, await SSHHandover.make(t, hub: nil, config: HubLogins.config)) } } }
            for _ in 0..<6 { next() }
            for await (n, w) in g {
                ways[n] = w
                next()
            }
        }
        var services: [String: String] = [:], keepers: [String: String] = [:]
        for n in names {
            // Where one runs, as this Mac knows it; else as it was told. This Mac doing
            // without a service does not end it.
            services[n] = (Hub.shared.has(Machines.target(n)) ? Linked.shared.id(of: n) : nil) ?? kept.services[n]
            if let k = Hub.shared.chosen(for: n), let id = Linked.shared.id(of: k) { keepers[n] = id }
        }
        return .init(mac: DemoMode.localName, me: Linked.shared.id(of: Machines.mac), hosts: SettingsValues(store).hostsObject(home: Self.home), all: Set(names),
                     aliases: Set(names).subtracting(saved), ways: ways, services: services, keepers: keepers, refused: Set(kept.refused))
    }

    /// What this Mac was told of its machines, with what its settings made of each then: from
    /// then on it says of them what it was told (`SharedMachines.Echo`). Of those that were
    /// taken since, the settings are asked now, unless something was set here meanwhile.
    private func fill(_ here: inout SharedMachines.Here) {
        var k = kept, told: [String: JSON.Object] = [:]
        here.echo = [:]
        for (n, e) in k.echo {
            guard let t = Self.object(e.told) else { k.echo[n] = nil; continue }
            if let mine = e.mine {
                here.echo[n] = .init(told: t, mine: Self.object(mine))
            } else if (here.hosts.object(n).map(Self.text) ?? "") == (e.hosts ?? "") {
                told[n] = t
                here.echo[n] = .init(told: t)
            } else {
                // Set here since: what it says now is what counts.
                k.echo[n] = nil
            }
        }
        for (n, e) in SharedMachines.echo(told, here) {
            k.echo[n] = .init(told: Self.text(e.told), mine: e.mine.map(Self.text))
            here.echo[n] = e
        }
        kept = k
    }

    private func bring() async {
        guard isMember else { return }
        hasLooked = true
        var keeps: Bool?, here = await here(), at = kept.at
        for _ in 0..<5 {
            fill(&here)
            var said = SharedMachines.said(here)
            // Nothing is left of a list that had machines: it is gone as a whole, and nobody
            // has deleted them one by one.
            said.lost = said.list.isEmpty && kept.echo.count > 1
            let sent = kept.renamed, seen = kept.seen
            let q = LinkedAsk.machines(said: said, seen: seen, renamed: sent.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil })
            guard let answer = await Linked.shared.asked(q).flatMap(SharedMachines.Answer.init) else { return }
            // Its service is in no network.
            guard let told = answer.list, let mark = answer.mark else { isSure = false; return }
            kept.renamed.removeFirst(min(sent.count, kept.renamed.count))
            // Set here while it was asked: the answer is to a list that is no more.
            guard SettingsValues(context.settings).hostsObject(home: Self.home) == here.hosts else { here = await self.here(); continue }
            var r = SharedMachines.take(told, renamed: answer.renamed, here, said: said, keeps: keeps ?? false)
            if !r.asks.isEmpty, keeps == nil {
                // Without an answer both stay as they are, until the next time.
                guard let isTaken = await ask(r.asks) else { return }
                keeps = !isTaken
                here = await self.here()
                continue
            }
            let isChanged = take(&r, here)
            var k = kept
            (k.seen, k.at, k.borns) = (mark, answer.at, answer.borns)
            kept = k
            at = answer.at
            if !isChanged, mark == seen { break }
            if isChanged { here = await self.here() }
        }
        await spread(at)
    }

    /// true: something here is another now.
    private func take(_ r: inout SharedMachines.Result, _ here: SharedMachines.Here) -> Bool {
        let store = context.settings
        let values = SharedMachines.adopted(&r, here, SettingsValues(store), home: Self.home, known: .init(themes: Self.themes, shortcuts: []))
        var isChanged = !r.renamed.isEmpty
        isTaking = true
        defer { isTaking = false }
        // What is kept by the names goes along, one by one.
        for (was, now) in SharedMachines.inOrder(r.renamed) {
            if var h = store.savedHosts.first(where: { $0.name == was }) {
                h.name = now
                store.saveHost(h, replacing: was)
            }
            try? context.passwords.rename(was, to: now)
            Hub.shared.renamed(was, now)
        }
        for name in r.gone {
            Hub.shared.gone(name)
            context.passwords.remove(name)
        }
        if values.hostsObject(home: Self.home) != SettingsValues(store).hostsObject(home: Self.home) {
            context.adopt(values)
            isChanged = true
        }
        for (name, id) in r.keepers where context.target(for: name) != nil {
            let key = id.isEmpty ? nil : Linked.shared.key(of: id)
            if id.isEmpty || key == Machines.mac {
                // Nobody, or this Mac's own: whoever opens them, which is this Mac here.
                if Hub.shared.chosen(for: name) != nil { Hub.shared.keep(name, by: nil); isChanged = true }
                continue
            }
            // One that this Mac does not use itself keeps them for the others only.
            guard let key, Hub.shared.names.contains(key), Hub.shared.chosen(for: name) != key else { continue }
            Hub.shared.keep(name, by: key)
            isChanged = true
            if !HubLogins.shared.isReady(name, on: key), let hub = Hub.shared.target(key) { Task { await HubLogins.shared.tried(name, on: hub) } }
        }
        let now = SettingsValues(store).hostsObject(home: Self.home)
        var k = kept, echo: [String: Kept.Told] = [:]
        for (n, t) in r.told {
            let text = Self.text(t)
            if let had = k.echo[n], had.told == text, had.mine != nil { echo[n] = had } else { echo[n] = .init(told: text, hosts: now.object(n).map(Self.text) ?? "") }
        }
        (k.echo, k.refused, k.services) = (echo, r.refused.sorted(), r.services)
        kept = k
        let (new, gone, called) = (r.new.count, r.gone.count, r.renamed.count)
        if new + gone + called > 0 { appLog.info("machines: \(new, privacy: .public) new, \(gone, privacy: .public) gone, \(called, privacy: .public) called otherwise") }
        return isChanged
    }

    /// Whether what was changed elsewhere is changed here as well; nil: nobody could be asked.
    private func ask(_ all: [SharedMachines.Ask]) async -> Bool? {
        guard let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.windowController is MainWindowController }) else { return nil }
        let a = NSAlert()
        a.messageText = L("别处改了这些，这台 Mac 也改？")
        a.informativeText = all.map { x in x.runs.map { L("\(x.name)：连上后运行 \($0)") } ?? L("\(x.name)：不再是红色主机") }.joined(separator: "\n")
        a.addButton(withTitle: L("也改"))
        a.addButton(withTitle: L("都改回去"))
        // On the sheet that is up: behind that one it would wait for ever, and so would the sheet.
        return await a.beginSheetModal(for: w.attachedSheet ?? w) == .alertFirstButtonReturn
    }

    // MARK: Between this Mac's service and the others

    /// Which machines the network had when each of them last heard of them from here.
    private var carried: [String: String] = [:]

    /// The service on `t` is in one network with this Mac's from now on, or is connected again:
    /// when this is over each has the other's machines.
    func meet(_ t: SSHTarget) async {
        await looked(sure: true)
        if await carry(to: t, sure: true) { await looked() }
    }

    /// The service on `hub` has that machine in its list, now or after what is carried there.
    func known(_ name: String, on hub: SSHTarget) async {
        if let b = kept.borns[name], kept.names[hub.value]?[b] != nil { return }
        await looked()
        await carry(to: hub)
    }

    /// What this Mac's service and the one on `t` have of the machines, each to the other, and
    /// what that one calls them. Only for one that is in one network with this Mac's: `sure`,
    /// or as this Mac's service has said. (A service takes nothing from one that is no member
    /// of its own network.) true: this Mac's service has heard something new by it.
    @discardableResult
    func carry(to t: SSHTarget, sure: Bool = false) async -> Bool {
        guard sure || Linked.shared.isMember(t.value), let mine = await Linked.shared.asked(LinkedAsk.machines()).flatMap(SharedMachines.Answer.init), let state = mine.state else { return false }
        let r = await ServerPrograms.shared.run(ServerService.linkMachines, on: t, saying: state)
        carried[t.value] = mine.at
        guard r.status == 0, let theirs = SharedMachines.Answer(Data((r.stdout.split(separator: "\n").last ?? "").utf8)) else {
            // One of before this version knows no such word: its list is as it was.
            if !r.stderr.contains("unknown words") { appLog.error("machines of \(t.value, privacy: .public): \(ServerPrograms.last(r.stderr) ?? "no answer", privacy: .public)") }
            return false
        }
        kept.names[t.value] = theirs.names
        // It has this Mac's now: what both have is what it says.
        carried[t.value] = theirs.at ?? mine.at
        guard let s = theirs.state, theirs.at != mine.at else { return false }
        // This Mac hears of it on the line that it watches (`Linked.heard`), as of any news.
        _ = await Linked.shared.asked(LinkedAsk.machines(theirs: s))
        return true
    }

    /// Those that this Mac uses hear what is new, and say what they call the machines now.
    private func spread(_ at: String?) async {
        guard let at else { return }
        for name in Hub.shared.machines where carried[name] != at && Linked.shared.isMember(name) {
            guard let t = Machines.target(name), context.registry.isReady(t) else { continue }
            await carry(to: t)
        }
    }
}
