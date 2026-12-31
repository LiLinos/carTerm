import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// The machines that one with a service has, as this Mac has them (technical-design.md §23.12),
/// and which of them it gets to with a key of its own, as the user has ticked them (§23.11):
/// for each of the services that this Mac uses (§23.14). This Mac's keys and passwords stay here.
@MainActor
final class HubLogins {
    static let shared = HubLogins()

    private struct Its: Codable, Equatable {
        /// Its key has opened it. Else the key is still to be put there.
        var ready = false
    }
    /// By the one with the service, then by the machine.
    private var its: [String: [String: Its]] = HubLogins.kept() {
        didSet {
            guard its != oldValue else { return }
            Hub.defaults.set(try? JSONEncoder().encode(its), forKey: "serviceLogins")
            NotificationCenter.default.post(name: Hub.didChange, object: nil)
        }
    }
    private static func kept() -> [String: [String: Its]] {
        if let all = Hub.defaults.data(forKey: "serviceLogins").flatMap({ try? JSONDecoder().decode([String: [String: Its]].self, from: $0) }) { return all }
        // As it was with one service at most.
        guard let hub = Hub.defaults.string(forKey: "serviceOn"), let old = Hub.defaults.data(forKey: "serviceMachines").flatMap({ try? JSONDecoder().decode([String: Its].self, from: $0) }) else { return [:] }
        return [hub: old]
    }
    private var context: AppContext { .shared }

    func isWanted(_ name: String, on hub: String) -> Bool { its[hub]?[name] != nil }
    func isReady(_ name: String, on hub: String) -> Bool { its[hub]?[name]?.ready == true }
    /// This Mac does without that one.
    func forget(_ hub: String) { (its[hub], seen[hub]) = (nil, nil) }
    func renamed(_ old: String, _ new: String) {
        if let i = its.removeValue(forKey: old) { its[new] = i }
        for hub in its.keys { if let i = its[hub]?.removeValue(forKey: old) { its[hub]?[new] = i } }
        if let s = seen.removeValue(forKey: old) { seen[new] = s }
        if let a = agreed.removeValue(forKey: old) { agreed[new] = a }
    }
    /// A machine that is not ticked any more: tabs go there from this Mac again. Its line in
    /// `authorized_keys` stays; the key is only on the machine with the service.
    func drop(_ name: String, on hub: String) {
        its[hub]?[name] = nil
        if Hub.shared.chosen(for: name) == hub { Hub.shared.keep(name, by: nil) }
    }
    private func set(_ name: String, on hub: String, ready: Bool) { its[hub, default: [:]][name] = Its(ready: ready) }

    // MARK: The machines here and there

    /// By the name here of the one with the service: what it and this Mac last agreed on. Tabs
    /// that it keeps go by the names there after another one has it.
    private struct Agreed: Codable, Equatable {
        var machines: SharedMachines.Agreed
        /// This Mac's look, as it was told.
        var theme: String
    }
    private var agreed: [String: Agreed] = Hub.defaults.data(forKey: "serviceAgreed").flatMap { try? JSONDecoder().decode([String: Agreed].self, from: $0) } ?? [:] {
        didSet { if agreed != oldValue { Hub.defaults.set(try? JSONEncoder().encode(agreed), forKey: "serviceAgreed") } }
    }
    func cleared(_ hub: String) { agreed[hub] = nil }
    func name(of machine: String, on hub: SSHTarget) -> String { agreed[hub.value]?.machines.names[machine] ?? machine }
    func name(here there: String, on hub: SSHTarget) -> String { agreed[hub.value]?.machines.names.first { $0.value == there }?.key ?? there }

    /// How it gets to all that it can get to, ticked or not: from a phone a password can be typed.
    func handovers(to hub: SSHTarget) async -> [SSHHandover] {
        let its = await context.registry.effectiveConfig(for: hub)
        var all: [SSHHandover] = []
        for name in context.hostAliases() where name != hub.value {
            guard let t = context.target(for: name), t.isSSH, let h = await SSHHandover.make(t, hub: its, config: Self.config) else { continue }
            all.append(h)
        }
        return all
    }
    private nonisolated static let config: @Sendable ([String]) async -> SSHEffectiveConfig? = {
        var mine: [String] = []
        #if DEBUG
        // The machines on the way are the test's as well.
        if !$0.contains("-F"), let f = UserDefaults.standard.string(forKey: "selfTestAgentSSHFile") { mine = ["-F", f] }
        #endif
        let r = await ProcessSSHRunner().run(["-G"] + mine + $0)
        return r.status == 0 ? SSHEffectiveConfig(sshGOutput: r.stdout) : nil
    }

