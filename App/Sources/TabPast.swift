import CoreServices
import Foundation
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine
import WebRemote

/// What a device shows above a tab's full-screen program (technical-design.md §21.13): of Claude
/// Code and Pi a part of what was said; of anything else in tmux, rows that have gone off its top.
@MainActor
enum TabPast {
    case said(String, maybe: Bool, Conversation.Piece?), rows(TmuxRows), nothing
    /// As the service of a machine without ssh has answered.
    case given([String: JSONValue])

    /// On this Mac, of the program with that number and those below it.
    static func here(_ pid: Int32, _ p: PastPlace) async -> TabPast {
        if let c = await conversation(pid, p) { return await said(c, p) }
        guard let t = TerminalSurface.tmuxClient(from: pid) else { return .nothing }
        let script = TmuxRows.here(client: t.pid, command: [t.executable] + TmuxClientPanes.socket(of: t.args), p)
        return TmuxRows(await TimedProcess.run("/bin/sh", ["-c", script], timeout: 3).stdout).map { .rows($0) } ?? .nothing
    }
    static func said(_ c: Conversation, _ p: PastPlace) async -> TabPast {
        .said(c.id, maybe: c.maybe, await Task.detached { c.read(before: p.before, after: p.after) }.value)
    }

    static func below(_ pid: Int32, _ p: PastPlace) -> Conversation? {
        TerminalSurface.first(from: pid) { pid in
            @MainActor func folder(_ name: String, _ own: String) -> URL {
                TerminalSurface.environment(of: pid, name).map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(own)
            }
            if let c = Conversation.of(pid, config: folder("CLAUDE_CONFIG_DIR", ".claude")) { return c }
            guard AgentPrograms.isPi(TerminalSurface.arguments(of: pid)), let place = TerminalSurface.directory(of: pid), let since = TerminalSurface.since(pid) else { return nil }
            return Conversation.ofPi(config: folder("PI_CODING_AGENT_DIR", ".pi/agent"), place: place, since: since, not: p.not)
        }
    }
    private static func conversation(_ pid: Int32, _ p: PastPlace) async -> Conversation? {
        if let c = below(pid, p) { return c }
        guard let t = TerminalSurface.tmuxClient(from: pid) else { return nil }
        let r = await TimedProcess.run(t.executable, TmuxClientPanes.processes(client: t.args), timeout: 2)
        return TmuxClientPanes.process(in: r.stdout, client: t.pid).flatMap { below($0, p) }
    }

    /// For a host, first the one, then the other. `find` calls `front <process> [<pane>]`.
    nonisolated static func script(find: String) -> String {
        SSHCommandLine.shCommand(Conversation.script + TmuxRows.script
            + "front() { said \"$1\"; s=$?; [ $s -eq \(Conversation.noneStatus) ] && [ -n \"$2\" ] || return $s; rows \"$2\"; }\n" + find)
    }
    /// nil: there is no connection, or no answer in time.
    static func there(_ status: Int32, _ output: String, timedOut: Bool) -> TabPast? {
        if status == 255 || timedOut { return nil }
        guard status == 0 else { return .nothing }
        return TmuxRows(output).map { .rows($0) } ?? Conversation.there(output).map { .said($0.id, maybe: $0.maybe, $0.piece) }
    }

    func reply(_ n: Int) -> WebReply {
        switch self {
        case .said(let id, let maybe, let p): .past(n, id, maybe: maybe, p)
        case .rows(let r): .rows(n, r)
        case .nothing: .past(n, nil, nil)
        case .given(let a): .answer("past", n, a)
        }
    }
}

/// `CarTerm --for-page`: the service asks while carTerm is closed (technical-design.md §23.8). One
/// question on the standard input, its answer on the standard output, and gone. Its status is the
/// probe's when a server that is a Mac did not know which terminal is the tab's (§7.7).
@MainActor
enum PageHelper {
    private struct Question: Decodable {
        /// As the page sent it.
        var said: String
        /// What is in front on this Mac, and the folder it is in.
        var pid: Int32?
        var directory: String?
        /// What runs a command on the tab's host over the connection it has (`WebAway.command`
        /// stands for it), and how to find the tab's shell there.
        var reach: [String]?
        var marker: String?
        var tty: String?
        /// What the service there has said is in front, on a machine without ssh (§23.13).
        var front: String?
        /// The host whose files are meant (nil: this Mac's), what reaches them, and whether they
        /// are only to be looked at (§22.11).
        var host: String?
        var sftp: [String]?
        var red: Bool?
    }

