import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import WebRemote

/// carTerm in the browser of the user's phone (technical-design.md §21): off until switched on
/// in 设置 ▸ 网页访问; then a page on this Mac alone, which the user's Tailscale passes on.
@MainActor
final class WebAccess {
    static let shared = WebAccess()
    static let didChange = Notification.Name("CarTermWebAccessDidChange")

    let devices: WebDevices
    let tailscale = TailscaleServe()
    /// Where the page is on this Mac; nil while off.
    private(set) var port: UInt16?
    private(set) var failure: String?
    private var server: WebServer?
    private var viewers: [ObjectIdentifier: WebViewer] = [:]
    private var timer: Timer?
    private static let defaults: UserDefaults = {
        #if DEBUG
        // Tests do not switch it on for the author, nor see the author's devices.
        if DemoMode.defaults == nil, UserDefaults.standard.string(forKey: "selfTest") != nil { return UserDefaults(suiteName: "dev.carterm.CarTerm.webtest") ?? .standard }
        #endif
        return DemoMode.defaults ?? .standard
    }()

    private init() {
        // Settings of this Mac, not of the settings files (§16.4): who may look.
        nonisolated(unsafe) let store = Self.defaults
        devices = WebDevices(saved: store.data(forKey: "webDevices")) { store.set($0, forKey: "webDevices") }
        tailscale.onChange = { [weak self] s in
            guard let self else { return }
            if case .ready(let url) = s, let host = url.host() { self.server?.serve(under: [url.port.map { "\(host):\($0)" } ?? host]) } else { self.server?.serve(under: []) }
            self.changed()
        }
    }

    var isOn: Bool {
        get { Self.defaults.bool(forKey: "webAccess") }
        set {
            Self.defaults.set(newValue, forKey: "webAccess")
            if newValue { start() } else { stop() }
        }
    }

    /// At launch: only when it is switched on.
    func startIfOn() { if isOn { start() } }

    private func start() {
        guard server == nil else { return }
        failure = nil
        let s = WebServer(devices: devices, language: { Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh" : "en" }, files: WebPage.file, event: { e in
            DispatchQueue.main.async { MainActor.assumeIsolated { WebAccess.shared.handle(e) } }
        })
        server = s
        Task {
            do {
                let p = try await s.start(port: 0)
                guard server === s else { s.stop(); return }
                port = p
                tailscale.start(port: p)
            } catch {
                guard server === s else { return }
                server = nil
                failure = error.localizedDescription
                appLog.error("web access: \(error.localizedDescription, privacy: .public)")
            }
            changed()
        }
        changed()
    }

    func stop() {
        tailscale.stop()
        devices.hideCode()
        for v in viewers.values { v.close(later: false) }
        viewers = [:]
        server?.stop()
        server = nil
        port = nil
        timer?.invalidate()
        timer = nil
        changed()
    }

    private func changed() { NotificationCenter.default.post(name: Self.didChange, object: nil) }

    func remove(_ d: WebDevice) {
        if let server { server.remove(device: d.id) } else { devices.remove(d.id) }
        changed()
    }
    func isConnected(_ d: WebDevice) -> Bool { viewers.values.contains { $0.peer.device.id == d.id } }

    // MARK: Phones

    private func handle(_ e: WebServer.Event) {
        guard server != nil else { return }
        switch e {
        case .paired: changed()
        case .connected(let p):
            viewers[ObjectIdentifier(p)] = WebViewer(p)
            if timer == nil {
                // What tabs are called and how they are changes in many places; twice a second is enough.
                let t = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { WebAccess.shared.look() } }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
            look()
            changed()
        case .request(let p, let r): viewers[ObjectIdentifier(p)]?.handle(r)
        case .disconnected(let p):
            viewers.removeValue(forKey: ObjectIdentifier(p))?.close(later: true)
            if viewers.isEmpty { timer?.invalidate(); timer = nil }
            changed()
        }
    }

    private func look() {
        guard !viewers.isEmpty else { return }
        let tabs = Self.tabs.map(WebTab.init), colors = WebColors(Palette.current, Palette.currentTheme)
        for v in viewers.values { v.look(tabs, colors) }
    }

    /// In the order of the windows and their tab strips.
    static var tabs: [SessionViewController] { ((NSApp.delegate as? AppDelegate)?.windowControllers ?? []).flatMap(\.sessionControllers) }
}

