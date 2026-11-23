import Foundation
import SSHControl

/// App-wide preferences (technical-design.md §11 M1: font, theme, Option key).
public struct AppPreferences: Codable, Equatable, Sendable {
    public var fontFamily: String?
    public var fontSize: Double = 13
    public var themeID: String = "default"
    /// `false`, `true`, `left` or `right` (ghostty `macos-option-as-alt`).
    public var optionAsAlt: String = "false"
    /// Close a tab automatically when its ssh exits with status 0 (the user typed `exit`).
    public var closeTabOnCleanExit: Bool = true

    public init() {}
}

/// Per-host session settings.
public struct HostSettings: Codable, Equatable, Sendable {
    /// e.g. `tmux new -A -s main`; empty or nil = plain login shell.
    public var remoteCommand: String?
    /// Sent as `SetEnv=LANG=…`; nil = don't send. A server whose PAM sets LANG wins.
    public var remoteLang: String? = "C.UTF-8"

    public init(remoteCommand: String? = nil, remoteLang: String? = "C.UTF-8") {
        self.remoteCommand = remoteCommand
        self.remoteLang = remoteLang
    }
}

/// UserDefaults-backed storage. The defaults suite is injectable for tests.
public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private static let prefsKey = "preferences.v1"
    private static let hostsKey = "hostSettings.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var preferences: AppPreferences {
        get { decode(AppPreferences.self, Self.prefsKey) ?? AppPreferences() }
        set { encode(newValue, Self.prefsKey) }
    }

    public func hostSettings(for alias: String) -> HostSettings {
        allHostSettings[alias] ?? HostSettings()
    }

    public func setHostSettings(_ s: HostSettings, for alias: String) {
        var all = allHostSettings
        all[alias] = s == HostSettings() ? nil : s
        encode(all, Self.hostsKey)
    }

    private var allHostSettings: [String: HostSettings] {
        decode([String: HostSettings].self, Self.hostsKey) ?? [:]
    }

    private func decode<T: Decodable>(_ t: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(t, from: $0) }
    }

    private func encode<T: Encodable>(_ v: T, _ key: String) {
        if let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: key) }
    }
}

/// What a new terminal tab runs.
public struct TerminalLaunch: Equatable, Sendable {
    public var command: String
    public var environment: [String: String]

    public init(target: SSHTarget, controlPath: String, settings: HostSettings) {
        let lang = settings.remoteLang.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let options = SSHCommandLine.TerminalOptions(remoteLang: lang, remoteCommand: settings.remoteCommand)
        command = SSHCommandLine.terminalCommand(target, controlPath: controlPath, options: options)
        environment = ChildEnvironment.terminalVariables(remoteLang: lang)
    }
}
