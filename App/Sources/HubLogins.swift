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
    }
    /// A machine that is not ticked any more: tabs go there from this Mac again. Its line in
    /// `authorized_keys` stays; the key is only on the machine with the service.
    func drop(_ name: String, on hub: String) {
        its[hub]?[name] = nil
        if Hub.shared.chosen(for: name) == hub { Hub.shared.keep(name, by: nil) }
    }
    private func set(_ name: String, on hub: String, ready: Bool) { its[hub, default: [:]][name] = Its(ready: ready) }

    // MARK: What it is told

    /// What it calls one of this Mac's machines, and the other way round (`LinkedMachines`).
    func name(of machine: String, on hub: SSHTarget) -> String { LinkedMachines.shared.name(of: machine, on: hub) }
    func name(here there: String, on hub: SSHTarget) -> String { LinkedMachines.shared.name(here: there, on: hub) }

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
    nonisolated static let config: @Sendable ([String]) async -> SSHEffectiveConfig? = {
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

    /// Says which machines' keys this Mac knows, and what this Mac calls it if nobody has said
    /// so. The machines themselves the services keep alike between them (`LinkedMachines`).
    /// The public key that is to open them; nil: `why`. Nothing is done twice at a time.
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
    /// Other Macs that use it; nothing is changed.
    func others(on hub: SSHTarget) async -> Int { await kept(hub, as: nil).its?.others(than: Hub.me) ?? 0 }

    private func bring(_ hub: SSHTarget) async -> (key: KeyLogin.PublicKey?, why: String?) {
        let none = L("没有连着这台服务器。")
        let ways = await handovers(to: hub)
        seen[hub.value, default: Seen()].ways = ways
        let known = await known(hub, ways)
        var (its, why) = await kept(hub, as: Hub.me)
        // Somebody else may be faster.
        for _ in 0..<4 {
            guard let there = its, let k = KeyLogin.PublicKey(path: "", text: there.key) else { return (nil, why ?? none) }
            guard isListed(hub) else { return (nil, none) }
            seen[hub.value, default: Seen()].key = k
            let told = seen[hub.value]?.told ?? []
            var new = ServerService.New()
            if !known.isSubset(of: told) { new.known = known.subtracting(told).sorted() }
            new.settings = settings(there, hub)
            if new.settings != nil || !new.known.isEmpty {
                new.seen["settings"] = there.settings.mark
                let said = await ServerPrograms.shared.run(ServerService.putSettings(as: Hub.me), on: hub, saying: (try? JSONEncoder().encode(new)) ?? Data())
                guard said.status == 0, let now = ServerService.Kept(said.stdout) else { return (nil, ServerPrograms.last(said.stderr) ?? none) }
                seen[hub.value]?.told.formUnion(new.known)
                guard now.refused.isEmpty else { its = now; continue }
            }
            if Hub.shared.isJoined(hub) { Hub.shared.heard(there, from: hub.value) }
            return (k, nil)
        }
        return (seen[hub.value]?.key, nil)
    }

    /// Neither gone nor called something else since.
    private func isListed(_ hub: SSHTarget) -> Bool { context.target(for: hub.value) != nil }

    /// What it calls itself, if nobody has said so yet: as this Mac calls it. nil: as it is.
    private func settings(_ there: ServerService.Kept, _ hub: SSHTarget) -> String? {
        guard case .object(var o)? = there.settings.text.isEmpty ? .object(.init()) : try? JSONText(there.settings.text).value, o["name"] == nil, hub.value != there.name else { return nil }
        let old = o
        o["name"] = .string(hub.value)
        guard !there.settings.text.isEmpty, var t = try? JSONText(there.settings.text) else { return JSONText(new: o).text }
        t.change(from: old, to: o)
        return t.text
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
        // It goes by its own list of machines, which is the network's (`LinkedMachines`).
        await LinkedMachines.shared.known(name, on: hub)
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

    /// Another one has said that it keeps the tabs of that machine: so here, once it gets in.
    func tried(_ name: String, on hub: SSHTarget) async {
        guard its[hub.value]?[name]?.ready != true, await tries(name, hub) == nil, Hub.shared.isJoined(hub) else { return }
        set(name, on: hub.value, ready: true)
    }

    /// nil: it gets in.
    private func tries(_ name: String, _ hub: SSHTarget) async -> String? {
        let r = await ServerPrograms.shared.run(ServerService.tries(self.name(of: name, on: hub)), on: hub)
        return r.status == 0 ? nil : ServerPrograms.last(r.stderr) ?? L("从那边登录不了")
    }

    /// Those that it can log in to anyway: a key of its own is there already.
    func look(_ hub: SSHTarget) async {
        let all = Set(LinkedMachines.shared.shared)
        let names = context.hostAliases().filter { n in
            its[hub.value]?[n] == nil && all.contains(n) && n != hub.value && context.target(for: n).map { !AgentService.shared.isProduction($0) } == true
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
        // Those that it keeps because another front end has said so.
        for name in context.hostAliases() where Hub.shared.chosen(for: name) == hub.value && its[hub.value]?[name] == nil { await tried(name, on: hub) }
    }
}