/// The page's files, out of the app: these and no others.
enum WebPage {
    private static let files: [String: (name: String, type: String)] = {
        var f = ["/": ("web/index.html", "text/html; charset=utf-8"), "/app.css": ("web/app.css", "text/css; charset=utf-8"),
                 "/manifest.webmanifest": ("web/manifest.webmanifest", "application/manifest+json"),
                 "/icon-180.png": ("web/icon-180.png", "image/png"), "/icon-512.png": ("web/icon-512.png", "image/png"),
                 "/lib/symbols.woff2": ("web/lib/symbols.woff2", "font/woff2"), "/lib/symbols-md.woff2": ("web/lib/symbols-md.woff2", "font/woff2")]
        for s in ["app.js", "screen.js", "sw.js", "lib/xterm-headless.js", "lib/addon-unicode11.js"] { f["/" + s] = ("web/" + s, "text/javascript; charset=utf-8") }
        for s in ["Regular", "Bold", "Italic", "BoldItalic"] { f["/fonts/JetBrainsMono-\(s).ttf"] = ("fonts/JetBrainsMono-\(s).ttf", "font/ttf") }
        return f
    }()

    static let file: @Sendable (String) -> WebFile? = { path in
        guard let f = files[path], let d = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/" + f.name)) else { return nil }
        return WebFile(data: d, type: f.type)
    }
}

/// One phone: the list it shows, and the tab it looks at.
@MainActor
final class WebViewer {
    let peer: WebServer.Peer
    /// The tab on its way to the phone.
    private struct Look {
        var stream: WebStream
        /// The terminal's copy for this phone (`TerminalSurface.picture`).
        var mirror: Int
        var tab: SessionViewController
        weak var surface: TerminalSurface?
        var lines: Int
    }
    private var looking: Look?
    private var shown: ([WebTab], WebColors)?
    private static var mirrors = 0

    init(_ p: WebServer.Peer) { peer = p }

    func handle(_ r: WebRequest) {
        switch r {
        case .open(let stream, let id, let fit, let columns, let rows, let lines): open(stream, id, fit ? (columns, rows) : nil, lines)
        case .close: close(later: true)
        case .confirmed(let n, let bytes): if looking?.stream.number == n { looking?.stream.confirmed(bytes) }
        case .ping(let n): peer.send(.pong(n))
        }
    }

    private func open(_ number: UInt8, _ id: UUID, _ grid: (cols: Int, rows: Int)?, _ lines: Int) {
        let last = looking?.tab
        end()
        guard let tab = WebAccess.tabs.first(where: { $0.id == id }) else {
            last?.leavePhoneGrid(self, later: false)
            peer.send(.gone(stream: number))
            return
        }
        if last !== tab { last?.leavePhoneGrid(self, later: false) }
        Self.mirrors += 1
        let mirror = Self.mirrors
        let stream = WebStream(number: number, queue: peer.queue, send: { [peer] in peer.send(frame: $0) }, picture: { [weak self] g, brief in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.takePicture(mirror, g, brief) } }
        })
        looking = Look(stream: stream, mirror: mirror, tab: tab, surface: tab.liveSurface, lines: lines)
        if let grid { tab.takePhoneGrid(self, grid.cols, grid.rows, device: peer.device.name) } else { tab.leavePhoneGrid(self, later: false) }
        // The program draws for the new width before the picture is taken.
        if tab.phoneGrid != nil { stream.resized() } else { stream.start() }
    }

    /// `later`: the phone may be back in a moment, and the width would change twice.
    func close(later: Bool) {
        let tab = looking?.tab
        end()
        tab?.leavePhoneGrid(self, later: later)
    }

    private func end() {
        guard let l = looking else { return }
        l.stream.stop()
        l.surface?.endMirror(l.mirror)
        looking = nil
    }

    func look(_ tabs: [WebTab], _ colors: WebColors) {
        if shown?.0 != tabs || shown?.1 != colors {
            if let old = shown?.1, old != colors { looking?.stream.resized() }
            shown = (tabs, colors)
            peer.send(.tabs(mac: DemoMode.localName, tabs: tabs, colors: colors))
        }
        guard let l = looking else { return }
        if l.tab.isClosed || !WebAccess.tabs.contains(where: { $0 === l.tab }) {
            let n = l.stream.number
            close(later: false)
            peer.send(.gone(stream: n))
        } else if l.tab.liveSurface !== l.surface {
            // Reconnected, or another pane of the tmux window.
            l.surface?.endMirror(l.mirror)
            looking?.surface = l.tab.liveSurface
            l.stream.resized()
        } else {
            l.tab.keepPhoneGrid()
        }
    }

    private func takePicture(_ mirror: Int, _ generation: Int, _ brief: Bool) {
        guard let l = looking, l.mirror == mirror else { return }
        guard let surface = l.surface else { l.stream.failed(generation); return }
        let stream = l.stream, main = MainScreen()
        Task {
            let p = await surface.picture(lines: brief ? 0 : l.lines, id: mirror) { e in
                switch e {
                case .output(let d, let full):
                    stream.output(d, generation)
                    if !full, main.isMissing() { stream.mainScreenMissing() }
                case .outdated: stream.resized()
                }
            }
            guard looking?.mirror == mirror, let p else {
                surface.endMirror(mirror)
                if looking?.mirror == mirror { stream.failed(generation) }
                return
            }
            if p.isFullScreen { main.isLeftOut() }
            let fit = l.tab.phoneGrid != nil
            let head = WebReply.screen(stream: stream.number, columns: p.columns, rows: p.rows, fit: fit, fixed: !l.tab.canTakePhoneGrid,
                                       more: p.hasMore && !brief && l.lines < WebRequest.lines.upperBound, colors: l.tab.ownColors.map { WebColors.Terminal($0.0, $0.1) })
            stream.ready(generation, p.data, brief: brief && p.hasMore, first: head.json)
        }
    }

    /// The main screen was left out of the picture, a full-screen program being on: said once,
    /// when that has ended.
    private final class MainScreen: @unchecked Sendable {
        private let lock = NSLock()
        private var missing = false
        func isLeftOut() { lock.withLock { missing = true } }
        func isMissing() -> Bool { lock.withLock { defer { missing = false }; return missing } }
    }
}

