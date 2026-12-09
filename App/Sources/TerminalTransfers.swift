import AppKit
import SessionCore
import TerminalEngine

/// One transfer running in a terminal (technical-design.md §6.6): its session gets the
/// program's output, ⌃C cancels it, and a line in the terminal says how far it is.
final class TransferTakeover: TerminalTakeover, @unchecked Sendable {
    enum Way: Sendable { case up, down }

    /// How a run ended, for whoever started it.
    struct Outcome: Sendable {
        var error: String?
        var exists = false
        var cancelled = false
    }

    let port: TerminalPort
    private let way: Way
    private let lock = NSLock()
    private var session: TerminalTransferSession?
    private let queue = DispatchQueue(label: "dev.carterm.transfer")
    private var timer: DispatchSourceTimer?
    private var ended = false
    private var outcome = Outcome()
    // The line in the terminal.
    private var name = ""
    private var size: Int64?
    private var done: Int64 = 0
    private var started = Date()
    private var lineOpen = false
    private var atLineStart = false
    /// Set before `run`; called on the main thread once it is over.
    var onEnd: (@MainActor @Sendable (Outcome) -> Void)?
    /// Set before `run`: rz waits for files.
    var onChooseFiles: (@Sendable () -> Void)?

    init(port: TerminalPort, way: Way) {
        self.port = port
        self.way = way
    }

    deinit { timer?.cancel() }

    func run(_ s: TerminalTransferSession) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in
            guard let self, let s = self.current else { return }
            self.apply(s.tick())
        }
        lock.withLock {
            session = s
            timer = t
        }
        t.resume()
    }

    private var current: TerminalTransferSession? { lock.withLock { ended ? nil : session } }

    func output(_ bytes: UnsafeRawBufferPointer) {
        guard let s = current else { port.show(Data(bytes)); return }
        apply(s.received(bytes))
    }

    /// On libghostty's IO thread: only ⌃C counts, and it is acted on elsewhere.
    func input(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.contains(0x03) else { return }
        queue.async { [weak self] in
            guard let self, let s = self.current else { return }
            self.lock.withLock { self.outcome.cancelled = true }
            s.cancel()
        }
    }

    private func apply(_ out: TransferOutput) {
        if !out.show.isEmpty { port.show(out.show) }
        if out.ended { end() }
    }

    private func end() {
        let result: Outcome? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            timer?.cancel()
            timer = nil
            session = nil
            return outcome
        }
        guard let result else { return }
        port.release(self)
        let done = onEnd
        DispatchQueue.main.async { MainActor.assumeIsolated { done?(result) } }
    }

    // MARK: The line

    func note(_ n: TransferNote) {
        var text = ""
        var choose = false
        lock.withLock {
            switch n {
            case .file(let file, let bytes):
                if lineOpen || !atLineStart { text += "\r\n" }
                name = file
                size = bytes
                done = 0
                started = Date()
                lineOpen = true
                atLineStart = false
                text += render()
            case .progress(let d):
                done = d
                if lineOpen { text = render() }
            case .fileDone(let saved):
                guard lineOpen else { break }
                var where_ = way == .up ? L("已上传") : L("已下载")
                if let saved {
                    // The folder; the whole path when the name had to change ("name 2").
                    where_ = "→ " + Self.tilde(saved.lastPathComponent == name ? saved.deletingLastPathComponent().path + "/" : saved.path)
                }
                text = closing(mark: "\u{1B}[32m✓\u{1B}[0m", detail: Self.bytes(done) + "  " + where_)
            case .skipped:
                text = closing(mark: "\u{1B}[33m⊘\u{1B}[0m", detail: L("已跳过：服务器上已有同名文件（要覆盖可以用 rz -y）"))
            case .fileFailed(let message):
                text = closing(mark: "\u{1B}[31m✗\u{1B}[0m", detail: message)
            case .exists:
                // The Return the command ended with was not shown: the prompt that follows
                // goes on a line of its own.
                outcome.exists = true
                text = "\r\n"
                atLineStart = true
            case .chooseFiles:
                choose = true
            case .finished(let error):
                outcome.error = error
                guard let error, !outcome.exists else { break }
                if lineOpen {
                    text = closing(mark: "\u{1B}[31m✗\u{1B}[0m", detail: error)
                } else {
                    text = (atLineStart ? "" : "\r\n") + "\u{1B}[31m✗\u{1B}[0m " + error + "\r\n"
                    atLineStart = true
                }
            }
        }
        if !text.isEmpty { port.show(text) }
        if choose { onChooseFiles?() }
    }

    /// With the lock held.
    private func render() -> String {
        var detail = Self.bytes(done)
        if let size, size > 0 {
            detail += " / " + Self.bytes(size) + "  " + "\(min(100, done * 100 / size))%"
        }
        let secs = Date().timeIntervalSince(started)
        if secs > 0.5, done > 0 { detail += "  " + Self.bytes(Int64(Double(done) / secs)) + "/s" }
        return "\r\u{1B}[K" + fit(mark: "\u{1B}[2m" + (way == .up ? "↑" : "↓") + "\u{1B}[0m", detail: detail)
    }

    /// With the lock held: the file's last line, and a new line after it.
    private func closing(mark: String, detail: String) -> String {
        let fresh = lineOpen || atLineStart ? "" : "\r\n"
        lineOpen = false
        atLineStart = true
        return fresh + "\r\u{1B}[K" + fit(mark: mark, detail: detail) + "\r\n"
    }

    /// "<mark> <name>  <detail>" in one row of the terminal: the detail gives way first
    /// (down to 16 cells), then the name.
    private func fit(mark: String, detail: String) -> String {
        let room = max(24, port.columns - 1) - 2
        var n = name, d = detail
        if Self.width(n) + 2 + Self.width(d) > room {
            d = Self.cut(d, to: max(16, room - 2 - Self.width(n)))
            if Self.width(n) + 2 + Self.width(d) > room { n = Self.cut(n, to: max(6, room - 2 - Self.width(d))) }
        }
        return mark + " " + n + "  " + d
    }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Cells a string takes in the terminal (wide East Asian characters take two).
    static func width(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { w, u in
            let v = u.value
            if v < 0x20 || (0x300..<0x370).contains(v) || v == 0x200B { return w }
            let wide = (0x1100...0x115F).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v)
                || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v) || (0x1F300...0x1F64F).contains(v) || (0x20000...0x3FFFD).contains(v)
            return w + (wide ? 2 : 1)
        }
    }

    /// The start and the end of `s` with "…" between, in `cells`.
    static func cut(_ s: String, to cells: Int) -> String {
        guard width(s) > cells else { return s }
        let chars = Array(s)
        var head = "", tail = ""
        var i = 0, j = chars.count - 1
        var used = 1
        while i <= j {
            let a = width(String(chars[i]))
            if used + a > cells { break }
            head.append(chars[i]); used += a; i += 1
            guard i <= j else { break }
            let b = width(String(chars[j]))
            if used + b > cells { break }
            tail = String(chars[j]) + tail; used += b; j -= 1
        }
        return head + "…" + tail
    }
}

