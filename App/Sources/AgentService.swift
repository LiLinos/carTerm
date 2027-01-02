import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine
import WebRemote

/// carTerm's side of what programs can ask for (technical-design.md §24.2): `carterm`, its MCP
/// server and scripts ask the service, and the service asks here, on a line that stays, what only
/// carTerm knows or can do: which tabs there are, opening, closing and choosing them, connecting.
/// The rules are the service's. It says on the same line what the user is to be asked (§24.5) and
/// which commands run (§24.8).
@MainActor
final class AgentService {
    static let shared = AgentService()

    private var line: ServiceWebLine?, opens = 0, isOpening = false, isOver = false
    /// What was said of this carTerm last.
    private var said: JSONValue?
    /// Machines that the user has allowed until the service ends ("本次运行期间都允许").
    private var allowedHosts = Set<String>()
    /// The sockets of carTerm up to 0.22, which programs that were started in its tabs still ask:
    /// the service tells them to connect again.
    private var before: [String] = []
    private var isWatching = false

    /// For a terminal of this Mac, by its id: where the service is, and `carterm` for its shell,
    /// behind whatever the user has of that name.
    func environment(tab: String) -> [String: String] {
        guard KeptPrograms.shared.service != nil else { return [:] }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        return [AgentWire.socketVariable: KeptPrograms.servicePath, AgentWire.tokenVariable: "carterm", AgentWire.tabVariable: tab,
                "PATH": path + ":" + (KeptPrograms.serviceProgram as NSString).deletingLastPathComponent + "/bin"]
    }

    // MARK: The line

