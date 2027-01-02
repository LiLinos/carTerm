import AppKit
import CryptoKit
import SessionCore
import SSHControl
import WebRemote

/// Programs that servers keep when the connection drops (technical-design.md §23.7): putting
/// `carterm-service` on a server, ending what was closed here, and what still runs there. One
/// that is reached by the address of its page (§23.13) was installed there: nothing is put on it.
@MainActor
final class ServerPrograms {
    static let shared = ServerPrograms()
    static let didChange = Notification.Name("ServerPrograms.didChange")

    /// What this carTerm goes with; nil: built without it.
    static var files: ServerFiles? {
        #if DEBUG
        if let f = filesForTests { return f }
        #endif
        return listed
    }
    private static let listed = (try? String(contentsOf: folder.appendingPathComponent("list"), encoding: .utf8)).flatMap(ServerFiles.init)
    #if DEBUG
    static var filesForTests: ServerFiles?
    #endif
    /// Where the list is, and in a carTerm that was built here the files too.
    private static let folder: URL = {
        #if DEBUG
        if let f = UserDefaults.standard.string(forKey: "selfTestServerFiles") { return URL(fileURLWithPath: f, isDirectory: true) }
        #endif
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/servers", isDirectory: true)
    }()
    /// In the app, or downloaded before.
    private static func here(_ f: ServerFiles.File) -> URL? {
        let u = folder.appendingPathComponent(f.name)
        return FileManager.default.fileExists(atPath: u.path) ? u : f.kept(in: ServerDownload.folder)
    }
    /// Whether what `t` needs has to be downloaded first.
    func isToDownload(for t: SSHTarget) -> Bool { file(for: t).map { Self.here($0) == nil } ?? false }
    private func file(for t: SSHTarget) -> ServerFiles.File? {
        guard let files = Self.files, let f = found[t], case .install(let kind) = ServerService.plan(f, build: files.build, version: Self.version) else { return nil }
        return files.files[kind]
    }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// carTerm quits: what servers keep goes on.
    var isQuitting = false
    /// As it was found when the host was asked last.
    private(set) var found: [SSHTarget: ServerService.Found] = [:]
    private var atWork: [SSHTarget: Task<String?, Never>] = [:]
    /// Ours for one that goes on with an older one meanwhile; and why it has not come.
    private var coming: Task<Void, Never>?
    private(set) var missed: String? { didSet { NotificationCenter.default.post(name: Self.didChange, object: nil) } }
    var isComing: Bool { coming != nil }
    private var context: AppContext { .shared }

