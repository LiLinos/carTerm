import CoreGraphics
import Foundation
import ImageIO
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine
import WebRemote

/// What a device's page asks about files (technical-design.md §22.11): answered by carTerm, or by
/// `CarTerm --for-page` while it is closed (`PageHelper`).
@MainActor
enum PageFiles {
    static let drafts: WebDrafts = {
        #if DEBUG
        let name = "drafts-debug"
        #else
        let name = "drafts"
        #endif
        return WebDrafts(URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".carterm/" + name))
    }()

    /// The files of a host over the connection it has; nil: of this Mac.
    static func of(_ t: SSHTarget?) async throws -> WebFileAnswers {
        guard let t else { return here }
        let ctx = AppContext.shared, s = ctx.registry.sftp(for: t)
        if s.state != .ready {
            guard await ctx.registry.connection(for: t).verify() else { throw WebTrouble("connect") }
            s.connect()
            for _ in 0..<80 where s.state == .connecting { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard let c = try? s.browser() else {
            switch s.state {
            case .noServer: throw WebTrouble(L("这台服务器没有 SFTP，可以在 Mac 上的文件面板里安装"))
            case .unavailable(let why): throw WebTrouble(why)
            default: throw WebTrouble("connect")
            }
        }
        return WebFileAnswers(WebFiles(host: c, home: s.home ?? "/"), host: t.value, red: AgentService.shared.isProduction(t), drafts: drafts)
    }
    /// nil: this Mac. One that is not known any more is not taken for it.
    private static func target(_ host: String?) throws -> SSHTarget? {
        guard let host else { return nil }
        guard let t = AppContext.shared.target(for: host) else { throw WebTrouble("connect") }
        return t
    }
    static var here: WebFileAnswers { WebFileAnswers(WebFiles(home: DemoMode.home ?? NSHomeDirectory()), host: nil, red: false, drafts: drafts) }

    /// Where a tab of this Mac is with that in front: in tmux, where its active pane is.
    static func place(_ client: TerminalSurface.TmuxClient?, _ directory: String?) async -> String? {
        guard let c = client else { return directory }
        let r = await TimedProcess.run(c.executable, TmuxClientPanes.arguments(client: c.args), timeout: 2)
        return TmuxClientPanes.directory(in: r.stdout, client: c.pid, row: -1, column: -1) ?? directory
    }

    // MARK: In carTerm

    /// `was` nil: where the tab is; else `path`, and only told where the tab is.
    static func folder(_ n: Int, tab: SessionViewController?, was: String?, host: String?, path: String?, tag: String?) async -> WebFolder {
        let asks = tab != nil && was == nil, place = await tab?.placeNow(first: asks)
        do { return await (try of(asks ? tab?.target : target(host))).folder(n, asks ? place : path, place: place, orHome: asks, tag: tag) } catch {
            var r = WebFolder(n, host: asks ? tab?.target?.value : host)
            (r.place, r.why) = (place, (error as? WebTrouble)?.why ?? "\(error)")
            return r
        }
    }

    static func file(_ n: Int, _ a: WebFileAsked, tab: SessionViewController?) async -> (WebFile, Data?) {
        var t: SSHTarget?, path = a.path, line = a.line
        do {
            t = try target(a.host)
            if path == nil, let tab, let at = a.at {
                t = tab.target
                if t != nil, tab.isConnected != true { throw WebTrouble("connect") }
                let found = await tab.locate(WebPicture.links(at), at: (at.row, at.column))?.0
                (path, line) = (found?.path, found?.line)
            }
            guard let path else { throw WebTrouble("missing") }
            return await shown(try await of(t), n, a, path, line)
        } catch {
            var r = WebFile(n, host: t?.value ?? a.host)
            (r.path, r.why) = (path ?? "", (error as? WebTrouble)?.why ?? "\(error)")
            return (r, nil)
        }
    }

    static func save(_ n: Int, host: String?, _ path: String, _ text: String, tag: String, crlf: Bool, over: Bool, by device: String) async -> WebSaved {
        do {
            let t = try target(host), r = await (try of(t)).save(n, path, text, tag: tag, crlf: crlf, over: over)
            if let t, r.ok || r.why != nil {
                let list = BackgroundCommands.shared, id = list.begin(host: t.value, kind: .write, text: path, by: .init(name: device))
                list.finish(id, status: r.ok ? 0 : 1, detail: r.ok ? "\(text.utf8.count) bytes" : r.why ?? "")
                if r.ok { RemoteFileChange.post(host: t.value, path: path) }
            }
            return r
        } catch {
            var r = WebSaved(n)
            r.why = (error as? WebTrouble)?.why ?? "\(error)"
            return r
        }
    }

    /// Also of a host that is not connected any more.
    static func draft(host: String?, _ path: String, _ text: String?, tag: String) {
        if let t = try? target(host), AgentService.shared.isProduction(t) { return }
        var a = here
        a.host = host
        a.draft(path, text, tag: tag)
    }

    // MARK: Git (§22.12)

    static func git(_ a: WebGitAsked, host: String?) async -> WebSaid {
        guard let changes = a.changes else { return .init(0, why: "none") }
        let command = GitWatcher.tabEnvironment + GitPage.command(a.do, in: a.path, a.args)
        return await said(host, changes: changes, there: { SSHCommandLine.exec($0, controlPath: AppContext.shared.controlPath, command: command) }, here: GitWatcher.testEnvironment + ["/bin/sh"] + GitPage.arguments(a.do, in: a.path, a.args))
    }
    /// What a script of ours says, on that host or on this Mac (what `env` is given).
    private static func said(_ host: String?, changes: Bool, there: (SSHTarget) -> Invocation, here: [String]) async -> WebSaid {
        let t: SSHTarget?
        do { t = try target(host) } catch { return .init(0, why: "connect") }
        if let t {
            let ctx = AppContext.shared
            guard !changes || !AgentService.shared.isProduction(t) else { return .init(0, why: "red") }
            guard await ctx.registry.connection(for: t).verify() else { return .init(0, why: "connect") }
            let r = await ProcessSSHRunner().run(there(t))
            return r.status == 255 ? .init(0, why: "connect") : .init(0, status: Int(r.status), out: r.stdout)
        }
        let r = await TimedProcess.run("/usr/bin/env", here, timeout: changes ? 70 : 20)
        return r.timedOut ? .init(0, why: "none") : .init(0, status: Int(r.status), out: r.stdout)
    }

    // MARK: Ports (§22.12)

    static func ports(host: String?) async -> WebSaid {
        var r = await said(host, changes: false, there: { RemoteListeners.invocation(on: $0, controlPath: AppContext.shared.controlPath) }, here: ["/bin/sh", "-c", RemoteListeners.script])
        r.t = "ports"
        return r
    }
    /// How ssh is told to lead to a program there; nothing, when that is this Mac.
    static func lead(host: String?) async -> Result<[String], WebTrouble> {
        guard let t = try? target(host) else { return host == nil ? .success([]) : .failure(.init("connect")) }
        let ctx = AppContext.shared
        guard !AgentService.shared.isProduction(t) else { return .failure(.init("red")) }
        guard await ctx.registry.connection(for: t).verify() else { return .failure(.init("connect")) }
        guard let l = SSHCommandLine.lead(t, controlPath: ctx.controlPath, WebAway.command, WebAway.way) else { return .failure(.init("box")) }
        return .success([l.executable] + l.arguments)
    }

    // MARK: What is no text

    /// With the picture, if it is one, or a page of a PDF.
    static func shown(_ a: WebFileAnswers, _ n: Int, _ q: WebFileAsked, _ path: String, _ line: Int?) async -> (WebFile, Data?) {
        var (r, f) = await a.file(n, q, path, line: line)
        guard let f, case .binary(let head) = f.content else { return (r, nil) }
        let isPDF = head.starts(with: Data("%PDF-".utf8))
        guard isPDF || isPicture(head) else { return (r, nil) }
        do {
            guard let d = try await bytes(a, f) else { r.why = L("文件太大，不能在这里显示"); return (r, nil) }
            if isPDF {
                let page = max(1, q.page ?? 1)
                guard let (sizes, d) = await Task.detached(operation: { pdf(d, page) }).value else { return (r, nil) }
                (r.kind, r.page, r.pages) = ("pdf", page, page == 1 ? sizes : nil)
                return (r, d)
            }
            guard let d = await Task.detached(operation: { WebPicture.prepared(d) }).value else { return (r, nil) }
            r.kind = "picture"
            return (r, d)
        } catch { r.why = "\(error)"; return (r, nil) }
    }

    private static func isPicture(_ head: Data) -> Bool {
        let s = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(s, head as CFData, false)
        return CGImageSourceGetType(s) != nil
    }

    /// A host's is kept until another one is looked at: a PDF is asked for page by page.
    private static func bytes(_ a: WebFileAnswers, _ f: WebFiles.File) async throws -> Data? {
        guard f.size <= WebFiles.picture else { return nil }
        guard let host = a.host else { return try await a.files.whole(f) }
        let fm = FileManager.default, folder = fm.temporaryDirectory, start = "carterm-page-"
        let name = start + TerminalPictures.name(Data([host, f.path, f.tag].joined(separator: "\0").utf8)), u = folder.appendingPathComponent(name)
        if let d = try? Data(contentsOf: u) { return d }
        guard let d = try await a.files.whole(f) else { return nil }
        for old in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where old.hasPrefix(start) { try? fm.removeItem(at: folder.appendingPathComponent(old)) }
        fm.createFile(atPath: u.path, contents: d, attributes: [.posixPermissions: 0o600])
        return d
    }

    /// How large each page is, and that page as a picture.
    nonisolated static func pdf(_ d: Data, _ page: Int) -> ([[Int]], Data)? {
        guard let doc = CGDataProvider(data: d as CFData).flatMap(CGPDFDocument.init), doc.isUnlocked, let p = doc.page(at: page) else { return nil }
        func size(_ p: CGPDFPage) -> CGSize {
            let b = p.getBoxRect(.cropBox).size
            return p.rotationAngle % 180 == 0 ? b : CGSize(width: b.height, height: b.width)
        }
        let s = size(p), scale = min(1800 / max(1, s.width), 3600 / max(1, s.height)), w = Int(s.width * scale), h = Int(s.height * scale)
        guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.scaleBy(x: scale, y: scale)
        // It only makes a page smaller by itself.
        c.concatenate(p.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: s), rotate: 0, preserveAspectRatio: true))
        c.drawPDFPage(p)
        let out = NSMutableData()
        guard let i = c.makeImage(), let to = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, i, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(to) else { return nil }
        let sizes = page > 1 ? [] : (1...max(1, min(2000, doc.numberOfPages))).map { n in doc.page(at: n).map { let s = size($0); return [Int(s.width), Int(s.height)] } ?? [612, 792] }
        return (sizes, out as Data)
    }
}