    func start() {
        if !isWatching {
            isWatching = true
            before = (KeptPrograms.shared.left?.agents ?? []).map(\.socket)
            for n in [SettingsStore.hostSettingsDidChange, SettingsStore.savedHostsDidChange] {
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { AgentService.shared.shareConnections() }
                }
            }
            shareConnections()
        }
        guard line == nil, !isOpening, !isOver, let service = KeptPrograms.shared.service else { return }
        isOpening = true
        opens += 1
        let n = opens, me = me
        Task {
            let l = await Task.detached {
                service.standingLine(Data((["t": "desk", "said": me] as JSONValue).line.utf8),
                                     received: { d in
                                         guard let v = JSONValue.parse(String(decoding: d, as: UTF8.self)) else { return }
                                         Task { @MainActor in AgentService.shared.heard(v, n) }
                                     },
                                     over: { Task { @MainActor in AgentService.shared.lost(n) } })
            }.value
            isOpening = false
            guard n == opens, !isOver, let l else { l?.close(); return again() }
            line = l
            said = me
            settingsChanged()
        }
    }

    #if DEBUG
    /// Programs can ask now.
    func readyForTests() async {
        start()
        for _ in 0..<100 where line == nil { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(100))
    }
    #endif

    private func lost(_ n: Int) {
        guard n == opens else { return }
        line?.close()
        line = nil
        opens += 1
        Asks.shared.show([])
        Scripts.shared.take(.null)
        if !isOver { again() }
    }
    /// The service was replaced by a newer one, or is gone: again in a moment.
    private func again() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { AgentService.shared.start() } }
    }

    func stop() {
        isOver = true
        line?.close()
        line = nil
    }

    private func send(_ v: JSONValue) { line?.send(Data(v.line.utf8)) }

    /// What the service goes by.
    private var me: JSONValue {
        let p = AppContext.shared.settings.preferences
        let confirm = ["all": "all", "never": "none"][p.agentConfirm] ?? "production"
        return ["off": .bool(!p.agentEnabled), "confirm": .string(confirm), "version": .string(Self.version),
                "before": .array(before.map { .string($0) })]
    }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    func settingsChanged() {
        shareConnections()
        guard line != nil, me != said else { return }
        said = me
        send(["t": "desk", "said": me])
    }

    private func heard(_ v: JSONValue, _ n: Int) {
        guard n == opens, !isOver else { return }
        switch v["t"]?.string {
        case "call":
            let number = v["n"] ?? .null, verb = v["verb"]?.string ?? "", a = v["a"] ?? .null
            Task {
                var answer: JSONValue
                do { answer = ["v": try await does(verb, a)] } catch {
                    let no = error as? No ?? No("none", "\(error)")
                    answer = ["why": .string(no.why), "more": .string(no.more)]
                }
                send(["t": "answer", "n": number, "v": answer])
            }
        case "asks": Asks.shared.show((v["list"]?.list ?? []).compactMap(Asks.Question.init))
        case "works": BackgroundCommands.shared.take((v["list"]?.list ?? []).compactMap(ProgramWork.init))
        case "work": (v["work"].flatMap(ProgramWork.init)).map(BackgroundCommands.shared.goesOn)
        case "scripts": Scripts.shared.take(v)
        case "script": Scripts.shared.heard(v)
        case "allowed":
            v["host"]?.string.map { _ = allowedHosts.insert($0) }
            shareConnections()
        default: break
        }
    }

    /// `n`: which answer, as it stands; -1: no.
    func answer(_ id: String, _ n: Int) { send(["t": "answered", "id": .string(id), "n": .number(Double(n))]) }
    /// What the user says about the scripts (`Scripts`).
    func script(_ what: String, _ a: [String: JSONValue] = [:]) { send(.object(a.merging(["t": "script", "do": .string(what)]) { $1 })) }
    func stopWork(_ id: UUID) { send(["t": "stopwork", "id": .string(id.uuidString)]) }

    // MARK: What it is asked

    /// A word that the service knows (`api::known`), and what goes with it.
    struct No: Error { var why: String, more = ""; init(_ why: String, _ more: String = "") { (self.why, self.more) = (why, more) } }

    private var app: AppDelegate? { NSApp.delegate as? AppDelegate }
    private var front: MainWindowController? { app?.keyWindowController ?? app?.frontWindowController }

    func does(_ verb: String, _ a: JSONValue) async throws -> JSONValue {
        switch verb {
        case "tabs": return .array(await rows(deep: a["deep"]?.bool == true, only: a["only"]?.string?.lowercased()))
        case "text":
            let s = try tab(a), lines = a["lines"]?.int ?? 100
            return ["text": .string(lines > 0 ? s.recentText(lines: lines) : s.liveSurface?.text(history: false) ?? "")]
        case "type": try await type(a)
        case "rename": try tab(a).rename(a["name"]?.string.flatMap { $0.isEmpty ? nil : $0 })
        case "select":
            let s = try tab(a)
            guard let w = window(of: s) else { throw No("window") }
            w.select(s)
        case "open": return ["id": .string(try open(a).id.uuidString.lowercased())]
        case "close":
            let s = try tab(a)
            if let w = window(of: s) { w.close(s) } else { DeviceTabs.shared.close(s) }
        case "notify":
            let s = try? tab(a), title = a["script"]?.string.map { L("脚本命令“\($0)”出错") } ?? a["title"]?.string ?? ""
            NotificationPresenter.shared.post(title: title.isEmpty ? s?.plainTitle ?? "carTerm" : title, body: a["text"]?.string ?? "", session: s?.id)
            s?.markAttention()
        case "hosts": return .array(await machines())
        case "way": return try await way(a)
        case "show": return try await show(a)
        default: throw No("old")
        }
        return .null
    }

    private func tab(_ a: JSONValue) throws -> SessionViewController {
        guard let id = a["tab"]?.string.flatMap(UUID.init(uuidString:)), let s = app?.everySession.first(where: { $0.id == id }) else { throw No("tab") }
        return s
    }
    private func window(of s: SessionViewController) -> MainWindowController? {
        app?.windowControllers.first { $0.sessionControllers.contains { $0 === s } }
    }

    // MARK: Tabs

    private func rows(deep: Bool, only: String?) async -> [JSONValue] {
        guard let app else { return [] }
        let all = app.windowControllers.enumerated().flatMap { i, w in w.sessionControllers.map { (i + 1, w.activeSession === $0, $0) } }
            + DeviceTabs.shared.sessions.map { (0, false, $0) }
        // Side by side: each of a server asks its host.
        let asked = all.map { r in Task { await row(r.2, window: r.0, active: r.1, deep: deep && (only == nil || only == r.2.id.uuidString.lowercased())) } }
        var out: [JSONValue] = []
        for t in asked { out.append(await t.value) }
        return out
    }

    /// As `api::Row` has it.
    private func row(_ s: SessionViewController, window: Int, active: Bool, deep: Bool) async -> JSONValue {
        let p = deep || s.isLocal || s.isTmux ? await s.foregroundProgram() : nil
        let folder = s.currentDirectory ?? p?.directory
        var title = s.tabTitle
        if title == s.displayName { title = folder.map { s.isLocal ? ($0 as NSString).abbreviatingWithTildeInPath : $0 } ?? title }
        let t = s.tmuxActive ?? s
        var r: [String: JSONValue] = [
            "id": .string(s.id.uuidString.lowercased()), "machine": .string(s.displayName),
            "title": .string(s.tmuxLabel.map { title.isEmpty ? $0 : "\($0) · \(title)" } ?? title),
            "full_screen": .bool(s.liveSurface?.isAlternateScreen ?? false), "read_only": .bool(await isReadOnly(s, p)),
            "active": .bool(active), "elsewhere": .bool(s.isLoose),
        ]
        r["host"] = s.target.map { .string($0.value) }
        r["folder"] = folder.map { .string($0) }
        if window > 0 { r["window"] = .number(Double(window)) }
        if let p {
            r["program"] = .string(WorkActivity.effective(command: p.name, args: p.args))
            r["command"] = .string(String((p.args.isEmpty ? p.name : p.args.joined(separator: " ")).map { $0.isNewline || $0 == "\t" ? " " : $0 }.prefix(200)))
            r["at_prompt"] = .bool(p.atPrompt)
        }
        if let pane = s.tmuxActive?.tmuxPaneOf?.pane { r["pane"] = .number(Double(pane)) }
        if s.tmuxPanes.count > 1 { r["panes"] = .number(Double(s.tmuxPanes.count)) }
        r["idle"] = t.lastOutput.map { .number(Date().timeIntervalSince($0)) }
        r["state"] = state(s).map { .string($0) }
        r["message"] = t.programStatus?.message.map { .string($0) }
        return .object(r)
    }
    private func state(_ s: SessionViewController) -> String? {
        if !s.isRunning { return "ended" }
        if s.tmuxWindow?.controller.state == .lost { return "lost" }
        // Where a login may be asking for a password.
        if !s.isLocal, !s.isTmux, s.isLive != true { return s.isLive == false ? "lost" : "connecting" }
        if s.liveSurface?.port.isTakenOver == true { return "transfer" }
        switch (s.tmuxActive ?? s).programStatus?.state {
        case .blocked?: return "waiting"
        case .working?: return "working"
        case .done?: return "done"
        case .error?: return "error"
        default: return s.needsAttention ? "attention" : nil
        }
    }

    private func type(_ a: JSONValue) async throws {
        let s = try tab(a)
        guard s.isRunning, let surface = s.liveSurface else { throw No("ended") }
        let text = a["text"]?.string ?? ""
        let keys = try (a["keys"]?.list ?? []).compactMap(\.string).map { n in
            guard let k = TerminalKey(n) else { throw No("key", n) }
            return k
        }
        if !text.isEmpty { surface.typeText(text) }
        for (i, k) in keys.enumerated() {
            // A program that gets the text and Return at once may take both for a paste.
            try? await Task.sleep(for: .milliseconds(i == 0 ? (text.isEmpty ? 0 : 200) : 40))
            surface.press(k)
        }
    }

    private func open(_ a: JSONValue) throws -> SessionViewController {
        let host = a["host"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let t = try host.map { try target($0) }
        let beside = a["beside"]?.string.flatMap(UUID.init(uuidString:))
        guard let app else { throw No("desk") }
        let w = beside.flatMap { b in app.windowControllers.first { $0.sessionControllers.contains { $0.id == b } } } ?? front ?? app.windowToOpenIn()
        // For `/bin/sh` of that machine; what starts a local one has its own `exec`.
        let command = a["command"]?.string.map { c in t == nil && c.hasPrefix("exec ") ? String(c.dropFirst(5)) : c }
        let folder = t == nil ? a["cwd"]?.string.map { ($0 as NSString).expandingTildeInPath } : nil
        let split: SplitDirection? = ["right": .right, "down": .down, "left": .left, "up": .up][a["split"]?.string ?? ""]
        let s = w.openByProgram(t, command: command, folder: folder, name: a["name"]?.string, beside: beside, split: split, focus: a["focus"]?.bool == true)
        if a["focus"]?.bool == true { w.window?.makeKeyAndOrderFront(nil) }
        return s
    }

    // MARK: Machines

    /// One of the lists, or one that there is a tab for; anything else is refused, so a typo does
    /// not open a failing tab in front of the user.
    private func target(_ name: String) throws -> SSHTarget {
        let ctx = AppContext.shared
        guard let t = ctx.target(for: name), ctx.hostAliases().contains(name) || app?.everySession.contains(where: { $0.target == t }) == true else { throw No("host", name) }
        return t
    }

    func isProduction(_ t: SSHTarget) -> Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTestProductionHost") == t.value { return true }
        #endif
        return AppContext.shared.hostColor(t) == .red
    }

    /// The tab of a host the user tagged red (§14.4), a tab whose remote keeper reports red/read-only (§25.5), or one with `ssh` to such a host in front.
    func isReadOnly(_ s: SessionViewController, _ p: SessionViewController.Program?) async -> Bool {
        if s.isRemoteReadOnly { return true }
        if let t = s.target, isProduction(t) { return true }
        guard p?.name == "ssh" else { return false }
        let ctx = AppContext.shared
        let red = ctx.hostAliases().compactMap { ctx.target(for: $0) }.filter { isProduction($0) }
        // Which host it goes to is not known (a tmux pane): it may be a red one.
        guard let to = AgentTabs.sshDestination(p?.args ?? []) else { return !red.isEmpty }
        if let t = ctx.target(for: to), isProduction(t) { return true }
        // Typed by address, or under another name of the same host.
        guard !red.isEmpty, let t = try? SSHTarget(to), let here = await ctx.registry.effectiveConfig(for: t)?.hostname else { return false }
        for r in red where await ctx.registry.effectiveConfig(for: r)?.hostname == here { return true }
        return false
    }

    /// As `api::Machine` has it.
    private func machines() async -> [JSONValue] {
        let ctx = AppContext.shared, registry = ctx.registry!
        let asked = ctx.hostAliases().compactMap { ctx.target(for: $0) }.map { t in
            Task { () -> JSONValue in
                // Confirmed for a host whose tabs are closed (§5.3); a local check, milliseconds.
                let connected = registry.isReady(t) ? await registry.connection(for: t).verify() : false
                var m: [String: JSONValue] = ["name": .string(t.value), "red": .bool(isProduction(t)), "connected": .bool(connected)]
                if let p = t.page { m["detail"] = .string(p.short) } else if connected, let s = await registry.effectiveConfig(for: t)?.summary { m["detail"] = .string(s) }
                m["service"] = (Linked.shared.id(of: t.value) ?? LinkedMachines.shared.service(on: t.value)).map { .string($0) }
                return .object(m)
            }
        }
        var out: [JSONValue] = []
        for t in asked { out.append(await t.value) }
        return out
    }

    /// How a program gets there, once it is connected. `files`: and to its files.
    private func way(_ a: JSONValue) async throws -> JSONValue {
        let t = try target(a["host"]?.string ?? ""), ctx = AppContext.shared
        try await ensureConnected(t)
        let files = ctx.registry.sftp(for: t)
        if a["files"]?.bool == true {
            for _ in 0..<150 where files.state != .ready {
                if case .unavailable(let why) = files.state { throw No("files", "\(t.value): \(why)") }
                if files.state == .noServer { throw No("files", "\(t.value): no sftp-server") }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        let run = SSHCommandLine.exec(t, controlPath: ctx.controlPath, command: WebAway.command)
        let sftp = SSHCommandLine.sftp(t, controlPath: ctx.controlPath, direct: files.route == .direct)
        func words(_ i: Invocation) -> JSONValue { .array(([i.executable] + i.arguments).map { .string($0) }) }
        return ["name": .string(t.value), "red": .bool(isProduction(t)), "connected": true, "reach": words(run), "sftp": words(sftp)]
    }

    /// Ready connection for `t`; opens a tab for it (the user may have to log in there) and
    /// waits up to 90 s when there is none.
    private func ensureConnected(_ t: SSHTarget) async throws {
        let registry = AppContext.shared.registry!
        let conn = registry.connection(for: t)
        // Ready as last seen is not enough once the host's tabs are closed: the master may
        // have expired since (§5.3).
        if await conn.verify() { return }
        // A failure from an earlier attempt is not this one's answer: only after a change.
        var moved = false
        let watch = conn.observe { _ in moved = true }
        moved = false
        defer { conn.removeObserver(watch) }
        let tabs = app?.everySession.filter { $0.target == t } ?? []
        // The tab the connection is made in stays in the background, so the user keeps what
        // they are looking at; it comes forward when it waits for them (§14).
        var tab = tabs.first { $0.ended == nil }
        if tab == nil {
            if let dropped = tabs.first {
                // Its tabs are there, their connection dropped (sleep, network): reconnect
                // one rather than add another.
                dropped.reconnect()
                tab = dropped
            } else {
                guard let w = front ?? app?.windowToOpenIn() else { throw No("desk") }
                tab = w.connectInBackground(to: t, byProgram: true)
            }
        }
        /// What ssh said there, for the program to pass on ("Operation timed out", a refused key).
        func said(_ why: String) -> No { No("connect", ([t.value + (why.isEmpty ? "" : ": " + why)] + (tab?.lastScreenLines(6) ?? [])).joined(separator: "\n")) }
        var shown = false
        for i in 0..<900 {
            if conn.state == .ready { return }
            if moved, case .failed(let why) = conn.state {
                // ssh's last words reach the screen just after it ends; and through a jump host
                // the tab may go on to the host's next address (§5.12).
                try await Task.sleep(for: .seconds(1))
                if case .failed = conn.state { throw said(why) }
                continue
            }
            if !shown, i % 5 == 4, let tab, let last = tab.lastScreenLines(1).last, AgentTabs.waitsForInput(last) {
                shown = true
                window(of: tab)?.select(tab)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw said("90 s")
    }

    private func asksFirst(_ t: SSHTarget) -> Bool {
        let p = AppContext.shared.settings.preferences.agentConfirm
        return (p == "all" || p == "production" && isProduction(t)) && !allowedHosts.contains(t.value)
    }

    /// Writes the ssh config file that lends carTerm's connections to the programs' own ssh,
    /// scp and rsync (§14.9), when it would say something new. Not to hosts where commands need
    /// the user's word first. It stays when carTerm quits: then ssh logs in by itself.
    func shareConnections() {
        let path = AgentWire.sshConfigPath, ctx = AppContext.shared
        guard ctx.settings.preferences.agentEnabled else { unlink(path); return }
        var user = "~/.ssh/config"
        #if DEBUG
        if let f = UserDefaults.standard.string(forKey: "selfTestAgentSSHFile") { user = f }
        #endif
        let hosts = ctx.hostAliases().compactMap { ctx.target(for: $0) }.map { SharedSSHConfig.Host($0, shared: !asksFirst($0)) }
        let text = Data(SharedSSHConfig.text(hosts, controlPath: ctx.controlPath, userConfig: user).utf8)
        guard FileManager.default.contents(atPath: path) != text else { return }
        let new = path + ".new"
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: new, contents: text, attributes: [.posixPermissions: 0o600]), rename(new, path) == 0 else {
            appLog.error("cannot write \(path, privacy: .public)")
            return
        }
    }

    // MARK: Showing (§14.9)

    /// A folder, or with `panel` a file as well, in the files panel; a picture or a PDF in Quick
    /// Look; any other file in a tab, to be read or with `edit` to be changed. Says what it did.
    private func show(_ a: JSONValue) async throws -> JSONValue {
        guard let w = front ?? app?.windowToOpenIn() else { throw No("desk") }
        let raw = a["path"]?.string ?? "", host = a["host"]?.string ?? "", edit = a["edit"]?.bool == true, panel = a["panel"]?.bool == true
        func title(_ p: String) -> String { (edit ? "✎ " : "") + (p as NSString).lastPathComponent }
        guard !host.isEmpty else {
            let path = (raw as NSString).expandingTildeInPath
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { throw No("file", raw) }
            if isFolder.boolValue || panel {
                await w.reveal(nil, path: path, isDirectory: isFolder.boolValue)
                return .string("Showing \(path) in carTerm's file panel.")
            }
            if !edit, FileKind.isForLooking(path) {
                AgentPreview.shared.show(URL(fileURLWithPath: path), key: "\u{0}" + path)
                return .string("Showing \(path) in Quick Look.")
            }
            w.openTab(nil, command: edit ? RemoteEditor.localCommand(for: path) : RemoteEditor.localPagerCommand(for: path), title: title(path), editing: path, readOnly: !edit)
            return .string("Opened \(path) in a local tab.")
        }
        let t = try target(host), ctx = AppContext.shared
        _ = try await way(["host": .string(host), "files": true])
        let files = ctx.registry.sftp(for: t)
        guard let c = try? files.browser(), let path = try? await c.realpath(AgentTabs.absolute(raw, home: files.home)), let attrs = try? await c.stat(path) else { throw No("file", raw) }
        if attrs.isDirectory || panel {
            await w.reveal(t, path: path, isDirectory: attrs.isDirectory)
            return .string("Showing \(path) in carTerm's file panel.")
        }
        if !edit, FileKind.isForLooking(path) {
            let most = ctx.settings.preferences.previewMaxMB
            guard (attrs.size ?? 0) <= UInt64(max(1, most)) << 20 else {
                throw No("none", "\(path) has \((attrs.size ?? 0) >> 20) MB, and the limit for previews of remote files is \(most) MB (carTerm's settings, Files)")
            }
            let dir = FileOpener.openedCache().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let job = files.queue.download(path, toDirectory: dir, as: (path as NSString).lastPathComponent)
            await job.wait()
            guard job.state == .done, let url = job.resultURL else { throw No("files", "\(path): \(job.state)") }
            AgentPreview.shared.show(url, key: t.value + "\u{0}" + path)
            return .string("Showing \(path) from \(t.value) in Quick Look.")
        }
        guard await RemoteBackend(service: files, controlPath: ctx.controlPath).hasShell() else {
            throw No("none", "\(t.value) has no editor for a terminal; that comes with Git for Windows")
        }
        w.openTab(t, command: RemoteEditor.command(for: path, conveniences: ctx.settings.preferences.editorConveniences, readOnly: !edit), title: title(path), editing: path, readOnly: !edit)
        return .string("Opened \(path) on \(t.value) in a new tab.")
    }
}

/// A command that a program runs, as the service has it (`works::Work`).
struct ProgramWork {
    let id: UUID, kind: BackgroundCommands.Kind
    var machine: String, what: String, cwd: String?, by: String, tab: UUID?
    var began: Date, ended: Date?, status: Int32?
    var stopped: Bool, left: Bool, output: String

    init?(_ v: JSONValue) {
        guard let id = v["id"]?.string.flatMap(UUID.init(uuidString:)) else { return nil }
        func time(_ k: String) -> Date? { v[k]?.int.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
        self.id = id
        kind = switch v["kind"]?.string { case "edit": .edit; case "write": .write; default: .command }
        (machine, what, cwd) = (v["machine"]?.string ?? "", v["what"]?.string ?? "", v["cwd"]?.string)
        (by, tab) = (v["by"]?.string ?? "", v["tab"]?.string.flatMap(UUID.init(uuidString:)))
        (began, ended, status) = (time("began") ?? Date(), time("ended"), v["status"]?.int.map(Int32.init(truncatingIfNeeded:)))
        (stopped, left, output) = (v["stopped"]?.bool == true, v["left"]?.bool == true, v["output"]?.string ?? "")
    }
}

/// What the user is asked before a program does it, or by a program itself (§24.5), in the front
/// window. It may be answered on another device as well: then it goes.
@MainActor
final class Asks {
    static let shared = Asks()

    struct Question {
        let id: String, kind: String, by: String, from: String, machine: String, what: String, title: String, detail: String
        let red: Bool, always: Bool, options: [String]

        init?(_ v: JSONValue) {
            func of(_ k: String) -> String { v[k]?.string ?? "" }
            guard !of("id").isEmpty else { return nil }
            (id, kind, by, from, machine, what, title, detail) = (of("id"), of("kind"), of("by"), of("from"), of("machine"), of("what"), of("title"), of("detail"))
            (red, always, options) = (v["red"]?.bool == true, v["always"]?.bool == true, (v["options"]?.list ?? []).compactMap(\.string))
        }

        @MainActor var text: String {
            let who = by.isEmpty ? L("一个程序") : by
            return switch kind {
            case "type": L("\(who) 请求在标签页“\(what)”里输入")
            case "close": L("\(who) 请求关闭标签页“\(what)”")
            case "job": L("\(who) 请求在 \(machine) 上启动任务“\(what)”（断开连接后继续运行）")
            case "write": L("\(who) 请求覆盖 \(machine) 上的文件 \(what)")
            case "new": L("\(who) 请求在 \(machine) 上新建文件 \(what)")
            case "edit": L("\(who) 请求修改 \(machine) 上的文件 \(what)")
            case "ask": title
            default: L("\(who) 请求在 \(machine) 上执行命令")
            }
        }
        /// From left to right, and the number that says each.
        @MainActor var answers: [(title: String, n: Int)] {
            if kind == "ask" { return options.isEmpty ? [(L("是"), 0), (L("否"), -1)] : options.enumerated().map { ($1, $0) } + [(L("不回答"), -1)] }
            return [(L("允许"), 0)] + (always ? [(L("本次运行期间对这台机器都允许"), 1)] : []) + [(L("拒绝"), -1)]
        }
    }

    private var waiting: [Question] = []
    private var shown: (question: Question, alert: NSAlert, in: NSWindow?)?

    func show(_ list: [Question]) {
        waiting = list
        if let s = shown {
            guard !list.contains(where: { $0.id == s.question.id }) else { return }
            // Answered elsewhere, or nobody waits for it any more.
            if let w = s.in { w.endSheet(s.alert.window, returnCode: .abort) } else { NSApp.stopModal(withCode: .abort) }
            return
        }
        next()
    }

    private func next() {
        guard shown == nil, let q = waiting.first else { return }
        #if DEBUG
        if let answer = UserDefaults.standard.string(forKey: "selfTestAgentApproval") {
            appLog.info("agent approval asked: \(q.text, privacy: .public) -> \(answer, privacy: .public)")
            waiting.removeFirst()
            AgentService.shared.answer(q.id, answer == "allow" ? 0 : -1)
            return next()
        }
        #endif
        let a = NSAlert(), answers = q.answers
        a.messageText = q.text
        a.informativeText = [q.kind == "ask" && !q.by.isEmpty ? q.by : nil, q.from.isEmpty ? nil : L("来自标签页“\(q.from)”"), q.red ? L("这台机器标记为红色（生产机）。") : nil].compactMap { $0 }.joined(separator: "\n")
        if !q.detail.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            guard let text = scroll.documentView as? NSTextView else { return }
            text.string = q.detail
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.isEditable = false
            text.textContainerInset = NSSize(width: 2, height: 5)
            scroll.borderType = .bezelBorder
            // As high as its lines are once they are broken: what is asked about begins at the top.
            scroll.frame = NSRect(x: 0, y: 0, width: 460, height: 40)
            scroll.layoutSubtreeIfNeeded()
            if let l = text.layoutManager, let c = text.textContainer {
                l.ensureLayout(for: c)
                scroll.frame.size.height = min(200, max(30, l.usedRect(for: c).height + 14))
            }
            text.scrollToBeginningOfDocument(nil)
            a.accessoryView = scroll
        }
        for x in answers {
            let b = a.addButton(withTitle: x.title)
            if x.n < 0 { b.keyEquivalent = "\u{1b}" } else {
                // It comes while somebody types: not the Return that was meant for a terminal.
                b.isEnabled = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { b.isEnabled = true }
            }
        }
        let app = NSApp.delegate as? AppDelegate, w = (app?.keyWindowController ?? app?.frontWindowController)?.window
        shown = (q, a, w)
        if !NSApp.isActive { NotificationPresenter.shared.post(title: q.text, body: q.detail) }
        let said = { (r: NSApplication.ModalResponse) in
            self.shown = nil
            self.waiting.removeAll { $0.id == q.id }
            let i = r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if answers.indices.contains(i) { AgentService.shared.answer(q.id, answers[i].n) }
            self.next()
        }
        if let w {
            w.makeKeyAndOrderFront(nil)
            a.beginSheetModal(for: w, completionHandler: said)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { said(a.runModal()) } }
        }
    }

    #if DEBUG
    var shownForTests: NSWindow? { shown?.alert.window }
    var wordsForTests: String { shown.map { s in ([s.alert.messageText, s.alert.informativeText] + s.alert.buttons.map { "[\($0.title)]" }).joined(separator: " | ").replacingOccurrences(of: "\n", with: "⏎") } ?? "" }
    #endif
}

/// A remote file changed through carTerm (agent edits): the files panel refreshes and
/// highlights it when it shows that directory.
enum RemoteFileChange {
    static let notification = Notification.Name("CarTermRemoteFileChanged")
    @MainActor static func post(host: String, path: String) {
        NotificationCenter.default.post(name: notification, object: nil, userInfo: ["host": host, "path": path])
    }
}
