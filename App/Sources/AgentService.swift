import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine

/// Lets programs started in carTerm's local terminals (e.g. Claude Code via `CarTerm --mcp`)
/// work on remote hosts through carTerm's connections and show results in carTerm
/// (technical-design.md §14). Their work appears as ordinary background activity.
@MainActor
final class AgentService {
    static let shared = AgentService()

    /// The first is this run's; others were earlier runs', whose programs know no other (§20).
    private var servers: [AgentSocketServer] = []
    private(set) var identities: [RunState.Agent] = []
    private static func random(_ words: Int) -> String {
        (0..<words).map { _ in String(format: "%08x", UInt32.random(in: .min ... .max)) }.joined()
    }
    /// What one program (one `CarTerm --mcp`) has seen: it says nothing about another's view
    /// (technical-design.md §14.5b).
    private final class Program {
        /// (host, real path) → the file as it last read or wrote it.
        var files: [String: Seen] = [:]
        /// What each tab was called to it: what it may call the tab when it asks to type there
        /// (§14.7).
        var tabNames: [UUID: [String]] = [:]
        /// What was in front in a tab when it last read it.
        var tabReads: [UUID: Situation] = [:]
        var used = Date()
    }
    /// `writes`: how often a file was written through here; its size and time (in seconds) miss
    /// a quick change to the same length.
    private struct Seen: Equatable { var mtime: UInt32?; var size: UInt64?; var writes: Int }
    private var programs: [String: Program] = [:]
    private var writes: [String: Int] = [:]
    /// Files being read, changed and written back: one at a time each.
    private var writing = Set<String>()
    /// Hosts approved for this run ("本次运行期间对此主机都允许").
    private var approvedHosts = Set<String>()
    /// `waiting`: the screen, when nothing had been printed for a while (a question, a prompt).
    private struct Situation { var program: String?; var fullScreen: Bool; var pane: Int?; var waiting: String? }

    /// Variables for a local terminal; empty when disabled or not running. `tab`: which
    /// terminal (a tab's UUID, or "dock") for where_am_i (§14.2).
    func environment(tab: String) -> [String: String] {
        guard !servers.isEmpty, let me = identities.first, AppContext.shared.settings.preferences.agentEnabled else { return [:] }
        return [AgentWire.socketVariable: me.socket, AgentWire.tokenVariable: me.token, AgentWire.tabVariable: tab]
    }

    /// One socket per run (`agent-r<random>.sock`), so two carTerm instances never take each
    /// other's; or that of the run whose programs were taken over. Those of versions that
    /// named them by process are removed once that is gone.
    func start() {
        guard servers.isEmpty, AppContext.shared.settings.preferences.agentEnabled else { return }
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent(".carterm")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("agent-") && name.hasSuffix(".sock") {
            let pid = Int32(name.dropFirst(6).dropLast(5)) ?? 0
            if pid > 0, kill(pid, 0) != 0 { unlink((dir as NSString).appendingPathComponent(name)) }
        }
        if identities.isEmpty { identities = KeptPrograms.shared.left?.agents ?? [] }
        if identities.isEmpty {
            let name = "agent-r\(Self.random(1)).sock"
            var path = (dir as NSString).appendingPathComponent(name)
            if path.utf8.count > 100 { path = NSTemporaryDirectory() + "carterm-" + name }
            identities = [.init(socket: path, token: Self.random(4))]
        }
        do {
            for i in identities {
                let s = AgentSocketServer(path: i.socket, token: i.token) { tool, args in
                    await AgentService.shared.call(tool, args)
                }
                try s.start()
                servers.append(s)
                appLog.info("agent socket at \(i.socket, privacy: .public)")
            }
            #if DEBUG
            // Self-tests drive `CarTerm --mcp` from a script instead of a local tab.
            if let f = UserDefaults.standard.string(forKey: "selfTestAgentEnvFile") {
                try? JSONSerialization.data(withJSONObject: environment(tab: "selftest")).write(to: URL(fileURLWithPath: f))
            }
            #endif
        } catch {
            appLog.error("agent socket: \(String(describing: error), privacy: .public)")
        }
    }

    func stop() {
        servers.forEach { $0.stop() }
        servers = []
    }

    // MARK: Dispatch

    func call(_ tool: String, _ a: JSONValue) async -> AgentWire.Reply {
        guard AppContext.shared.settings.preferences.agentEnabled else {
            return .error("The user has turned this off in carTerm's settings.")
        }
        do {
            switch tool {
            case "list_hosts": return .init(ok: true, text: await listHosts())
            case "run_command": return try await runCommand(a)
            case "read_file": return try await readFile(a)
            case "edit_file": return try await editFile(a)
            case "write_file": return try await writeFile(a)
            case "open_terminal": return try openTerminal(a)
            case "open_file": return try await openFile(a)
            case "show_in_files": return try await showInFiles(a)
            case "list_tabs": return .init(ok: true, text: await listTabs(a))
            case "read_tab": return try await readTab(a)
            case "send_to_tab": return try await sendToTab(a)
            case "where_am_i": return .init(ok: true, text: whereAmI(a["tab"]?.string))
            case "select_tab": return try selectTab(a)
            default: return .error("Unknown tool \(tool)")
            }
        } catch let e as ToolError {
            return .error(e.message)
        } catch {
            return .error(String(describing: error))
        }
    }

