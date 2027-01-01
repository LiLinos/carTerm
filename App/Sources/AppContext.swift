import AppKit
import os
import SessionCore
import SSHControl
import TerminalEngine
import Updates

let appLog = Logger(subsystem: "dev.carterm.CarTerm", category: "App")

/// Process-wide services. Main-thread only.
@MainActor
final class AppContext {
    static let shared = AppContext()
    /// nil in builds without updates (§9.9).
    let updater = Updater()

    let settings = SettingsStore(defaults: DemoMode.defaults ?? .standard)
    /// The passwords of connections (§5.4). Demo mode and self-tests never see the user's:
    /// they are given a keychain file of their own, or one that is not there.
    let passwords: PasswordStore = {
        #if DEBUG
        if let k = UserDefaults.standard.string(forKey: "selfTestKeychain") { return PasswordStore(keychain: k) }
        #endif
        return PasswordStore(keychain: DemoMode.isOn ? "/var/empty/none.keychain-db" : nil)
    }()
    private(set) var registry: HostRegistry!
    private(set) var controlPath = ""

    private init() {}

    func start() {
        // Before libghostty copies our environment into children (§5.1 子进程环境).
        ChildEnvironment.scrubProcessEnvironment()
        do {
            controlPath = try ControlPath.prepareDefault()
        } catch {
            appLog.error("ControlPath directory: \(error.localizedDescription, privacy: .public)")
            controlPath = ControlPath.pattern(inDirectory: ControlPath.directory(home: NSHomeDirectory(), uid: getuid()))
        }
        #if DEBUG
        // Self-tests that stop masters use their own sockets, never the user's live ones.
        if let dir = UserDefaults.standard.string(forKey: "selfTestControlDir"), (try? ControlPath.ensureDirectory(dir)) != nil {
            controlPath = ControlPath.pattern(inDirectory: dir)
        }
        #endif
        // The old default ("Ghostty Default") becomes the new one once (M5, author's choice).
        if !UserDefaults.standard.bool(forKey: "themeMigratedToCarterm") {
            UserDefaults.standard.set(true, forKey: "themeMigratedToCarterm")
            var p = settings.preferences
            if p.themeID == "default" { p.themeID = TerminalTheme.automaticID; settings.preferences = p }
        }
        unifySettings()
        // Before anything reads a setting: the files are what counts (§16.4).
        SettingsFiles.shared.start()
        ServicePage.program = [KeptPrograms.serviceProgram].first(where: FileManager.default.isExecutableFile)
        #if DEBUG
        // One with the test's own keychain, for tabs that come back at once.
        if let p = UserDefaults.standard.string(forKey: "selfTestPageProgram") { ServicePage.program = p }
        #endif
        registry = HostRegistry(controlPath: controlPath)
        registry.settingsStore = settings
        registry.separateTransferConnection = settings.preferences.separateTransferConnection
        registry.useRsync = settings.preferences.useRsync
        // Layout state saved by earlier builds (old window, and pane widths saved while the
        // tab strip was squeezing the centre column).
        for key in ["NSSplitView Subview Frames CarTermSplit", "NSWindow Frame CarTermMainWindow",
                    "NSSplitView Subview Frames CarTermPanes", "NSSplitView Subview Frames CarTermPanes2",
                    "sidebarCollapsed", "filesCollapsed"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        KeptPrograms.shared.begin()
        // Exit-status files from a previous run (a closing tab's wrapper may write late), but
        // those of programs that went on (§20).
        let fm = FileManager.default, kept = Set((KeptPrograms.shared.left?.programs ?? []).compactMap(\.exitStatusFile))
        let exits = fm.temporaryDirectory.appendingPathComponent("carTerm-exit", isDirectory: true).path
        for f in (try? fm.contentsOfDirectory(atPath: exits)) ?? [] where !kept.contains(exits + "/" + f) { try? fm.removeItem(atPath: exits + "/" + f) }
        applyAppAppearance(settings.preferences)
        Palette.update(theme: currentTheme(settings.preferences))
        applyHighlighting(settings.preferences)
        AgentService.shared.start()
        // The automatic theme follows macOS dark / light.
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let p = AppContext.shared.settings.preferences
                    guard p.themeID == TerminalTheme.automaticID else { return }
                    AppContext.shared.applyTheme(p)
                }
            }
        }
        // JetBrains Mono by name for the font-family list (process scope only, §4.4).
        let fonts = TerminalFonts.registerBundled()
        appLog.info("registered \(fonts) bundled fonts")
        TerminalEngine.shared.start(config: terminalConfig(settings.preferences))
    }

    func terminalConfig(_ p: AppPreferences) -> TerminalConfig {
        TerminalConfig(
            fontFamily: p.fontFamily,
            cjkFontFamily: p.cjkFontFamily.isEmpty ? nil : p.cjkFontFamily,
            fontSize: p.fontSize,
            theme: currentTheme(p),
            optionAsAlt: TerminalConfig.OptionAsAlt(rawValue: p.optionAsAlt) ?? .off,
            copyOnSelect: p.copyOnSelect,
            rightClickPaste: p.rightClickPaste,
            pasteProtection: TerminalConfig.PasteProtection(rawValue: p.pasteProtection) ?? .unsafe,
            cursorShape: TerminalConfig.CursorShape(rawValue: p.cursorShape) ?? .block,
            cursorBlinks: p.cursorBlink,
            ligatures: p.ligatures,
            historyMB: p.historyMB,
            keybinds: ShortcutCenter.shared.keybindLines())
    }

    /// The shortcuts changed (§16.2): the menu and every terminal follow at once.
    func updateShortcuts(_ map: ShortcutMap) {
        settings.shortcuts = map
        ShortcutCenter.shared.applyToMenu()
        TerminalEngine.shared.apply(config: terminalConfig(settings.preferences))
    }

    func updatePreferences(_ p: AppPreferences) {
        let gutterChanged = p.showLineGutter != settings.preferences.showLineGutter
        defer {
            if gutterChanged { NotificationCenter.default.post(name: Self.gutterSettingDidChange, object: nil) }
            NotificationCenter.default.post(name: Self.preferencesDidChange, object: nil)
        }
        settings.preferences = p
        applyAppAppearance(p)
        registry.separateTransferConnection = p.separateTransferConnection
        registry.useRsync = p.useRsync
        if p.agentEnabled { AgentService.shared.start() } else { AgentService.shared.stop() }
        AgentService.shared.shareConnections()
        TerminalEngine.shared.apply(config: terminalConfig(p))
        Palette.update(theme: currentTheme(p))
        applyHighlighting(p)
    }

    /// Rules that stood in profiles, and looks of single machines (§17.2, §18), as versions up
    /// to 0.21.3 wrote them.
    private func unifySettings() {
        #if DEBUG
        // Self-tests outside the demo share the author's defaults, which an installed carTerm
        // of before goes on reading.
        if UserDefaults.standard.string(forKey: "selfTest") != nil, !DemoMode.isOn { return }
        #endif
        settings.unify(themes: Self.themeNames, examples: Self.exampleTriggers)
    }
    /// What the themes are called, by their ids.
    static let themeNames = Dictionary(uniqueKeysWithValues: PreferencesWindowController.themeChoices)

    /// What the settings files say now (§16.4): each part that changed takes effect as if it
    /// had been set in the app.
    func adopt(_ v: SettingsValues) {
        let old = SettingsValues(settings)
        settings.replaceHosts(v)
        if v.profiles != old.profiles || v.hostSettings.mapValues(\.profile) != old.hostSettings.mapValues(\.profile) { updateProfiles(v.profiles) }
        if v.triggers != old.triggers {
            settings.triggers = v.triggers
            updateTriggersInEffect()
        }
        if v.quickCommands != old.quickCommands { settings.quickCommands = v.quickCommands }
        if v.shortcuts != old.shortcuts { updateShortcuts(v.shortcuts) }
        if v.preferences != old.preferences { updatePreferences(v.preferences) }
    }

    /// Any preference changed (after it was applied).
    static let preferencesDidChange = Notification.Name("CarTermPreferencesDidChange")

    /// Where downloads go (§6.4): the chosen folder while it exists, else ~/Downloads.
    var downloadsDirectory: URL {
        let fallback = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        guard let d = settings.preferences.downloadDirectory else { return fallback }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: d, isDirectory: &isDir) && isDir.boolValue
            ? URL(fileURLWithPath: d, isDirectory: true) : fallback
    }

    /// The timestamp column was switched on or off (§4.9).
    static let gutterSettingDidChange = Notification.Name("CarTermGutterSettingDidChange")

    /// Output colouring (§4.8): on or off. The colours are the theme's.
    private func applyHighlighting(_ p: AppPreferences) {
        HighlightSettings.set(enabled: p.outputHighlighting, fullScreen: p.highlightFullScreen)
        applyTriggers()         // their colours follow the theme too
    }

    // MARK: Triggers (§17)

    static let triggersDidChange = Notification.Name("CarTermTriggersDidChange")

    /// The rules; the examples (switched off) the first time.
    var triggers: [Trigger] { settings.triggers ?? Self.exampleTriggers }
    static let exampleTriggers = Trigger.examples(names: (L("出现 error、fatal、panic 时标记标签页"), L("等待输入密码时通知"), L("构建结束时通知")))
    /// Those that are for every machine: what a terminal goes by that has none of its own.
    private var usualTriggers: [Trigger] { triggers.filter { $0.only == nil && $0.except == nil } }

    func updateTriggers(_ list: [Trigger]) {
        settings.triggers = list
        updateTriggersInEffect()
    }

    private func updateTriggersInEffect() {
        applyTriggers()
        NotificationCenter.default.post(name: Self.triggersDidChange, object: nil)
    }

    /// What a list of rules needs of an output stream: the highlights, done in the stream
    /// in the theme's colours, and whether lines are wanted at all.
    private func tap(_ triggers: [Trigger], dark: Bool) -> (highlights: [UserHighlight], lines: Bool, partial: Bool) {
        let on = triggers.filter { $0.enabled && $0.patternProblem == nil }
        let highlights = on.filter(\.highlights).compactMap { t -> UserHighlight? in
            guard let re = try? t.regex() else { return nil }
            return UserHighlight(id: t.id, regex: re, foreground: t.foreground.map { .init($0.foreground(dark: dark)) },
                                 background: t.background.map { .init($0.background(dark: dark)) })
        }
        return (highlights, on.contains(where: \.acts), on.contains { $0.acts && $0.instant })
    }

    private func applyTriggers() {
        let t = tap(usualTriggers, dark: currentTheme(settings.preferences).isDark)
        TriggerTap.set(highlights: t.highlights, lines: t.lines, partial: t.partial)
        TriggerTap.onSlowHighlight { id in
            DispatchQueue.main.async { MainActor.assumeIsolated { TriggerLog.shared.slow(id, highlight: true) } }
        }
    }

    // MARK: Looks for some of the machines (§18)

    static let profilesDidChange = Notification.Name("CarTermProfilesDidChange")

    /// The key a host's look is kept under (this Mac has one too).
    static func profileKey(_ target: SSHTarget?) -> String { target?.value ?? SettingsStore.localBookmarksKey }

    func updateProfiles(_ list: [Profile]) {
        settings.profiles = list
        NotificationCenter.default.post(name: Self.profilesDidChange, object: nil)
    }

    func removeProfile(_ id: UUID) {
        settings.removeProfile(id)
        NotificationCenter.default.post(name: Self.profilesDidChange, object: nil)
    }

    func setProfile(_ id: UUID?, forHost alias: String) {
        settings.setProfile(id, forHost: alias)
        NotificationCenter.default.post(name: Self.profilesDidChange, object: nil)
    }

    /// What a new tab on it runs in place of the login shell.
    func startCommand(on target: SSHTarget?) -> String? {
        let s = settings.hostSettings(for: Machines.key(target))
        guard target == nil else { return s.launchCommand }
        return s.tmuxSession.map { TmuxSessionController.launchCommand(session: $0, target: nil) } ?? s.remoteCommand
    }

    /// How the terminals of one host look and what they watch for (§18.2).
    struct TerminalStyle {
        /// Nil: as the preferences have it.
        let profile: Profile?
        /// Nil: the window's.
        let palette: Palette?
        /// A configuration of the terminal's own; nil: the app's.
        let config: TerminalConfig?
        let output: OutputStyle?
        let triggers: [Trigger]
    }

    func style(for target: SSHTarget?) -> TerminalStyle {
        let key = Self.profileKey(target), profile = settings.profile(forHost: key), p = settings.preferences
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let themeID = profile?.themeID, font = profile?.fontFamily
        let theme = themeID.map { TerminalTheme.resolved($0, dark: dark) } ?? currentTheme(p)
        var config: TerminalConfig?
        if themeID != nil || font != nil || profile?.fontSize != nil {
            var c = terminalConfig(p)
            c.theme = theme
            if let font { c.fontFamily = font }
            if let s = profile?.fontSize { c.fontSize = s }
            config = c
        }
        let palette = themeID == nil ? nil : Palette(theme: theme), triggers = self.triggers.filter { $0.isFor(key) }
        // The window's colours, and the rules that all have: nothing of its own.
        guard themeID != nil || triggers != usualTriggers else { return TerminalStyle(profile: profile, palette: nil, config: config, output: nil, triggers: triggers) }
        let t = tap(triggers, dark: theme.isDark)
        return TerminalStyle(profile: profile, palette: palette, config: config,
                             output: OutputStyle(highlights: t.highlights, lines: t.lines, partial: t.partial),
                             triggers: triggers)
    }

    /// The machine's mark on its tabs and in the list (§13 主机记号).
    func hostMark(_ key: String) -> HostMark {
        var m = HostMark(key, tag: settings.hostSettings(for: key).color, palette: Palette.current)
        // A service is drawn as it says itself (§23.14): the same here and on a page.
        if let s = Linked.shared.shape(of: key) { m.shape = s }
        return m
    }
    /// What stands for it in lists and menus: its mark; a dot where this Mac uses the services
    /// of several machines and it has none, for there the shapes say who keeps a tab (§23.14).
    func sign(_ key: String) -> HostMark {
        Hub.shared.isAlone || Hub.shared.keeps(key) || Linked.shared.unused(on: key) != nil ? hostMark(key) : .plain(tag: settings.hostSettings(for: key).color, palette: Palette.current)
    }

    /// The machine's colour tag.
    func hostColor(_ target: SSHTarget?) -> HostColor? { settings.hostSettings(for: Machines.key(target)).color }

    private var appearanceObservation: NSKeyValueObservation?

    /// The theme in effect: the automatic one resolved for the system appearance.
    func currentTheme(_ p: AppPreferences) -> TerminalTheme {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        #if DEBUG
        // Screenshots of a theme without touching the saved preference.
        if let id = UserDefaults.standard.string(forKey: "selfTestTheme") { return TerminalTheme.resolved(id, dark: dark) }
        #endif
        return TerminalTheme.resolved(p.themeID, dark: dark)
    }

    /// Every window, sheet, alert and menu follows carTerm's theme (§4.4 主题配色): a fixed
    /// theme sets the app's appearance; the automatic one clears it so macOS decides. Done
    /// before `currentTheme`, which reads the app's effective appearance for the automatic one.
    private func applyAppAppearance(_ p: AppPreferences) {
        if p.themeID == TerminalTheme.automaticID {
            if NSApp.appearance != nil { NSApp.appearance = nil }
            return
        }
        let dark = TerminalTheme.resolved(p.themeID, dark: true).isDark
        let want = NSAppearance(named: dark ? .darkAqua : .aqua)
        if NSApp.appearance?.name != want?.name { NSApp.appearance = want }
    }

    private func applyTheme(_ p: AppPreferences) {
        let theme = currentTheme(p)
        guard theme != Palette.currentTheme else { return }
        TerminalEngine.shared.apply(config: terminalConfig(p))
        Palette.update(theme: theme)
        applyHighlighting(p)
    }

    /// Work on `target` (nil: this Mac) counts for 最近 (§6.4 收藏与最近); in the target's home or
    /// start directory a quarter of it.
    func recordWork(on target: SSHTarget?, _ w: WorkEvent) {
        let key = target?.value ?? SettingsStore.localBookmarksKey
        let home = target.map { t in registry.allSFTPServices.first { $0.target == t }?.home } ?? (DemoMode.home ?? NSHomeDirectory())
        let weight = w.weight * (w.directory == home ? WorkActivity.homeWeight : 1)
        appLog.info("work in \(w.directory, privacy: .public) weight=\(weight)")
        settings.recordVisit(host: key, path: w.directory, weight: weight)
    }

    /// ~/.ssh/config aliases, then connections saved in carTerm (§5.10).
    /// Session-list names: ~/.ssh/config aliases, saved connections, then containers.
    func hostAliases() -> [String] {
        #if DEBUG
        if let f = UserDefaults.standard.string(forKey: "selfTestAgentSSHFile") {
            // Those that came from a server count as well where that is what is tested.
            return SSHConfigHostLister().hosts(configPath: f) + (["hubJoin", "linkedMachines", "passwords"].contains(UserDefaults.standard.string(forKey: "selfTest")) ? settings.savedHosts.map(\.name) : [])
        }
        #endif
        let config = configAliases()
        return config + settings.savedHosts.map(\.name).filter { !config.contains($0) }
            + containers.map(\.ref.sessionName)
    }

    // MARK: Containers (§5.11)

    /// The last `docker ps -a` (empty without docker or when it is not running).
    private(set) var containers: [Docker.Listed] = []
    static let containersDidChange = Notification.Name("CarTermContainersDidChange")
    private var listingContainers = false
    /// A refresh was asked for while one ran: run again when it ends.
    private var refreshAgain = false

    /// Re-lists containers in the background (3 s limit each call); posts on change.
    func refreshContainers() {
        guard let docker = Docker.path else { return }
        guard !listingContainers else { refreshAgain = true; return }
        listingContainers = true
        Task {
            let ctx = await TimedProcess.run(docker, Docker.currentContextInvocation().arguments, timeout: 3)
            let context = ctx.status == 0 ? ctx.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let inv = Docker.listInvocation(context: context.isEmpty ? nil : context)
            let r = await TimedProcess.run(inv.executable, inv.arguments, timeout: 3)
            listingContainers = false
            let ok = r.status == 0 && !r.timedOut
            var list = ok ? Docker.parseList(r.stdout, context: context.isEmpty ? nil : context) : []
            if DemoMode.isOn { list = list.filter { DemoMode.containers.contains($0.ref.name) } }
            // Docker answered: follow its events from now on (not before, so a stopped
            // OrbStack / Docker Desktop is not kept awake by retries).
            if ok { watchContainerEvents(context: context.isEmpty ? nil : context) }
            if refreshAgain { refreshAgain = false; refreshContainers() }
            guard list != containers else { return }
            containers = list
            NotificationCenter.default.post(name: Self.containersDidChange, object: nil)
        }
    }

    /// `docker events` for container changes: a container created or removed in any
    /// terminal shows up in the session list at once (author, 2026-11-25).
    private var eventsProcess: Process?
    private var eventsContext: String?
    private var eventRefresh: DispatchWorkItem?

    private func watchContainerEvents(context: String?) {
        if let p = eventsProcess, p.isRunning, eventsContext == context { return }
        stopContainerEvents()
        let inv = Docker.eventsInvocation(context: context)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: inv.executable)
        p.arguments = inv.arguments
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { AppContext.shared.containerEventArrived() } }
        }
        // Docker stopped (or the context went away): the next successful listing restarts it.
        p.terminationHandler = { ended in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if AppContext.shared.eventsProcess === ended { AppContext.shared.eventsProcess = nil }
                }
            }
        }
        do {
            try p.run()
            eventsProcess = p
            eventsContext = context
        } catch {
            appLog.info("docker events: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Several events come together (create + start): one refresh after they settle.
    private func containerEventArrived() {
        eventRefresh?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { AppContext.shared.refreshContainers() } }
        eventRefresh = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    func stopContainerEvents() {
        if let p = eventsProcess, p.isRunning { p.terminate() }
        eventsProcess = nil
    }

    func container(named sessionName: String) -> Docker.Listed? {
        containers.first { $0.ref.sessionName == sessionName }
    }

    /// Containers whose last tab closed while carTerm had started them (§5.11).
    private var startedContainers: Set<SSHTarget> = []

    /// For the next run (§20), and from the one before.
    var containersStarted: [String] { startedContainers.map(\.value).sorted() }
    func takeOver(containers: [String]) {
        startedContainers.formUnion(containers.compactMap { target(for: $0) })
        registry.quitInvocations = settings.preferences.stopStartedContainers
            ? startedContainers.compactMap { $0.container.map(Docker.stop) } : []
    }

    /// Before a container tab starts: remember the container if it is not running yet.
    func noteContainerStart(_ t: SSHTarget) async {
        guard t.isContainer, !startedContainers.contains(t) else { return }
        let r = await ProcessSSHRunner().run(SSHCommandLine.check(t, controlPath: controlPath))
        if r.status == 0, !SSHCommandLine.checkSucceeded(t, r) { startedContainers.insert(t) }
        registry.quitInvocations = settings.preferences.stopStartedContainers
            ? startedContainers.compactMap { $0.container.map(Docker.stop) } : []
    }

    /// The last tab of `t` closed: stop it if carTerm started it and the setting says so.
    func containerTabsClosed(_ t: SSHTarget) {
        guard let c = t.container, settings.preferences.stopStartedContainers, startedContainers.remove(t) != nil else { return }
        registry.quitInvocations = startedContainers.compactMap { $0.container.map(Docker.stop) }
        let inv = Docker.stop(c)
        appLog.info("stopping container \(c.name, privacy: .public) (started by carTerm)")
        Task { _ = await TimedProcess.run(inv.executable, inv.arguments, timeout: 30) }
    }

    func configAliases() -> [String] {
        if sshConfigPath == nil, DemoMode.isOn { return DemoMode.hosts.map(\.alias) }
        return SSHConfigHostLister().hosts(configPath: sshConfigPath)
    }

    /// The ssh config the host list is read from: `~/.ssh/config` (nil), or a self-test's file.
    var sshConfigPath: String? {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "selfTestSSHConfig")
        #else
        return nil
        #endif
    }

    /// Where a host of the ssh config is declared (§5.5): file and line of its `Host` line.
    func configLocation(of alias: String) -> (path: String, line: Int)? {
        if sshConfigPath == nil, DemoMode.isOn { return nil }
        return SSHConfigHostLister().location(of: alias, configPath: sshConfigPath)
    }

    /// The ssh config file and its Includes, to watch for edits (§5.5).
    func configFiles() -> [String] {
        if sshConfigPath == nil, DemoMode.isOn { return [] }
        let main = sshConfigPath ?? NSHomeDirectory() + "/.ssh/config"
        // The main file even when it does not exist yet: creating it is a change too.
        return [main] + SSHConfigHostLister().files(configPath: sshConfigPath).filter { $0 != main }
    }

    /// Unsaved connections opened this run (quick connect, or the dialog with "保存" off),
    /// so reconnects and the agent can resolve them by name.
    private var transientHosts: [String: SavedHost] = [:]

    func rememberTransient(_ h: SavedHost) { transientHosts[h.name] = h }

    /// The saved or transient connection called `name`, if any.
    func savedHost(named name: String) -> SavedHost? {
        settings.savedHosts.first { $0.name == name } ?? transientHosts[name]
    }

    /// The kept passwords a connection to `target` takes along (§5.4).
    func keptLogins(for target: SSHTarget) async -> [Askpass.Login] {
        let kept = passwords.names().sorted().compactMap { self.target(for: $0) }
        return await Askpass.logins(to: target, kept: kept) { await registry.effectiveConfig(for: $0) }
    }

    /// The ssh target for a session-list name: a saved connection with its options, or a
    /// ~/.ssh/config alias / plain `user@host`.
    func target(for name: String) -> SSHTarget? {
        if name.hasPrefix(ContainerRef.namePrefix) {
            if let l = container(named: name) { return SSHTarget(container: l.ref) }
            return (try? ContainerRef(name: String(name.dropFirst(ContainerRef.namePrefix.count)))).map(SSHTarget.init(container:))
        }
        if let h = savedHost(named: name) { return try? h.target(savedHosts: settings.savedHosts) }
        #if DEBUG
        // Self-tests driving the MCP tools against a test server's own ssh config.
        if let f = UserDefaults.standard.string(forKey: "selfTestAgentSSHFile") { return try? SSHTarget(name, options: ["-F", f]) }
        #endif
        return try? SSHTarget(name)
    }
}
