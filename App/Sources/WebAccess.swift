import AppKit
import ImageIO
import IOKit.ps
import SessionCore
import SSHControl
import TerminalEngine
import UniformTypeIdentifiers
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
    /// The Mac does not go to sleep by itself under a phone that is connected (§21.9), nor is
    /// carTerm slowed down for being in the background.
    private var awake: NSObjectProtocol?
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

    // MARK: Within reach while it charges (§21.9)

    /// While this Mac is plugged in it does not go to sleep by itself: a phone that comes back
    /// after an hour would find nobody.
    var staysAwake: Bool {
        get { Self.defaults.bool(forKey: "webStaysAwake") }
        set { Self.defaults.set(newValue, forKey: "webStaysAwake"); keepAwake() }
    }
    private var reachable: NSObjectProtocol?
    private var powerChanges: CFRunLoopSource?
    private var isPluggedIn: Bool {
        #if DEBUG
        if let p = isPluggedInForTests { return p }
        #endif
        let now = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        return IOPSGetProvidingPowerSourceType(now)?.takeUnretainedValue() as String? == kIOPSACPowerValue
    }
    #if DEBUG
    var isPluggedInForTests: Bool? { didSet { keepAwake() } }
    #endif

    private func keepAwake() {
        let wanted = port != nil && staysAwake
        if wanted, powerChanges == nil, let s = IOPSNotificationCreateRunLoopSource({ _ in MainActor.assumeIsolated { WebAccess.shared.keepAwake() } }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
            powerChanges = s
        } else if !wanted, let s = powerChanges {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes)
            powerChanges = nil
        }
        if wanted, isPluggedIn {
            if reachable == nil { reachable = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "carTerm can be reached from a phone") }
        } else if let a = reachable {
            ProcessInfo.processInfo.endActivity(a)
            reachable = nil
        }
    }

    /// At launch: only when it is switched on.
    func startIfOn() { if isOn { start() } }

    private func start() {
        guard server == nil else { return }
        failure = nil
        let s = WebServer(devices: devices, language: { Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh" : "en" }, files: WebPage.file, pictures: WebPicture.file, event: { e in
            DispatchQueue.main.async { MainActor.assumeIsolated { WebAccess.shared.handle(e) } }
        })
        server = s
        TerminalPictures.shared.isOn = true
        Task {
            do {
                let p = try await s.start(port: 0)
                guard server === s else { s.stop(); return }
                port = p
                keepAwake()
                tailscale.start(port: p)
            } catch {
                guard server === s else { return }
                server = nil
                TerminalPictures.shared.isOn = false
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
        for v in viewers.values { v.end() }
        viewers = [:]
        server?.stop()
        server = nil
        TerminalPictures.shared.isOn = false
        port = nil
        keepAwake()
        phonesChanged()
        nobodyLooks()
        changed()
    }

    #if DEBUG
    var isAwakeForTests: Bool { awake != nil }
    #endif

    private func nobodyLooks() {
        DeviceTabs.shared.seen([])
        for s in Self.tabs where s.marksWanted { s.marksWanted = false }
    }

    private func phonesChanged() {
        if viewers.isEmpty {
            timer?.invalidate()
            timer = nil
            if let a = awake { ProcessInfo.processInfo.endActivity(a) }
            awake = nil
        } else if timer == nil {
            // What tabs are called and how they are changes in many places; twice a second is enough.
            let t = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { WebAccess.shared.look() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "A phone looks at carTerm")
            (looks, summaries) = (0, [:])
        }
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
            phonesChanged()
            look()
            changed()
        case .request(let p, let r): viewers[ObjectIdentifier(p)]?.handle(r)
        case .disconnected(let p):
            viewers.removeValue(forKey: ObjectIdentifier(p))?.end()
            phonesChanged()
            if viewers.isEmpty { nobodyLooks() } else { look() }
            changed()
        }
    }

    /// What stands beside the lines of a tab has been read anew (§22.10).
    func marksChanged(_ s: SessionViewController) { for v in viewers.values { v.tellMarks(of: s) } }

    fileprivate func look() {
        guard !viewers.isEmpty else { return }
        if looks % 20 == 0 { lookAtHosts() }
        looks += 1
        let seen = Set(viewers.values.flatMap(\.tabs).map(\.id)), all = Self.tabs
        DeviceTabs.shared.seen(seen)
        let marked = viewers.values.flatMap(\.marked)
        for s in all { let m = marked.contains { $0 === s }; if s.marksWanted != m { s.marksWanted = m } }
        inFront = inFront.filter { k, _ in all.contains { $0.id == k } }
        let tabs = all.map { s in
            var t = WebTab(s)
            let (tmux, whole) = screen(of: s, asking: seen.contains(s.id))
            if tmux { t.tmux = true }
            if whole { t.whole = true }
            return t
        }
        let colors = WebColors(Palette.current, Palette.currentTheme)
        let hosts = hosts.map { var h = $0; h.detail = summaries[h.name] ?? ""; return h }
        for v in viewers.values { v.look(tabs, hosts, colors) }
    }

    // MARK: Hosts, and what may only be looked at (§21.9)

    private var looks = 0
    private var hosts: [WebHost] = []
    private var summaries: [String: String] = [:]

    private func lookAtHosts() {
        let ctx = AppContext.shared, registry = ctx.registry!
        hosts = ctx.hostAliases().filter { !$0.hasPrefix(ContainerRef.namePrefix) }.compactMap { name in
            guard let t = ctx.target(for: name), let m = ctx.hostMark(name) else { return nil }
            if summaries[name] == nil {
                let known = DemoMode.summary(name)
                summaries[name] = known ?? ""
                if known == nil { Task { summaries[name] = await registry.effectiveConfig(for: t)?.summary ?? "" } }
            }
            return WebHost(name: name, detail: "", shape: "\(m.shape)", color: m.color.webHex, readOnly: AgentService.shared.isProduction(t) ? true : nil)
        }
    }

    /// Tabs of servers with a full-screen program on: what is in front there, once asked.
    private var inFront: [UUID: (program: (tmux: Bool, text: Bool)?, asked: Date)] = [:]

    /// Whether there is a tmux session to leave (§21.11); whether the screen is set by rows and
    /// columns, and not running text: whatever is in tmux is taken for that (§21.4).
    /// `asking`: a device looks at it, a server may be asked.
    private func screen(of s: SessionViewController, asking: Bool) -> (tmux: Bool, whole: Bool) {
        let full = s.liveSurface?.isAlternateScreen == true
        if s.isTmux { return (s.showsTmuxHere, full && !s.showsTextHere) }
        guard full else { inFront[s.id] = nil; return (false, false) }
        if s.isLocal {
            let tmux = s.showsTmuxHere
            return (tmux, !tmux && !s.showsTextHere)
        }
        let known = inFront[s.id]
        if asking, known.map({ Date().timeIntervalSince($0.asked) > 4 }) ?? true {
            inFront[s.id] = (known?.program, Date())
            Task {
                let p = await s.inFrontThere()
                if inFront[s.id] != nil { inFront[s.id] = (p, Date()) }
            }
        }
        guard let p = known?.program else { return (false, false) }
        return (p.tmux, !p.tmux && !p.text)
    }

    fileprivate func hasLeftTmux(_ s: SessionViewController) {
        inFront[s.id] = nil
        look()
    }

    /// `ssh` command lines in tabs of this Mac: whether they go to a host tagged red.
    private var destinations: [String: (red: Bool, asked: Date)] = [:]

    /// A tab of a host tagged red, or of this Mac with `ssh` to one in front.
    func isReadOnly(_ s: SessionViewController) -> Bool {
        if let t = s.target, AgentService.shared.isProduction(t) { return true }
        guard s.isLocal, !s.isTmux, let p = s.liveSurface?.foregroundProcess, p.name == "ssh" else { return false }
        let line = p.args.joined(separator: "\n"), known = destinations[line]
        if known.map({ Date().timeIntervalSince($0.asked) > 10 }) ?? true {
            // Until it is known: not to be typed in.
            destinations[line] = (known?.red ?? true, Date())
            Task {
                let red = await AgentService.shared.isReadOnly(s, .init(name: p.name, args: p.args, atPrompt: false))
                destinations[line] = (red, Date())
            }
        }
        return destinations[line]?.red ?? true
    }

    /// In the order of the windows and their tab strips, then those of no window.
    static var tabs: [SessionViewController] { (NSApp.delegate as? AppDelegate)?.everySession ?? [] }
}

