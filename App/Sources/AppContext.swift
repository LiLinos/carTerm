import AppKit
import os
import SessionCore
import SSHControl
import TerminalEngine

let appLog = Logger(subsystem: "dev.carterm.CarTerm", category: "App")

/// Process-wide services. Main-thread only.
@MainActor
final class AppContext {
    static let shared = AppContext()

    let settings = SettingsStore()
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
        registry = HostRegistry(controlPath: controlPath)
        registry.settingsStore = settings
        registry.separateTransferConnection = settings.preferences.separateTransferConnection
        // Layout state saved by earlier builds (old window, and pane widths saved while the
        // tab strip was squeezing the centre column).
        for key in ["NSSplitView Subview Frames CarTermSplit", "NSWindow Frame CarTermMainWindow",
                    "NSSplitView Subview Frames CarTermPanes", "NSSplitView Subview Frames CarTermPanes2",
                    "sidebarCollapsed", "filesCollapsed"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // Exit-status files from a previous run (a closing tab's wrapper may write late).
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory
            .appendingPathComponent("carTerm-exit", isDirectory: true))
        // The old default ("Ghostty Default") becomes the new one once (M5, author's choice).
        if !UserDefaults.standard.bool(forKey: "themeMigratedToCarterm") {
            UserDefaults.standard.set(true, forKey: "themeMigratedToCarterm")
            var p = settings.preferences
            if p.themeID == "default" { p.themeID = TerminalTheme.automaticID; settings.preferences = p }
        }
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
            pasteProtection: TerminalConfig.PasteProtection(rawValue: p.pasteProtection) ?? .unsafe)
    }

    func updatePreferences(_ p: AppPreferences) {
        let gutterChanged = p.showLineGutter != settings.preferences.showLineGutter
        defer { if gutterChanged { NotificationCenter.default.post(name: Self.gutterSettingDidChange, object: nil) } }
        settings.preferences = p
        registry.separateTransferConnection = p.separateTransferConnection
        if p.agentEnabled { AgentService.shared.start() } else { AgentService.shared.stop() }
        TerminalEngine.shared.apply(config: terminalConfig(p))
        Palette.update(theme: currentTheme(p))
        applyHighlighting(p)
    }

    /// The timestamp column was switched on or off (§4.9).
    static let gutterSettingDidChange = Notification.Name("CarTermGutterSettingDidChange")

    /// Output colouring (§4.8): on or off, and the palette for the theme's background.
    private func applyHighlighting(_ p: AppPreferences) {
        HighlightSettings.set(enabled: p.outputHighlighting, fullScreen: p.highlightFullScreen,
                              palette: currentTheme(p).isDark ? .dark : .light)
    }

    /// The host's colour tag (nil for local tabs and untagged hosts).
    func hostColor(_ target: SSHTarget?) -> HostColor? {
        target.flatMap { settings.hostSettings(for: $0.value).color }
    }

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

    private func applyTheme(_ p: AppPreferences) {
        let theme = currentTheme(p)
        guard theme != Palette.currentTheme else { return }
        TerminalEngine.shared.apply(config: terminalConfig(p))
        Palette.update(theme: theme)
        applyHighlighting(p)
    }

    /// ~/.ssh/config aliases, then connections saved in carTerm (§5.10).
    func hostAliases() -> [String] {
        let config = configAliases()
        return config + settings.savedHosts.map(\.name).filter { !config.contains($0) }
    }

    func configAliases() -> [String] { SSHConfigHostLister().hosts() }

    /// Unsaved connections opened this run (quick connect, or the dialog with "保存" off),
    /// so reconnects and the agent can resolve them by name.
    private var transientHosts: [String: SavedHost] = [:]

    func rememberTransient(_ h: SavedHost) { transientHosts[h.name] = h }

    /// The saved or transient connection called `name`, if any.
    func savedHost(named name: String) -> SavedHost? {
        settings.savedHosts.first { $0.name == name } ?? transientHosts[name]
    }

    /// The ssh target for a session-list name: a saved connection with its options, or a
    /// ~/.ssh/config alias / plain `user@host`.
    func target(for name: String) -> SSHTarget? {
        if let h = savedHost(named: name) { return try? h.target() }
        return try? SSHTarget(name)
    }
}