    private static var status: Int32 = 0

    static func run() async -> Int32 {
        await answer()
        return status
    }

    private static func answer() async {
        // Whatever hangs: the page asks again.
        alarm(15)
        guard let q = try? JSONDecoder().decode(Question.self, from: FileHandle.standardInput.readDataToEndOfFile()), let r = WebRequest(q.said) else { return }
        switch r {
        case .past(let n, _, let place):
            if let p = await past(q, place) { FileHandle.standardOutput.write(p.reply(n).json) }
        case .folder(let n, let id, let was, _, let path, let tag):
            let asks = id != nil && was == nil, place = id == nil ? nil : await place(q)
            var r = WebFolder(n, host: q.host)
            do { r = await (try files(q)).folder(n, asks ? place : path, place: place, orHome: asks, tag: tag) } catch {
                (r.place, r.why) = (place, (error as? WebTrouble)?.why ?? "\(error)")
            }
            FileHandle.standardOutput.write(WebReply.folder(r).json)
        case .file(let n, let a):
            var r = WebFile(n, host: q.host), picture: Data?
            do {
                let there = try await files(q)
                var path = a.path, line = a.line
                if path == nil, let at = a.at {
                    let l = WebPicture.links(at)
                    let bases = q.host != nil ? [await place(q)]
                        : await ClickedPath.localBases(q.pid.flatMap(TerminalSurface.tmuxClient(from:)), q.directory, l, at: (at.row, at.column))
                    (path, line) = await ClickedPath.find(l, home: there.files.home, from: bases, there.files.stat).map { ($0.path, $0.line) } ?? (nil, nil)
                }
                guard let path else { throw WebTrouble("missing") }
                (r, picture) = await PageFiles.shown(there, n, a, path, line)
            } catch { r.why = (error as? WebTrouble)?.why ?? "\(error)" }
            // The picture right behind it.
            FileHandle.standardOutput.write(WebReply.file(r).json + Data("\n".utf8) + (picture ?? Data()))
        case .save(let n, _, let path, let text, let tag, let crlf, let over):
            var r = WebSaved(n)
            do { r = await (try files(q)).save(n, path, text, tag: tag, crlf: crlf, over: over) } catch { r.why = (error as? WebTrouble)?.why ?? "\(error)" }
            FileHandle.standardOutput.write(WebReply.saved(r).json)
        case .draft(_, let path, let text, let tag):
            var a = PageFiles.here
            (a.host, a.red) = (q.host, q.red ?? false)
            a.draft(path, text, tag: tag)
        default: return
        }
    }

    private static func files(_ q: Question) async throws -> WebFileAnswers {
        guard let host = q.host else { return PageFiles.here }
        guard let program = q.sftp?.first, let c = try? await SFTPClient.connect(ProcessTransport(executable: program, arguments: Array(q.sftp!.dropFirst()))),
              let home = try? await c.realpath(".") else { throw WebTrouble("connect") }
        return WebFileAnswers(WebFiles(host: c, home: home), host: host, red: q.red ?? false, drafts: PageFiles.drafts)
    }

    /// Where the tab is.
    private static func place(_ q: Question) async -> String? {
        if let pid = q.pid { return await PageFiles.place(TerminalSurface.tmuxClient(from: pid), q.directory) }
        if let f = q.front { return DirectoryProbe.parse(f)?.path }
        guard let reach = q.reach, let program = reach.first, let marker = q.marker else { return nil }
        let r = await TimedProcess.run(program, reach.dropFirst().map { $0.replacingOccurrences(of: WebAway.command, with: DirectoryProbe.command(marker: marker, tty: q.tty, sampleDir: nil)) }, timeout: 8)
        if r.status == DirectoryProbe.askedStatus || q.tty != nil && r.status == DirectoryProbe.wrongTerminalStatus { status = r.status }
        return DirectoryProbe.parse(r.stdout)?.path
    }

    private static func past(_ q: Question, _ p: PastPlace) async -> TabPast? {
        if let pid = q.pid { return await TabPast.here(pid, p) }
        guard let reach = q.reach, let program = reach.first, let marker = q.marker else { return .nothing }
        let script = p.put(in: TabPast.script(find: DirectoryProbe.script(marker: marker, tty: q.tty, purpose: .front(then: "front"))))
        let r = await TimedProcess.run(program, reach.dropFirst().map { $0.replacingOccurrences(of: WebAway.command, with: script) }, timeout: 8)
        return TabPast.there(r.status, r.stdout, timedOut: r.timedOut)
    }
}
