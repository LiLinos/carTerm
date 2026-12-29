import AppKit
import SessionCore
import SSHControl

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
        let keeps = context.settings.hostSettings(for: t.value).keepsRunning
        guard keeps || !toEnd(t.value).isEmpty else { return }
        Task {
            await endThose(on: t)
            guard keeps else { return }
            let isNew = found[t] == nil
            if let why = await setUp(t) {
                appLog.error("programs on \(t.value, privacy: .public): \(why, privacy: .public)")
                if isNew { say(L("\(t.value)：断线后程序不会继续运行。\(why)"), 10) }
            }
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

    /// Before it is switched on for a host the first time: what is put there. true: go on.
    func mayInstall(on host: String, in window: NSWindow, _ done: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.messageText = L("要在 \(host) 上放一个程序吗？")
        a.informativeText = L("标签页里的程序由它保管：断网、合上 Mac、退出 carTerm，它们都接着运行，重新连上后画面和这段时间的输出都在。")
            + "\n\n" + L("它约 6 MB，放在服务器的 ~/.carterm/ 里，不需要管理员权限，关掉这个开关时可以删掉。")
        a.addButton(withTitle: L("放上去"))
        a.addButton(withTitle: L("取消"))
        a.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
    }

    /// Switched on: at once where the host is connected.
    func switchedOn(_ host: String, in window: NSWindow) {
        guard let t = context.target(for: host), context.registry.connection(for: t).state == .ready else {
            return say(L("下次连接 \(host) 时放上去，之后新开的标签页断线后会继续运行"), 8)
        }
        Task {
            guard let why = await setUp(t) else { return say(L("\(host)：新开的标签页断线后会继续运行"), 8) }
            let a = NSAlert()
            a.messageText = L("\(host) 上的程序断线后不会继续运行")
            a.informativeText = why
            a.beginSheetModal(for: window) { _ in }
        }
    }

    /// Switched off: whether it stays there.
    func switchedOff(_ host: String, in window: NSWindow) {
        guard let t = context.target(for: host), context.registry.connection(for: t).state == .ready else { return }
        Task {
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