/// The page's files, out of the app: these and no others.
enum WebPage {
    private static let files: [String: (name: String, type: String)] = {
        var f = ["/": ("web/index.html", "text/html; charset=utf-8"), "/app.css": ("web/app.css", "text/css; charset=utf-8"),
                 "/manifest.webmanifest": ("web/manifest.webmanifest", "application/manifest+json"),
                 "/icon-180.png": ("web/icon-180.png", "image/png"), "/icon-512.png": ("web/icon-512.png", "image/png"),
                 "/lib/symbols.woff2": ("web/lib/symbols.woff2", "font/woff2"), "/lib/symbols-md.woff2": ("web/lib/symbols-md.woff2", "font/woff2")]
        for s in ["app.js", "screen.js", "links.js", "fold.js", "typing.js", "pictures.js", "shapes.js", "rows.js", "keyboard.js", "talk.js", "hand.js", "lines.js", "find.js", "pane.js", "desk.js", "sw.js", "lib/xterm-headless.js", "lib/addon-unicode11.js"] { f["/" + s] = ("web/" + s, "text/javascript; charset=utf-8") }
        for s in ["Regular", "Bold", "Italic", "BoldItalic"] { f["/fonts/JetBrainsMono-\(s).ttf"] = ("fonts/JetBrainsMono-\(s).ttf", "font/ttf") }
        return f
    }()

