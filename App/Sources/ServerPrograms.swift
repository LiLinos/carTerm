import AppKit
import SessionCore
import SSHControl
import WebRemote

/// Programs that servers keep when the connection drops (technical-design.md §23.7): putting
/// `carterm-service` on a server, ending what was closed here, and what still runs there.
@MainActor
final class ServerPrograms {
    static let shared = ServerPrograms()
    static let didChange = Notification.Name("ServerPrograms.didChange")

    /// What this carTerm brings; nil: built without it.
    static let packed: (folder: URL, build: String)? = {
        guard let f = Bundle.main.resourceURL?.appendingPathComponent("servers", isDirectory: true),
              let b = try? String(contentsOf: f.appendingPathComponent("build"), encoding: .utf8) else { return nil }
        return (f, b.trimmingCharacters(in: .whitespacesAndNewlines))
    }()
    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// carTerm quits: what servers keep goes on.
    var isQuitting = false
    /// As it was found when the host was asked last.
    private(set) var found: [SSHTarget: ServerService.Found] = [:]
    private var atWork: [SSHTarget: Task<String?, Never>] = [:]
    private var context: AppContext { .shared }

    private func run(_ command: String, on t: SSHTarget, input: URL? = nil) async -> SSHRunResult {
        await ProcessSSHRunner(input: input).run(SSHCommandLine.exec(t, controlPath: context.controlPath, command: command))
    }

    // MARK: Setting up

    /// A tab of this host is connected.
    func connected(_ t: SSHTarget) {
        guard !t.isContainer else { return }
        let keeps = context.settings.hostSettings(for: t.value).keepsRunning, direct = WebAccess.shared.goesDirect(t)
        guard keeps || direct || !toEnd(t.value).isEmpty || WebAccess.shared.servers[t.value] != nil else { return }
        Task {
            await endThose(on: t)
            if !direct { await closePage(on: t) }
            guard keeps || direct else { return }
            let isNew = found[t] == nil
            if let why = await setUp(t) {
                appLog.error("programs on \(t.value, privacy: .public): \(why, privacy: .public)")
                if isNew, keeps { say(L("\(t.value)：断线后程序不会继续运行。\(why)"), 10) }
            }
            if direct, let no = await openPage(on: t) { appLog.error("page of \(t.value, privacy: .public): \(no.why, privacy: .public)") }
        }
    }

    // MARK: The page for devices

    /// Why there is none, and what helps: a line to copy, or a page of Tailscale's.
    struct NoPage { var why: String, line: String? = nil, url: URL? = nil, go = "" }

    /// Whether the page is there again when the server has restarted, as `openPage` found.
    private var startsAlone: [SSHTarget: Bool] = [:]
    /// Devices reach the server without this Mac from now on.
    private func openPage(on t: SSHTarget) async -> NoPage? {
        guard found[t]?.build.isEmpty == false, let d = WebAccess.shared.told(t.value) else { return NoPage(why: L("没有连着这台服务器。")) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        guard FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return NoPage(why: String(cString: strerror(errno))) }
        let r = await run(ServerService.pageOn(lang: context.settings.hostSettings(for: t.value).remoteLang), on: t, input: file)
        guard r.status == 0, let w = WebWay(Data(r.stdout.utf8)) else { return NoPage(why: Self.last(r.stderr) ?? L("没有连着这台服务器。")) }
        startsAlone[t] = w.atBoot
        switch w.address {
        case .ready(let u):
            WebAccess.shared.setServer(t.value, u)
            return nil
        case .off, .looking: return NoPage(why: L("那边的 Tailscale 没有回答，过一会儿再连接一次。"))
        case .missing: return NoPage(why: L("那边没有 Tailscale。在服务器上装好并登录，再连接一次。"), url: URL(string: "https://tailscale.com/download/linux"), go: L("去下载"))
        case .notConnected: return NoPage(why: L("那边的 Tailscale 没有连接。在服务器上运行这一行，再连接一次："), line: "sudo tailscale up")
        case .noCertificates: return NoPage(why: L("要先在 Tailscale 的 DNS 页面打开 HTTPS Certificates"), url: URL(string: "https://login.tailscale.com/admin/dns"), go: L("去打开"))
        case .toAllow(let u): return NoPage(why: L("要先在 Tailscale 网页上允许一次 Serve"), url: u, go: L("去允许"))
        case .taken: return NoPage(why: L("Tailscale 没能转发：\(L("443、8443、10443 都已经被别的服务占用"))"))
        case .failed where w.wantsOperator: return NoPage(why: L("那边的 Tailscale 只让管理员开放网页。在服务器上运行一次这一行，再连接一次："), line: "sudo tailscale set --operator=$USER")
        case .failed(let why): return NoPage(why: L("Tailscale 没能转发：\(why.isEmpty ? L("Tailscale 没有说明原因") : why)"))
        }
    }
    private func closePage(on t: SSHTarget) async {
        guard WebAccess.shared.servers[t.value] != nil else { return }
        // 126, 127: as below.
        if [0, 126, 127].contains(await run(ServerService.pageOff(mac: WebAccess.shared.keys.mac), on: t).status) { WebAccess.shared.setServer(t.value, nil) }
    }
    /// A device has been paired or taken away, or the page is switched on or off: those that are
    /// connected know at once, the others when they are.
    func tellServers() {
        for name in context.hostAliases() {
            guard let t = context.target(for: name), !t.isContainer, context.registry.connection(for: t).state == .ready else { continue }
            if WebAccess.shared.goesDirect(t), found[t] != nil { Task { _ = await openPage(on: t) } } else { Task { await closePage(on: t) } }
        }
    }

