import AppKit
import SessionCore
import SFTPKit

/// Remote files edited in a Mac app and uploaded on save (technical-design.md §6.4): a local
/// copy per file, checked once a second; a change that has settled is uploaded after making
/// sure the server's file is still the one the edit started from. In memory only.
@MainActor
final class EditSync {
    static let shared = EditSync()

    final class Session {
        let service: SFTPService
        let host: String
        let remote: String
        let local: URL
        /// The server's file as last downloaded or uploaded.
        var remoteBase: (mtime: UInt32?, size: UInt64?)
        /// The local copy as last downloaded or uploaded.
        var synced: Fingerprint
        /// Changed and waiting to settle (one more check without change).
        var pending: Fingerprint?
        /// A local version the user chose not to upload (asked once per version).
        var declined: Fingerprint?
        var busy = false

        init(service: SFTPService, host: String, remote: String, local: URL, remoteBase: (UInt32?, UInt64?), synced: Fingerprint) {
            self.service = service; self.host = host; self.remote = remote; self.local = local
            self.remoteBase = remoteBase; self.synced = synced
        }
    }

    struct Fingerprint: Equatable { let mtime: Date; let size: Int }

    private var sessions: [String: Session] = [:] { didSet { KeptPrograms.shared.changed() } }

    /// For the next run (technical-design.md §20): a file open in another app is still
    /// uploaded when it is saved there.
    var saved: [RunState.Edit] {
        sessions.values.map {
            .init(host: $0.host, remote: $0.remote, local: $0.local.path, remoteTime: $0.remoteBase.mtime, remoteSize: $0.remoteBase.size,
                  localTime: $0.synced.mtime, localSize: $0.synced.size)
        }.sorted { ($0.host, $0.remote) < ($1.host, $1.remote) }
    }
    func restore(_ list: [RunState.Edit]) {
        for e in list where FileManager.default.fileExists(atPath: e.local) {
            guard let t = AppContext.shared.target(for: e.host) else { continue }
            sessions[e.host + "\n" + e.remote] = Session(service: AppContext.shared.registry.sftp(for: t), host: e.host, remote: e.remote,
                                                        local: URL(fileURLWithPath: e.local), remoteBase: (e.remoteTime, e.remoteSize),
                                                        synced: Fingerprint(mtime: e.localTime, size: e.localSize))
        }
        if !sessions.isEmpty { startTimer() }
    }
    private var timer: Timer?
    private var cleaned = false
    /// Answers the conflict question (true: overwrite); nil asks with an alert. For tests.
    var decide: ((String) async -> Bool)?

    static func fingerprint(_ u: URL) -> Fingerprint? {
        guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let m = v.contentModificationDate else { return nil }
        return Fingerprint(mtime: m, size: v.fileSize ?? 0)
    }

    private static var cache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.carterm.CarTerm", isDirectory: true)
            .appendingPathComponent("Editing", isDirectory: true)
    }

    /// Downloads (or reuses) the local copy, opens it with `open`, and starts watching it.
    /// Returns an error message, or nil.
    func edit(_ remote: String, service: SFTPService, open: (URL) -> Void) async -> String? {
        cleanOldCopies()
        let host = service.target.value
        let key = host + "\n" + remote
        let client = try? service.browser()
        let now = try? await client?.stat(remote)
        if let s = sessions[key], FileManager.default.fileExists(atPath: s.local.path) {
            // Unchanged here but changed on the server: fetch the server's version again.
            if Self.fingerprint(s.local) == s.synced, let now, now.mtime != s.remoteBase.mtime || now.size != s.remoteBase.size {
                if let e = await download(s, service: service) { return e }
            }
            open(s.local)
            return nil
        }
        let dir = Self.cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent((remote as NSString).lastPathComponent)
        let s = Session(service: service, host: host, remote: remote, local: local,
                        remoteBase: (now?.mtime, now?.size), synced: Fingerprint(mtime: .distantPast, size: -1))
        if let e = await download(s, service: service) { return e }
        sessions[key] = s
        startTimer()
        open(local)
        return nil
    }

    private func download(_ s: Session, service: SFTPService) async -> String? {
        let job = service.queue.download(s.remote, toDirectory: s.local.deletingLastPathComponent(), as: s.local.lastPathComponent)
        await job.wait()
        if case .failed(let why) = job.state { return why }
        guard job.state == .done else { return L("已取消") }
        if let a = try? await service.browser().stat(s.remote) { s.remoteBase = (a.mtime, a.size) }
        if let f = Self.fingerprint(s.local) { s.synced = f }
        s.pending = nil
        s.declined = nil
        return nil
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        for s in sessions.values where !s.busy {
            guard let f = Self.fingerprint(s.local), f != s.synced, f != s.declined else { s.pending = nil; continue }
            if s.pending == f { s.busy = true; Task { await upload(s, f) } } else { s.pending = f }
        }
    }

    private func upload(_ s: Session, _ f: Fingerprint) async {
        defer { s.busy = false; s.pending = nil }
        let now = try? await s.service.browser().stat(s.remote)
        if now == nil || now?.mtime != s.remoteBase.mtime || now?.size != s.remoteBase.size {
            let name = (s.remote as NSString).lastPathComponent
            let why = now == nil ? L("服务器上的“\(name)”已不存在。") : L("服务器上的“\(name)”在你编辑期间被修改过。")
            guard await ask(why + L("要用你的版本覆盖吗？")) else { s.declined = f; return }
        }
        let id = BackgroundCommands.shared.begin(host: s.host, kind: .write, text: s.remote)
        let job = s.service.queue.upload(s.local, toDirectory: RemotePath.parent(s.remote))
        await job.wait()
        guard job.state == .done else {
            var why = L("已取消")
            if case .failed(let w) = job.state { why = w }
            BackgroundCommands.shared.finish(id, status: 1, detail: why)
            s.declined = nil
            return
        }
        if let a = try? await s.service.browser().stat(s.remote) { s.remoteBase = (a.mtime, a.size) }
        s.synced = f
        s.declined = nil
        BackgroundCommands.shared.finish(id, status: 0, detail: L("已从本机副本上传"))
        RemoteFileChange.post(host: s.host, path: s.remote)
    }

    private func ask(_ text: String) async -> Bool {
        if let decide { return await decide(text) }
        let a = NSAlert()
        a.messageText = L("上传前发现冲突")
        a.informativeText = text + L("\n选择“这次不上传”会保留本机副本，下次保存时再问。")
        a.addButton(withTitle: L("用我的版本覆盖")).hasDestructiveAction = true
        a.addButton(withTitle: L("这次不上传"))
        guard let w = NSApp.keyWindow ?? NSApp.mainWindow else { return a.runModal() == .alertFirstButtonReturn }
        return await withCheckedContinuation { c in a.beginSheetModal(for: w) { c.resume(returning: $0 == .alertFirstButtonReturn) } }
    }

    /// Copies from earlier runs (no longer watched) after a week.
    private func cleanOldCopies() {
        guard !cleaned else { return }
        cleaned = true
        let fm = FileManager.default
        let old = Date().addingTimeInterval(-7 * 86_400)
        for u in (try? fm.contentsOfDirectory(at: Self.cache, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if m < old { try? fm.removeItem(at: u) }
        }
    }

    #if DEBUG
    func localCopyForTests(_ host: String, _ remote: String) -> URL? { sessions[host + "\n" + remote]?.local }
    #endif
}