extension NSColor {
    var webHex: String {
        guard let c = usingColorSpace(.sRGB) else { return "#000000" }
        func n(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", n(c.redComponent), n(c.greenComponent), n(c.blueComponent))
    }
}

extension WebColors {
    @MainActor init(_ p: Palette, _ theme: TerminalTheme) {
        self.init(terminal: .init(p, theme), ui: [
            "panel": p.panel.webHex, "chrome": p.chrome.webHex, "line": p.hover.webHex, "hover": p.hover.webHex, "selected": p.selection.webHex,
            "text": p.text.webHex, "dim": p.secondaryText.webHex, "accent": p.accent.webHex, "mark": p.accent2.webHex,
            "good": p.good.webHex, "warn": p.warn.webHex, "bad": p.bad.webHex,
        ], dark: p.isDark)
    }
}

extension WebColors.Terminal {
    @MainActor init(_ p: Palette, _ theme: TerminalTheme) {
        func c(_ s: String?, _ or: NSColor) -> String { (s.flatMap { NSColor(hex: $0) } ?? or).webHex }
        var others: [String: String] = [:]
        for l in theme.configLines where l.hasPrefix("palette = ") {
            let f = l.dropFirst(10).split(separator: "=")
            if f.count == 2, let n = Int(f[0]), n > 15 { others[String(n)] = String(f[1]) }
        }
        self.init(background: p.terminalBackground.webHex, text: c(theme.foreground, p.text), cursor: c(theme.cursor, p.accent),
                  selection: c(theme.selectionBackground, p.selection), ansi: p.ansi.map(\.webHex), others: others)
    }
}

extension WebTab {
    @MainActor init(_ s: SessionViewController) {
        let where_ = [s.displayName, s.tmuxLabel].compactMap { $0 }.joined(separator: " · ")
        self.init(id: s.id, title: s.plainTitle, place: where_)
        if let m = AppContext.shared.hostMark(s.target?.value) { (shape, color) = ("\(m.shape)", m.color.webHex) }
        if title == where_, let d = s.currentDirectory { place = s.isLocal ? (d as NSString).abbreviatingWithTildeInPath : d }
        if s.isConnected == false || !s.isRunning { broken = s.stateText }
        if AppContext.shared.hostColor(s.target) == .red { readOnly = true }
        let r = s.programStatus
        switch r?.state {
        case .blocked?: state = "blocked"
        case .error?: state = "error"
        case .done?: state = "done"
        case _ where s.needsAttention: state = "attention"
        case .working?: state = "working"
        default: break
        }
        words = r?.words
        if state == "blocked" || state == "error" { detail = (r?.message ?? r?.title).map { String($0.prefix(200)) } }
        switch s.progress {
        case .value(let n)?: progress = n
        case .indeterminate?: progress = -1
        case .error?: state = state ?? "error"
        case .paused(let n)?: progress = n
        case .remove?, nil: progress = r?.progress
        }
    }
}
