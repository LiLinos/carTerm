// Portions adapted from Ghostty (macos/Sources/Ghostty/Ghostty.App.swift) at 5ebe501a.
// Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors. MIT License.

import AppKit
import Carbon
import GhosttyKit

/// Owns the single `ghostty_app_t` for the process and creates surfaces. Main-thread only.
/// This is the module boundary of technical-design.md §4.5: no GhosttyKit type is public.
@MainActor
public final class TerminalEngine {
    public static let shared = TerminalEngine()

    /// Actions libghostty targets at the app (Cmd+Q binding, Cmd+N with no focused surface).
    public var onAppAction: ((TerminalAppAction) -> Void)?

    private var app: ghostty_app_t?
    /// Kept alive for the app's lifetime, as upstream does; replaced on `apply`.
    private var config: ghostty_config_t?
    /// What `config` was made from.
    private var applied: TerminalConfig?
    private var surfaces: [ObjectIdentifier: Weak] = [:]
    private var secureInputEnabled = false

    private struct Weak { weak var surface: TerminalSurface? }

    private init() {}

    public var isStarted: Bool { app != nil }

    /// libghostty's version string (shown in the About window).
    public private(set) var version = ""

    /// Initialises libghostty with `config`. Call once, before creating surfaces.
    public func start(config initial: TerminalConfig) {
        guard app == nil else { return }
        // Where libghostty finds shell-integration/ (release builds read this variable).
        // Our bundle ships only carTerm's own zsh script there (technical-design.md §4.4).
        // CARTERM_NO_SHELL_INTEGRATION=1 turns it off (comparison runs, troubleshooting).
        if ProcessInfo.processInfo.environment["CARTERM_NO_SHELL_INTEGRATION"] == nil,
           let res = Bundle.main.resourceURL?.appendingPathComponent("ghostty", isDirectory: true),
           FileManager.default.fileExists(atPath: res.appendingPathComponent("shell-integration/zsh/.zshenv").path) {
            setenv("GHOSTTY_RESOURCES_DIR", res.path, 1)
        }
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            fatalError("ghostty_init failed")
        }
        let info = ghostty_info()
        let version = String(
            decoding: UnsafeRawBufferPointer(start: info.version, count: Int(info.version_len)), as: UTF8.self)
        engineLog.info("libghostty \(version, privacy: .public)")
        self.version = version

        guard let cfg = makeConfig(initial) else { fatalError("ghostty_config_new failed") }
        config = cfg
        applied = initial