    /// The program is there and as new as ours; else why not. Nothing is done twice at a time.
    func setUp(_ t: SSHTarget) async -> String? {
        if let w = atWork[t] { return await w.value }
        let w = Task { await self.check(t) }
        atWork[t] = w
        defer { atWork[t] = nil }
        return await w.value
    }

    private func check(_ t: SSHTarget) async -> String? {
        guard let packed = Self.packed else { return L("这个 carTerm 没有带上给服务器用的程序。") }
        let r = await run(ServerService.probe, on: t)
        guard r.status == 0, let f = ServerService.parse(r.stdout) else { return Self.last(r.stderr) ?? L("没有连着这台服务器。") }
        switch ServerService.plan(f, build: packed.build, version: Self.version) {
        case .unsupported(let why): return why
        case .ready: take(f, of: t)
        case .install(let name):
            let i = await run(ServerService.install(build: packed.build, version: Self.version), on: t,
                              input: packed.folder.appendingPathComponent(name + ".gz"))
            appLog.info("programs on \(t.value, privacy: .public): \(name, privacy: .public) put there, status \(i.status)")
            guard i.status == 0 else { return Self.last(i.stderr) ?? L("程序放不上去（状态 \(i.status)）。") }
            await refresh(t)
        }
        return found[t]?.endsAll == true ? L("这台服务器会在你退出登录时结束你的所有程序（systemd 的 KillUserProcesses），断线后程序仍会被它结束。") : nil
    }