    static let file: @Sendable (String) -> WebFile? = { path in
        guard let f = files[path], let d = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/" + f.name)) else { return nil }
        return WebFile(data: d, type: f.type)
    }
}

/// Pictures on their way to a phone (§21.10).
enum WebPicture {
    /// What browsers show as it is.
    private static func type(_ d: Data) -> String? {
        let b = [UInt8](d.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if b.count == 12, b.starts(with: Array("RIFF".utf8)), b[8...].elementsEqual("WEBP".utf8) { return "image/webp" }
        return nil
    }

    static let file: @Sendable (String) -> WebFile? = { name in
        guard let d = TerminalPictures.shared.data(name), let t = type(d) else { return nil }
        return WebFile(data: d, type: t)
    }

    private static let most = 40 << 20, light = 1_500_000, side = 2560

    @MainActor
    static func read(_ path: String, _ backend: FileBackend) async -> Data? {
        guard let size = try? await backend.stat(path).size, size <= most, let d = try? await backend.readPrefix(path, length: Int(size)) else { return nil }
        return await Task.detached { prepared(d) }.value
    }

    /// nil: no picture. Large ones, and those only a Mac can read, are made smaller first.
    static func prepared(_ d: Data) -> Data? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), CGImageSourceGetCount(s) > 0,
              CGImageSourceCopyPropertiesAtIndex(s, 0, nil) != nil else { return nil }
        if type(d) != nil, d.count <= light || CGImageSourceGetCount(s) > 1 { return d }
        let small = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as [CFString: Any]
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, 0, small as CFDictionary) else { return nil }
        let clear = ![.none, .noneSkipFirst, .noneSkipLast].contains(i.alphaInfo), out = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(out, (clear ? UTType.png : .jpeg).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, i, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }
}

/// One phone: the list it shows, and the tabs it looks at.
@MainActor
final class WebViewer {
    let peer: WebServer.Peer
    /// A tab on its way to the phone.
    private struct Look {
        var stream: WebStream
        /// The terminal's copy for this phone (`TerminalSurface.picture`).
        var mirror: Int
        var tab: SessionViewController
        weak var surface: TerminalSurface?
        var lines: Int
        /// What the device has room for.
        var grid: TerminalGrid?
        /// The commands it was told of; nil: it shows no marks, or has no picture yet.
        var marks: (wanted: Bool, told: [Int: LineStamps.CommandMark]?, waiting: Int?)
        /// Whose lines it shows: of a tmux window, the active pane's.
        @MainActor var liner: SessionViewController { tab.tmuxActive ?? tab }
    }
    /// By the stream's number.
    private var looking: [UInt8: Look] = [:]
    var tabs: [SessionViewController] { looking.values.map(\.tab) }
    fileprivate var marked: [SessionViewController] { looking.values.filter(\.marks.wanted).map(\.liner) }
    private var shown: ([WebTab], [WebHost], WebColors)?
    private static var mirrors = 0

