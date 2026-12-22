import AppKit

/// User-visible text (technical-design.md §9.8). The Chinese original is the key; the String
/// Catalog App/Resources/Localizable.xcstrings holds the English. The parameter type lets the
/// compiler record every call for Scripts/dev/l10n.sh.
func L(_ key: String.LocalizationValue) -> String {
    // POSIX: numbers as written (ports and PIDs without grouping), §9.8.
    String(localized: key, locale: Locale(identifier: "en_US_POSIX"))
}

/// 设置 → 语言: the app's own `AppleLanguages`, which macOS reads at launch.
@MainActor
enum AppLanguage: CaseIterable {
    case system, chinese, english

    private static let defaultsKey = "AppleLanguages"

    var code: String? {
        switch self {
        case .system: nil
        case .chinese: "zh-Hans"
        case .english: "en"
        }
    }

    /// Each language in its own words; only 跟随系统 is translated.
    var title: String {
        switch self {
        case .system: L("跟随系统")
        case .chinese: L("简体中文")
        case .english: "English"
        }
    }

    /// What carTerm's own defaults say, not the system's list.
    static var chosen: AppLanguage {
        let mine = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[defaultsKey] as? [String]
        guard let first = mine?.first else { return .system }
        return first.hasPrefix("zh") ? .chinese : first.hasPrefix("en") ? .english : .system
    }

    static func choose(_ l: AppLanguage) {
        if let code = l.code { UserDefaults.standard.set([code], forKey: defaultsKey) }
        else { UserDefaults.standard.removeObject(forKey: defaultsKey) }
    }

    /// The language this run shows (`zh-Hans` or `en`).
    static var running: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// The language a launch with `l` chosen would show.
    static func wouldShow(_ l: AppLanguage) -> String {
        if let code = l.code { return code }
        let system = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[defaultsKey] as? [String] ?? []
        return Bundle.preferredLocalizations(from: ["zh-Hans", "en"], forPreferences: system).first ?? "en"
    }

    /// Set by 现在重启: when the app really quits, a small shell waits for it to exit and
    /// opens it again (§9.8). An update waiting for the quit is put in place first (§9.9):
    /// Sparkle's installer is `…/Autoupdate <our bundle id> …`.
    static var relaunchOnQuit = false

    static func spawnRelauncherIfAsked() {
        guard relaunchOnQuit else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", """
            while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
            n=0; while [ $n -lt 150 ] && /usr/bin/pgrep -qf "/Autoupdate $3 "; do /bin/sleep 0.2; n=$((n+1)); done
            exec /usr/bin/open $4 "$2"
            """, "carterm-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
                       Bundle.main.bundleIdentifier ?? ""]
        #if DEBUG
        // A self-test comes back behind the author's windows.
        if UserDefaults.standard.bool(forKey: "selfTestNoActivate") { p.arguments?.append("-g") }
        #endif
        try? p.run()
    }
}
