import AppKit
import SessionCore
import SFTPKit
import UniformTypeIdentifiers

/// Files handed to Mac apps (technical-design.md §6.4), from the files panel and from paths
/// clicked in a terminal (§13 ⌘ 点击路径).
@MainActor
struct FileOpener {
    struct File {
        var path: String
        var size: UInt64?
        /// For the apps that take one.
        var line: Int?
        var name: String { (path as NSString).lastPathComponent }
    }

    /// Where the files are; nil: on this Mac.
    let service: SFTPService?
    /// Questions and errors go there.
    let window: NSWindow?

    /// By the user's rule for its suffix; one that says the terminal editor is the caller's.
    func open(_ f: File, by rule: OpenRule) {
        let app: URL? = if case .app(let path) = rule.action { URL(fileURLWithPath: path) } else { nil }
        if rule.syncBack { edit(f, app: app) } else { open([f], app: app) }
    }

    /// Local files open directly; remote ones are downloaded to a cache folder first (a copy:
    /// changes are not written back). Over 200 MB asks first. `app` nil: the default one.
    func open(_ files: [File], app: URL? = nil) {
        guard !files.isEmpty else { return }
        guard let q = service?.queue else {
            for f in files { hand(over: URL(fileURLWithPath: f.path), to: app, line: f.line) }
            return
        }
        Task {
            let total = files.reduce(UInt64(0)) { $0 + ($1.size ?? 0) }
            if total > 200 << 20 {
                let size = RemoteFilesViewController.sizeFormatter.string(fromByteCount: Int64(total))
                guard await confirm(L("要下载 \(size) 后打开吗？"), detail: L("文件会下载到本机的缓存文件夹，用默认应用打开。在那里的修改不会写回服务器。"), ok: L("下载并打开"))
                else { return }
            }
            let base = Self.openedCache()
            for f in files {
                let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let job = q.download(f.path, toDirectory: dir, as: f.name)
                Task {
                    await job.wait()
                    if job.state == .done, let u = job.resultURL { hand(over: u, to: app, line: f.line) }
                }
            }
        }
    }

    /// What this Mac opens plain text with.
    static var textEditor: URL? { NSWorkspace.shared.urlForApplication(toOpen: .plainText) }

    /// A local copy edited in a Mac app, uploaded on save (§6.4).
    func edit(_ f: File, app: URL? = nil) {
        guard let service else { return open([f], app: app) }
        Task {
            if (f.size ?? 0) > 200 << 20 {
                let size = RemoteFilesViewController.sizeFormatter.string(fromByteCount: Int64(f.size ?? 0))
                guard await confirm(L("要下载 \(size) 来编辑吗？"), detail: L("保存后会整份上传回服务器。"), ok: L("下载并编辑")) else { return }
            }
            if let e = await EditSync.shared.edit(f.path, service: service, open: { hand(over: $0, to: app, line: f.line) }) {
                guard let window else { NSSound.beep(); return }
                let a = NSAlert()
                a.messageText = L("无法编辑“\(f.name)”")
                a.informativeText = e
                a.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }

    private func confirm(_ text: String, detail: String, ok: String) async -> Bool {
        guard let window else { return false }
        let a = NSAlert()
        a.messageText = text
        a.informativeText = detail
        a.alertStyle = .informational
        a.addButton(withTitle: ok)
        a.addButton(withTitle: L("取消"))
        return await withCheckedContinuation { c in a.beginSheetModal(for: window) { c.resume(returning: $0 == .alertFirstButtonReturn) } }
    }

    #if DEBUG
    static var openedForTests: [String] = []
    #endif

    private func hand(over u: URL, to app: URL?, line: Int?) {
        let command = line.flatMap { n in (app ?? NSWorkspace.shared.urlForApplication(toOpen: u)).flatMap { Self.command(of: $0, u.path, line: n) } }
        #if DEBUG
        // Self-tests record instead of launching Preview & co. on the author's desktop.
        if UserDefaults.standard.string(forKey: "selfTest") != nil {
            Self.openedForTests.append(command.map { "\($0.tool.lastPathComponent) \($0.arguments.joined(separator: " "))" }
                ?? u.path + (app.map { " with " + $0.lastPathComponent } ?? ""))
            return
        }
        #endif
        if let command, (try? Process.run(command.tool, arguments: command.arguments)) != nil { return }
        guard let app else { NSWorkspace.shared.open(u); return }
        NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { appLog.error("open with \(app.path, privacy: .public): \(String(describing: error), privacy: .public)") }
        }
    }

    /// What opens a file at a line: the tool VS Code and those made from it carry, and Xcode's.
    static func command(of app: URL, _ file: String, line: Int) -> (tool: URL, arguments: [String])? {
        func tool(_ path: String) -> URL? {
            let u = app.appendingPathComponent("Contents/" + path)
            return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
        }
        for name in ["code", "code-insiders", "codium", "cursor", "windsurf"] {
            if let t = tool("Resources/app/bin/" + name) { return (t, ["-g", "\(file):\(line)"]) }
        }
        return tool("Developer/usr/bin/xed").map { ($0, ["-l", "\(line)", file]) }
    }

    /// `~/Library/Caches/<bundle id>/Opened`, emptied of copies older than a day.
    static func openedCache() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.carterm.CarTerm", isDirectory: true)
            .appendingPathComponent("Opened", isDirectory: true)
        let old = Date().addingTimeInterval(-86_400)
        for u in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if m < old { try? fm.removeItem(at: u) }
        }
        return base
    }
}
