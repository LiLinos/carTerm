import AppKit
import SessionCore

/// Demo mode for README screenshots (technical-design.md §9.7): invented hosts, names and
/// settings, nothing of the author's. Debug builds only (`-demo YES -demoHome <dir>`).
enum DemoMode {
    static let isOn: Bool = {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "demo")
        #else
        return false
        #endif
    }()

    /// The local "home": shells start there, the local files panel calls it ~.
    static let home: String? = isOn ? UserDefaults.standard.string(forKey: "demoHome") : nil

    static let computerName = "MacBook Pro"

    /// Tiling window managers (Defi, for one) give a standard window a size of their own;
    /// a test or a picture needs the one it asked for. They leave dialogs where they are.
    @MainActor static func keepOutOfTiling(_ w: NSWindow) {
        guard isOn else { return }
        w.setAccessibilitySubrole(.dialog)
        #if DEBUG
        looksActive(w)
        #endif
    }

    #if DEBUG
    /// `-demoLooksActive YES`: a window in a picture is drawn as the active one, coloured
    /// buttons and a solid cursor, while the author goes on typing in theirs.
    @MainActor static func looksActive(_ w: NSWindow) {
        guard UserDefaults.standard.bool(forKey: "demoLooksActive"), type(of: w) == NSWindow.self else { return }
        object_setClass(w, ActiveLookingWindow.self)
    }

    /// No stored properties: ordinary windows are turned into it.
    private final class ActiveLookingWindow: NSWindow {
        nonisolated override var isKeyWindow: Bool { true }
        nonisolated override var isMainWindow: Bool { true }
        // What AppKit asks when it draws the title bar and controls. Not public; Debug only.
        @objc nonisolated func _hasActiveAppearance() -> Bool { true }
        @objc nonisolated func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
        @objc nonisolated func hasKeyAppearance() -> Bool { true }
        @objc nonisolated func hasMainAppearance() -> Bool { true }
        @objc nonisolated func _hasKeyAppearance() -> Bool { true }
        @objc nonisolated func _hasMainAppearance() -> Bool { true }
        @objc nonisolated func _hasActiveControls() -> Bool { true }
    }
    #endif

    /// "本机"'s summary: the real computer name outside demo mode.
    static var localName: String { isOn ? computerName : Host.current().localizedName ?? "" }

    struct DemoHost { let alias: String; let summary: String; let color: HostColor? }

    /// Invented SSH hosts (private-range addresses), shown in the session list only.
    static let hosts: [DemoHost] = [
        DemoHost(alias: "web-02", summary: "deploy@10.0.1.12", color: nil),
        DemoHost(alias: "db-prod", summary: "postgres@10.0.2.5", color: .red),
        DemoHost(alias: "db-staging", summary: "postgres@10.0.2.15", color: nil),
        DemoHost(alias: "gpu-box", summary: "ml@10.0.3.8:2222", color: .purple),
        DemoHost(alias: "nas", summary: "admin@192.168.1.20", color: nil),
    ]

    /// The only containers listed: the screenshot script's.
    static let containers: Set<String> = ["web-01"]

    static func summary(_ alias: String) -> String? {
        isOn ? hosts.first { $0.alias == alias }?.summary : nil
    }

    /// The shell of a demo local terminal: zsh in an emptied environment, home and ZDOTDIR the
    /// demo folder (its .zshrc sets the prompt), so no shell configuration of the author's loads.
    static var localShellCommand: String? {
        guard isOn, let home else { return nil }
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        // `-demoIntegration YES`: with the prompt marks, as an ordinary local tab has them (HostPTY).
        let marks = UserDefaults.standard.bool(forKey: "demoIntegration") ? Bundle.main.resourcePath.map { $0 + "/ghostty/shell-integration/zsh" } : nil
        let zdotdir = marks.map { "GHOSTTY_ZSH_ZDOTDIR=\(q(home)) ZDOTDIR=\(q($0))" } ?? "ZDOTDIR=\(q(home))"
        return "/usr/bin/env -i HOME=\(q(home)) \(zdotdir) USER=demo LOGNAME=demo SHELL=/bin/zsh "
            + "TERM=xterm-256color COLORTERM=truecolor LANG=en_US.UTF-8 PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/zsh -i"
    }

    /// The settings store: a separate domain, emptied and filled with demo settings each launch.
    // UserDefaults is thread-safe; written once at launch.
    nonisolated(unsafe) static let defaults: UserDefaults? = {
        guard isOn, let d = UserDefaults(suiteName: "dev.carterm.CarTerm.demo") else { return nil }
        // The restore self-test's second launch reads what its first one saved (§13 恢复窗口和标签).
        let keeps = UserDefaults.standard.string(forKey: "selfTestRestorePhase") == "check" || UserDefaults.standard.string(forKey: "selfTest") == "panelState"
        let keep = keeps ? ["workspace.v1", "savedHosts.v1"].map { ($0, d.data(forKey: $0)) } : []
        d.removePersistentDomain(forName: "dev.carterm.CarTerm.demo")
        for case (let k, let v?) in keep { d.set(v, forKey: k) }
        let s = SettingsStore(defaults: d)
        var p = AppPreferences()
        p.themeID = "carterm-dark"
        p.showLineGutter = true
        p.outputHighlighting = true
        p.openLocalOnLaunch = false
        p.agentEnabled = UserDefaults.standard.string(forKey: "selfTestMCPClient") != nil
        p.openRules = [
            OpenRule(suffix: "md", action: .defaultApp, syncBack: true),
            OpenRule(suffix: "pdf", action: .app("/System/Applications/Preview.app")),
            OpenRule(suffix: "log", action: .editor),
        ]
        p.downloadDirectory = home.map { $0 + "/Downloads" }
        s.preferences = p
        s.quickCommands = [
            QuickCommand(name: L("磁盘占用"), command: "df -h"),
            QuickCommand(name: L("最近的错误"), command: "grep -n ERROR /srv/shop/logs/app.log | tail -n 20"),
            QuickCommand(name: L("重启服务"), command: "systemctl restart shop"),
            QuickCommand(name: L("监听端口"), command: "ss -tlnp"),
        ]
        for h in hosts where h.color != nil { s.setHostSettings(HostSettings(color: h.color), for: h.alias) }
        _ = s.toggleBookmark("/srv/shop", for: "docker:web-01")
        _ = s.toggleBookmark("/srv/shop/logs", for: "docker:web-01")
        return d
    }()
}
