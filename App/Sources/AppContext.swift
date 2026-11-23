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
        Palette.update(theme: TerminalTheme.named(settings.preferences.themeID))
        TerminalEngine.shared.start(config: terminalConfig(settings.preferences))
    }

    func terminalConfig(_ p: AppPreferences) -> TerminalConfig {
        TerminalConfig(
            fontFamily: p.fontFamily,
            fontSize: p.fontSize,
            theme: TerminalTheme.named(p.themeID),
            optionAsAlt: TerminalConfig.OptionAsAlt(rawValue: p.optionAsAlt) ?? .off,
            copyOnSelect: p.copyOnSelect,
            rightClickPaste: p.rightClickPaste,
            pasteProtection: TerminalConfig.PasteProtection(rawValue: p.pasteProtection) ?? .unsafe)
    }

    func updatePreferences(_ p: AppPreferences) {
        settings.preferences = p
        registry.separateTransferConnection = p.separateTransferConnection
        TerminalEngine.shared.apply(config: terminalConfig(p))
        Palette.update(theme: TerminalTheme.named(p.themeID))
    }

    /// The host's colour tag (nil for local tabs and untagged hosts).
    func hostColor(_ target: SSHTarget?) -> HostColor? {
        target.flatMap { settings.hostSettings(for: $0.value).color }
    }

    func hostAliases() -> [String] {
        SSHConfigHostLister().hosts()
    }
}