    init(_ p: WebServer.Peer) { peer = p }

    func handle(_ r: WebRequest) {
        switch r {
        case .open(let stream, let id, let lines, let beside, let g, let marks): open(stream, id, lines, beside, g.map(TerminalGrid.init), marks)
        case .size(let s, let g):
            looking[s]?.grid = TerminalGrid(g)
            goBy(s)
        case .close(let n): if let n { end(n) } else { end() }
        case .confirmed(let n, let bytes): looking[n]?.stream.confirmed(bytes)
        case .ping(let n): peer.send(.pong(n))
        case .text(let s, let n, let text, let enter): type(s, n, text, enter)
        case .key(let s, let name):
            guard let k = TerminalKey(name, typed: true), let t = terminal(s) else { return }
            goBy(s)
            inOrder { t.press(k) }
        case .wheel(let s, let lines, let column, let row): mouse(s) { $0.wheel(lines: lines, column: column, row: row) }
        case .click(let s, let column, let row): mouse(s) { $0.click(column: column, row: row) }
        case .new(let host, let g, let like):
            let ctx = AppContext.shared, other = like.flatMap(tab), target = other?.target ?? host.flatMap { ctx.hostAliases().contains($0) ? ctx.target(for: $0) : nil }
            guard like == nil || other != nil, host == nil || target != nil, target.map({ !AgentService.shared.isProduction($0) }) ?? true, let app = NSApp.delegate as? AppDelegate else { return }
            guard let t = g.map({ DeviceTabs.shared.open(target, TerminalGrid($0), in: other?.currentDirectory) }) ?? app.windowToOpenIn().connectInBackground(to: target) else { return }
            show(t)
        case .rename(let id, let name): tab(id)?.rename(name.isEmpty ? nil : name)
        case .shut(let id):
            guard let t = tab(id), !WebAccess.shared.isReadOnly(t) else { return }
            if t.isLoose { DeviceTabs.shared.close(t) }
            (NSApp.delegate as? AppDelegate)?.windowControllers.first { $0.sessionControllers.contains { $0 === t } }?.close(t)
            WebAccess.shared.look()
        case .detach(let id):
            guard let t = tab(id), !WebAccess.shared.isReadOnly(t) else { return }
            Task {
                await t.leaveTmux()
                WebAccess.shared.hasLeftTmux(t)
            }
        case .picture(let n, let id, let at):
            guard let t = tab(id) else { return }
            Task {
                let l = at.link.map { [TerminalLink.parse($0)].compactMap(\.self) } ?? TerminalLink.readings(rows: at.rows, index: at.index, column: at.column, columns: at.columns)
                var name: String?
                if let (p, files) = await t.locate(l, at: (at.row, at.column)), !p.isDirectory, let d = await WebPicture.read(p.path, files) { name = TerminalPictures.shared.add(d) }
                peer.send(.picture(n, name))
            }
        case .past(let n, let id, let before, let after, let seen, let have):
            guard let t = tab(id) else { return }
            Task {
                // No answer from a server: the page asks again.
                switch await t.past(before: before, after: after, seen: seen, have: have) {
                case .said(let id, let p): peer.send(.past(n, id, p))
                case .rows(let r): peer.send(.rows(n, r))
                case .nothing: peer.send(.past(n, nil, nil))
                case nil: break
                }
            }
        case .reconnect(let id): if let t = tab(id), t.canReconnect, !WebAccess.shared.isReadOnly(t) { t.reconnect() }
        }
    }

    private func tab(_ id: UUID) -> SessionViewController? { WebAccess.tabs.first { $0.id == id } }
    private func show(_ t: SessionViewController) {
        // In the phone's list first.
        WebAccess.shared.look()
        peer.send(.opened(t.id))
    }

