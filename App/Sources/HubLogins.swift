import AppKit
import SessionCore
import SSHControl

/// The machines that the one with the service gets to with a key of its own, as the user has
/// ticked them (technical-design.md §23.11). This Mac's keys and passwords stay here.
@MainActor
final class HubLogins {
    static let shared = HubLogins()

    private struct Its: Codable, Equatable {
        /// Its key has opened it. Else the key is still to be put there.
        var ready = false
        /// Where it finds it, if not at the first of its addresses.
        var at: String?
    }
    private var its: [String: Its] = Hub.defaults.data(forKey: "serviceMachines").flatMap { try? JSONDecoder().decode([String: Its].self, from: $0) } ?? [:] {
        didSet {
            guard its != oldValue else { return }
            Hub.defaults.set(try? JSONEncoder().encode(its), forKey: "serviceMachines")
            NotificationCenter.default.post(name: Hub.didChange, object: nil)
        }
    }
    private var context: AppContext { .shared }

    func isWanted(_ name: String) -> Bool { its[name] != nil }
    func isReady(_ name: String) -> Bool { its[name]?.ready == true }
    func forget() { (its, told, key) = ([:], nil, nil) }
    /// A machine that is not ticked any more: tabs go there from this Mac again. Its line in
    /// `authorized_keys` stays; the key is only on the machine with the service.
    func drop(_ name: String) { its[name] = nil }

    // MARK: How it gets to them

    /// All that it can get to, ticked or not: from a phone a password can be typed.
    func handovers(to hub: SSHTarget) async -> [SSHHandover] {
        let its = await context.registry.effectiveConfig(for: hub)
        var all: [SSHHandover] = []
        for name in context.hostAliases() where name != hub.value {
            guard let t = context.target(for: name), !t.isContainer,
                  var h = await SSHHandover.make(t, lang: context.settings.hostSettings(for: name).remoteLang, hub: its, config: Self.config) else { continue }
            if let a = self.its[name]?.at.flatMap(HostAddress.init) { h = h.at(a) }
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

    private var told: (hub: SSHTarget, all: [SSHHandover])?
    private var key: KeyLogin.PublicKey?
    /// The names of those that it gets to, as of now.
    var within: Set<String>? { told.map { Set($0.all.map(\.name)) } }

    /// Puts that on it, unless it is there. The public key that is to open the machines; nil: `why`.
    func tell(_ hub: SSHTarget) async -> (key: KeyLogin.PublicKey?, why: String?) {
        let all = await handovers(to: hub)
        if let told, let key, told.hub == hub, told.all == all { return (key, nil) }
        var known: [String] = []
        let files = await context.registry.effectiveConfig(for: hub)?.knownHostsFiles.filter(FileManager.default.fileExists(atPath:)) ?? []
        for name in Set(all.flatMap(\.keyNames)).sorted() {
            for f in files { known += SSHHandover.known(await ProcessSSHRunner().run(Invocation("/usr/bin/ssh-keygen", ["-F", name, "-f", f])).stdout) }
        }
        let r = await ServerPrograms.shared.run(ServerService.logins, on: hub, saying: (try? JSONEncoder().encode(ServerService.Logins(config: SSHHandover.config(all), known: known))) ?? Data())
        guard r.status == 0, let k = r.stdout.split(whereSeparator: \.isNewline).last.flatMap({ KeyLogin.PublicKey(path: "", text: String($0)) }) else {
            return (nil, ServerPrograms.last(r.stderr) ?? L("没有连着这台服务器。"))
        }
        (told, key) = ((hub, all), k)
        return (k, nil)
    }

    // MARK: Its key on them

    enum Outcome: Equatable { case ready, later, failed(String) }

    /// Puts the key on that machine, over the connection that this Mac has or can have without
    /// asking, and sees whether it opens it from there.
    func add(_ name: String, from hub: SSHTarget) async -> Outcome {
        guard let t = context.target(for: name) else { return .failed(L("没有这台机器")) }
        let (key, why) = await tell(hub)
        guard let key, let way = told?.all.first(where: { $0.name == name }) else { return .failed(why ?? L("只有这台 Mac 够得着")) }
        if its[name] == nil { its[name] = Its() }
        guard await Hub.reach(t) else { return .later }
        let put = await ServerPrograms.shared.run(KeyLogin.installCommand(key), on: t)
        guard ["added", "present"].contains(KeyLogin.installAnswer(put.stdout)) else {
            return put.status == 255 ? .later : .failed(ServerPrograms.last(put.stderr) ?? L("加不上公钥"))
        }
        var no = await tries(name, hub)
        if no != nil, !way.through.isEmpty {
            // The machines on the way ask for it as well.
            for j in way.through {
                _ = await ProcessSSHRunner().run(["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-T"] + SSHCommandLine.backgroundOptions + j + [KeyLogin.installCommand(key)])
            }
            no = await tries(name, hub)
        }
        if let no {
            its[name]?.ready = false
            appLog.info("\(hub.value, privacy: .public) does not get to \(name, privacy: .public): \(no, privacy: .public)")
            return .failed(no)
        }
        its[name]?.ready = true
        // Another of its addresses may be the one that works.
        _ = await tell(hub)
        return .ready
    }

    /// nil: its key opens it.
    private func tries(_ name: String, _ hub: SSHTarget) async -> String? {
        let first = await ServerPrograms.shared.run(ServerService.tries(name), on: hub)
        if first.status == 0 { return nil }
        for a in HostAddress.parseList(context.settings.hostSettings(for: name).alternates.joined(separator: " ")).addresses
        where await ServerPrograms.shared.run(ServerService.tries(name, at: a), on: hub).status == 0 {
            its[name]?.at = a.description
            return nil
        }
        return ServerPrograms.last(first.stderr) ?? L("从那边登录不了")
    }

    /// Those that were not connected when they were ticked, now that `t` is.
    func connected(_ t: SSHTarget) {
        guard let hub = Hub.shared.target, its[t.value]?.ready == false, context.registry.isReady(hub) else { return }
        Task { _ = await add(t.value, from: hub) }
    }
    /// The one with the service is connected: the others follow.
    func hubConnected(_ hub: SSHTarget) async {
        _ = await tell(hub)
        for (name, i) in its where !i.ready { if let t = context.target(for: name), context.registry.isReady(t) { _ = await add(name, from: hub) } }
    }
}
