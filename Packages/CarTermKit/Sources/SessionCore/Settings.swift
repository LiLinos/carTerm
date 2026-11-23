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
    /// Mouse habits (author: select-to-copy, right-click paste).
    public var copyOnSelect: Bool = true
    public var rightClickPaste: Bool = true
    /// Ask before closing a tab, window or the app while sessions are still running.
    public var confirmCloseRunning: Bool = true
    /// Transfers use their own SSH connection (key/agent auth only) at full window. M4
    /// measurement on the author's link: download 67 vs 61 MiB/s, but keystroke echo during
    /// download 21 vs 11 ms — the link, not the shared TCP, is the bottleneck. Off by default.
    public var separateTransferConnection: Bool = false
    /// Open a local shell tab when a window opens (author: a terminal should work locally
    /// out of the box).
    public var openLocalOnLaunch: Bool = true
    /// `unsafe`, `multiline` or `off` (TerminalConfig.PasteProtection).
    public var pasteProtection: String = "unsafe"

    public init() {}

    // Missing keys (older stored preferences) take the defaults above.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences()
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        themeID = try c.decodeIfPresent(String.self, forKey: .themeID) ?? d.themeID
        optionAsAlt = try c.decodeIfPresent(String.self, forKey: .optionAsAlt) ?? d.optionAsAlt
        closeTabOnCleanExit = try c.decodeIfPresent(Bool.self, forKey: .closeTabOnCleanExit) ?? d.closeTabOnCleanExit
        copyOnSelect = try c.decodeIfPresent(Bool.self, forKey: .copyOnSelect) ?? d.copyOnSelect
        rightClickPaste = try c.decodeIfPresent(Bool.self, forKey: .rightClickPaste) ?? d.rightClickPaste
        confirmCloseRunning = try c.decodeIfPresent(Bool.self, forKey: .confirmCloseRunning) ?? d.confirmCloseRunning
        separateTransferConnection = try c.decodeIfPresent(Bool.self, forKey: .separateTransferConnection) ?? d.separateTransferConnection
        openLocalOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .openLocalOnLaunch) ?? d.openLocalOnLaunch
        pasteProtection = try c.decodeIfPresent(String.self, forKey: .pasteProtection) ?? d.pasteProtection
    }
}

/// Colour tag of a host (technical-design.md §13 主机颜色), e.g. red for production.
public enum HostColor: String, CaseIterable, Codable, Sendable {
    case red, orange, yellow, green, blue, purple

    public var title: String {
        switch self {
        case .red: "红色"
        case .orange: "橙色"
        case .yellow: "黄色"
        case .green: "绿色"
        case .blue: "蓝色"
        case .purple: "紫色"
        }
    }
}

/// Per-host session settings.
public struct HostSettings: Codable, Equatable, Sendable {
    /// e.g. `tmux new -A -s main`; empty or nil = plain login shell.
    public var remoteCommand: String?
    /// Sent as `SetEnv=LANG=…`; nil = don't send. A server whose PAM sets LANG wins.
    public var remoteLang: String? = "C.UTF-8"
    /// Tab, status bar and session-list colour; nil = none.
    public var color: HostColor?

    public init(remoteCommand: String? = nil, remoteLang: String? = "C.UTF-8", color: HostColor? = nil) {
        self.remoteCommand = remoteCommand
        self.remoteLang = remoteLang
        self.color = color
    }
}

/// UserDefaults-backed storage. The defaults suite is injectable for tests.
public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private static let prefsKey = "preferences.v1"
    private static let hostsKey = "hostSettings.v1"

    /// Posted after any host's settings change (object: the alias).
    public static let hostSettingsDidChange = Notification.Name("CarTermHostSettingsDidChange")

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
        NotificationCenter.default.post(name: Self.hostSettingsDidChange, object: alias)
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
    /// Where the wrapper writes ssh's exit status, when requested.
    public var exitStatusFile: String?

    /// On macOS libghostty runs the command under `/usr/bin/login`, which does not pass the
    /// child's exit status on: `SHOW_CHILD_EXITED` always reports 0 (M1 finding). With
    /// `exitStatusFile`, the ssh runs inside `/bin/sh -c '…; echo $? > file'` — still a
    /// single simple command for libghostty's `exec -l` — and the status is read back.
    public init(target: SSHTarget, controlPath: String, settings: HostSettings, exitStatusFile: String? = nil,
                sessionMarker: String? = nil) {
        let lang = settings.remoteLang.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let options = SSHCommandLine.TerminalOptions(remoteLang: lang, remoteCommand: settings.remoteCommand,
                                                     sessionMarker: sessionMarker)
        let ssh = SSHCommandLine.terminalCommand(target, controlPath: controlPath, options: options)
        if let exitStatusFile {
            let script = "\(ssh); echo $? > \(SSHCommandLine.shellQuote(exitStatusFile))"
            command = "/bin/sh -c \(SSHCommandLine.shellQuote(script))"
        } else {
            command = ssh
        }
        self.exitStatusFile = exitStatusFile
        environment = ChildEnvironment.terminalVariables(remoteLang: lang)
    }

    /// Reads and removes the status file. nil = unknown (killed before writing, or no file).
    public static func consumeExitStatus(at path: String) -> Int32? {
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return Int32(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// How a tab's ssh ended.
public enum SessionEnd: Equatable, Sendable {
    /// Status 0: the user left the shell (`exit`, Ctrl+D).
    case clean
    /// 255: ssh itself failed or the connection dropped.
    case connectionLost
    /// Any other status from the remote command.
    case remoteFailure(Int32)
    /// No status (process killed).
    case unknown

    public init(status: Int32?) {
        switch status {
        case 0?: self = .clean
        case 255?: self = .connectionLost
        case let s?: self = .remoteFailure(s)
        case nil: self = .unknown
        }
    }
}