    struct ToolError: Error { let message: String; init(_ m: String) { message = m } }

    private func string(_ a: JSONValue, _ key: String) throws -> String {
        guard let s = a[key]?.string, !s.isEmpty else { throw ToolError("Missing argument: \(key)") }
        return s
    }

    /// The program that asks. A `--mcp` from before §14.5b does not say; then it is the one of
    /// its terminal.
    private func program(_ a: JSONValue) -> Program {
        let id = a[AgentWire.programArgument]?.string ?? a[AgentWire.ownTabArgument]?.string ?? ""
        let p = programs[id] ?? Program()
        p.used = Date()
        programs[id] = p
        // They end without a word: the longest unused makes room.
        if programs.count > 64, let old = programs.min(by: { $0.value.used < $1.value.used }) { programs[old.key] = nil }
        return p
    }

    /// A host from ~/.ssh/config or one carTerm already has a tab for; anything else is
    /// refused, so a typo does not open a failing tab in front of the user.
    private func target(_ a: JSONValue) throws -> SSHTarget {
        let alias = try string(a, "host")
        guard let t = AppContext.shared.target(for: alias) else { throw ToolError("Not a valid host: \(alias)") }
        let open = (NSApp.delegate as? AppDelegate)?.allSessions.contains { $0.target == t } ?? false
        guard open || AppContext.shared.hostAliases().contains(alias) else {
            throw ToolError("Unknown host \(alias); use list_hosts to see the hosts carTerm knows.")
        }
        return t
    }

    private var front: MainWindowController? {
        let d = NSApp.delegate as? AppDelegate
        return d?.keyWindowController ?? d?.frontWindowController
    }

