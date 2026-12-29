import CoreServices
import Foundation
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine
import WebRemote

/// What a device shows above a tab's full-screen program (technical-design.md §21.13): of Claude
/// Code a part of what was said; of anything else in tmux, rows that have gone off its top.
@MainActor
enum TabPast {
    case said(String, Conversation.Piece?), rows(TmuxRows), nothing

    /// What the page has and wants, as `WebRequest.past` has it.
    struct Place { var before, after, seen, have: Int? }

    /// On this Mac, of the program with that number and those below it.
    static func here(_ pid: Int32, _ p: Place) async -> TabPast {
        if let c = await conversation(pid) { return await said(c, p) }
        guard let t = TerminalSurface.tmuxClient(from: pid) else { return .nothing }
        let script = TmuxRows.here(client: t.pid, command: [t.executable] + TmuxClientPanes.socket(of: t.args), seen: p.seen, have: p.have)
        return TmuxRows(await TimedProcess.run("/bin/sh", ["-c", script], timeout: 3).stdout).map { .rows($0) } ?? .nothing
    }
    static func said(_ c: Conversation, _ p: Place) async -> TabPast {
        .said(c.id, await Task.detached { c.read(before: p.before, after: p.after) }.value)
    }

    static func below(_ pid: Int32) -> Conversation? {
        TerminalSurface.first(from: pid) { pid in
            let own = TerminalSurface.environment(of: pid, "CLAUDE_CONFIG_DIR").map { URL(fileURLWithPath: $0) }
            return Conversation.of(pid, config: own ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude"))
        }
    }
    private static func conversation(_ pid: Int32) async -> Conversation? {
        if let c = below(pid) { return c }
        guard let t = TerminalSurface.tmuxClient(from: pid) else { return nil }
        let r = await TimedProcess.run(t.executable, TmuxClientPanes.processes(client: t.args), timeout: 2)
        return TmuxClientPanes.process(in: r.stdout, client: t.pid).flatMap(below)
    }

    /// For a host, first the one, then the other. `find` calls `front <process> [<pane>]`.
    static func script(_ p: Place, find: String) -> String {
        SSHCommandLine.shCommand(Conversation.script(before: p.before, after: p.after) + TmuxRows.script(seen: p.seen, have: p.have)
            + "front() { said \"$1\"; s=$?; [ $s -eq \(Conversation.noneStatus) ] && [ -n \"$2\" ] || return $s; rows \"$2\"; }\n" + find)
    }
    /// nil: there is no connection, or no answer in time.
    static func there(_ status: Int32, _ output: String, timedOut: Bool) -> TabPast? {
        if status == 255 || timedOut { return nil }
        guard status == 0 else { return .nothing }
        return TmuxRows(output).map { .rows($0) } ?? Conversation.there(output).map { .said($0.id, $0.piece) }
    }

    func reply(_ n: Int) -> WebReply {
        switch self {
        case .said(let id, let p): .past(n, id, p)
        case .rows(let r): .rows(n, r)
        case .nothing: .past(n, nil, nil)
        }
    }
}

/// `CarTerm --for-page`: the service asks while carTerm is closed (technical-design.md §23.8). One
/// question on the standard input, its answer on the standard output, and gone.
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
        /// The host whose files are meant (nil: this Mac's), what reaches them, and whether they
        /// are only to be looked at (§22.11).
        var host: String?
        var sftp: [String]?
        var red: Bool?
    }

    static func run() async {
        // Whatever hangs: the page asks again.
        alarm(15)
        guard let q = try? JSONDecoder().decode(Question.self, from: FileHandle.standardInput.readDataToEndOfFile()), let r = WebRequest(q.said) else { return }
        switch r {
        case .past(let n, _, let before, let after, let seen, let have):
            if let p = await past(q, .init(before: before, after: after, seen: seen, have: have)) { FileHandle.standardOutput.write(p.reply(n).json) }
        case .picture(_, _, let at):
            guard let pid = q.pid else { return }
            let l = WebPicture.links(at), files = LocalBackend()
            let bases = await ClickedPath.localBases(TerminalSurface.tmuxClient(from: pid), q.directory, l, at: (at.row, at.column))
            if let p = await ClickedPath.find(l, in: files, from: bases), !p.isDirectory, let d = await WebPicture.read(p.path, files) { FileHandle.standardOutput.write(d) }
        case .folder(let n, let id, let was, _, let path, let tag):
            let place = id == nil ? nil : await place(q, asking: was == nil), moved = id != nil && (was == nil || place != nil && place != was)
            var r = WebFolder(n, host: q.host)
            do {
                let a = try await files(q)
                r = await a.folder(n, moved ? place : path, place: place, tag: moved ? nil : tag)
                if moved, r.why == "missing" { r = await a.folder(n, nil, place: place, tag: nil) }
            } catch { r.why = (error as? WebTrouble)?.why ?? "\(error)" }
            FileHandle.standardOutput.write(WebReply.folder(r).json)
        case .file(let n, let a):
            var r = WebFile(n, host: q.host), picture: Data?
            do {
                let there = try await files(q)
                var path = a.path, line = a.line
                if path == nil, let at = a.at {
                    let l = WebPicture.links(at)
                    let bases = q.host != nil ? [await place(q, asking: true)]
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
    private static func place(_ q: Question, asking: Bool) async -> String? {
        if let pid = q.pid { return await PageFiles.place(TerminalSurface.tmuxClient(from: pid), q.directory) }
        guard asking, let reach = q.reach, let program = reach.first, let marker = q.marker else { return nil }
        let r = await TimedProcess.run(program, reach.dropFirst().map { $0.replacingOccurrences(of: WebAway.command, with: DirectoryProbe.command(marker: marker, tty: nil, sampleDir: nil)) }, timeout: 8)
        return DirectoryProbe.parse(r.stdout)?.path
    }

    private static func past(_ q: Question, _ p: TabPast.Place) async -> TabPast? {
        if let pid = q.pid { return await TabPast.here(pid, p) }
        guard let reach = q.reach, let program = reach.first, let marker = q.marker else { return .nothing }
        let script = TabPast.script(p, find: DirectoryProbe.script(marker: marker, tty: nil, purpose: .front(then: "front")))
        let r = await TimedProcess.run(program, reach.dropFirst().map { $0.replacingOccurrences(of: WebAway.command, with: script) }, timeout: 8)
        return TabPast.there(r.status, r.stdout, timedOut: r.timedOut)
    }
}