    func run(_ said: ServerService.Said, on t: SSHTarget) async -> SSHRunResult {
        await ProcessSSHRunner().run(said.invocation(on: t, controlPath: context.controlPath))
    }
    /// With something on its input.
    func run(_ said: ServerService.Said, on t: SSHTarget, saying d: Data) async -> SSHRunResult {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        guard FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return .init(status: -1, stderr: String(cString: strerror(errno))) }
        return await ProcessSSHRunner(input: file).run(said.invocation(on: t, controlPath: context.controlPath))
    }
    /// Something else over ssh.
    func run(_ command: String, on t: SSHTarget, input: URL? = nil) async -> SSHRunResult {
        await ProcessSSHRunner(input: input).run(SSHCommandLine.exec(t, controlPath: context.controlPath, command: command))
    }

    // MARK: Setting up

    /// A tab of this host is connected, or carTerm is by itself.
    func connected(_ t: SSHTarget) {
        guard !t.isContainer else { return }
        HubLogins.shared.connected(t)
        HubWatch.shared.there(t)
        let isHub = Hub.shared.isJoined(t)
        if t.page != nil {
            // It has every tab there itself, and says when some come or go.
            context.registry.connection(for: t).onTerminals = { [weak self] in self?.heard($0, from: t) }
            if found[t] == nil, !isHub { Task { await refresh(t) } }
            // One network with this Mac's own service (§23.14).
            if !isHub { Task { await Linked.shared.link(t) } }
        }
        let wish = wishes(t)
        guard isHub || wish || Hub.shared.before.contains(t.value) || !toEnd(t.value).isEmpty else { return }
        if t.page == nil, isHub || wish {
            context.registry.connection(for: t).onTerminals = { [weak self] in self?.heard($0, from: t) }
        }
        Task {
            await endThose(on: t)
            if wish {
                // Its own program holds its terminals, and nothing else (§23.14).
                let isNew = found[t] == nil
                if let why = await setUp(t), !why.isEmpty {
                    appLog.error("program on \(t.value, privacy: .public): \(why, privacy: .public)")
                    if isNew { say(L("\(t.value)：断线后程序不会继续运行。\(why)"), 10) }
                }
                if found[t]?.build.isEmpty == false { startSSHWatch(t) }
                return
            }
            guard isHub else { return }
            let isNew = found[t] == nil
            if let why = await setUp(t) {
                appLog.error("service on \(t.value, privacy: .public): \(why, privacy: .public)")
                if isNew { say(L("\(t.value)：断线后程序不会继续运行。\(why)"), 10) }
            }
            guard let f = found[t] else { return }
            guard !f.build.isEmpty || t.page != nil else {
                // Taken away there: it is not for this Mac to put it back. Its key went with it,
                // so it is no member of the network any more (§23.14).
                Hub.shared.remove(t.value)
                await Linked.shared.gone(t.value)
                return say(L("\(t.value) 上的后台已经删掉，以后的会话由这台 Mac 保管"), 10)
            }
            if t.page == nil { startSSHWatch(t) }
            await HubLogins.shared.hubConnected(t)
            await page(on: t)
            await Linked.shared.link(t)
        }
    }

    private func startSSHWatch(_ t: SSHTarget) {
        guard t.page == nil, Hub.shared.isJoined(t) || wishes(t) else { return }
        let c = context.registry.connection(for: t)
        c.onTerminals = { [weak self] in self?.heard($0, from: t) }
        c.watchTerminals(ServerService.watch.invocation(on: t, controlPath: context.controlPath))
    }

    /// This Mac does without the service there: no page of this Mac's there any more.
    func leave(_ t: SSHTarget) async {
        context.registry.connection(for: t).stopWatchingTerminals()
        await clear(t)
    }
    /// "断线后程序继续运行" is on for it (§23.14): a machine without a service, whose own small
    /// program is to hold its terminals for whoever keeps its tabs.
    func wishes(_ t: SSHTarget) -> Bool { t.isSSH && !Hub.shared.isJoined(t) && context.settings.hostSettings(for: t.value).keepsPrograms }
    /// The switch was turned. On: the program is put there now if the machine is connected,
    /// else when it is next. Off: what this Mac has put there goes once nothing of this Mac's
    /// runs there.
    func wishChanged(_ name: String, in w: NSWindow?) {
        guard let t = context.target(for: name), t.isSSH, !Hub.shared.isJoined(t) else { return }
        guard wishes(t) else {
            Hub.shared.left(name)
            if context.registry.isReady(t) { Task { await clear(t) } }
            return
        }
        guard context.registry.isReady(t) else { return }
        Task {
            if let why = await setUp(t, in: w), !why.isEmpty, let w { HubMove.tell(L("\(name)：断线后程序不会继续运行"), why, in: w) }
        }
    }

    /// This Mac has used its service before. Where only this Mac has used it, all that is there
    /// of it goes once nothing runs there any more; else it stays, without this Mac.
    private func clear(_ t: SSHTarget) async {
        guard Hub.shared.before.contains(t.value), !Hub.shared.isJoined(t), !wishes(t) else { return }
        let r = await run(ServerService.leave(Hub.me), on: t), left = ServerService.Left(said: r.stdout)
        await refresh(t)
        guard let f = found[t], Hub.shared.before.contains(t.value) else { return }
        let runs = f.terminals.filter { !$0.ended }.map { $0.id.lowercased() }
        switch left {
        case .gone:
            Hub.shared.cleared(t.value)
            await Linked.shared.gone(t.value)
        case .kept: break
        case .shared: if here.isDisjoint(with: runs) { Hub.shared.cleared(t.value) }
        // One of 0.16 does not know the word.
        case nil:
            if f.build.isEmpty { Hub.shared.cleared(t.value) } else if r.stderr.contains("unknown words") {
                _ = await run(ServerService.pageOff, on: t)
                if runs.isEmpty { _ = await remove(from: t) }
            }
        }
    }
    /// What this Mac shows, by the ids.
    private var here: Set<String> { Set(((NSApp.delegate as? AppDelegate)?.everySession ?? []).map { $0.id.uuidString.lowercased() }) }

    // MARK: The page for devices

    /// Its files: what they are called by, and packed.
    private static let pageFiles: Task<(version: String, packed: URL)?, Never> = Task.detached {
        guard let from = Bundle.main.resourceURL, let web = FileManager.default.enumerator(atPath: from.path + "/web") else { return nil }
        let fonts = ((try? FileManager.default.contentsOfDirectory(atPath: from.path + "/fonts")) ?? []).filter { $0.hasPrefix("JetBrainsMono-") }.map { "fonts/" + $0 }.sorted()
        var h = SHA256()
        for f in web.compactMap({ ($0 as? String).map { "web/" + $0 } }).sorted() + fonts {
            guard let d = try? Data(contentsOf: from.appendingPathComponent(f)) else { continue }
            h.update(data: Data((f + "\n").utf8))
            h.update(data: d)
        }
        let version = h.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-page-\(version).tar.gz")
        if !FileManager.default.fileExists(atPath: to.path) {
            // Nothing of this Mac's file system comes along.
            let r = await ProcessSSHRunner(environment: ["COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin"]).run(Invocation("/usr/bin/tar", ["--no-xattrs", "-czf", to.path, "-C", from.path, "web"] + fonts))
            guard r.status == 0 else { return nil }
        }
        return (version, to)
    }

    /// The page there is as this Mac has it, or gone; what it says of itself then.
    func page(on t: SSHTarget) async {
        guard WebAccess.shared.isOn else {
            // Where others use it as well the page is not only this Mac's.
            let off = Hub.shared.isOurs(t.value) ? ServerService.pageOff : ServerService.page(without: Hub.me)
            if WebAccess.shared.hasPage(on: t), await run(off, on: t).status == 0 { WebAccess.shared.heard(nil, from: t) }
            return
        }
        guard let files = await Self.pageFiles.value else { return }
        // An older service keeps the page that goes with it, an installed one always.
        if t.page == nil, let f = found[t], f.page != files.version, f.page.isEmpty || file(for: t) == nil {
            let r = await run(ServerService.putPage(version: files.version), on: t, input: files.packed)
            appLog.info("page on \(t.value, privacy: .public): files put there, status \(r.status)")
            guard r.status == 0 else { return }
            found[t]?.page = files.version
        }
        guard let d = try? JSONEncoder().encode(WebAccess.shared.machines) else { return }
        // Its terminals are told the language as a login of this Mac's is.
        let r = await run(ServerService.pageOn(lang: context.settings.hostSettings(for: t.value).remoteLang), on: t, saying: d)
        let w = WebWay(Data((r.stdout.split(separator: "\n").last ?? "").utf8))
        if w == nil { appLog.error("page on \(t.value, privacy: .public): \(Self.last(r.stderr) ?? "no answer", privacy: .public)") }
        if let w, Hub.shared.has(t) { WebAccess.shared.heard(w, from: t) }
    }

    /// Those of the machines with these names that are connected now: one network with this
    /// Mac's own service, said again (`Linked.link`).
    func linkAgain(_ names: [String]) {
        for t in names.compactMap(Machines.target) where context.registry.isReady(t) { Task { await Linked.shared.link(t) } }
    }

    /// Something may have been changed there meanwhile: a look now and then, when the user comes
    /// back to carTerm.
    func lookAgain() { if Date().timeIntervalSince(HubLogins.shared.last) > 30 { tellHub() } }
    private var telling: DispatchWorkItem?
    /// Machines, colours or the way to this Mac may have changed: said in a moment.
    func tellHub() {
        guard !Hub.shared.names.isEmpty else { return }
        telling?.cancel()
        let w = DispatchWorkItem {
            MainActor.assumeIsolated {
                for t in Hub.shared.names.compactMap(Hub.shared.target) where self.context.registry.isReady(t) && self.found[t]?.build.isEmpty == false {
                    Task {
                        _ = await HubLogins.shared.tell(t)
                        await self.page(on: t)
                        // Its page may be at another address now: this Mac's service hears of it.
                        await Linked.shared.link(t)
                    }
                }
            }
        }
        telling = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    /// Why there is none, and what helps: a line to copy, or a page of Tailscale's.
    struct NoPage { var why: String, line: String? = nil, url: URL? = nil, go = "" }
    static func trouble(_ w: WebWay) -> NoPage? {
        switch w.address {
        case .ready: nil
        case .off, .looking: NoPage(why: L("那边的 Tailscale 没有回答"))
        case .missing: NoPage(why: L("那边没有 Tailscale，先装好并登录"), url: URL(string: "https://tailscale.com/download/linux"), go: L("去下载"))
        case .notConnected: NoPage(why: L("那边的 Tailscale 没有连接"), line: "sudo tailscale up")
        case .noCertificates: NoPage(why: L("要先在 Tailscale 的 DNS 页面打开 HTTPS Certificates"), url: URL(string: "https://login.tailscale.com/admin/dns"), go: L("去打开"))
        case .toAllow(let u): NoPage(why: L("要先在 Tailscale 网页上允许一次 Serve"), url: u, go: L("去允许"))
        case .taken: NoPage(why: L("Tailscale 没能转发：\(L("443、8443、10443 都已经被别的服务占用"))"))
        case .failed where w.wantsOperator: NoPage(why: L("那边的 Tailscale 只让管理员开放网页"), line: "sudo tailscale set --operator=$USER")
        case .failed(let why): NoPage(why: L("Tailscale 没能转发：\(why.isEmpty ? L("Tailscale 没有说明原因") : why)"))
        }
    }

    /// The program is there and as new as ours; else why not, or nothing when the user has given
    /// it up. `w`: they wait for it. Without, one that is there goes on while ours is downloaded.
    /// Nothing is done twice at a time.
    func setUp(_ t: SSHTarget, in w: NSWindow? = nil) async -> String? {
        if let w = atWork[t] { return await w.value }
        let w = Task { await self.check(t, w) }
        atWork[t] = w
        defer { atWork[t] = nil }
        return await w.value
    }

    /// Why it cannot have the service; nil: it can.
    func canTake(_ t: SSHTarget) async -> String? {
        guard Self.files != nil || t.page != nil else { return L("这个 carTerm 没有带上给服务器用的程序。") }
        let r = await run(ServerService.probe, on: t)
        guard r.status == 0, let f = ServerService.parse(r.stdout) else { return Self.last(r.stderr) ?? L("没有连着这台服务器。") }
        if case .unsupported(let why) = ServerService.plan(f, build: Self.files?.build ?? "", version: Self.version) { return why }
        take(f, of: t)
        return f.endsAll && !f.hasOwn ? L("这台服务器会在你退出登录时结束你的所有程序（systemd 的 KillUserProcesses），断线后程序仍会被它结束。") : nil
    }

    private func check(_ t: SSHTarget, _ w: NSWindow?) async -> String? {
        if t.page != nil { return await canTake(t) }
        guard let files = Self.files else { return L("这个 carTerm 没有带上给服务器用的程序。") }
        let r = await run(ServerService.probe, on: t)
        guard r.status == 0, let f = ServerService.parse(r.stdout) else { return Self.last(r.stderr) ?? L("没有连着这台服务器。") }
        switch ServerService.plan(f, build: files.build, version: Self.version) {
        case .unsupported(let why): return why
        case .ready: take(f, of: t)
        // It is put there only when the user says so: with the sheet, or by the machine's switch.
        case .install where w == nil && f.build.isEmpty && !wishes(t): take(f, of: t)
        case .install(let kind):
            guard let file = files.files[kind] else { return L("这个 carTerm 没有带上给服务器用的程序。") }
            var packed = Self.here(file)
            if packed == nil {
                take(f, of: t)
                if let w {
                    packed = await ServerDownload.get(file, for: t.value, in: w)
                    if packed == nil { return "" }
                } else { get(file, for: t) }
            }
            guard let packed else { break }
            let i = await run(ServerService.install(build: files.build, version: Self.version, by: f.wasPut ? Hub.me.id : nil), on: t, input: packed)
            appLog.info("programs on \(t.value, privacy: .public): \(file.name, privacy: .public) put there, status \(i.status)")
            guard i.status == 0 else { return Self.last(i.stderr) ?? L("程序没有部署成功（状态 \(i.status)）。") }
            missed = nil
            await refresh(t)
        }
        return found[t].map { $0.endsAll && !$0.goesOn } == true ? L("这台服务器会在你退出登录时结束你的所有程序（systemd 的 KillUserProcesses），断线后程序仍会被它结束。") : nil
    }

    /// Downloads ours while the older one goes on, then puts it there.
    private func get(_ f: ServerFiles.File, for t: SSHTarget) {
        guard coming == nil else { return }
        coming = Task {
            var why: String?
            do throws(ServerFiles.File.Trouble) { _ = try await f.get(into: ServerDownload.folder) } catch { why = error.text }
            coming = nil
            missed = why
            appLog.info("\(f.name, privacy: .public): \(why ?? "downloaded", privacy: .public)")
            if why == nil, Hub.shared.isJoined(t) || wishes(t), context.registry.isReady(t) { connected(t) }
        }
    }
    /// The user waits for it now.
    func update(_ t: SSHTarget, in w: NSWindow) async {
        if let why = await setUp(t, in: w), !why.isEmpty, found[t].map({ $0.build != Self.files?.build }) ?? true { return HubMove.tell(L("\(t.value) 上的后台没有更新"), why, in: w) }
        if found[t]?.build.isEmpty == false, Hub.shared.has(t) { await page(on: t) }
    }

    static func last(_ err: String) -> String? {
        // What a jump host's end looks like says nothing: the line before it does.
        err.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("Connection closed by UNKNOWN") }.map(String.init)
    }
    private func take(_ f: ServerService.Found, of t: SSHTarget) {
        var f = f
        // By what they are called here.
        for i in f.terminals.indices { f.terminals[i].host = f.terminals[i].host.map { HubLogins.shared.name(here: $0, on: t) } }
        found[t] = f
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
    /// What runs there now.
    func refresh(_ t: SSHTarget) async {
        if let f = ServerService.parse(await run(ServerService.probe, on: t).stdout) { take(f, of: t) }
    }
    /// The same, as it says by itself: a JSON array of terminals from `watch` (§25.2).
    private func heard(_ list: String, from t: SSHTarget) {
        guard let now = ServerService.parseTerminals(list) else { return }
        var f = found[t] ?? ServerService.Found()
        f.terminals = now
        take(f, of: t)
    }
    /// It is no longer in the list.
    func forget(_ t: SSHTarget) {
        context.registry.connection(for: t).stopWatchingTerminals()
        if found.removeValue(forKey: t) != nil { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    /// All that is there of it goes, and what it keeps ends; nil: done.
    func remove(from t: SSHTarget) async -> String? {
        context.registry.connection(for: t).stopWatchingTerminals()
        let r = await run(ServerService.remove, on: t)
        found[t] = nil
        if r.status == 0 { Hub.shared.cleared(t.value) }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        return r.status == 0 ? nil : Self.last(r.stderr) ?? L("没有连着这台服务器。")
    }

    /// Syncs a user-given tab name (or empty to revert to automatic) to the service keeping it (§25.5).
    func rename(_ id: UUID, to name: String?, on host: String) {
        let host = names[host] ?? host
        guard let t = context.target(for: host) else { return }
        let clean = name ?? ""
        Task { _ = await run(ServerService.rename(id.uuidString.lowercased(), to: clean), on: t) }
    }

    /// Clears bell / finished status for a tab on the service keeping it (§25.5).
    func seen(_ id: UUID, on host: String) {
        let host = names[host] ?? host
        guard let t = context.target(for: host) else { return }
        Task { _ = await run(ServerService.seen(id.uuidString.lowercased()), on: t) }
    }

    /// Clears Mac-exclusive size lock when this Mac detaches a tab without ending it (§25.1).
    func loosen(_ id: UUID, on host: String) {
        let host = names[host] ?? host
        guard let t = context.target(for: host) else { return }
        Task { _ = await run(ServerService.loosen(id.uuidString.lowercased()), on: t) }
    }

    // MARK: Closed here

    private static let key = "serverProgramsToEnd.v1"
    private func toEnd(_ host: String) -> [String] { (Hub.defaults.dictionary(forKey: Self.key) as? [String: [String]])?[host] ?? [] }
    /// Lowercased ids of remote tabs closed while their service was offline (§25.2).
    var pendingEndIDs: Set<String> {
        let all = Hub.defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
        return Set(all.values.flatMap { $0 }.map { $0.lowercased() })
    }
    private func setToEnd(_ ids: [String], _ host: String) {
        var all = Hub.defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
        let old = all
        all[host] = ids.isEmpty ? nil : ids
        if all.isEmpty { Hub.defaults.removeObject(forKey: Self.key) } else { Hub.defaults.set(all, forKey: Self.key) }
        if all != old { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
    /// By what a machine was called before: an open tab knows it by the name it had then.
    private var names: [String: String] = [:]
    func renamed(_ old: String, _ new: String) {
        names = names.mapValues { $0 == old ? new : $0 }
        (names[old], names[new]) = (new, nil)
        let ids = toEnd(old)
        if !ids.isEmpty { setToEnd([], old); setToEnd(toEnd(new) + ids, new) }
    }

    /// Its tab has been closed: at once, or when the host is connected again.
    func end(_ id: UUID, on host: String) {
        let host = names[host] ?? host
        setToEnd(toEnd(host) + [id.uuidString.lowercased()], host)
        if let t = context.target(for: host) { Task { await endThose(on: t) } }
    }
    private func endThose(on t: SSHTarget) async {
        let ids = toEnd(t.value)
        // 126, 127: the program is not there any more, and what it kept neither.
        if !ids.isEmpty, [0, 126, 127].contains(await run(ServerService.end(ids), on: t).status) { setToEnd(toEnd(t.value).filter { !ids.contains($0) }, t.value) }
        await clear(t)
    }

    /// What goes on on that machine that no tab here shows, and who keeps it: itself, or the one
    /// that has the service or had it.
    func left(on t: SSHTarget) -> [(keeper: SSHTarget, its: ServerService.Terminal)] {
        let here = here, ending = pendingEndIDs
        return found.flatMap { k, f in f.terminals.filter { ($0.host ?? k.value) == t.value && !$0.ended && !here.contains($0.id.lowercased()) && !ending.contains($0.id.lowercased()) }.map { (k, $0) } }.sorted { $0.its.started < $1.its.started }
    }

    private func say(_ s: String, _ seconds: Double) { (NSApp.delegate as? AppDelegate)?.keyWindowController?.say(s, for: seconds) }
}