    private func isProduction(_ t: SSHTarget) -> Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTestProductionHost") == t.value { return true }
        #endif
        return AppContext.shared.hostColor(t) == .red
    }

    // MARK: Connections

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
        let delegate = NSApp.delegate as? AppDelegate
        let tabs = delegate?.allSessions.filter { $0.target == t } ?? []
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
                guard let w = front else { throw ToolError("carTerm has no window open") }
                tab = w.connectInBackground(to: t)
            }
        }
        /// What ssh said there, for the agent to pass on ("Operation timed out", a refused key).
        func said() -> String {
            let lines = tab?.lastScreenLines(6) ?? []
            return lines.isEmpty ? "" : "\nIts tab in carTerm shows:\n" + lines.joined(separator: "\n")
        }
        var shown = false
        for i in 0..<900 {
            if conn.state == .ready { return }
            if moved, case .failed(let why) = conn.state {
                // ssh's last words reach the screen just after it ends; and through a jump host
                // the tab may go on to the host's next address (§5.12).
                try await Task.sleep(for: .seconds(1))
                if case .failed = conn.state { throw ToolError("Connecting to \(t.value) failed: \(why)" + said()) }
                continue
            }
            if !shown, i % 5 == 4, let tab, let last = tab.lastScreenLines(1).last, AgentFiles.waitsForInput(last) {
                shown = true
                delegate?.windowControllers.first { $0.sessionControllers.contains { $0 === tab } }?.select(tab)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ToolError("Not connected to \(t.value) (waited 90 s; the user may need to log in in its tab)" + said())
    }

    /// The host's SFTP browser once it is ready.
    private func sftp(_ t: SSHTarget) async throws -> (SFTPClient, String?) {
        try await ensureConnected(t)
        let s = AppContext.shared.registry.sftp(for: t)
        for _ in 0..<150 {
            if s.state == .ready, let c = try? s.browser() { return (c, s.home) }
            if case .unavailable(let why) = s.state { throw ToolError("SFTP is unavailable on \(t.value): \(why)") }
            if s.state == .noServer {
                throw ToolError("SFTP is unavailable on \(t.value): the server has no sftp-server (the user can install it from carTerm's file panel; run_command still works)")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ToolError("SFTP did not become ready on \(t.value)")
    }

    // MARK: Approval (§14.4)

    private func asksFirst(_ t: SSHTarget) -> Bool {
        let policy = AppContext.shared.settings.preferences.agentConfirm
        return (policy == "all" || (policy == "production" && isProduction(t))) && !approvedHosts.contains(t.value)
    }

    private func approve(_ t: SSHTarget, action: String, detail: String) async -> Bool {
        guard asksFirst(t) else { return true }
        switch await ask(L("本地程序请求在 \(t.value) 上\(action)"), info: isProduction(t) ? L("这台主机标记为红色（生产机）。") : "",
                         detail: detail, always: L("本次运行期间对此主机都允许")) {
        case .yes: return true
        case .always: approvedHosts.insert(t.value); return true
        case .no: return false
        }
    }

    private enum Answer { case yes, always, no }

    /// Asks in carTerm's window. `always`: the button that stops asking (nil: none).
    private func ask(_ message: String, info: String, detail: String, always: String?) async -> Answer {
        #if DEBUG
        if let answer = UserDefaults.standard.string(forKey: "selfTestAgentApproval") {
            appLog.info("agent approval asked: \(message, privacy: .public) -> \(answer, privacy: .public)")
            return answer == "allow" ? .yes : .no
        }
        #endif
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 10))
        text.string = String(detail.prefix(4000))
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.isEditable = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        text.autoresizingMask = [.width]
        a.accessoryView = scroll
        a.addButton(withTitle: L("允许"))
        if let always { a.addButton(withTitle: always) }
        a.addButton(withTitle: L("拒绝")).keyEquivalent = "\u{1b}"
        let resp: NSApplication.ModalResponse
        if let w = front?.window {
            w.makeKeyAndOrderFront(nil)
            resp = await withCheckedContinuation { c in a.beginSheetModal(for: w) { c.resume(returning: $0) } }
        } else {
            resp = a.runModal()
        }
        switch resp {
        case .alertFirstButtonReturn: return .yes
        case .alertSecondButtonReturn where always != nil: return .always
        default: return .no
        }
    }

    // MARK: Tools

    private func listHosts() async -> String {
        let registry = AppContext.shared.registry!
        var lines: [String] = []
        for alias in AppContext.shared.hostAliases() {
            guard let t = AppContext.shared.target(for: alias) else { continue }
            // Confirmed for a host whose tabs are closed (§5.3); a local check, milliseconds.
            let connected = registry.isReady(t) ? await registry.connection(for: t).verify() : false
            var line = "\(alias)\t\(connected ? "connected" : "not connected")"
            if connected, let s = await registry.effectiveConfig(for: t)?.summary { line += "\t\(s)" }
            if isProduction(t) { line += "\tproduction (writes need the user's approval)" }
            lines.append(line)
        }
        return lines.isEmpty ? "No hosts in ~/.ssh/config." : lines.joined(separator: "\n")
    }

    private func runCommand(_ a: JSONValue) async throws -> AgentWire.Reply {
        let t = try target(a)
        let command = try string(a, "command")
        let cwd = a["cwd"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let timeout = TimeInterval(min(AgentWire.longestWait, max(1, a["timeout_seconds"]?.int ?? 120)))
        guard await approve(t, action: L("执行命令"), detail: (cwd.map { "cd \($0)\n" } ?? "") + command) else {
            return .error("The user declined to run this command on \(t.value).")
        }
        try await ensureConnected(t)
        // A login bash, as in the user's terminal, whatever their login shell (§14.5a).
        let remote = AgentFiles.remoteCommand(command, cwd: cwd)
        let inv = SSHCommandLine.exec(t, controlPath: AppContext.shared.controlPath, command: remote)
        let started = Date()
        // The input held open: closing it is what stops the command on the host (§14.5a). A
        // task of its own: the user can stop it in carTerm (§14.8), and the program is told.
        let run = Task { await TimedProcess.run(inv.executable, inv.arguments, timeout: timeout, holdInput: true) }
        let id = BackgroundCommands.shared.begin(host: t.value, kind: .command, text: command, cwd: cwd, by: source(a)) { run.cancel() }
        let r = await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
        let secs = Date().timeIntervalSince(started)
        // The program called it off (§14.5a): stopped on the host, and nobody waits for this.
        if Task.isCancelled {
            BackgroundCommands.shared.finish(id, status: r.status, cancelled: true, detail: AgentFiles.capped(r.stdout + r.stderr, limit: 16_384))
            return .error("cancelled")
        }
        let stopped = BackgroundCommands.shared.wasStopped(id)
        var text = stopped ? "The user stopped this command in carTerm after \(String(format: "%.1f", secs)) s. Do not run it again unless they ask for it.\n"
            : r.timedOut ? "Timed out after \(Int(timeout)) s (stopped).\n" : "exit code: \(r.status) (took \(String(format: "%.1f", secs)) s)\n"
        if !r.stdout.isEmpty { text += "--- stdout ---\n" + AgentFiles.capped(r.stdout) + (r.stdout.hasSuffix("\n") ? "" : "\n") }
        if !r.stderr.isEmpty { text += "--- stderr ---\n" + AgentFiles.capped(r.stderr) }
        // ssh's own 255, or the command's: the connection says which.
        if r.status == 255, !stopped, !(await AppContext.shared.registry.connection(for: t).checkOnce()) {
            text += "(The connection to \(t.value) was lost, and the command is stopped with it. The next call connects again.)\n"
        }
        BackgroundCommands.shared.finish(id, status: r.timedOut ? -1 : r.status, timedOut: r.timedOut, cancelled: stopped,
                                         detail: AgentFiles.capped(r.stdout + (r.stderr.isEmpty ? "" : "\n" + r.stderr), limit: 16_384))
        return .init(ok: !r.timedOut && !stopped, text: text)
    }

    private func key(_ t: SSHTarget, _ path: String) -> String { t.value + "\u{0}" + path }

    /// Absolute and symlink-resolved; a file that does not exist yet keeps its own name in its
    /// resolved parent.
    private func resolve(_ c: SFTPClient, _ path: String, home: String?) async throws -> String {
        let abs = AgentFiles.absolute(path, home: home)
        if let r = try? await c.realpath(abs) { return r }
        let parent = (abs as NSString).deletingLastPathComponent
        guard let p = try? await c.realpath(parent) else { throw ToolError("No such directory: \(parent)") }
        return (p as NSString).appendingPathComponent((abs as NSString).lastPathComponent)
    }

    private func readFile(_ a: JSONValue) async throws -> AgentWire.Reply {
        let t = try target(a)
        let (c, home) = try await sftp(t)
        let path = try await resolve(c, try string(a, "path"), home: home)
        guard let attrs = try? await c.stat(path) else { throw ToolError("No such file: \(path)") }
        if attrs.isDirectory { throw ToolError("\(path) is a directory; use run_command with ls") }
        let now = seen(attrs, key(t, path))      // before reading: a write meanwhile shows
        guard let data = try await c.readFile(path) else { throw ToolError("No such file: \(path)") }
        guard let text = AgentFiles.text(data) else { throw ToolError("\(path) is not UTF-8 text (\(data.count) bytes)") }
        program(a).files[key(t, path)] = now
        return .init(ok: true, text: AgentFiles.numbered(text, offset: a["offset"]?.int ?? 1, limit: a["limit"]?.int ?? 2000))
    }

    private func seen(_ attrs: SFTPAttributes?, _ key: String) -> Seen { Seen(mtime: attrs?.mtime, size: attrs?.size, writes: writes[key] ?? 0) }

    /// The file must be one this program read (or wrote) and unchanged since, by anyone.
    private func checkUnchanged(_ c: SFTPClient, _ p: Program, _ key: String, _ path: String) async throws {
        guard let k = p.files[key] else { throw ToolError("Read \(path) with read_file first.") }
        let now = try? await c.stat(path)
        guard seen(now, key) == k else { throw ToolError("\(path) changed since you read it; read it again before overwriting it.") }
    }

    /// `body` with nobody else here changing the file meanwhile.
    private func alone<T>(_ key: String, _ body: () async throws -> T) async throws -> T {
        while writing.contains(key) { try await Task.sleep(for: .milliseconds(10)) }
        writing.insert(key)
        defer { writing.remove(key) }
        return try await body()
    }

    /// Writes the file, for `p` to know as it now is when it knew what it replaced.
    private func write(_ c: SFTPClient, _ t: SSHTarget, _ path: String, _ data: Data, kind: BackgroundCommands.Kind, detail: String, by p: Program, from: BackgroundCommands.Source?,
                       knew: Bool) async throws {
        let key = key(t, path), id = BackgroundCommands.shared.begin(host: t.value, kind: kind, text: path, by: from)
        do { try await c.writeFileAtomically(path, data: data) } catch {
            BackgroundCommands.shared.finish(id, status: 1, detail: "\(error)")
            throw ToolError("Cannot write \(path): \(error)")
        }
        writes[key, default: 0] += 1
        if knew { p.files[key] = seen(try? await c.stat(path), key) }
        BackgroundCommands.shared.finish(id, status: 0, detail: detail)
        RemoteFileChange.post(host: t.value, path: path)
    }

    private func editFile(_ a: JSONValue) async throws -> AgentWire.Reply {
        let t = try target(a)
        let (c, home) = try await sftp(t)
        let path = try await resolve(c, try string(a, "path"), home: home)
        let old = try string(a, "old_string"), new = a["new_string"]?.string ?? "", all = a["replace_all"]?.bool ?? false
        let p = program(a), key = key(t, path)
        /// The file with the change made, and whether this program knows the rest of it.
        func edited() async throws -> (text: String, places: Int, knew: Bool) {
            let now = try? await c.stat(path)
            guard let data = try await c.readFile(path) else { throw ToolError("No such file: \(path)") }
            guard let text = AgentFiles.text(data) else { throw ToolError("\(path) is not UTF-8 text (\(data.count) bytes)") }
            switch AgentFiles.applyEdit(text, old: old, new: new, replaceAll: all) {
            case .success(let r): return (r.0, r.1, p.files[key] == seen(now, key))
            case .failure(let e): throw ToolError(e.description)
            }
        }
        let snippet = AgentFiles.snippet(old: old, new: new)
        if asksFirst(t) {
            _ = try await edited()      // nobody is asked about a change that cannot be made
            guard await approve(t, action: L("修改文件 \(path)"), detail: snippet) else {
                return .error("The user declined this change to \(path).")
            }
        }
        return try await alone(key) {
            let e = try await edited()
            try await write(c, t, path, Data(e.text.utf8), kind: .edit, detail: snippet, by: p, from: source(a), knew: e.knew)
            return .init(ok: true, text: "Edited \(path) (\(e.places) replacement\(e.places == 1 ? "" : "s")).")
        }
    }

    private func writeFile(_ a: JSONValue) async throws -> AgentWire.Reply {
        let t = try target(a)
        let (c, home) = try await sftp(t)
        let path = try await resolve(c, try string(a, "path"), home: home)
        guard let content = a["content"]?.string else { throw ToolError("Missing argument: content") }
        let p = program(a), key = key(t, path)
        /// Whether a file is there, which must then be as this program last saw it.
        func exists() async throws -> Bool {
            guard (try? await c.stat(path)) != nil else { return false }
            try await checkUnchanged(c, p, key, path)
            return true
        }
        if asksFirst(t) {
            let there = try await exists()
            guard await approve(t, action: there ? L("覆盖文件 \(path)") : L("新建文件 \(path)"), detail: AgentFiles.capped(content, limit: 2000)) else {
                return .error("The user declined writing \(path).")
            }
        }
        return try await alone(key) {
            let there = try await exists(), size = content.utf8.count
            try await write(c, t, path, Data(content.utf8), kind: .write, detail: "\(size) bytes", by: p, from: source(a), knew: true)
            return .init(ok: true, text: "\(there ? "Overwrote" : "Created") \(path) (\(size) bytes).")
        }
    }

    private func openTerminal(_ a: JSONValue) throws -> AgentWire.Reply {
        guard let w = front else { throw ToolError("carTerm has no window open") }
        let host = try string(a, "host")
        let command = a["command"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let title = a["title"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        if host == "local" {
            // Then the user's own shell stays, so the output does not vanish with the command.
            let cmd = command.map { "/bin/sh -c " + SSHCommandLine.shellQuote($0 + #"; exec "${SHELL:-/bin/zsh}" -l"#) }
            w.openTab(nil, command: cmd, title: title)
            return .init(ok: true, text: "Opened a local terminal tab\(command.map { " running \($0)" } ?? "").")
        }
        let t = try target(a)
        // Through /bin/sh: the host's login shell may be fish or csh (§5.1).
        w.openTab(t, command: command.map { SSHCommandLine.shCommand($0 + #"; exec "${SHELL:-/bin/sh}" -l"#) }, title: title)
        return .init(ok: true, text: "Opened a terminal tab on \(t.value)\(command.map { " running \($0)" } ?? "").")
    }

    private func openFile(_ a: JSONValue) async throws -> AgentWire.Reply {
        guard let w = front else { throw ToolError("carTerm has no window open") }
        let host = try string(a, "host")
        let readOnly = a["read_only"]?.bool ?? true
        let raw = try string(a, "path")
        let title = (readOnly ? "" : "✎ ") + (raw as NSString).lastPathComponent
        if host == "local" {
            let path = AgentFiles.absolute(raw, home: NSHomeDirectory())
            let cmd = readOnly ? RemoteEditor.localPagerCommand(for: path) : RemoteEditor.localCommand(for: path)
            w.openTab(nil, command: cmd, title: title, editing: path, readOnly: readOnly)
            return .init(ok: true, text: "Opened \(path) in a local tab.")
        }
        let t = try target(a)
        let (c, home) = try await sftp(t)
        let path = try await resolve(c, raw, home: home)
        let cmd = RemoteEditor.command(for: path, conveniences: AppContext.shared.settings.preferences.editorConveniences, readOnly: readOnly)
        w.openTab(t, command: cmd, title: title, editing: path, readOnly: readOnly)
        return .init(ok: true, text: "Opened \(path) on \(t.value) in a new tab\(readOnly ? " (read-only)" : "").")
    }

    private func showInFiles(_ a: JSONValue) async throws -> AgentWire.Reply {
        guard let w = front else { throw ToolError("carTerm has no window open") }
        let t = try target(a)
        let (c, home) = try await sftp(t)
        let path = try await resolve(c, try string(a, "path"), home: home)
        let isDir = (try? await c.stat(path))?.isDirectory ?? false
        await w.reveal(t, path: path, isDirectory: isDir)
        return .init(ok: true, text: "Showing \(path) in carTerm's file panel.")
    }

    private func listTabs(_ a: JSONValue) async -> String {
        let own = a[AgentWire.ownTabArgument]?.string, p = program(a)
        guard let d = NSApp.delegate as? AppDelegate else { return "" }
        let rows = d.windowControllers.enumerated().flatMap { wi, w in w.sessionControllers.map { (wi, w, $0) } }
        guard !rows.isEmpty else { return "No tabs open." }
        // Side by side: each remote one asks its host.
        let asked = rows.map { r in
            Task {
                let p = await r.2.foregroundProgram()
                return (self.running(r.2, p), r.2.currentDirectory ?? p?.directory ?? "", await self.isReadOnly(r.2, p))
            }
        }
        var out = ["id\twindow\tname\trunning\tdirectory\tlast output\tnotes"]
        for (i, (wi, w, s)) in rows.enumerated() {
            let (running, directory, readOnly) = await asked[i].value
            var notes: [String] = []
            if w.activeSession === s { notes.append("active") }
            if own?.lowercased() == s.id.uuidString.lowercased() { notes.append("the tab you run in") }
            if s.needsAttention { notes.append("has a notification the user has not seen") }
            if readOnly { notes.append("production: read-only for you") }
            out.append([shortID(s), "\(wi + 1)", name(s, to: p), running, directory, lastOutput(s), notes.joined(separator: ", ")].joined(separator: "\t"))
        }
        return out.joined(separator: "\n")
    }

    // MARK: Reading and typing in tabs (§14.7)

    /// The terminal the asking program runs in, for the list of background work (§14.8).
    private func source(_ a: JSONValue) -> BackgroundCommands.Source? {
        guard let own = a[AgentWire.ownTabArgument]?.string else { return nil }
        if own == "dock" { return .init(tab: nil, name: L("本地 Shell")) }
        guard let s = allTabs.first(where: { $0.id.uuidString.lowercased() == own.lowercased() }) else { return nil }
        return .init(tab: s.id, name: s.plainTitle)
    }

    private func shortID(_ s: SessionViewController) -> String { String(s.id.uuidString.prefix(8)) }

    private var allTabs: [SessionViewController] {
        ((NSApp.delegate as? AppDelegate)?.windowControllers ?? []).flatMap(\.sessionControllers)
    }

    /// What the tab is called to `p`, remembered as one of its names. Tabs that would share one
    /// are numbered.
    private func name(_ s: SessionViewController, to p: Program) -> String {
        func plain(_ s: SessionViewController) -> String {
            var title = s.tabTitle
            if title == s.displayName, let p = s.currentDirectory { title = s.isLocal ? (p as NSString).abbreviatingWithTildeInPath : p }
            return AgentTabs.name(host: s.tmuxLabel.map { "\(s.displayName) \($0)" } ?? s.displayName, title: title)
        }
        var n = plain(s)
        let same = allTabs.filter { plain($0) == n }
        if same.count > 1, let i = same.firstIndex(where: { $0 === s }) { n += " #\(i + 1)" }
        if p.tabNames[s.id]?.contains(n) != true { p.tabNames[s.id] = (p.tabNames[s.id] ?? []).suffix(19) + [n] }
        return n
    }

    private func silence(_ s: SessionViewController) -> TimeInterval? {
        (s.tmuxActive ?? s).lastOutput.map { Date().timeIntervalSince($0) }
    }

    private func lastOutput(_ s: SessionViewController) -> String { silence(s).map { AgentTabs.span($0) + " ago" } ?? "none" }

    private func running(_ s: SessionViewController, _ p: SessionViewController.Program?) -> String {
        guard s.isRunning else { return "ended" }
        guard let p else { return s.isConnected == true ? "unknown" : "not connected" }
        if p.atPrompt { return "shell at its prompt (\(p.name))" }
        let line = String((p.args.isEmpty ? p.name : p.args.joined(separator: " ")).map { $0.isNewline || $0 == "\t" ? " " : $0 })
        return line.count > 120 ? line.prefix(119) + "…" : line
    }

    private func tab(_ a: JSONValue) throws -> SessionViewController {
        let id = try string(a, "id").lowercased()
        let found = allTabs.filter { id.count >= 4 && $0.id.uuidString.lowercased().hasPrefix(id) }
        guard found.count == 1, let s = found.first else { throw ToolError("No tab with id \(id); use list_tabs.") }
        return s
    }

    /// The tab of a host the user tagged red (§14.4), or one with `ssh` to such a host in front.
    private func isReadOnly(_ s: SessionViewController, _ p: SessionViewController.Program?) async -> Bool {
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

    private func screen(_ s: SessionViewController) -> String { AgentTabs.tail(s.liveSurface?.text(history: false) ?? "", lines: 1000) }

    private static let waitLimit = Double(AgentWire.longestWait)
    /// Nothing printed for this long: the tab waits for something.
    private static let quiet = 3.0

    /// Waits as the call asks (wait_seconds, wait_for); what ended the wait, or nil for none.
    /// `since`: quiet counts from then at the earliest (just after typing).
    private func settle(_ s: SessionViewController, _ a: JSONValue, seconds: Int, since: Date = .distantPast) async throws -> String? {
        let limit = min(Self.waitLimit, Double(max(0, a["wait_seconds"]?.int ?? seconds)))
        guard limit > 0 else { return nil }
        let forPrompt = a["wait_for"]?.string == "prompt"
        let began = Date()
        var asked = began, misses = 0
        while true {
            guard s.isRunning else { return "the session ended" }
            if forPrompt {
                // A local tab's is in the process table; a remote one's costs a question, asked
                // less often the longer it takes.
                if Date().timeIntervalSince(asked) >= (s.isLocal ? 0.5 : min(15, max(2, Date().timeIntervalSince(began) / 60))) {
                    let p = await s.foregroundProgram()
                    asked = Date()
                    if p?.atPrompt == true { return "the shell prompt is back" }
                    misses = p == nil ? misses + 1 : 0
                    if misses == 3 { return "ended: carTerm cannot tell what runs in this tab; use wait_for quiet" }
                }
            } else if Date().timeIntervalSince(max(since, (s.tmuxActive ?? s).lastOutput ?? .distantPast)) >= Self.quiet {
                return "no output for 3 s"
            }
            if Date().timeIntervalSince(began) >= limit {
                return "waited \(Int(limit)) s"
            }
            try await Task.sleep(for: .milliseconds(Date().timeIntervalSince(began) > 60 ? 1000 : 200))
        }
    }

    /// The tab's state and text, as it is now, which is then what `who` has read.
    private func report(_ s: SessionViewController, to who: Program, lines: Int, waited: String?) async -> String {
        let p = await s.foregroundProgram(), readOnly = await isReadOnly(s, p)
        let text = s.recentText(lines: lines)
        who.tabReads[s.id] = Situation(program: p?.name, fullScreen: s.liveSurface?.isAlternateScreen ?? false, pane: s.tmuxActive?.tmuxPaneOf?.pane,
                                       waiting: silence(s) ?? .infinity >= Self.quiet ? screen(s) : nil)
        var head = ["\(shortID(s))\t\(name(s, to: who))", "running: \(running(s, p))", "last output: \(lastOutput(s))"]
        if let d = s.currentDirectory ?? p?.directory { head.append("directory: \(d)") }
        if s.tmuxPanes.count > 1 { head.append("the active one of the tmux window's \(s.tmuxPanes.count) panes") }
        if readOnly { head.append("production host: read-only for you") }
        if let waited { head.append("wait: \(waited)") }
        return head.joined(separator: "\n") + "\n--- what it shows ---\n" + (text.isEmpty ? "(nothing)" : text)
    }

    private func readTab(_ a: JSONValue) async throws -> AgentWire.Reply {
        let s = try tab(a)
        let waited = try await settle(s, a, seconds: 0)
        return .init(ok: true, text: await report(s, to: program(a), lines: min(2000, max(1, a["lines"]?.int ?? 100)), waited: waited))
    }

    /// Refuses (by throwing) to type in `s`.
    private func checkMayType(_ s: SessionViewController, _ a: JSONValue) async throws {
        if a[AgentWire.ownTabArgument]?.string?.lowercased() == s.id.uuidString.lowercased() { throw ToolError("That is the tab you run in.") }
        guard s.isRunning, let surface = s.liveSurface, s.tmuxWindow?.controller.state != .lost else {
            throw ToolError("This tab's session has ended; the user can reconnect it.")
        }
        // Not where a login may be asking for a password.
        if !s.isLocal, !s.isTmux, s.isConnected != true { throw ToolError("This tab is not connected yet.") }
        if surface.port.isTakenOver { throw ToolError("A file transfer is running in this tab.") }
        let p = await s.foregroundProgram()
        if await isReadOnly(s, p) { throw ToolError("This tab is on a host the user tagged red (production): you may read it, not type in it.") }
        guard let was = program(a).tabReads[s.id] else { throw ToolError("Read this tab with read_tab first.") }
        guard p?.name == was.program, surface.isAlternateScreen == was.fullScreen, s.tmuxActive?.tmuxPaneOf?.pane == was.pane else {
            throw ToolError("Another program has come to the front in this tab since you read it (\(was.program ?? "unknown") → \(p?.name ?? "unknown")); read it again.")
        }
        // It waited for an answer then: what is typed must not answer something else.
        if let waiting = was.waiting, waiting != screen(s) { throw ToolError("This tab shows something else than when you read it; read it again.") }
    }

    private func sendToTab(_ a: JSONValue) async throws -> AgentWire.Reply {
        let s = try tab(a)
        let called = try string(a, "tab_name")
        guard program(a).tabNames[s.id]?.contains(called) == true else {
            throw ToolError("tab_name is not the name of tab \(shortID(s)); give it exactly as list_tabs does.")
        }
        let text = a["text"]?.string ?? ""
        if let why = AgentTabs.problem(text: text) { throw ToolError("Not typed: \(why).") }
        var names: [String] = []
        if case .array(let list)? = a["keys"] { names = list.map { $0.string ?? "" } }
        let keys = try names.map { n in
            guard let k = TerminalKey(n) else { throw ToolError("Unknown key \"\(n)\".") }
            return k
        }
        guard !text.isEmpty || !keys.isEmpty else { throw ToolError("Nothing to type: give text, keys or both.") }
        guard keys.count <= 50 else { throw ToolError("At most 50 keys.") }
        try await checkMayType(s, a)
        // Claude Code has asked the user already, on every call (§14.7); others are asked about here.
        if !AgentTabs.asksUser(client: a[AgentWire.clientArgument]?.string) {
            let detail = ([text] + names.map { "[\($0)]" }).filter { !$0.isEmpty }.joined(separator: "\n")
            guard await ask(L("本地程序请求在标签“\(called)”里打字"), info: "", detail: detail, always: nil) == .yes else {
                return .error("The user declined to type this.")
            }
            try Task.checkCancellation()
            try await checkMayType(s, a)
        }
        guard let surface = s.liveSurface else { throw ToolError("This tab's session has ended.") }
        appLog.info("typing in a tab for a local program: \(called, privacy: .public)")
        if !text.isEmpty { surface.typeText(text) }
        for (i, k) in keys.enumerated() {
            // A program that gets the text and Return at once may take both for a paste.
            try? await Task.sleep(for: .milliseconds(i == 0 ? (text.isEmpty ? 0 : 200) : 40))
            surface.press(k)
        }
        let waited = try await settle(s, a, seconds: 2, since: Date())
        return .init(ok: true, text: "Typed.\n" + (await report(s, to: program(a), lines: 60, waited: waited)))
    }

    /// The terminal the asking program runs in, by its CARTERM_TAB_ID (§14.2).
    private func whereAmI(_ tab: String?) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        var lines = ["Inside carTerm \(version) (process \(getpid()), \(Bundle.main.bundlePath))."]
        guard let d = NSApp.delegate as? AppDelegate else { return lines.joined(separator: "\n") }
        // The frontmost carTerm window (key/main are nil while carTerm is not the active app).
        let front = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? MainWindowController }.first
        func describe(_ s: SessionViewController) -> String {
            "tab \"\(s.tabTitle)\" (id \(s.id.uuidString.prefix(8)), \(s.isLocal ? "a terminal on this Mac" : "host \(s.displayName)"))"
        }
        if tab == "dock" {
            lines.append("You run in the bottom panel's local shell (\(L("本地 Shell"))), a terminal on this Mac.")
        } else if let tab, let (wi, w, s) = d.windowControllers.enumerated().lazy.compactMap({ wi, w in
            w.sessionControllers.first { $0.id.uuidString.lowercased() == tab.lowercased() }.map { (wi, w, $0) }
        }).first {
            let active = w.activeSession === s
            lines.append("You run in \(describe(s)), window \(wi + 1)\(active ? ", the window's active tab" : ", not the active tab").")
            if let p = s.currentDirectory { lines.append("That terminal's current directory: \(p)") }
        } else if let tab {
            lines.append("You were started from a carTerm terminal (id \(tab.prefix(8))) that is no longer open; carTerm's tools still work.")
        } else {
            lines.append("You were started from a carTerm terminal, but it does not say which one (an older carTerm, or the variable was removed).")
        }
        if let f = front, let s = f.activeSession {
            let wi = (d.windowControllers.firstIndex { $0 === f } ?? 0) + 1
            lines.append("The user is looking at \(describe(s)) in window \(wi)\(NSApp.isActive ? "" : " (carTerm is not the frontmost app right now)").")
        }
        lines.append("carTerm's tools work from here. Shell commands you run yourself execute on this Mac; for remote hosts use run_command.")
        return lines.joined(separator: "\n")
    }

    private func selectTab(_ a: JSONValue) throws -> AgentWire.Reply {
        let s = try tab(a)
        (NSApp.delegate as? AppDelegate)?.windowControllers.first { $0.sessionControllers.contains { $0 === s } }?.select(s)
        return .init(ok: true, text: "Selected \(s.tabTitle).")
    }
}

/// A remote file changed through carTerm (agent edits): the files panel refreshes and
/// highlights it when it shows that directory.
enum RemoteFileChange {
    static let notification = Notification.Name("CarTermRemoteFileChanged")
    @MainActor static func post(host: String, path: String) {
        NotificationCenter.default.post(name: notification, object: nil, userInfo: ["host": host, "path": path])
    }
}