        var runtime = ghostty_runtime_config_s(
            userdata: Unmanaged.passUnretained(self).toOpaque(),
            supports_selection_clipboard: false,
            wakeup_cb: { ud in TerminalEngine.wakeup(ud) },
            action_cb: { app, target, action in TerminalEngine.action(app, target, action) },
            read_clipboard_cb: { ud, loc, state, mimes, len, list in
                TerminalEngine.readClipboard(ud, loc, state, mimes, len, list)
            },
            confirm_read_clipboard_cb: { ud, confirm, state, req in
                TerminalEngine.confirmReadClipboard(ud, confirm, state, req)
            },
            write_clipboard_cb: { ud, loc, content, len, confirm in
                TerminalEngine.writeClipboard(ud, loc, content, len, confirm)
            },
            close_surface_cb: { ud, alive in TerminalEngine.closeSurface(ud, alive) }
        )
        guard let app = ghostty_app_new(&runtime, cfg) else { fatalError("ghostty_app_new failed") }
        self.app = app
        ghostty_app_set_focus(app, NSApp.isActive)

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if let a = TerminalEngine.shared.app { ghostty_app_set_focus(a, true) } }
        }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if let a = TerminalEngine.shared.app { ghostty_app_set_focus(a, false) } }
        }
        nc.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if let a = TerminalEngine.shared.app { ghostty_app_keyboard_changed(a) } }
        }
    }

    /// Regenerates the config file and applies it to the app and every live surface that has
    /// no configuration of its own.
    public func apply(config new: TerminalConfig) {
        // Each update makes libghostty tell programs that subscribed (mode 2031) light or dark
        // again, changed or not (§4.10): only a real change is applied.
        guard new != applied, let app, let cfg = makeConfig(new) else { return }
        let live = surfaces.values.compactMap(\.surface)
        // Light or dark first, so that the reports the update causes say it.
        for s in live {
            let dark = own[ObjectIdentifier(s)]?.config.theme.isDark ?? new.theme.isDark
            s.applyConfig { $0.schemeChanging(dark: dark) }
        }
        // libghostty hands the app's configuration to every surface, also those with one of
        // their own (§18.2): only they get theirs again.
        ghostty_app_update_config(app, cfg)
        for s in live {
            if let mine = own[ObjectIdentifier(s)]?.handle { s.applyConfig { $0.updateConfig(mine) } }
        }
        if let old = config { ghostty_config_free(old) }
        config = cfg
        applied = new
    }

    /// Configurations that single terminals have instead of the app's (profiles, §18).
    private var own: [ObjectIdentifier: (config: TerminalConfig, handle: ghostty_config_t)] = [:]

    /// Gives one terminal a configuration of its own (its profile's colours and font); nil
    /// puts it back on the app's.
    public func setConfig(_ new: TerminalConfig?, for surface: TerminalSurface) {
        let key = ObjectIdentifier(surface)
        if let new {
            if own[key]?.config == new { return }
            guard let cfg = makeConfig(new, file: "ghostty-profile.conf") else { return }
            surface.applyConfig { $0.schemeChanging(dark: new.theme.isDark); $0.updateConfig(cfg) }
            if let old = own[key] { ghostty_config_free(old.handle) }
            own[key] = (new, cfg)
        } else if let old = own.removeValue(forKey: key) {
            if let config, let applied {
                surface.applyConfig { $0.schemeChanging(dark: applied.theme.isDark); $0.updateConfig(config) }
            }
            ghostty_config_free(old.handle)
        }
    }

    /// Creates a terminal running `command` (see `SSHCommandLine.terminalCommand`); nil runs
    /// the user's local login shell.
    /// A terminal running `command` (nil: the user's login shell) on a pseudo-terminal of
    /// carTerm's own (technical-design.md §4.7).
    /// `workingDirectory`: where the process starts (default: home). login(1) with `-l` keeps it.
    /// `id`: what the program is known by if it outlives this run (technical-design.md §20).
    /// `onServer`: a server may keep what runs in it (§23.7).
    public func makeSurface(command: String?, environment: [String: String] = [:], initialInput: String? = nil,
                            workingDirectory: String? = nil, grid: TerminalGrid? = nil, id: UUID = UUID(), onServer: Bool = false) -> TerminalSurface? {
        guard let app else { return nil }
        let bridge = HostIOBridge()
        let view = SurfaceView(app: app, hostIO: bridge)
        guard let raw = view.surface else { view.free(); return nil }
        bridge.attach(surface: raw)
        var size = bridge.size
        // The program begins at the size it will have: libghostty's own word comes later.
        if let grid { view.fixedGrid = grid; (size.cols, size.rows) = (UInt16(grid.columns), UInt16(grid.rows)) }
        guard let program = programs.start(ProgramRequest(command: command, environment: environment, directory: workingDirectory, size: size, id: id)) else {
            engineLog.error("pty spawn failed: \(String(cString: strerror(errno)), privacy: .public)")
            view.free()
            return nil
        }
        bridge.attach(program: program)
        let surface = finish(view, bridge)
        remember(program, bridge)
        if onServer { watchForPast(view, bridge) }
        start(program, view, bridge)
        if let initialInput { program.write(Data(initialInput.utf8)) }
        return surface
    }

    private func watchForPast(_ view: SurfaceView, _ bridge: HostIOBridge) {
        let viewRef = MainThreadRef(view)
        bridge.watchForPast(missing: Data("\u{1B}[2m\(L("（原来的程序已经不在了，这是新开的终端）"))\u{1B}[0m\r\n".utf8), front: { said in
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = viewRef.value?.emit?(.inFront(said)) } }
        }) { what, begins in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // As for a program that is taken over (`adoptSurface`): nothing in it is news.
                    if begins { viewRef.value?.isReplaying = true; return }
                    if what == .back { TerminalEngine.shared.tick(); viewRef.value?.isReplaying = false }
                    _ = viewRef.value?.emit?(.onServer(what))
                    _ = viewRef.value?.emit?(.output)
                }
            }
        }
    }

    private func start(_ program: any TerminalProgram, _ view: SurfaceView, _ bridge: HostIOBridge, first: (@Sendable () -> Data)? = nil) {
        // Touched only on the main queue (below); the box just carries it across threads.
        let viewRef = MainThreadRef(view)
        program.start(first: first, midway: bridge.isMidway, waiting: { bridge.waiting($0) }, alone: {
            // What was on its way is lost: a full-screen program draws again.
            bridge.resizeChild(redrawing: bridge.modesNow?().full ?? false)
        }, output: { bytes in
            bridge.output(bytes, write: Self.write)
        }, exit: { code, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { viewRef.value?.emit?(.childExited(code: UInt32(bitPattern: code))) }
            }
        })
    }

    // MARK: Programs that outlive carTerm (technical-design.md §20)

    /// Who runs the programs of the terminals (§23.8).
    private var programs: any ProgramHost { local }
    private let local = LocalPrograms(version: version, integrationDir: shellIntegrationDir)

    /// Holds every terminal made from now on; nil: programs end with carTerm.
    public var keeper: ProgramKeeper? {
        didSet {
            local.keeper = keeper
            keeper?.onRestart = {
                DispatchQueue.main.async { MainActor.assumeIsolated { TerminalEngine.shared.keepAgain() } }
            }
        }
    }

    /// How a terminal's program is started, for whoever does it while carTerm is closed (§23.8).
    public func launch(command: String?, environment: [String: String] = [:], workingDirectory: String? = nil) -> (argv: [String], environment: [String: String], directory: String) {
        local.launch(command, environment, in: workingDirectory)
    }

    /// Runs the programs of terminals while it is on; nil: this carTerm has none (§23.8).
    public var service: ProgramService? { didSet { local.service = service } }

    /// The keeper gets the terminal, and memory for its last output.
    private func remember(_ program: any TerminalProgram, _ bridge: HostIOBridge) {
        guard programs.wantsMemory else { return }
        let m = TerminalMemory.forOutput()
        bridge.remember(in: m)
        program.keep(m)
    }

    private func keepAgain() {
        for s in surfaces.values.compactMap(\.surface) { s.keepAgain() }
    }

    /// The terminal of a program an earlier run left; `showing`: with what it showed. Its view
    /// is to get its place in a window right after: the program goes on once it has its size.
    public func adoptSurface(_ held: LeftProgram, showing: Bool = true, grid: TerminalGrid? = nil, onServer: Bool = false) -> AdoptedTerminal? {
        guard let app else { return nil }
        let bridge = HostIOBridge()
        let view = SurfaceView(app: app, hostIO: bridge)
        guard let raw = view.surface else { view.free(); return nil }
        bridge.attach(surface: raw)
        view.fixedGrid = grid
        let surface = finish(view, bridge)
        var content = held.memory.flatMap { TerminalMemory.content(of: $0) }
        held.memory.map { _ = Darwin.close($0) }
        // The service knows what came after the screen that was handed over, and when that is
        // missing, what the terminal shows (§23.8).
        var isScreen = false
        if case .screen? = content { isScreen = true }
        guard let (program, past) = programs.adopt(held, want: !showing ? .nothing : isScreen ? .rest : .picture) else { surface.close(); return nil }
        if past?.what == .picture {
            if case .screen(let s)? = content { for r in s.reports { view.emit?(.programStatus(r)) } }
            content = nil
        }
        var size = (columns: 0, rows: 0), unfinished = Data()
        // Without its picture, a program is made to draw again.
        var redraws = !showing || content == nil
        switch content {
        case .screen(let s)?:
            size = (s.columns, s.rows)
            unfinished = s.unfinished
            #if DEBUG
            surface.adoptedForTests = s
            #endif
            surface.highlighter?.resume(s.state, pen: (s.full ?? s.main).pen, marks: s.marks)
            view.resume(typed: s.typed)
            for r in s.reports { view.emit?(.programStatus(r)) }
        case .output(let o)?:
            size = (o.columns, o.rows)
            redraws = redraws || o.state.full
            surface.highlighter?.resume(o.state)
        case nil:
            if let past, past.what == .picture { size = past.size; redraws = false }
        }
        // What it showed is no news: it rings no bell, sends no notification, copies nothing.
        view.isReplaying = true
        let viewRef = MainThreadRef(view)
        remember(program, bridge)
        if onServer { watchForPast(view, bridge) }
        DispatchQueue.main.async { bridge.placed() }
        start(program, view, bridge) { [size, unfinished, redraws, content, front = past?.front] in
            bridge.waitForGrid(columns: size.columns, rows: size.rows, limit: 0.6)
            let now = bridge.size
            // Without its picture, still on the screen and in the modes the program thinks it is.
            switch content {
            case .screen(let s)?: bridge.replay(showing ? s.sequences(columns: Int(now.cols), rows: Int(now.rows)) : TerminalOutput(s.state).sequences)
            case .output(let o)?: bridge.replay(showing ? o.sequences : TerminalOutput(o.state).sequences)
            case nil: break
            }
            var unfinished = unfinished
            if let past, past.length > 0 {
                let start = ContinuousClock.now
                unfinished = bridge.catchUp(past.what == .rest ? unfinished + past.bytes() : TerminalScreen.following(past.bytes(), palette: [:]))
                engineLog.info("\(past.length) bytes (\(past.what.rawValue, privacy: .public)) of the time away in \(String(describing: ContinuousClock.now - start), privacy: .public)")
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    TerminalEngine.shared.tick()
                    viewRef.value?.isReplaying = false
                    // For the time column, which has let everything pass until now.
                    viewRef.value?.emit?(.output)
                    front.map { viewRef.value?.emit?(.inFront($0)) }
                }
            }
            // From here on what is typed reaches the program, and it learns of a new size.
            bridge.attach(program: program)
            bridge.resizeChild(redrawing: redraws)
            return unfinished
        }
        guard case .screen? = content, showing else { return AdoptedTerminal(surface: surface, added: nil) }
        return AdoptedTerminal(surface: surface, added: past == nil ? (0, []) : past?.written)
    }

    /// What a program is told of a terminal while no carTerm shows it.
    func look(of surface: TerminalSurface) -> TerminalLook { look((own[ObjectIdentifier(surface)]?.config ?? applied)?.theme ?? .defaultDark) }
    public func look(_ t: TerminalTheme) -> TerminalLook {
        func rgb(_ s: String) -> [Int] { let c = Int(s.drop { $0 == "#" }, radix: 16) ?? 0; return [c >> 16 & 255, c >> 8 & 255, c & 255] }
        return TerminalLook(foreground: rgb(t.foreground ?? "#ffffff"), background: rgb(t.background ?? "#282c34"), dark: t.isDark, name: "ghostty " + Self.version)
    }

    /// Every reader stops between two reads: what programs print from now on stays for the
    /// next run (§20.3).
    public func stopReading() { programs.stopReading() }
    /// Quitting, with programs left behind: the rest end, as at any quit (the connection to a
    /// tmux session, a closed tab that could have been taken back). The service would keep
    /// them, as after a crash.
    public func closeWhatIsNotHandedOver() {
        for s in surfaces.values.compactMap(\.surface) where !s.isHandedOver { s.close() }
    }

    /// The colours of a terminal's table, for putting an export back on the theme.
    func palette(of surface: TerminalSurface) -> [UInt32: Int] {
        guard let theme = (own[ObjectIdentifier(surface)]?.config ?? applied)?.theme else { return [:] }
        var table: [UInt32: Int] = [:]
        for line in theme.configLines where line.hasPrefix("palette = ") {
            let f = line.dropFirst(10).split(separator: "=")
            guard f.count == 2, let i = Int(f[0]), let c = UInt32(f[1].drop { $0 == "#" }, radix: 16), table[c] == nil else { continue }
            table[c] = i
        }
        return table
    }

    /// A terminal with no process of its own: a tmux pane (technical-design.md §15.3). Its
    /// output is written through the returned feed; what the terminal produces (keys, paste,
    /// mouse reports, answers to queries) goes to `input`, and its grid to `resized`, both on
    /// libghostty's IO thread.
    public func makeDetachedSurface(input: @escaping @Sendable (Data) -> Void,
                                    resized: @escaping @Sendable (_ cols: Int, _ rows: Int) -> Void) -> (TerminalSurface, TerminalFeed)? {
        guard let app else { return nil }
        let bridge = HostIOBridge()
        bridge.sink = input
        bridge.onResize = { c, r in resized(Int(c), Int(r)) }
        let view = SurfaceView(app: app, hostIO: bridge)
        guard let raw = view.surface else { view.free(); return nil }
        bridge.attach(surface: raw)
        return (finish(view, bridge), TerminalFeed(bridge: bridge))
    }

    nonisolated static func write(_ s: UnsafeMutableRawPointer, _ b: UnsafeRawBufferPointer) {
        if let base = b.baseAddress { ghostty_surface_write_buffer(s, base.assumingMemoryBound(to: UInt8.self), UInt(b.count)) }
    }

    nonisolated static func replay(_ s: UnsafeMutableRawPointer, _ b: UnsafeRawBufferPointer) {
        if let base = b.baseAddress { ghostty_surface_write_buffer_replay(s, base.assumingMemoryBound(to: UInt8.self), UInt(b.count)) }
    }

    /// What every terminal gets, whoever supplies its bytes: output colouring and the
    /// coalesced "output" event.
    private func finish(_ view: SurfaceView, _ bridge: HostIOBridge) -> TerminalSurface {
        // Output colouring (§4.8), one stream state per terminal.
        let highlighter = OutputHighlighter()
        let style = OutputStyleBox()
        bridge.transform = { bytes in
            // The terminal's own rules (its profile's, §18.2), else the app's.
            guard let s = style.value else { return highlighter.process(bytes, colours: HighlightSettings.isEnabled) }
            return highlighter.process(bytes, colours: HighlightSettings.isEnabled,
                                       triggers: (s.highlights.filter { !TriggerTap.isSlow($0.id) }, s.lines, s.partial))
        }
        bridge.transformPast = { bytes, recent in
            let rules = style.value.map { $0.highlights.filter { !TriggerTap.isSlow($0.id) } } ?? TriggerTap.current.highlights
            return highlighter.processPast(bytes, colours: recent && HighlightSettings.isEnabled, highlights: recent ? rules : [])
        }
        bridge.modesNow = { highlighter.outputState }
        bridge.isMidway = { highlighter.isMidway }
        bridge.savedCursors = { highlighter.savedCursors }
        bridge.promptBegins = { highlighter.promptBegins() }
        bridge.promptEnd = { highlighter.promptEnd }
        highlighter.shellInFront = { [weak bridge] in bridge?.itsProgram?.shellInFront ?? false }
        let surface = TerminalSurface(surfaceView: view)
        surface.highlighter = highlighter
        view.commandMarks = { highlighter.commandMarks }
        view.isFullScreen = { highlighter.isAlternateScreen }
        surface.outputStyleBox = style
        let viewRef = MainThreadRef(view)
        // "output" for the timestamp column (§4.9): at most every 100 ms.
        let pending = OutputCoalescer()
        bridge.afterOutput = {
            guard pending.arm() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                pending.disarm()
                MainActor.assumeIsolated { viewRef.value?.emit?(.output) }
            }
        }
        bridge.onRedrawn = { DispatchQueue.main.async { MainActor.assumeIsolated { viewRef.value?.emit?(.redrawn) } } }
        bridge.onProgramReport = { r in
            DispatchQueue.main.async { MainActor.assumeIsolated { viewRef.value?.emit?(.programStatus(r)) } }
        }
        surfaces[ObjectIdentifier(surface)] = Weak(surface: surface)
        // Light/dark reports say the terminal's colours (§4.10).
        if let applied { view.setScheme(dark: applied.theme.isDark) }
        return surface
    }

    /// libghostty's version, for TERM_PROGRAM_VERSION.
    static let version: String = {
        let i = ghostty_info()
        return String(decoding: UnsafeRawBufferPointer(start: i.version, count: Int(i.version_len)), as: UTF8.self)
    }()

    /// `<resources>/shell-integration`, when shell integration is on (GHOSTTY_RESOURCES_DIR set at start).
    static var shellIntegrationDir: String? {
        ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"].map { $0 + "/shell-integration" }
    }

    func surfaceClosed(_ s: TerminalSurface) {
        if let old = own.removeValue(forKey: ObjectIdentifier(s)) { ghostty_config_free(old.handle) }
        surfaces[ObjectIdentifier(s)] = nil
    }

    /// technical-design.md §4.4: our own config file, never the user's Ghostty config.
    private func makeConfig(_ c: TerminalConfig, file: String = "ghostty.conf") -> ghostty_config_t? {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/carTerm", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Read once, here: a profile's file is only a way to hand libghostty the text.
        let path = dir.appendingPathComponent(file)
        do { try c.render().write(to: path, atomically: true, encoding: .utf8) } catch {
            engineLog.error("writing ghostty.conf failed: \(error.localizedDescription, privacy: .public)")
        }
        guard let cfg = ghostty_config_new() else { return nil }
        path.path.withCString { ghostty_config_load_file(cfg, $0) }
        ghostty_config_finalize(cfg)
        for i in 0..<ghostty_config_diagnostics_count(cfg) {
            let d = ghostty_config_get_diagnostic(cfg, i)
            engineLog.warning("config: \(String(cString: d.message), privacy: .public)")
        }
        return cfg
    }

    func tick() {
        if let app { ghostty_app_tick(app) }
    }

    // MARK: C callbacks

    /// May be called from any thread. Only posts one tick to the main queue (CLAUDE.md).
    nonisolated static func wakeup(_ userdata: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { TerminalEngine.shared.tick() }
        }
    }

    nonisolated static func surfaceView(_ surface: ghostty_surface_t?) -> SurfaceView? {
        guard let surface, let ud = ghostty_surface_userdata(surface) else { return nil }
        return Unmanaged<SurfaceView>.fromOpaque(ud).takeUnretainedValue()
    }

    nonisolated static func surfaceView(userdata: UnsafeMutableRawPointer?) -> SurfaceView? {
        guard let userdata else { return nil }
        return Unmanaged<SurfaceView>.fromOpaque(userdata).takeUnretainedValue()
    }

    /// Called synchronously inside tick or a surface API call (main thread). Copies the
    /// payload, then hands it to the view. Anything that needs to read surface state back
    /// is deferred one main-queue turn by the view.
    nonisolated static func action(
        _ app: ghostty_app_t, _ target: ghostty_target_s, _ action: ghostty_action_s
    ) -> Bool {
        guard Thread.isMainThread else {
            engineLog.fault("action_cb off main thread, tag \(action.tag.rawValue)")
            return false
        }
        return MainActor.assumeIsolated {
            let view: SurfaceView? =
                target.tag == GHOSTTY_TARGET_SURFACE ? surfaceView(target.target.surface) : nil
            return handle(action, view: view)
        }
    }

    private static func handle(_ action: ghostty_action_s, view: SurfaceView?) -> Bool {
        let a = action.action
        if view?.isReplaying == true {
            switch action.tag {
            case GHOSTTY_ACTION_RING_BELL, GHOSTTY_ACTION_DESKTOP_NOTIFICATION, GHOSTTY_ACTION_COMMAND_FINISHED,
                 GHOSTTY_ACTION_OPEN_URL, GHOSTTY_ACTION_PROGRESS_REPORT: return true
            default: break
            }
        }
        let emit: (TerminalEvent) -> Bool = { e in
            guard let view, let f = view.emit else { return false }
            f(e)
            return true
        }
        switch action.tag {
        case GHOSTTY_ACTION_PWD:
            return emit(.pwdChanged(String(cString: a.pwd.pwd)))

        case GHOSTTY_ACTION_SET_TITLE:
            return emit(.titleChanged(String(cString: a.set_title.title)))

        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // Handled: the host shows its own reconnect bar instead of libghostty's message.
            return emit(.childExited(code: a.child_exited.exit_code))

        case GHOSTTY_ACTION_RING_BELL:
            return emit(.bell)

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            let n = a.desktop_notification
            return emit(.desktopNotification(title: String(cString: n.title), body: String(cString: n.body)))

        case GHOSTTY_ACTION_CELL_SIZE:
            view?.cellSizeChanged(width: a.cell_size.width, height: a.cell_size.height)
            return true

        case GHOSTTY_ACTION_INITIAL_SIZE, GHOSTTY_ACTION_SIZE_LIMIT, GHOSTTY_ACTION_CONFIG_CHANGE, GHOSTTY_ACTION_COLOR_CHANGE:
            return true

        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            let l = a.mouse_over_link
            let url = String(decoding: UnsafeRawBufferPointer(start: l.url, count: Int(l.len)), as: UTF8.self)
            view?.linkHovered(url.isEmpty ? nil : url)
            return true

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            view?.setCursorShape(a.mouse_shape)
            return true

        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            if a.mouse_visibility == GHOSTTY_MOUSE_HIDDEN { NSCursor.setHiddenUntilMouseMoves(true) }
            return true

        case GHOSTTY_ACTION_OPEN_URL:
            let u = a.open_url
            let str = String(decoding: UnsafeRawBufferPointer(start: u.url, count: Int(u.len)), as: UTF8.self)
            // The owner knows the host: a path means a file there, not on this Mac. It asks
            // before anything but a web page is opened, too. Always taken: libghostty would
            // open the link itself.
            view?.linkOpened(str)
            return true

        case GHOSTTY_ACTION_SECURE_INPUT:
            shared.setSecureInput(a.secure_input)
            return true

        case GHOSTTY_ACTION_NEW_TAB:
            return emit(.newTabRequested)

        case GHOSTTY_ACTION_NEW_WINDOW:
            if emit(.newWindowRequested) { return true }
            shared.onAppAction?(.newWindow)
            return true

        case GHOSTTY_ACTION_CLOSE_TAB:
            return emit(.closeTabRequested)

        case GHOSTTY_ACTION_CLOSE_WINDOW:
            return emit(.closeWindowRequested)

        case GHOSTTY_ACTION_GOTO_TAB:
            let raw = a.goto_tab.rawValue
            let target: TabTarget
            switch raw {
            case GHOSTTY_GOTO_TAB_PREVIOUS.rawValue: target = .previous
            case GHOSTTY_GOTO_TAB_NEXT.rawValue: target = .next
            case GHOSTTY_GOTO_TAB_LAST.rawValue: target = .last
            default: target = .index(Int(raw))
            }
            return emit(.gotoTab(target))

        case GHOSTTY_ACTION_COMMAND_FINISHED:
            let c = a.command_finished
            return emit(.commandFinished(exitCode: c.exit_code < 0 ? nil : Int(c.exit_code),
                                         seconds: Double(c.duration) / 1e9))

        case GHOSTTY_ACTION_START_SEARCH:
            let p: UnsafePointer<CChar>? = a.start_search.needle
            let needle = p.map { String(cString: $0) } ?? ""
            return emit(.searchStarted(needle: needle.isEmpty ? nil : needle))

        case GHOSTTY_ACTION_END_SEARCH:
            return emit(.searchEnded)

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            let t = a.search_total.total
            return emit(.searchTotal(t < 0 ? nil : Int(t)))

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            let s = a.search_selected.selected
            return emit(.searchSelected(s < 0 ? nil : Int(s)))

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            let r = a.progress_report
            let v: Int? = r.progress < 0 ? nil : Int(r.progress)
            let p: TerminalProgress = switch r.state {
            case GHOSTTY_PROGRESS_STATE_REMOVE: .remove
            case GHOSTTY_PROGRESS_STATE_SET: v.map { .value($0) } ?? .indeterminate
            case GHOSTTY_PROGRESS_STATE_ERROR: .error(v)
            case GHOSTTY_PROGRESS_STATE_PAUSE: .paused(v)
            default: .indeterminate
            }
            return emit(.progress(p))

        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
            return emit(.zoomRequested)

        case GHOSTTY_ACTION_SCROLLBAR:
            let b = a.scrollbar
            return emit(.scrollbar(total: Int(b.total), offset: Int(b.offset), length: Int(b.len)))

        case GHOSTTY_ACTION_NEW_SPLIT:
            let d: SplitDirection = switch a.new_split {
            case GHOSTTY_SPLIT_DIRECTION_DOWN: .down
            case GHOSTTY_SPLIT_DIRECTION_LEFT: .left
            case GHOSTTY_SPLIT_DIRECTION_UP: .up
            default: .right
            }
            return emit(.newSplit(d))

        case GHOSTTY_ACTION_GOTO_SPLIT:
            let t: SplitTarget = switch a.goto_split {
            case GHOSTTY_GOTO_SPLIT_PREVIOUS: .previous
            case GHOSTTY_GOTO_SPLIT_NEXT: .next
            case GHOSTTY_GOTO_SPLIT_UP: .direction(.up)
            case GHOSTTY_GOTO_SPLIT_LEFT: .direction(.left)
            case GHOSTTY_GOTO_SPLIT_DOWN: .direction(.down)
            default: .direction(.right)
            }
            return emit(.gotoSplit(t))

        case GHOSTTY_ACTION_RESIZE_SPLIT:
            let r = a.resize_split
            let d: SplitDirection = switch r.direction {
            case GHOSTTY_RESIZE_SPLIT_UP: .up
            case GHOSTTY_RESIZE_SPLIT_DOWN: .down
            case GHOSTTY_RESIZE_SPLIT_LEFT: .left
            default: .right
            }
            return emit(.resizeSplit(d, amount: Int(r.amount)))

        case GHOSTTY_ACTION_EQUALIZE_SPLITS:
            return emit(.equalizeSplits)

        case GHOSTTY_ACTION_TOGGLE_COMMAND_PALETTE:
            return emit(.commandPaletteRequested)

        case GHOSTTY_ACTION_QUIT:
            shared.onAppAction?(.quit)
            return true

        default:
            return false
        }
    }

    /// `EnableSecureEventInput` is reference counted system-wide; keep exactly one reference.
    private func setSecureInput(_ mode: ghostty_action_secure_input_e) {
        let want: Bool
        switch mode {
        case GHOSTTY_SECURE_INPUT_ON: want = true
        case GHOSTTY_SECURE_INPUT_OFF: want = false
        default: want = !secureInputEnabled
        }
        guard want != secureInputEnabled else { return }
        secureInputEnabled = want
        if want { EnableSecureEventInput() } else { DisableSecureEventInput() }
    }

    nonisolated static func closeSurface(_ userdata: UnsafeMutableRawPointer?, _ processAlive: Bool) {
        // C pointers are only touched on the main thread (callbacks run inside tick / surface calls).
        nonisolated(unsafe) let userdata = userdata
        MainActor.assumeIsolated {
            surfaceView(userdata: userdata)?.emit?(.closeRequested(processAlive: processAlive))
        }
    }

    // MARK: Clipboard

    private static func pasteboard(_ loc: ghostty_clipboard_e) -> NSPasteboard? {
        #if DEBUG
        if loc == GHOSTTY_CLIPBOARD_STANDARD, let pb = clipboardForTests { return pb }
        #endif
        return loc == GHOSTTY_CLIPBOARD_STANDARD ? .general : nil
    }

    /// Whether `view` is a terminal: its keys belong to the program in it, Esc too.
    public static func isTerminal(_ view: NSView) -> Bool { view is SurfaceView }

    #if DEBUG
    public static var coveredWindowsDrawForTests: Bool {
        get { SurfaceView.coveredWindowsDrawForTests }
        set { SurfaceView.coveredWindowsDrawForTests = newValue }
    }

    /// Self-tests do not bring the app forward, so no window of theirs is the key one: the
    /// terminal with the keyboard counts as focused all the same.
    public static var keyWindowNotRequiredForTests: Bool {
        get { SurfaceView.keyWindowNotRequiredForTests }
        set { SurfaceView.keyWindowNotRequiredForTests = newValue }
    }

    /// Self-tests paste from a pasteboard of their own: the author's clipboard is untouched.
    nonisolated(unsafe) public static var clipboardForTests: NSPasteboard?
    #endif
    /// Set for the length of one binding action: what it copies comes here instead of the
    /// pasteboard. Main thread.
    nonisolated(unsafe) static var copied: ((String) -> Void)?

    private static func pasteboardType(forMime mime: String) -> NSPasteboard.PasteboardType? {
        let base = mime.split(separator: ";").first.map(String.init) ?? mime
        switch base {
        case "text/plain": return .string
        case "text/html": return .html
        case "image/png": return .png
        default: return nil
        }
    }

    nonisolated static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ location: ghostty_clipboard_e,
        _ state: UnsafeMutableRawPointer,
        _ mimes: UnsafePointer<UnsafePointer<CChar>>,
        _ mimesLen: Int,
        _ list: Bool
    ) -> ghostty_clipboard_read_result_e {
        // C pointers are only touched on the main thread (callbacks run inside tick / surface calls).
        nonisolated(unsafe) let userdata = userdata
        nonisolated(unsafe) let mimes = mimes
        nonisolated(unsafe) let state = state
        return MainActor.assumeIsolated {
            guard let view = surfaceView(userdata: userdata), let surface = view.surface,
                  let pb = pasteboard(location) else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
            // The user pasting Finder files, or an image with no text, into a server's
            // terminal: uploaded and the paths typed (§6.4). Not for a program's OSC 52 read.
            if !list, view.inUserAction > 0, location == GHOSTTY_CLIPBOARD_STANDARD, let onUpload = view.onUpload,
               let u = TerminalUpload.from(pb, pasting: true), onUpload(u) {
                return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
            }
            var contents: [(String, Data)] = []
            for i in 0..<mimesLen {
                let mime = String(cString: mimes[i])
                guard let t = pasteboardType(forMime: mime), let d = pb.data(forType: t) else { continue }
                if !contents.contains(where: { $0.0 == mime }) { contents.append((mime, d)) }
            }
            var available: [String] = []
            if list {
                let types = pb.types ?? []
                if types.contains(.string) { available.append("text/plain") }
                if types.contains(.html) { available.append("text/html") }
                if types.contains(.png) { available.append("image/png") }
            }
            if contents.isEmpty && !list { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
            complete(surface, contents: contents, available: available, state: state)
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
    }

    nonisolated static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ confirm: UnsafePointer<ghostty_clipboard_confirm_s>,
        _ state: UnsafeMutableRawPointer,
        _ request: ghostty_clipboard_request_e
    ) {
        // C pointers are only touched on the main thread (callbacks run inside tick / surface calls).
        nonisolated(unsafe) let userdata = userdata
        nonisolated(unsafe) let confirm = confirm
        nonisolated(unsafe) let state = state
        MainActor.assumeIsolated {
            guard let view = surfaceView(userdata: userdata), let surface = view.surface else { return }
            let c = confirm.pointee
            var reps: [(String, Data)] = []
            if let p = c.contents {
                for i in 0..<c.contents_len {
                    let e = p[i]
                    reps.append((String(cString: e.mime), Data(bytes: e.data, count: e.len)))
                }
            }
            var avail: [String] = []
            if let p = c.available { for i in 0..<c.available_len { avail.append(String(cString: p[i])) } }

            let text = reps.first(where: { $0.0.hasPrefix("text/plain") })
                .flatMap { String(data: $0.1, encoding: .utf8) } ?? ""
            let alert = request == GHOSTTY_CLIPBOARD_REQUEST_PASTE
                ? pasteAlert(text)
                : {
                    let a = NSAlert()
                    a.messageText = request == GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ
                        ? L("远端程序请求读取剪贴板") : L("确认剪贴板操作")
                    a.informativeText = String(text.prefix(500))
                    a.addButton(withTitle: L("允许"))
                    a.addButton(withTitle: L("拒绝"))
                    return a
                }()
            // The sheet stops the user, not the app: by the time it is answered the terminal
            // may be gone (its connection dropped and it reconnected, its shell ended), and
            // `surface` and `state` with it.
            let finish: (NSApplication.ModalResponse) -> Void = { [weak view] resp in
                guard view?.surface == surface else { return }
                if resp == .alertFirstButtonReturn {
                    complete(surface, contents: reps, available: avail, state: state, confirmed: true)
                } else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                }
            }
            if let w = view.window { alert.beginSheetModal(for: w, completionHandler: finish) }
            else { finish(alert.runModal()) }
        }
    }

    /// Multi-line paste confirmation (technical-design.md §4.4): line count and a preview.
    private static func pasteAlert(_ text: String) -> NSAlert {
        var lines = text.components(separatedBy: .newlines)
        if lines.last == "" { lines.removeLast() }
        let a = NSAlert()
        a.messageText = L("粘贴 \(lines.count) 行文本？")
        a.informativeText = L("文本中的换行可能会被当作回车，逐行直接执行。")
        let preview = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 10))
        preview.string = String(text.prefix(4000))
        preview.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        preview.isEditable = false
        preview.textContainerInset = NSSize(width: 4, height: 4)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: min(180, CGFloat(lines.count) * 15 + 12)))
        scroll.documentView = preview
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        preview.autoresizingMask = [.width]
        a.accessoryView = scroll
        a.addButton(withTitle: L("粘贴"))
        a.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        return a
    }

    private static func complete(
        _ surface: ghostty_surface_t,
        contents: [(String, Data)],
        available: [String],
        state: UnsafeMutableRawPointer,
        confirmed: Bool = false
    ) {
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        var buffers: [UnsafeMutableRawPointer] = []
        defer {
            cStrings.forEach { free($0) }
            buffers.forEach { $0.deallocate() }
        }
        var cContents: [ghostty_clipboard_content_s] = []
        for (mime, data) in contents {
            guard let m = strdup(mime) else { continue }
            cStrings.append(m)
            let buf = UnsafeMutableRawPointer.allocate(byteCount: max(data.count, 1), alignment: 1)
            buffers.append(buf)
            data.withUnsafeBytes { if let b = $0.baseAddress { buf.copyMemory(from: b, byteCount: $0.count) } }
            cContents.append(ghostty_clipboard_content_s(
                mime: m, data: buf.assumingMemoryBound(to: CChar.self), len: data.count))
        }
        var cAvail: [UnsafePointer<CChar>] = []
        for mime in available {
            guard let s = strdup(mime) else { continue }
            cStrings.append(s)
            cAvail.append(UnsafePointer(s))
        }
        cContents.withUnsafeBufferPointer { cb in
            cAvail.withUnsafeBufferPointer { ab in
                var done = ghostty_clipboard_complete_s(
                    contents: cb.baseAddress, contents_len: cb.count,
                    available: ab.baseAddress, available_len: ab.count,
                    confirmed: confirmed, remember: false)
                ghostty_surface_complete_clipboard_request(surface, &done, state)
            }
        }
    }

    nonisolated static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ location: ghostty_clipboard_e,
        _ content: UnsafePointer<ghostty_clipboard_content_s>,
        _ len: Int,
        _ confirm: Bool
    ) {
        // C pointers are only touched on the main thread (callbacks run inside tick / surface calls).
        nonisolated(unsafe) let content = content
        nonisolated(unsafe) let userdata = userdata
        MainActor.assumeIsolated {
            if let copied {
                if len > 0 { copied(String(decoding: Data(bytes: content[0].data, count: content[0].len), as: UTF8.self)) }
                return
            }
            if surfaceView(userdata: userdata)?.isReplaying == true { return }
            guard let pb = pasteboard(location), len > 0 else { return }
            var items: [(NSPasteboard.PasteboardType, Data, String)] = []
            for i in 0..<len {
                let e = content[i]
                let mime = String(cString: e.mime)
                guard let t = pasteboardType(forMime: mime) else { continue }
                items.append((t, Data(bytes: e.data, count: e.len), mime))
            }
            // clipboard-write = allow, so `confirm` is expected to be false here.
            pb.declareTypes(items.map(\.0), owner: nil)
            for (t, d, _) in items { pb.setData(d, forType: t) }
        }
    }
}

/// A weak reference carried to the main queue from another thread; dereferenced only there.
struct MainThreadRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

/// One pending main-queue notification at a time.
final class OutputCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    /// true if this call armed it (the caller schedules the notification).
    func arm() -> Bool { lock.withLock { if armed { return false }; armed = true; return true } }
    func disarm() { lock.withLock { armed = false } }
}