/// Where files through the terminal start: the watch every terminal has, and the two
/// commands of the Session menu (§6.6).
enum TerminalTransfers {
    /// The download folder, readable on the threads that feed terminals.
    private static let downloadsLock = NSLock()
    nonisolated(unsafe) private static var downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

    @MainActor static func refreshDownloads() {
        let d = AppContext.shared.downloadsDirectory
        downloadsLock.withLock { downloadsDir = d }
    }

    /// A free name in the download folder ("name 2" when taken).
    static func place(_ name: String) -> URL? {
        let dir = downloadsLock.withLock { downloadsDir }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(uniqueLocalName(name, in: dir))
    }

    /// For every terminal: ZMODEM starting, and (a server's) shell saying it has no rz or sz.
    @MainActor static func watch(for tab: WeakTab, remote: Bool) -> TerminalWatch {
        refreshDownloads()
        return { bytes, port in
            if let (offset, direction) = Zmodem.findStart(bytes) {
                return (offset, zmodem(direction, port: port, tab: tab))
            }
            if remote, let d = TerminalTransfer.missingCommand(in: bytes) {
                DispatchQueue.main.async { MainActor.assumeIsolated { tab.tab?.offerTerminalTransfer(d) } }
            }
            return nil
        }
    }

    private static func zmodem(_ d: Zmodem.Direction, port: TerminalPort, tab: WeakTab) -> TransferTakeover {
        let t = TransferTakeover(port: port, way: d == .upload ? .up : .down)
        switch d {
        case .download:
            t.run(ZmodemDownload(send: { port.send($0) }, place: place, note: { [weak t] in t?.note($0) }))
        case .upload:
            let s = ZmodemUpload(send: { port.send($0, wait: true) }, note: { [weak t] in t?.note($0) })
            t.onChooseFiles = { [weak s] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        chooseFiles(in: tab.tab?.view.window, message: L("选择要传到服务器的文件（rz）")) { urls in s?.begin(urls) }
                    }
                }
            }
            t.run(s)
        }
        return t
    }

    // MARK: Without anything on the server

    /// 会话 ▸ 经终端上传文件…: one file after the other, into the shell's directory.
    @MainActor static func upload(_ files: [URL], port: TerminalPort, window: NSWindow?, overwrite: Bool = false) {
        guard let file = files.first else { return }
        let t = TransferTakeover(port: port, way: .up)
        let s = ShellUpload(file: file, overwrite: overwrite, send: { port.send($0, wait: true) }, note: { [weak t] in t?.note($0) })
        guard port.takeOver(t) else { NSSound.beep(); return }
        t.onEnd = { outcome in
            if outcome.exists {
                askOverwrite(file.lastPathComponent, window: window) { yes in
                    upload(yes ? files : Array(files.dropFirst()), port: port, window: window, overwrite: yes)
                }
            } else if !outcome.cancelled {
                upload(Array(files.dropFirst()), port: port, window: window)
            }
        }
        t.run(s)
        port.send(s.command)
    }

    /// 会话 ▸ 经终端下载文件…: into the download folder.
    @MainActor static func download(_ path: String, port: TerminalPort) {
        refreshDownloads()
        let t = TransferTakeover(port: port, way: .down)
        let s = ShellDownload(path: path, send: { port.send($0) }, place: place, note: { [weak t] in t?.note($0) })
        guard port.takeOver(t) else { NSSound.beep(); return }
        t.run(s)
        port.send(s.command)
    }

    // MARK: Asking

    #if DEBUG
    /// Self-tests answer the panels.
    @MainActor static var filesForTests: [URL]?
    @MainActor static var pathForTests: String?
    @MainActor static var overwriteForTests: Bool?
    #endif

    @MainActor static func chooseFiles(in window: NSWindow?, message: String, _ done: @escaping ([URL]) -> Void) {
        #if DEBUG
        if let f = filesForTests { done(f); return }
        #endif
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        p.message = message
        p.prompt = L("上传")
        let finish: (NSApplication.ModalResponse) -> Void = { r in done(r == .OK ? p.urls : []) }
        if let window { p.beginSheetModal(for: window, completionHandler: finish) } else { finish(p.runModal()) }
    }

    @MainActor static func askPath(in window: NSWindow?, _ done: @escaping (String) -> Void) {
        #if DEBUG
        if let p = pathForTests { done(p); return }
        #endif
        let a = NSAlert()
        a.messageText = L("经终端下载文件")
        a.informativeText = L("服务器上的文件路径，相对 shell 当前所在的目录（~/ 开头表示家目录）。文件存到下载文件夹。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 22))
        field.placeholderString = L("例如 logs/app.log")
        a.accessoryView = field
        a.addButton(withTitle: L("下载"))
        a.addButton(withTitle: L("取消"))
        a.window.initialFirstResponder = field
        let finish: (NSApplication.ModalResponse) -> Void = { r in
            let path = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if r == .alertFirstButtonReturn, !path.isEmpty { done(path) }
        }
        if let window { a.beginSheetModal(for: window, completionHandler: finish) } else { finish(a.runModal()) }
    }

    @MainActor static func askOverwrite(_ name: String, window: NSWindow?, _ done: @escaping (Bool) -> Void) {
        #if DEBUG
        if let o = overwriteForTests { done(o); return }
        #endif
        let a = NSAlert()
        a.messageText = L("服务器上已有“\(name)”")
        a.informativeText = L("要用这次上传的文件覆盖它吗？")
        a.addButton(withTitle: L("覆盖"))
        a.addButton(withTitle: L("跳过"))
        let finish: (NSApplication.ModalResponse) -> Void = { r in done(r == .alertFirstButtonReturn) }
        if let window { a.beginSheetModal(for: window, completionHandler: finish) } else { finish(a.runModal()) }
    }
}