    // MARK: Typing (§21.9)

    /// A terminal this phone looks at, if it may type there.
    private func terminal(_ stream: UInt8) -> TerminalSurface? {
        guard let l = looking[stream], l.tab.isRunning, !WebAccess.shared.isReadOnly(l.tab),
              let s = l.tab.liveSurface, !s.port.isTakenOver else { return nil }
        return s
    }

    private var typing: Task<Void, Never>?
    private func inOrder(_ act: @escaping @MainActor () async -> Void) {
        let before = typing
        typing = Task { await before?.value; await act() }
    }

    private func type(_ stream: UInt8, _ n: Int, _ text: String, _ enter: Bool) {
        guard let t = terminal(stream) else { peer.send(.typed(n, false)); return }
        goBy(stream)
        inOrder { [peer] in
            if text.contains(where: { $0 == "\n" || $0 == "\t" }) { t.paste(text) } else { t.typeText(text) }
            peer.send(.typed(n, true))
            guard enter, let k = TerminalKey("enter") else { return }
            // A program that gets the text and Return at once may take both for a paste.
            try? await Task.sleep(for: .milliseconds(200))
            t.press(k)
        }
    }

    // MARK: Tabs opened on a device (§22.5)

    /// They are as large as the device has room for that looked or typed there last.
    private func goBy(_ stream: UInt8) {
        guard let l = looking[stream], l.tab.isLoose, let g = l.grid, l.tab.deviceGrid != g else { return }
        l.tab.deviceGrid = g
    }

    /// Fingers and mice act on a full-screen program of such a tab alone: one of the Mac's
    /// windows is for its own mouse.
    private func mouse(_ stream: UInt8, _ act: @escaping @MainActor (TerminalSurface) -> Void) {
        guard let t = terminal(stream), looking[stream]?.tab.isLoose == true, t.isAlternateScreen || t.isMouseCaptured else { return }
        goBy(stream)
        inOrder { act(t) }
    }