    /// What is known of one of them since carTerm runs.
    private struct Seen {
        var ways: [SSHHandover] = []
        var key: KeyLogin.PublicKey?
        /// The keys of machines that it has been told.
        var told: Set<String> = []
    }
    private var seen: [String: Seen] = [:]
    private var atWork: Task<(key: KeyLogin.PublicKey?, why: String?), Never>?
    private(set) var last = Date.distantPast

    /// Brings the machines here and there together. The public key that is to open them; nil:
    /// `why`. Nothing is done twice at a time.
    @discardableResult
    func tell(_ hub: SSHTarget) async -> (key: KeyLogin.PublicKey?, why: String?) {
        while let atWork { _ = await atWork.value }
        // It clears `atWork` itself, before anybody who waits goes on.
        let t = Task {
            defer { atWork = nil; last = Date() }
            return await self.bring(hub)
        }
        atWork = t
        return await t.value
    }
    /// What it says of itself.
    private func kept(_ hub: SSHTarget, as mac: ServerService.Mac?) async -> (its: ServerService.Kept?, why: String?) {
        let r = await ServerPrograms.shared.run(ServerService.settings(as: mac), on: hub)
        return r.status == 0 ? (.init(r.stdout), nil) : (nil, ServerPrograms.last(r.stderr))
    }

    private func bring(_ hub: SSHTarget) async -> (key: KeyLogin.PublicKey?, why: String?) {
        let none = L("没有连着这台服务器。")
        let ways = await handovers(to: hub)
        seen[hub.value, default: Seen()].ways = ways
        let known = await known(hub, ways)
        var (its, why) = await kept(hub, as: Hub.me), keeps: Bool?, isUnanswered = false
        // Somebody else may be faster.
        for _ in 0..<4 {
            guard let there = its, let k = KeyLogin.PublicKey(path: "", text: there.key) else { return (nil, why ?? none) }
            guard isListed(hub) else { return (nil, none) }
            seen[hub.value, default: Seen()].key = k
            let told = seen[hub.value]?.told ?? []
            var new = ServerService.New()
            if !known.isSubset(of: told) { new.known = known.subtracting(told).sorted() }
            let old = agreed[hub.value]
            var r: SharedMachines.Result?
            if !isUnanswered { do {
                r = try joined(hub, there, ways, there.hosts.text.isEmpty ? nil : old?.machines, keeps: keeps ?? false)
            } catch {
                // Left alone until it is right again; the way to the machines goes on.
                appLog.error("\(hub.value, privacy: .public): hosts.json: \(error, privacy: .public)")
            } }
            if let r, !r.asks.isEmpty, keeps == nil {
                // Without an answer both lists stay as they are, until the next time.
                if let isTaken = await ask(r.asks, hub) { keeps = !isTaken } else { isUnanswered = true }
                continue
            }
            if let r, let t = text(there.hosts.text, r.there) { new.hosts = t }
            new.settings = settings(there, hub, old?.theme)
            if new.hosts != nil || new.settings != nil || !new.known.isEmpty {
                (new.seen["hosts"], new.seen["settings"]) = (there.hosts.mark, there.settings.mark)
                let said = await ServerPrograms.shared.run(ServerService.putSettings(as: Hub.me), on: hub, saying: (try? JSONEncoder().encode(new)) ?? Data())
                guard said.status == 0, let now = ServerService.Kept(said.stdout) else { return (nil, ServerPrograms.last(said.stderr) ?? none) }
                seen[hub.value]?.told.formUnion(new.known)
                guard now.refused.isEmpty else { its = now; continue }
            }
            if let r, isListed(hub) { take(r, hub) }
            if Hub.shared.isJoined(hub) { Hub.shared.heard(there, from: hub.value) }
            return (k, nil)
        }
        return (seen[hub.value]?.key, nil)
    }

    /// Neither gone nor called something else since: what they agreed on goes by its name.
    private func isListed(_ hub: SSHTarget) -> Bool { context.target(for: hub.value) != nil }