    private static func last(_ err: String) -> String? {
        err.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init)
    }
    private func take(_ f: ServerService.Found, of t: SSHTarget) {
        found[t] = f
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
    /// What runs there now.
    func refresh(_ t: SSHTarget) async {
        if let f = ServerService.parse(await run(ServerService.probe, on: t).stdout) { take(f, of: t) }
    }

    /// All that is there of it goes, and what it keeps ends; nil: done.
    func remove(from t: SSHTarget) async -> String? {
        let r = await run(ServerService.remove, on: t)
        found[t] = nil
        if r.status == 0 { WebAccess.shared.setServer(t.value, nil) }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        return r.status == 0 ? nil : Self.last(r.stderr) ?? L("没有连着这台服务器。")
    }

    // MARK: Closed here

    private static let key = "serverProgramsToEnd.v1"
    private func toEnd(_ host: String) -> [String] { (UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String]])?[host] ?? [] }
    private func setToEnd(_ ids: [String], _ host: String) {
        var all = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
        all[host] = ids.isEmpty ? nil : ids
        if all.isEmpty { UserDefaults.standard.removeObject(forKey: Self.key) } else { UserDefaults.standard.set(all, forKey: Self.key) }
    }

    /// Its tab has been closed: at once, or when the host is connected again.
    func end(_ id: UUID, on host: String) {
        setToEnd(toEnd(host) + [id.uuidString.lowercased()], host)
        if let t = context.target(for: host) { Task { await endThose(on: t) } }
    }
    private func endThose(on t: SSHTarget) async {
        let ids = toEnd(t.value)
        // 126, 127: the program is not there any more, and what it kept neither.
        guard !ids.isEmpty, [0, 126, 127].contains(await run(ServerService.end(ids), on: t).status) else { return }
        setToEnd(toEnd(t.value).filter { !ids.contains($0) }, t.value)
    }

    /// What a server keeps that no tab here shows.
    func left(on t: SSHTarget) -> [ServerService.Terminal] {
        let here = Set(((NSApp.delegate as? AppDelegate)?.everySession ?? []).map { $0.id.uuidString.lowercased() })
        return (found[t]?.terminals ?? []).filter { !here.contains($0.id.lowercased()) && !$0.ended }.sorted { $0.started < $1.started }
    }

    private func say(_ s: String, _ seconds: Double) { (NSApp.delegate as? AppDelegate)?.keyWindowController?.say(s, for: seconds) }

    // MARK: The switch in 会话设置

    /// The two switches.
    struct Wants: Equatable { var keeps: Bool, direct: Bool; var any: Bool { keeps || direct } }

    /// Before one is switched on: what is put there. true: go on. `was`: how they were.
    func mayInstall(_ now: Wants, was: Wants, on host: String, in window: NSWindow, _ done: @escaping (Bool) -> Void) {
        let isNew = !was.any
        guard isNew || now.direct && !was.direct else { return done(true) }
        let a = NSAlert()
        a.messageText = isNew ? L("要在 \(host) 上放一个程序吗？") : L("要让手机和网页直接连 \(host) 吗？")
        var said: [String] = []
        if now.keeps, !was.keeps { said.append(L("标签页里的程序由它保管：断网、合上 Mac、退出 carTerm，它们都接着运行，重新连上后画面和这段时间的输出都在。")) }
        if now.direct { said.append(L("配对过的手机和浏览器经 Tailscale 直接连到这台服务器，不经过这台 Mac，Mac 关着也能用。")) }
        if isNew { said.append(L("它约 6 MB，放在服务器的 ~/.carterm/ 里，不需要管理员权限，关掉这个开关时可以删掉。")) }
        if now.direct { said.append(L("为了在服务器重启后自己启动，你在那边的 crontab 里会多一行，关掉开关时去掉：") + "\n" + ServerService.atBoot) }
        a.informativeText = said.joined(separator: "\n\n")
        a.addButton(withTitle: isNew ? L("放上去") : L("打开"))
        a.addButton(withTitle: L("取消"))
        a.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
    }

    /// Switched on: at once where the host is connected.
    func switchedOn(_ now: Wants, was: Wants, _ host: String, in window: NSWindow) {
        let keeps = now.keeps && !was.keeps, direct = now.direct && !was.direct
        guard let t = context.target(for: host), context.registry.connection(for: t).state == .ready else {
            return say(keeps ? L("下次连接 \(host) 时放上去，之后新开的标签页断线后会继续运行") : L("下次连接 \(host) 时放上去，之后手机和网页可以直接连它"), 8)
        }
        func tell(_ title: String, _ no: NoPage) async {
            let a = NSAlert()
            a.messageText = title
            a.informativeText = no.why + (no.line.map { "\n\n" + $0 } ?? "")
            if no.line != nil { a.addButton(withTitle: L("拷贝")) } else if no.url != nil { a.addButton(withTitle: no.go) }
            a.addButton(withTitle: L("好"))
            guard no.line != nil || no.url != nil, await a.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
            if let l = no.line { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(l, forType: .string) } else if let u = no.url { NSWorkspace.shared.open(u) }
        }
        Task {
            if !now.direct { await closePage(on: t) }
            let why = await setUp(t)
            if keeps, let why { await tell(L("\(host) 上的程序断线后不会继续运行"), NoPage(why: why)) }
            guard direct else { if keeps, why == nil { say(L("\(host)：新开的标签页断线后会继续运行"), 8) }; return }
            let title = L("手机和网页还不能直接连 \(host)")
            guard found[t] != nil else { if !keeps { await tell(title, NoPage(why: why ?? "")) }; return }
            guard WebAccess.shared.isOn else { return await tell(title, NoPage(why: L("先打开 设置 ▸ 网页访问，给手机或浏览器配对。"))) }
            if let no = await openPage(on: t) { return await tell(title, no) }
            say(L("\(host)：在网页左上角选它，就直接连到这台服务器") + (startsAlone[t] == false ? L("。那边没有能用的 crontab，服务器重启后要先从 Mac 连一次") : ""), 10)
        }
    }

    /// Switched off: whether it stays there, once nothing needs it.
    func switchedOff(_ now: Wants, _ host: String, in window: NSWindow) {
        guard let t = context.target(for: host), context.registry.connection(for: t).state == .ready else { return }
        Task {
            if !now.direct { await closePage(on: t) }
            guard !now.any else { return }
            await refresh(t)
            guard let f = found[t], !f.build.isEmpty else { return }
            let n = f.terminals.count { !$0.ended }
            let a = NSAlert()
            a.messageText = L("要把 \(host) 上的程序也删掉吗？")
            a.informativeText = n > 0 ? L("上面还有 \(n) 个终端在运行，删掉后它们都会结束。") : L("上面没有正在运行的终端。")
            a.addButton(withTitle: L("留着"))
            a.addButton(withTitle: L("删掉")).hasDestructiveAction = true
            a.beginSheetModal(for: window) { r in
                guard r == .alertSecondButtonReturn else { return }
                Task {
                    let why = await self.remove(from: t)
                    self.say(why.map { L("\(host)：没有删掉。\($0)") } ?? L("已从 \(host) 上删掉"), 8)
                }
            }
        }
    }
}