    /// Looking changes nothing here: a tab of a window keeps its size and its place (§21.4).
    private func open(_ number: UInt8, _ id: UUID, _ lines: Int, _ beside: Bool, _ grid: TerminalGrid?, _ marks: Bool) {
        if beside { end(number) } else { end() }
        guard let tab = tab(id) else { peer.send(.gone(stream: number)); return }
        Self.mirrors += 1
        let mirror = Self.mirrors
        let stream = WebStream(number: number, queue: peer.queue, send: { [peer] in peer.send($0) }, picture: { [weak self] g, brief in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.takePicture(number, mirror, g, brief) } }
        })
        looking[number] = Look(stream: stream, mirror: mirror, tab: tab, surface: tab.liveSurface, lines: lines, grid: grid, marks: (marks, nil, nil))
        goBy(number)
        stream.start()
    }

    func end() { for n in looking.keys { end(n) } }
    private func end(_ number: UInt8) {
        guard let l = looking.removeValue(forKey: number) else { return }
        l.stream.stop()
        l.surface?.endMirror(l.mirror)
    }

    func look(_ tabs: [WebTab], _ hosts: [WebHost], _ colors: WebColors) {
        if shown?.0 != tabs || shown?.1 != hosts || shown?.2 != colors {
            if let old = shown?.2, old != colors { looking.values.forEach { $0.stream.resized() } }
            shown = (tabs, hosts, colors)
            peer.send(.tabs(mac: DemoMode.localName, tabs: tabs, hosts: hosts, colors: colors))
        }
        for l in looking.values { follow(l) }
    }

    private func follow(_ l: Look) {
        let n = l.stream.number
        // tmux took it over (§15): its windows are the tabs now.
        if let c = l.tab.tmuxSession, l.tab.tmuxWindow == nil, !l.tab.isClosed {
            guard let first = c.allTabs.first else { return }
            end(n)
            peer.send(.opened(first.id, stream: n))
            return
        }
        if l.tab.isClosed || !WebAccess.tabs.contains(where: { $0 === l.tab }) {
            end(n)
            // Its tmux session was left: the tab that had entered it is back.
            if let g = l.tab.tmuxWindow?.controller.gateway, WebAccess.tabs.contains(where: { $0 === g }) { peer.send(.opened(g.id, stream: n)) } else { peer.send(.gone(stream: n)) }
        } else if l.tab.liveSurface !== l.surface {
            // Reconnected, or another pane of the tmux window.
            l.surface?.endMirror(l.mirror)
            looking[n]?.surface = l.tab.liveSurface
            l.stream.resized()
        }
    }

    private func takePicture(_ number: UInt8, _ mirror: Int, _ generation: Int, _ brief: Bool) {
        guard let l = looking[number], l.mirror == mirror else { return }
        guard let surface = l.surface else { l.stream.failed(generation); return }
        let stream = l.stream, main = MainScreen()
        Task {
            // On its way to another size: the picture is of that one.
            if let g = l.tab.deviceGrid { for _ in 0..<60 where surface.gridSize != (g.columns, g.rows) { try? await Task.sleep(for: .milliseconds(5)) } }
            let p = await surface.picture(lines: brief ? 0 : l.lines, id: mirror) { e in
                switch e {
                case .output(let d, let full):
                    stream.output(d, generation)
                    if !full, main.isMissing() { stream.mainScreenMissing() }
                case .outdated: stream.resized()
                }
            }
            guard looking[number]?.mirror == mirror, let p else {
                surface.endMirror(mirror)
                if looking[number]?.mirror == mirror { stream.failed(generation) }
                return
            }
            if p.isFullScreen { main.isLeftOut() }
            let head = WebReply.screen(stream: stream.number, columns: p.columns, rows: p.rows, more: p.hasMore && !brief && l.lines < WebRequest.lines.upperBound, colors: l.tab.ownColors.map { WebColors.Terminal($0.0, $0.1) }, marks: marks(number, p))
            stream.ready(generation, p.data, brief: brief && p.hasMore, first: head.json)
        }
    }

    // MARK: Beside the lines (§22.10)

    private func marks(_ number: UInt8, _ p: TerminalPicture) -> WebMarks? {
        guard let l = looking[number], l.marks.wanted, let total = p.total, !p.isFullScreen else { return nil }
        // Nothing is told while they are read: it would come before the picture.
        looking[number]?.marks.told = nil
        let s = l.liner, first = max(0, total - max(l.lines, p.rows)), m = s.marks(from: first, total: total), c = s.commandMarks(from: first)
        looking[number]?.marks = (true, Dictionary(uniqueKeysWithValues: c.commands.map { ($0.id, $0) }), c.waiting)
        return m
    }

    /// Only what is new or has ended.
    func tellMarks(of s: SessionViewController) {
        for (n, l) in looking where l.marks.wanted && l.liner === s {
            guard let told = l.marks.told, let total = s.liveSurface?.position?.total else { continue }
            let c = s.commandMarks(from: max(0, total - l.lines)), new = c.commands.filter { m in
                var old = told[m.id]
                old?.row = m.row
                return old != m
            }
            guard !new.isEmpty || c.waiting != l.marks.waiting else { continue }
            looking[n]?.marks = (true, Dictionary(uniqueKeysWithValues: c.commands.map { ($0.id, $0) }), c.waiting)
            peer.send(.commands(stream: n, WebMarks(commands: new.map { .init($0, total: total) }, waiting: c.waiting)))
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

extension WebMarks.Command {
    init(_ m: LineStamps.CommandMark, total: Int) {
        self.init(id: m.id, back: total - m.row, text: m.text, code: m.code, secs: m.seconds, above: m.above > 0 ? m.above : nil, runs: m.isRunning ? true : nil)
    }
}

extension TerminalGrid {
    init(_ g: WebRequest.Grid) { self.init(columns: g.columns, rows: g.rows) }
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
        if s.canReconnect { over = true }
        if WebAccess.shared.isReadOnly(s) { readOnly = true }
        if s.isLoose { loose = true }
        if s.isRunning, s.tmuxWindow == nil, !s.isAtPrompt { busy = true }
        if s.liveSurface?.readsSecret == true { secret = true }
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