    private func joined(_ hub: SSHTarget, _ there: ServerService.Kept, _ ways: [SSHHandover], _ old: SharedMachines.Agreed?, keeps: Bool = false) throws -> SharedMachines.Result {
        guard case .object(let hosts) = there.hosts.text.isEmpty ? .object(.init()) : try JSONText(there.hosts.text).value else { throw CocoaError(.fileReadCorruptFile) }
        let store = context.settings, names = context.hostAliases(), saved = Set(store.savedHosts.map(\.name))
        var looks: [String: JSON.Object] = [:]
        for n in names { if let p = store.profile(forHost: n) { looks[n] = .init([("theme", p.themeID.map(JSON.string)), ("font", p.fontFamily.map(JSON.string))]) } }
        var its = JSON.Object()
        for (n, a) in there.aliases { its[n] = try? JSON(encoding: a) }
        return SharedMachines.bring(
            .init(mac: DemoMode.localName, hub: hub.value, hosts: SettingsValues(store).hostsObject(home: Self.home), all: Set(names), aliases: Set(names).subtracting(saved),
                  ways: Dictionary(ways.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }), looks: looks),
            .init(name: there.name, user: there.user, hosts: hosts, aliases: its), agreed: old, themes: Self.themes, keeps: keeps)
    }
    /// What it has and who uses it, and which machines each would get from the other; nothing is
    /// changed. Names, entries as in hosts.json.
    struct Meeting { var others = 0, come: [(String, JSON.Object)] = [], go: [(String, JSON.Object)] = [] }
    func meeting(_ hub: SSHTarget) async -> Meeting {
        let ways = await handovers(to: hub)
        // One of 0.16 has no list yet.
        let its = await kept(hub, as: nil).its
        guard let r = try? its.map({ try joined(hub, $0, ways, nil) }), let its else {
            return .init(go: ways.map { ($0.name, .init([("hostName", .string($0.host)), ("user", $0.user.map(JSON.string)), ("port", $0.port == 22 ? nil : .number(Double($0.port)))])) })
        }
        let had = (try? JSONText(its.hosts.text).value).flatMap { if case .object(let o) = $0 { o } else { nil } } ?? .init()
        return .init(others: its.others(than: Hub.me), come: r.new.sorted().compactMap { n in r.here.object(n).map { (n, $0) } },
                     go: r.there.keys.filter { had[$0] == nil && its.aliases[$0] == nil && $0 != its.name }.sorted().compactMap { n in r.there.object(n).map { (n, $0) } })
    }
    private static let home = DemoMode.home ?? NSHomeDirectory()
    private static let themes = Set([TerminalTheme.automaticID] + TerminalTheme.builtIn.map(\.id))

    /// The file as it is to be, its comments kept; nil: as it is.
    private func text(_ had: String, _ new: JSON.Object) -> String? {
        guard !had.isEmpty else { return new.isEmpty ? nil : JSONText(new: new).text }
        guard var t = try? JSONText(had), case .object(let old) = t.value, old != new else { return nil }
        t.change(from: old, to: new)
        return t.text
    }
    /// What it calls itself, if nobody has said so yet; and how it looks, when that is changed
    /// here. The other way round nothing comes: no page changes how this Mac looks.
    private func settings(_ there: ServerService.Kept, _ hub: SSHTarget, _ before: String?) -> String? {
        guard case .object(var o)? = there.settings.text.isEmpty ? .object(.init()) : try? JSONText(there.settings.text).value else { return nil }
        let mine = context.settings.preferences.themeID
        if o["name"] == nil, hub.value != there.name { o["name"] = .string(hub.value) }
        if before.map({ $0 != mine }) ?? (o["theme"] == nil && mine != TerminalTheme.automaticID) { o["theme"] = .string(mine) }
        return text(there.settings.text, o)
    }

    private func take(_ r: SharedMachines.Result, _ hub: SSHTarget) {
        var values = SettingsValues(context.settings), new = r.agreed
        if r.here != values.hostsObject(home: Self.home) {
            let problems = values.read(hosts: r.here, home: Self.home, known: .init(themes: Self.themes, shortcuts: []))
            for p in problems { appLog.error("from \(hub.value, privacy: .public): \(p, privacy: .public)") }
            context.adopt(values)
        }
        new.leaveOut(r.new.filter { n in !values.savedHosts.contains { $0.name == n } })
        agreed[hub.value] = .init(machines: new, theme: context.settings.preferences.themeID)
        if !r.new.isEmpty { appLog.info("from \(hub.value, privacy: .public): \(r.new.joined(separator: ", "), privacy: .public)") }
    }

    /// Whether what was changed there is changed here as well; nil: nobody could be asked.
    private func ask(_ all: [SharedMachines.Ask], _ hub: SSHTarget) async -> Bool? {
        guard let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.windowController is MainWindowController }) else { return nil }
        let a = NSAlert()
        a.messageText = L("\(hub.value) 上改了这些，这台 Mac 也改？")
        a.informativeText = all.map { x in x.runs.map { L("\(x.name)：连上后运行 \($0)") } ?? L("\(x.name)：不再是红色主机") }.joined(separator: "\n")
        a.addButton(withTitle: L("也改"))
        a.addButton(withTitle: L("都改回去"))
        // On the sheet that asks for it (添加后台…): behind that one it would wait for ever,
        // and so would the sheet.
        return await a.beginSheetModal(for: w.attachedSheet ?? w) == .alertFirstButtonReturn
    }

    /// The keys of machines that this Mac knows, by the names that it looks them up by.
    private func known(_ hub: SSHTarget, _ ways: [SSHHandover]) async -> Set<String> {
        // Without ssh there is no entry for that one: as for any.
        let its = hub.isSSH ? await context.registry.effectiveConfig(for: hub) : await Self.config(["localhost"])
        let files = its?.knownHostsFiles.filter(FileManager.default.fileExists(atPath:)) ?? []
        var out: Set<String> = []
        for (name, there) in ways.reduce(into: [:], { $0.merge($1.keyNames) { a, _ in a } }) {
            for f in files { out.formUnion(SSHHandover.known(await ProcessSSHRunner().run(Invocation("/usr/bin/ssh-keygen", ["-F", name, "-f", f])).stdout, name, as: there)) }
        }
        return out
    }

    // MARK: Its key on them

    enum Outcome: Equatable { case ready, later, failed(String) }

    /// Puts the key on that machine, over the connection that this Mac has or can have without
    /// asking, and sees whether it opens it from there.
    func add(_ name: String, from hub: SSHTarget) async -> Outcome {
        guard let t = context.target(for: name) else { return .failed(L("没有这台机器")) }
        var key = seen[hub.value].flatMap { $0.ways.isEmpty ? nil : $0.key }, why: String?
        if key == nil { (key, why) = await tell(hub) }
        guard let key else { return .failed(why ?? L("没有连着这台服务器。")) }
        guard let way = seen[hub.value]?.ways.first(where: { $0.name == name }) else { return .failed(L("只有这台 Mac 够得着")) }
        if its[hub.value]?[name] == nil { set(name, on: hub.value, ready: false) }
        // It may have its own way in.
        var no = await tries(name, hub)
        if no != nil {
            guard await Hub.reach(t) else { return .later }
            let put = await ServerPrograms.shared.run(KeyLogin.installCommand(key), on: t)
            guard ["added", "present"].contains(KeyLogin.installAnswer(put.stdout)) else {
                return put.status == 255 ? .later : .failed(ServerPrograms.last(put.stderr) ?? L("加不上公钥"))
            }
            no = await tries(name, hub)
        }
        if no != nil, !way.through.isEmpty {
            // The machines on the way ask for it as well.
            for j in way.through {
                _ = await ProcessSSHRunner().run(["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-T"] + SSHCommandLine.backgroundOptions + j + [KeyLogin.installCommand(key)])
            }
            no = await tries(name, hub)
        }
        // It is no longer one of them, or the machine is no longer ticked: nothing to note.
        guard its[hub.value]?[name] != nil else { return no.map(Outcome.failed) ?? .ready }
        if let no {
            set(name, on: hub.value, ready: false)
            appLog.info("\(hub.value, privacy: .public) does not get to \(name, privacy: .public): \(no, privacy: .public)")
            return .failed(no)
        }
        set(name, on: hub.value, ready: true)
        Hub.shared.keepIfFree(name, by: hub.value)
        return .ready
    }

    /// nil: it gets in.
    private func tries(_ name: String, _ hub: SSHTarget) async -> String? {
        let r = await ServerPrograms.shared.run(ServerService.tries(self.name(of: name, on: hub)), on: hub)
        return r.status == 0 ? nil : ServerPrograms.last(r.stderr) ?? L("从那边登录不了")
    }

    /// Those that it can log in to anyway: a key of its own is there already.
    func look(_ hub: SSHTarget) async {
        guard let all = agreed[hub.value]?.machines.hosts.keys else { return }
        let names = context.hostAliases().filter { n in
            its[hub.value]?[n] == nil && all.contains(name(of: n, on: hub)) && n != hub.value && context.target(for: n).map { !AgentService.shared.isProduction($0) } == true
        }
        // One connection does not take many at a time.
        await withTaskGroup(of: String?.self) { g in
            var left = names[...]
            func next() { if let n = left.popFirst() { g.addTask { await self.tries(n, hub) == nil ? n : nil } } }
            for _ in 0..<4 { next() }
            for await n in g {
                if let n, Hub.shared.isJoined(hub) {
                    set(n, on: hub.value, ready: true)
                    Hub.shared.keepIfFree(n, by: hub.value)
                }
                next()
            }
        }
    }

    /// Those that were not connected when they were ticked, now that `t` is.
    func connected(_ t: SSHTarget) {
        for (name, all) in its where all[t.value]?.ready == false {
            guard let hub = Hub.shared.target(name), Hub.shared.isJoined(hub), context.registry.isReady(hub) else { continue }
            Task { _ = await add(t.value, from: hub) }
        }
    }
    /// One with a service is connected: the others follow.
    func hubConnected(_ hub: SSHTarget) async {
        await tell(hub)
        for (name, i) in its[hub.value] ?? [:] where !i.ready { if let t = context.target(for: name), context.registry.isReady(t) { _ = await add(name, from: hub) } }
    }
}
