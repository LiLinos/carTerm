import AppKit
import ImageIO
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

    /// The devices that may look.
    private(set) var devices: [WebDevice]
    /// The digits that pair another one, while they are shown and good.
    private(set) var code: (digits: String, expires: Date, told: Bool)?
    private(set) var address = WebAddress.off
    /// Where the page is on this Mac; nil while off.
    private(set) var port: UInt16?
    private(set) var failure: String?
    /// The service's side of it: it has the devices' connections (§23.8).
    private var relay: WebRelay?
    private var line: ServiceWebLine?
    private var viewers: [UInt32: WebViewer] = [:]
    private var timer: Timer?
    /// carTerm is not slowed down for being in the background while a phone looks.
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
        devices = Self.defaults.data(forKey: "webDevices").flatMap { try? JSONDecoder().decode([WebDevice].self, from: $0) } ?? []
    }

    var isOn: Bool {
        get { Self.defaults.bool(forKey: "webAccess") }
        set {
            Self.defaults.set(newValue, forKey: "webAccess")
            if newValue { start() } else { stop() }
            WebAtLogin.set(goesOn)
            ServerPrograms.shared.tellHub()
        }
    }

    /// While this Mac is plugged in it does not go to sleep by itself: a phone that comes back
    /// after an hour would find nobody (§21.9).
    var staysAwake: Bool {
        get { Self.defaults.bool(forKey: "webStaysAwake") }
        set { Self.defaults.set(newValue, forKey: "webStaysAwake"); relay?.set(settings) }
    }

    /// The page goes on while carTerm is closed: the service answers it (§23.8).
    var goesOnAlone: Bool {
        get { Self.defaults.bool(forKey: "webWithoutCarTerm") }
        set {
            Self.defaults.set(newValue, forKey: "webWithoutCarTerm")
            tellAway()
            WebAtLogin.set(goesOn)
        }
    }
    var goesOn: Bool { isOn && goesOnAlone && KeptPrograms.shared.canStay }

    // MARK: On and off

    /// At launch: only when it is switched on.
    func startIfOn() {
        if isOn { start() }
        if goesOn { WebAtLogin.set(true) }
    }

    private var settings: WebRelay.Settings {
        .init(page: Bundle.main.resourcePath ?? "", lang: Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh" : "en",
              devices: isElsewhere ? there!.devices : devices, tailscale: tailscale, awake: staysAwake, hub: isElsewhere ? there!.url : nil)
    }
    /// Its command.
    var tailscale: String? {
        #if DEBUG
        // A stand-in: tests leave the author's Tailscale alone.
        if let p = UserDefaults.standard.string(forKey: "selfTestTailscale") { return FileManager.default.isExecutableFile(atPath: p) ? p : nil }
        if UserDefaults.standard.string(forKey: "selfTest") != nil || DemoMode.isOn { return nil }
        #endif
        return WebAddress.places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func start() {
        guard relay == nil else { return }
        failure = nil
        guard let service = KeptPrograms.shared.service else {
            failure = L("这个 carTerm 构建时没有带上网页访问")
            return changed()
        }
        let (events, tell) = AsyncStream.makeStream(of: WebRelay.Event?.self)
        let out = Outlet()
        let r = WebRelay(send: { out.send($0, $1) }, picture: WebPicture.file, event: { tell.yield($0) })
        relay = r
        address = .looking
        TerminalPictures.shared.isOn = true
        let first = settings.data
        Task {
            let line = await Task.detached { service.webLine(first, received: { r.received($0) }, over: { tell.yield(nil); tell.finish() }) }.value
            guard relay === r else { line?.close(); return }
            guard let line else { return lost(r, L("网页访问没能启动")) }
            self.line = line
            out.open(line)
            for await e in events {
                guard relay === r else { break }
                if let e { handle(e) } else { lost(r, L("网页访问意外停止")) }
            }
        }
        changed()
    }

    /// What is said before the line is there waits for it.
    private final class Outlet: @unchecked Sendable {
        private let lock = NSLock()
        private var line: ServiceWebLine?, waiting: [(Bool, Data)] = []
        func send(_ isBytes: Bool, _ d: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard let line else { waiting.append((isBytes, d)); return }
            if isBytes { line.send(bytes: d) } else { line.send(d) }
        }
        func open(_ l: ServiceWebLine) {
            lock.lock()
            defer { lock.unlock() }
            line = l
            for (isBytes, d) in waiting { if isBytes { l.send(bytes: d) } else { l.send(d) } }
            waiting = []
        }
    }

    /// The service has gone, or is another carTerm's: again in a while.
    private var losses = 0
    private func lost(_ r: WebRelay, _ why: String) {
        guard relay === r else { return }
        appLog.error("web access: \(why, privacy: .public)")
        end()
        losses += 1
        if losses > 2 { failure = why }
        changed()
        DispatchQueue.main.asyncAfter(deadline: .now() + min(30, Double(losses * losses))) {
            MainActor.assumeIsolated { if self.isOn, self.relay == nil { self.start() } }
        }
    }

    func stop() {
        // Switched off, and not only for now.
        relay?.away(nil)
        end()
        losses = 0
        failure = nil
        changed()
    }
    private func end() {
        for v in viewers.values { v.end() }
        viewers = [:]
        line?.close()
        line = nil
        relay = nil
        isTold = false
        TerminalPictures.shared.isOn = false
        port = nil
        address = .off
        code = nil
        phonesChanged()
        nobodyLooks()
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
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "A phone looks at carTerm")
            (looks, summaries) = (0, [:])
        }
    }

    private func changed() { NotificationCenter.default.post(name: Self.didChange, object: nil) }

    // MARK: Devices

    func remove(_ d: WebDevice) {
        if Hub.shared.page != nil {
            Task { await ServerPrograms.shared.page(ServerService.pageDrop(d.id)) }
            return
        }
        keep(devices.filter { $0.id != d.id })
        relay?.remove(d.id)
        changed()
    }
    private func keep(_ list: [WebDevice]) {
        devices = list
        if let d = try? JSONEncoder().encode(list) { Self.defaults.set(d, forKey: "webDevices") }
    }
    func isConnected(_ d: WebDevice) -> Bool { Hub.shared.page != nil ? way?.here.contains(d.id) == true : viewers.values.contains { $0.isHere && $0.peer.device == d.id } }

    /// New digits; those before them are void.
    func showCode() -> String {
        let digits = String(format: "%06d", Int.random(in: 0..<1_000_000)), expires = Date(timeIntervalSinceNow: 300)
        code = (digits, expires, false)
        if Hub.shared.page == nil { relay?.show(digits) } else {
            Task {
                await ServerPrograms.shared.page(ServerService.pageCode(digits))
                // This Mac is to know the new device as well, whatever window is open here.
                while code?.expires == expires { try? await Task.sleep(for: .seconds(2)); await ServerPrograms.shared.page(ServerService.page) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { MainActor.assumeIsolated { if self.code?.expires == expires { self.hideCode() } } }
        changed()
        return digits
    }
    func hideCode() {
        guard code != nil else { return }
        code = nil
        if Hub.shared.page == nil { relay?.show(nil) } else { Task { await ServerPrograms.shared.page(ServerService.pageCode(nil)) } }
        changed()
    }

    // MARK: On another machine (§23.11)

    /// What this Mac goes by while that one gives the page out: where it is, and the devices.
    private struct There: Codable, Equatable { var host: String, url: URL, devices: [WebDevice] }
    private var there: There? = defaults.data(forKey: "webThere").flatMap { try? JSONDecoder().decode(There.self, from: $0) } {
        didSet {
            guard there != oldValue else { return }
            Self.defaults.set(there.flatMap { try? JSONEncoder().encode($0) }, forKey: "webThere")
            // What it had for them goes: this Mac has its tabs alone now, or everything again.
            if there?.url != oldValue?.url { hosts = [] }
            relay?.set(settings)
            tellAway()
        }
    }
    /// As it said last; nil: it has not said anything yet.
    private(set) var way: WebWay?
    func hasPage(on t: SSHTarget) -> Bool { there?.host == t.value }
    private var isElsewhere: Bool { there != nil && there?.host == Hub.shared.page }

    /// The machine that has the service goes by another name here.
    func hubRenamed(_ new: String) { there?.host = new }
    /// Another machine has the service, or this Mac again.
    func hubChanged() {
        (way, code) = (nil, nil)
        there = nil
        changed()
    }
    /// The page there says how it stands; nil: there is none any more.
    func heard(_ w: WebWay?) {
        way = w
        // The digits have been used.
        if code != nil, w?.isPairing == false, code!.told { code = nil } else if w?.isPairing == true { code?.told = true }
        if let host = Hub.shared.page, case .ready(let u)? = w?.address { there = There(host: host, url: u, devices: w?.devices ?? []) } else if w == nil { there = nil } else if let d = w?.devices { there?.devices = d }
        changed()
    }
    /// Where this Mac's own page is, for the one there.
    var machines: WebMachines {
        var address = address
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTestWebDir") != nil, tailscale == nil, let port, let u = URL(string: "http://127.0.0.1:\(port)") { address = .ready(u) }
        #endif
        guard case .ready(let u) = address else { return .init(nil) }
        let m = Self.mark
        return .init(.init(id: macID, name: DemoMode.localName, url: u, shape: m.shape, color: m.color))
    }
    /// What this Mac is known by there, whatever its name or address.
    private(set) lazy var macID: String = {
        let i = Self.defaults.string(forKey: "webID") ?? UUID().uuidString
        Self.defaults.set(i, forKey: "webID")
        return i
    }()

    /// The page's own: wherever it is.
    var pageAddress: WebAddress { Hub.shared.page == nil ? address : way?.address ?? .looking }
    var pageDevices: [WebDevice] { Hub.shared.page == nil ? devices : way?.devices ?? there?.devices ?? [] }

    // MARK: Phones

    private func handle(_ e: WebRelay.Event) {
        switch e {
        case .ready(let p):
            port = p
            (losses, failure) = (0, nil)
            changed()
            catchUp()
        case .broken(let why):
            if let relay { lost(relay, why == "in use" ? L("另一个正在运行的 carTerm 已经打开了网页访问") : why) }
        case .address(let a):
            // Installed meanwhile, as the settings ask for: the service says every few seconds that it is not there.
            if a == .missing, tailscale != nil { relay?.set(settings) }
            guard address != a else { return }
            address = a
            changed()
            ServerPrograms.shared.tellHub()
        // Those of another machine are its own.
        case .devices(let list): if !isElsewhere { keep(list); changed() }
        case .used: code = nil; changed()
        case .peer(let p, let isHere):
            let v = viewers[p.id] ?? WebViewer(p)
            v.isHere = isHere
            viewers[p.id] = v
            phonesChanged()
            look()
            changed()
        case .request(let p, let r): viewers[p.id]?.handle(r)
        case .gone(let p):
            viewers.removeValue(forKey: p.id)?.end()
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
        let seen = Set(viewers.values.flatMap(\.tabs).map(\.id)), all = Self.tabs.filter { !isElsewhere || !$0.isOnServer || !Hub.shared.isPage($0.carrier) }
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
        let colors = paint.colors
        let hosts = hosts.map { var h = $0; h.detail = summaries[h.name] ?? ""; return h }
        for v in viewers.values {
            v.look(tabs, hosts, colors)
        }
    }

    // MARK: Hosts, and what may only be looked at (§21.9)

    private var looks = 0
    private var hosts: [WebHost] = []
    private var summaries: [String: String] = [:]

    /// The page of another machine has them itself.
    private func lookAtHosts() { hosts = isElsewhere ? [] : hostList() }
    private func hostList() -> [WebHost] {
        let ctx = AppContext.shared, registry = ctx.registry!
        return ctx.hostAliases().filter { !$0.hasPrefix(ContainerRef.namePrefix) }.compactMap { name in
            guard let t = ctx.target(for: name) else { return nil }
            if summaries[name] == nil {
                let known = DemoMode.summary(name)
                summaries[name] = known ?? ""
                if known == nil { Task { summaries[name] = await registry.effectiveConfig(for: t)?.summary ?? "" } }
            }
            return webHost(name, t)
        }
    }
    /// This Mac's.
    fileprivate static var mark: WebMark { shared.paint.mark(Machines.mac) }
    /// What has just been set there.
    func machinesChanged(_ names: String...) {
        for n in names { summaries[n] = nil }
        lookAtHosts()
        look()
        tellAway()
    }

    /// How the page looks: as this Mac, or by a theme of its own. The other way round nothing
    /// follows: no device changes how this Mac looks (§23.12).
    var pageTheme: String? {
        get { Self.defaults.string(forKey: "webTheme") }
        set { Self.defaults.set(newValue, forKey: "webTheme"); look(); tellAway() }
    }
    private var painted: (id: String, paint: PagePaint)?
    fileprivate var paint: PagePaint {
        guard let id = pageTheme else { return PagePaint(Palette.current, Palette.currentTheme) }
        if painted?.id != id { painted = (id, PagePaint(id)) }
        return painted!.paint
    }
    private func webHost(_ name: String, _ t: SSHTarget) -> WebHost {
        WebHost(name: name, detail: summaries[name] ?? "", mark: paint.mark(name), readOnly: AgentService.shared.isProduction(t) ? true : nil)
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

    // MARK: While carTerm is closed (§23.8)

    /// The service knows what to go by, and carTerm what happened before it was there.
    private var isTold = false

    /// Devices may have gone on until this moment.
    private func catchUp() {
        guard !isTold, let relay, let service = KeptPrograms.shared.service else { return }
        Task {
            let away = await Task.detached { service.left().away }.value
            guard self.relay === relay, !isTold else { return }
            KeptPrograms.shared.adopt(away)
            isTold = true
            tellAway()
        }
    }

    /// Something of what it has to know may have changed.
    func tellAway() { if isTold { relay?.away(goesOn ? kit() : nil) } }

    /// carTerm goes: from when this line is closed the service answers. `tabs`: their programs
    /// go on. nil: the page ends here.
    func leave(tabs: Bool) -> ServiceWebLine? {
        guard goesOn, let relay, let line else { stop(); return nil }
        // Else the service goes by what it had before.
        if isTold { relay.away(kit(tabs: tabs)) }
        self.line = nil
        end()
        return line
    }

    private func kit(tabs: Bool = true) -> WebAway {
        let ctx = AppContext.shared, engine = TerminalEngine.shared
        let common = engine.launch(command: "").environment
        func launch(_ command: String?, _ env: [String: String], _ directory: String?, _ status: String? = nil) -> WebAway.Launch {
            let l = engine.launch(command: command, environment: env, workingDirectory: directory)
            return .init(argv: l.argv, env: l.environment.filter { common[$0.key] != $0.value }, cwd: l.directory, status: status)
        }
        func look(_ t: TerminalTheme) -> WebAway.Look { let l = engine.look(t); return .init(foreground: l.foreground, background: l.background, dark: l.dark, name: l.name) }
        let status = (TerminalLaunch.newExitStatusFile() as NSString).deletingLastPathComponent + "/" + WebAway.sample
        let there: [WebAway.Host] = (isElsewhere ? [] : hostList()).compactMap { h in
            guard let t = ctx.target(for: h.name) else { return nil }
            var s = ctx.settings.hostSettings(for: h.name)
            s.remoteCommand = s.launchCommand.map(TmuxLaunch.plain)
            let style = ctx.style(for: t), theme = style.config?.theme
            let colors = theme.flatMap { x in style.palette.map { WebColors.Terminal($0, x) } }
            let l = TerminalLaunch(target: t, controlPath: ctx.controlPath, settings: s, exitStatusFile: status, sessionMarker: WebAway.sample)
            let ssh = SSHCommandLine.exec(t, controlPath: ctx.controlPath, command: WebAway.command)
            let see = SSHCommandLine.exec(t, controlPath: ctx.controlPath, command: WebAway.command, terminal: WebAway.sample)
            let files = SSHCommandLine.sftp(t, controlPath: ctx.controlPath, direct: ctx.registry.sftp(for: t).route == .direct)
            let lead = SSHCommandLine.lead(t, controlPath: ctx.controlPath, WebAway.command, WebAway.way).map { [$0.executable] + $0.arguments } ?? []
            let its = t.page?.at([])
            return .init(web: h, colors: colors, look: theme.map(look), reach: [ssh.executable] + ssh.arguments, sftp: [files.executable] + files.arguments, lead: lead,
                         own: its.map { [$0.executable] + $0.arguments } ?? [], launch: h.readOnly == true ? nil : launch(l.command, l.environment, nil, status),
                         see: h.readOnly == true ? nil : .init(argv: [see.executable] + see.arguments, env: l.environment, cwd: NSHomeDirectory(), status: nil))
        }
        let own: [WebAway.Tab] = !tabs ? [] : Self.tabs.compactMap { s in
            guard !isElsewhere || !s.isOnServer || !Hub.shared.isPage(s.carrier), let r = s.savedRun(times: false), let p = r.program else { return nil }
            return .init(id: p.id, web: WebTab(s), host: r.host, named: r.name != nil || p.fixedTitle != nil, colors: s.ownColors.map { .init($0.0, $0.1) }, status: p.exitStatusFile,
                         grid: s.deviceGrid.map { [$0.columns, $0.rows] }, tty: s.remoteTTY)
        }
        var words = ["here": DemoMode.localName, "ended": L("已结束"), "lost": L("已断开")]
        for (k, state, kind) in [("blocked", .blocked, nil), ("permission", .blocked, .permission), ("question", .blocked, .question), ("auth", .blocked, .auth), ("error", .error, nil),
                                 ("done", .done, nil), ("working", .working, nil)] as [(String, ProgramReport.State, ProgramReport.Kind?)] { words[k] = ProgramReport(state: state, kind: kind).words }
        let r = OutputHighlighter.rules
        return WebAway(mac: DemoMode.localName, mark: Self.mark, tabs: own, hosts: there, shell: launch(ctx.startCommand(on: nil).flatMap { TmuxLaunch.entersControlMode($0) ? nil : $0 } ?? DemoMode.localShellCommand, AgentService.shared.environment(tab: WebAway.sample), DemoMode.home),
                       env: common, colors: paint.colors, look: look(Palette.currentTheme), words: words,
                       rules: .init(on: HighlightSettings.isEnabled, full: HighlightSettings.fullScreen, pattern: r.pattern, groups: r.groups, names: r.names, entries: r.entries))
    }

    /// In the order of the windows and their tab strips, then those of no window.
    static var tabs: [SessionViewController] { (NSApp.delegate as? AppDelegate)?.everySession ?? [] }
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

    static let file: @Sendable (String) -> (type: String, data: Data)? = { name in
        guard let d = TerminalPictures.shared.data(name), let t = type(d) else { return nil }
        return (t, d)
    }

    private static let light = 1_500_000, side = 2560

    /// What the text around a place the page was tapped at may mean.
    static func links(_ at: WebRequest.Place) -> [TerminalLink] {
        at.link.map { [TerminalLink.parse($0)].compactMap(\.self) } ?? TerminalLink.readings(rows: at.rows, index: at.index, column: at.column, columns: at.columns)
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
    let peer: WebRelay.Peer
    /// Connected now, and not just away for a while.
    var isHere = true
    /// A tab on its way to the phone.
    private struct Look {
        /// Its number is that of the terminal's copy for this phone (`TerminalSurface.picture`).
        var stream: WebStream
        var mirror: Int { Int(stream.id) }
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
    private var shown: ([WebTab], [WebHost], WebColors, WebMark)?

    init(_ p: WebRelay.Peer) { peer = p }

    func handle(_ r: WebRequest) {
        switch r {
        case .open(let stream, let id, let lines, let beside, let g, let marks): open(stream, id, lines, beside, g.map(TerminalGrid.init), marks)
        case .size(let s, let g):
            looking[s]?.grid = TerminalGrid(g)
            goBy(s)
        case .close(let n): if let n { end(n) } else { end() }
        case .text(let s, let n, let text, let enter): type(s, n, text, enter)
        case .key(let s, let name):
            guard let k = TerminalKey(name, typed: true), let t = terminal(s) else { return }
            goBy(s)
            inOrder { t.press(k) }
        case .wheel(let s, let lines, let column, let row): mouse(s) { $0.wheel(lines: lines, column: column, row: row) }
        case .click(let s, let column, let row): mouse(s) { $0.click(column: column, row: row) }
        case .new(let host, let g, let like, let git):
            let ctx = AppContext.shared, other = like.flatMap(tab), target = other?.target ?? host.flatMap { ctx.hostAliases().contains($0) ? ctx.target(for: $0) : nil }
            guard like == nil || other != nil, host == nil || target != nil, target.map({ !AgentService.shared.isProduction($0) }) ?? true, let app = NSApp.delegate as? AppDelegate else { return }
            if let git {
                if let g { show(DeviceTabs.shared.show(git, on: target, TerminalGrid(g))) }
                return
            }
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
        case .past(let n, let id, let before, let after, let seen, let have):
            guard let t = tab(id) else { return }
            Task {
                // No answer from a server: the page asks again.
                if let p = await t.past(.init(before: before, after: after, seen: seen, have: have)) { peer.send(p.reply(n)) }
            }
        case .reconnect(let id): if let t = tab(id), t.canReconnect, !WebAccess.shared.isReadOnly(t) { t.reconnect() }
        // Files (§22.11).
        case .folder(let n, let id, let was, let host, let path, let tag):
            let t = id.flatMap(tab)
            Task { peer.send(.folder(await PageFiles.folder(n, tab: t, was: was, host: host, path: path, tag: tag))) }
        case .file(let n, let a):
            let t = a.tab.flatMap(tab)
            Task {
                var (r, picture) = await PageFiles.file(n, a, tab: t)
                r.name = picture.map(TerminalPictures.shared.add)
                peer.send(.file(r))
            }
        case .save(let n, let host, let path, let text, let tag, let crlf, let over):
            let device = WebAccess.shared.devices.first { $0.id == peer.device }?.name ?? ""
            Task { peer.send(.saved(await PageFiles.save(n, host: host, path, text, tag: tag, crlf: crlf, over: over, by: device))) }
        case .git(let n, let host, let asked, let tag): says(n, tag) { await PageFiles.git(asked, host: host) }
        case .ports(let n, let host, let tag): says(n, tag) { await PageFiles.ports(host: host) }
        case .port(let n, let host, let to, let path):
            Task {
                switch await PageFiles.lead(host: host) {
                case .success(let reach): peer.open(n, host: host, to: to, path: path, reach: reach)
                case .failure(let e): peer.send(.answer("port", n, ["why": .string(e.why)]))
                }
            }
        case .draft(let host, let path, let text, let tag): PageFiles.draft(host: host, path, text, tag: tag)
        // What is set there (§23.12).
        case .machine, .keep, .drop, .settings, .set:
            Task { if let a = await WebSettings.answer(r, device: peer.device) { peer.send(a) } }
        }
    }

    /// `tag`: what the page has already.
    private func says(_ n: Int, _ tag: String?, _ ask: @escaping () async -> WebSaid) {
        Task {
            var r = await ask()
            if tag != nil, r.tag == tag { (r.status, r.out, r.tag, r.same) = (nil, nil, nil, true) }
            r.n = n
            peer.send(.said(r))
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
        let stream = peer.stream(number) { [weak self] id, g, brief in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.takePicture(number, id, g, brief) } }
        }
        looking[number] = Look(stream: stream, tab: tab, surface: tab.liveSurface, lines: lines, grid: grid, marks: (marks, nil, nil))
        goBy(number)
    }

    func end() { for n in looking.keys { end(n) } }
    private func end(_ number: UInt8) {
        guard let l = looking.removeValue(forKey: number) else { return }
        l.stream.stop()
        l.surface?.endMirror(l.mirror)
    }

    func look(_ tabs: [WebTab], _ hosts: [WebHost], _ colors: WebColors) {
        let mark = WebAccess.mark
        if shown?.0 != tabs || shown?.1 != hosts || shown?.2 != colors || shown?.3 != mark {
            if let old = shown?.2, old != colors { looking.values.forEach { $0.stream.resized() } }
            shown = (tabs, hosts, colors, mark)
            peer.send(.tabs(mac: DemoMode.localName, mark: mark, tabs: tabs, hosts: hosts, colors: colors))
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

    private func takePicture(_ number: UInt8, _ id: UInt32, _ generation: UInt32, _ brief: Bool) {
        guard let l = looking[number], l.stream.id == id else { return }
        guard let surface = l.surface else { l.stream.failed(generation); return }
        let stream = l.stream, mirror = l.mirror, main = MainScreen()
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

/// The colours of the page: the same always, or by night and by day.
@MainActor
struct PagePaint {
    private let looks: [(palette: Palette, appearance: NSAppearance)]
    let colors: WebColors

    init(_ p: Palette, _ t: TerminalTheme) { (looks, colors) = ([(p, NSApp.effectiveAppearance)], WebColors(p, t)) }
    /// A theme's, whatever this Mac's is: some of its colours are the system's, and those differ
    /// by day and by night.
    init(_ id: String) {
        let auto = id == TerminalTheme.automaticID, themes = auto ? [TerminalTheme.carTermDark, .carTermLight] : [TerminalTheme.named(id)]
        var both: [(Palette, NSAppearance)] = [], all: [WebColors] = []
        for t in themes {
            let a = NSAppearance(named: t.isDark ? .darkAqua : .aqua)!
            a.performAsCurrentDrawingAppearance {
                let p = Palette(theme: t)
                both.append((p, a))
                all.append(WebColors(p, t))
            }
        }
        var c = all[0]
        if auto { c.light = .init(all[1]) }
        (looks, colors) = (both, c)
    }

    func mark(_ key: String) -> WebMark {
        let tag = AppContext.shared.settings.hostSettings(for: key).color
        var shape = "", all: [String] = []
        for l in looks {
            l.appearance.performAsCurrentDrawingAppearance {
                let m = HostMark(key, tag: tag, palette: l.palette)
                shape = "\(m.shape)"
                all.append(m.color.webHex)
            }
        }
        return .init(shape: shape, color: all[0], light: all.count > 1 && all[1] != all[0] ? all[1] : nil)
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
        // On a device "this Mac" would be another one.
        let machine = s.isLocal ? DemoMode.localName : s.displayName, where_ = [machine, s.tmuxLabel].compactMap { $0 }.joined(separator: " · ")
        self.init(id: s.id, title: s.plainTitle == s.displayName ? machine : s.plainTitle, place: where_)
        let m = WebAccess.shared.paint.mark(Machines.key(s.target))
        (host, shape, color, light) = (s.target?.value, m.shape, m.color, m.light)
        if title == where_, let d = s.currentDirectory { place = s.isLocal ? (d as NSString).abbreviatingWithTildeInPath : d }
        if s.isLive == false || !s.isRunning { broken = s.stateText }
        if s.canReconnect { over = true }
        if WebAccess.shared.isReadOnly(s) { readOnly = true }
        if s.isLoose { loose = true }
        if s.isOnce { once = true }
        if s.mayUseKey { key = s.target?.value }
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
