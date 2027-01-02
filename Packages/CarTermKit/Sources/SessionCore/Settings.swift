import Foundation
import SFTPKit
import SSHControl

/// App-wide preferences (technical-design.md §11 M1: font, theme, Option key).
public struct AppPreferences: Codable, Equatable, Sendable {
    public var fontFamily: String?
    /// Chinese font listed after the terminal font (technical-design.md §4.4). "" = none,
    /// the system picks per character.
    public var cjkFontFamily: String = "Songti SC"
    /// Colour plain terminal output by content (technical-design.md §4.8).
    public var outputHighlighting: Bool = true
    /// …also inside full-screen programs (tmux, vim; the alternate screen).
    public var highlightFullScreen: Bool = true
    /// Timestamp and line-number column left of terminals (technical-design.md §4.9).
    public var showLineGutter: Bool = true
    /// Stop a container when its last tab closes, if carTerm started it (§5.11).
    public var stopStartedContainers: Bool = false
    public var fontSize: Double = 13
    /// Signs like `->` drawn as one, where the font has them.
    public var ligatures: Bool = true
    /// `block`, `bar` or `underline` (TerminalConfig.CursorShape).
    public var cursorShape: String = "block"
    public var cursorBlink: Bool = true
    /// A program rang the bell: with a sound (the tab is marked either way).
    public var bellSound: Bool = true
    /// How much each terminal keeps above its screen, in MB.
    public var historyMB: Int = 50
    public static let historyRange = 1...1000
    /// "carterm" follows the system appearance (carTerm dark / light).
    public var themeID: String = "carterm"
    /// `false`, `true`, `left` or `right` (ghostty `macos-option-as-alt`).
    public var optionAsAlt: String = "false"
    /// Close a tab automatically when its ssh exits with status 0 (the user typed `exit`).
    public var closeTabOnCleanExit: Bool = true
    /// Mouse habits (author: select-to-copy, right-click paste).
    public var copyOnSelect: Bool = true
    public var rightClickPaste: Bool = true
    /// Two-finger horizontal swipe on a trackpad switches tabs (§13).
    public var swipeBetweenTabs: Bool = true
    /// Over programs that asked for the mouse, horizontal gestures go to the program instead
    /// (vim `nowrap` scrolls long lines with them). Off: swipes switch tabs everywhere — most
    /// mouse programs (Claude Code, htop) ignore horizontal wheel events.
    public var horizontalScrollToMouseApps: Bool = false
    /// Ask before closing a tab, window or the app while sessions are still running.
    public var confirmCloseRunning: Bool = true
    /// Reopen the windows and tabs open at quit (§13 恢复窗口和标签).
    public var restoreWorkspace: Bool = true
    /// A command that ran at least this long and ends out of sight posts a notification (§13).
    public var notifyLongCommands: Bool = true
    public var longCommandSeconds: Int = CommandWatch.defaultThreshold
    /// Transfers use their own SSH connection (key/agent auth only) at full window. M4
    /// measurement on the author's link: download 67 vs 61 MiB/s, but keystroke echo during
    /// download 21 vs 11 ms — the link, not the shared TCP, is the bottleneck. Off by default.
    public var separateTransferConnection: Bool = false
    /// Transfers go through rsync when the server has it, else SFTP (§6.3 rsync).
    public var useRsync: Bool = true
    /// The file tree marks what git says of each file (§19.3a).
    public var gitMarks: Bool = true
    /// Open a local shell tab when a window opens (author: a terminal should work locally
    /// out of the box).
    public var openLocalOnLaunch: Bool = true
    /// `unsafe`, `multiline` or `off` (TerminalConfig.PasteProtection).
    public var pasteProtection: String = "unsafe"
    /// Server load in the tab strip (technical-design.md §5.8).
    public var showServerLoad: Bool = true
    /// Remote files open with temporary vim/nano conveniences (§13 编辑器临时设置).
    public var editorConveniences: Bool = true
    /// Programs started in carTerm's local terminals may act through carTerm (§14).
    public var agentEnabled: Bool = true
    /// Which agent writes need the author's approval: "production" (red hosts), "all", "never".
    public var agentConfirm: String = "production"
    /// How double-click opens files with these suffixes (technical-design.md §6.4).
    public var openRules: [OpenRule] = []
    /// Links of these schemes open in their app without asking (§13 终端里的链接).
    public var openedSchemes: [String] = []
    /// Where downloads go; nil = ~/Downloads (§6.4).
    public var downloadDirectory: String?
    /// Remote files larger than this are not downloaded for a quick preview (§6.4).
    public var previewMaxMB: Int = 50

    public init() {}

    // Missing keys (older stored preferences) take the defaults above.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences()
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily)
        cjkFontFamily = try c.decodeIfPresent(String.self, forKey: .cjkFontFamily) ?? d.cjkFontFamily
        outputHighlighting = try c.decodeIfPresent(Bool.self, forKey: .outputHighlighting) ?? d.outputHighlighting
        highlightFullScreen = try c.decodeIfPresent(Bool.self, forKey: .highlightFullScreen) ?? d.highlightFullScreen
        showLineGutter = try c.decodeIfPresent(Bool.self, forKey: .showLineGutter) ?? d.showLineGutter
        stopStartedContainers = try c.decodeIfPresent(Bool.self, forKey: .stopStartedContainers) ?? d.stopStartedContainers
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        ligatures = try c.decodeIfPresent(Bool.self, forKey: .ligatures) ?? d.ligatures
        cursorShape = try c.decodeIfPresent(String.self, forKey: .cursorShape) ?? d.cursorShape
        cursorBlink = try c.decodeIfPresent(Bool.self, forKey: .cursorBlink) ?? d.cursorBlink
        bellSound = try c.decodeIfPresent(Bool.self, forKey: .bellSound) ?? d.bellSound
        historyMB = try c.decodeIfPresent(Int.self, forKey: .historyMB) ?? d.historyMB
        themeID = try c.decodeIfPresent(String.self, forKey: .themeID) ?? d.themeID
        optionAsAlt = try c.decodeIfPresent(String.self, forKey: .optionAsAlt) ?? d.optionAsAlt
        closeTabOnCleanExit = try c.decodeIfPresent(Bool.self, forKey: .closeTabOnCleanExit) ?? d.closeTabOnCleanExit
        copyOnSelect = try c.decodeIfPresent(Bool.self, forKey: .copyOnSelect) ?? d.copyOnSelect
        rightClickPaste = try c.decodeIfPresent(Bool.self, forKey: .rightClickPaste) ?? d.rightClickPaste
        swipeBetweenTabs = try c.decodeIfPresent(Bool.self, forKey: .swipeBetweenTabs) ?? d.swipeBetweenTabs
        horizontalScrollToMouseApps = try c.decodeIfPresent(Bool.self, forKey: .horizontalScrollToMouseApps) ?? d.horizontalScrollToMouseApps
        confirmCloseRunning = try c.decodeIfPresent(Bool.self, forKey: .confirmCloseRunning) ?? d.confirmCloseRunning
        restoreWorkspace = try c.decodeIfPresent(Bool.self, forKey: .restoreWorkspace) ?? d.restoreWorkspace
        notifyLongCommands = try c.decodeIfPresent(Bool.self, forKey: .notifyLongCommands) ?? d.notifyLongCommands
        longCommandSeconds = try c.decodeIfPresent(Int.self, forKey: .longCommandSeconds) ?? d.longCommandSeconds
        separateTransferConnection = try c.decodeIfPresent(Bool.self, forKey: .separateTransferConnection) ?? d.separateTransferConnection
        useRsync = try c.decodeIfPresent(Bool.self, forKey: .useRsync) ?? d.useRsync
        gitMarks = try c.decodeIfPresent(Bool.self, forKey: .gitMarks) ?? d.gitMarks
        openLocalOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .openLocalOnLaunch) ?? d.openLocalOnLaunch
        pasteProtection = try c.decodeIfPresent(String.self, forKey: .pasteProtection) ?? d.pasteProtection
        showServerLoad = try c.decodeIfPresent(Bool.self, forKey: .showServerLoad) ?? d.showServerLoad
        editorConveniences = try c.decodeIfPresent(Bool.self, forKey: .editorConveniences) ?? d.editorConveniences
        agentEnabled = try c.decodeIfPresent(Bool.self, forKey: .agentEnabled) ?? d.agentEnabled
        agentConfirm = try c.decodeIfPresent(String.self, forKey: .agentConfirm) ?? d.agentConfirm
        openRules = try c.decodeIfPresent([OpenRule].self, forKey: .openRules) ?? d.openRules
        openedSchemes = try c.decodeIfPresent([String].self, forKey: .openedSchemes) ?? d.openedSchemes
        downloadDirectory = try c.decodeIfPresent(String.self, forKey: .downloadDirectory)
        previewMaxMB = try c.decodeIfPresent(Int.self, forKey: .previewMaxMB) ?? d.previewMaxMB
    }
}

/// Colour tag of a host (technical-design.md §13 主机颜色), e.g. red for production.
public enum HostColor: String, CaseIterable, Codable, Sendable {
    case red, orange, yellow, green, blue, purple

    public var title: String {
        switch self {
        case .red: L("红色")
        case .orange: L("橙色")
        case .yellow: L("黄色")
        case .green: L("绿色")
        case .blue: L("蓝色")
        case .purple: L("紫色")
        }
    }
}

/// A forwarding in a host's list; `autoStart` applies it whenever the connection is ready.
public struct SavedForward: Codable, Equatable, Sendable {
    public var forward: PortForward
    public var autoStart: Bool

    public init(_ forward: PortForward, autoStart: Bool = false) {
        self.forward = forward
        self.autoStart = autoStart
    }
}

/// Per-host session settings.
public struct HostSettings: Codable, Equatable, Sendable {
    /// e.g. `tmux new -A -s main`; empty or nil = plain login shell.
    public var remoteCommand: String?
    /// Sent as `LANG`; nil = don't send. A server whose PAM sets LANG wins.
    public var remoteLang: String? = "C.UTF-8"
    /// Tab and session-list colour; nil = none.
    public var color: HostColor?
    /// Saved port forwardings (technical-design.md §5.7).
    public var forwards: [SavedForward] = []
    /// Connect through tmux integration (§15): attach to this session, creating it if needed;
    /// its windows become tabs. Takes the place of `remoteCommand`. nil = off.
    public var tmuxSession: String?
    /// The profile this host's terminals use (§18); nil, or one that is gone: the default.
    public var profile: UUID?
    /// Other addresses the same machine answers at, tried when connecting (§5.12), as typed:
    /// `192.168.1.20`, `nas.example.com:2222`, `[fd00::5]:22`.
    public var alternates: [String] = []
    /// Only in what an earlier version wrote: a look of its own, now a profile (`SettingsValues.unify`).
    public var themeID: String?
    public var fontFamily: String?
    /// "断线后程序继续运行" (§23.14): a small program of carTerm's on the machine itself holds its
    /// terminals, whoever keeps the tabs. Where the program is not there, tabs are as ever.
    public var keepsPrograms = false

    public init(remoteCommand: String? = nil, remoteLang: String? = "C.UTF-8", color: HostColor? = nil,
                forwards: [SavedForward] = [], tmuxSession: String? = nil, profile: UUID? = nil) {
        self.profile = profile
        self.remoteCommand = remoteCommand
        self.remoteLang = remoteLang
        self.color = color
        self.forwards = forwards
        self.tmuxSession = tmuxSession
    }

    /// The command a new tab on this host runs: tmux in control mode when integration is on.
    public var launchCommand: String? {
        if let t = tmuxSession, TmuxCommand.isValidSessionName(t) { return TmuxLaunch.command(session: t) }
        return remoteCommand
    }

    private enum CodingKeys: String, CodingKey { case remoteCommand, remoteLang, color, forwards, tmuxSession, profile, alternates, themeID, fontFamily, keepsPrograms }

    // Settings stored by earlier versions lack the newer keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        remoteCommand = try c.decodeIfPresent(String.self, forKey: .remoteCommand)
        remoteLang = try c.decodeIfPresent(String.self, forKey: .remoteLang)
        color = try c.decodeIfPresent(HostColor.self, forKey: .color)
        forwards = try c.decodeIfPresent([SavedForward].self, forKey: .forwards) ?? []
        tmuxSession = try c.decodeIfPresent(String.self, forKey: .tmuxSession)
        profile = try c.decodeIfPresent(UUID.self, forKey: .profile)
        alternates = try c.decodeIfPresent([String].self, forKey: .alternates) ?? []
        themeID = try c.decodeIfPresent(String.self, forKey: .themeID)
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily)
        keepsPrograms = try c.decodeIfPresent(Bool.self, forKey: .keepsPrograms) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(remoteCommand, forKey: .remoteCommand)
        try c.encodeIfPresent(remoteLang, forKey: .remoteLang)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encode(forwards, forKey: .forwards)
        try c.encodeIfPresent(tmuxSession, forKey: .tmuxSession)
        try c.encodeIfPresent(profile, forKey: .profile)
        try c.encode(alternates, forKey: .alternates)
        try c.encodeIfPresent(themeID, forKey: .themeID)
        try c.encodeIfPresent(fontFamily, forKey: .fontFamily)
        // Only where it is on: what an earlier carTerm reads back is as it wrote it.
        if keepsPrograms { try c.encode(true, forKey: .keepsPrograms) }
    }
}

/// A saved command for the dock's quick-command page (technical-design.md §13 快捷命令).
public struct QuickCommand: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var command: String
    /// Press Return after each line; otherwise the text is typed and left at the prompt.
    public var pressReturn: Bool

    public init(id: UUID = UUID(), name: String, command: String, pressReturn: Bool = true) {
        self.id = id
        self.name = name
        self.command = command
        self.pressReturn = pressReturn
    }
}

/// UserDefaults-backed storage. The defaults suite is injectable for tests.
public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private static let prefsKey = "preferences.v1"
    private static let hostsKey = "hostSettings.v1"
    private static let quickKey = "quickCommands.v1"
    private static let bookmarksKey = "bookmarks.v1"
    /// Bookmarks with optional names (§6.4 收藏与最近); read from v1 until first written.
    private static let bookmarksV2Key = "bookmarks.v2"
    private static let recentKey = "recentDirectories.v1"
    private static let savedHostsKey = "savedHosts.v1"

    /// Posted after any host's settings change (object: the alias).
    public static let hostSettingsDidChange = Notification.Name("CarTermHostSettingsDidChange")

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var preferences: AppPreferences {
        get { decode(AppPreferences.self, Self.prefsKey) ?? AppPreferences() }
        set { encode(newValue, Self.prefsKey) }
    }

    /// Command palette picks, most recent first (§13 命令面板).
    public var paletteRecent: [String] {
        get { defaults.stringArray(forKey: "palette.recent.v1") ?? [] }
        set { defaults.set(Array(newValue.prefix(30)), forKey: "palette.recent.v1") }
    }

    /// The user's own shortcuts: what differs from the defaults (§16.2).
    public var shortcuts: ShortcutMap {
        get { decode(ShortcutMap.self, "shortcuts.v1") ?? ShortcutMap() }
        set {
            if newValue.overrides.isEmpty { remove("shortcuts.v1") } else { encode(newValue, "shortcuts.v1") }
        }
    }

    /// The looks for some of the machines (§18).
    public var profiles: [Profile] {
        get { decode([Profile].self, "profiles.v1") ?? [] }
        set {
            if newValue.isEmpty { remove("profiles.v1") } else { encode(newValue, "profiles.v1") }
        }
    }

    /// The profile a host is assigned (`localBookmarksKey` for this Mac), if it still exists.
    public func profile(forHost alias: String) -> Profile? {
        guard let id = hostSettings(for: alias).profile else { return nil }
        return profiles.first { $0.id == id }
    }

    /// Assigns a host to a profile (nil: the default). A host has one profile.
    public func setProfile(_ id: UUID?, forHost alias: String) {
        var h = hostSettings(for: alias)
        guard h.profile != id else { return }
        h.profile = id
        setHostSettings(h, for: alias)
    }

    /// The hosts assigned to a profile.
    public func hosts(usingProfile id: UUID) -> Set<String> {
        Set(allHostSettings.filter { $0.value.profile == id }.keys)
    }

    /// Removes a profile; its hosts go back to the default.
    public func removeProfile(_ id: UUID) {
        profiles = profiles.filter { $0.id != id }
        for alias in hosts(usingProfile: id) { setProfile(nil, forHost: alias) }
    }

    /// The triggers (§17). Nil: never set (the app then starts the list
    /// with its examples).
    public var triggers: [Trigger]? {
        get { decode([Trigger].self, "triggers.v1") }
        set { if let newValue { encode(newValue, "triggers.v1") } else { remove("triggers.v1") } }
    }

    /// Windows and tabs at the last quit (§13 恢复窗口和标签); nil: none saved.
    public var savedWorkspace: SavedWorkspace? {
        get { decode(SavedWorkspace.self, "workspace.v1") }
        set {
            if let newValue { encode(newValue, "workspace.v1") } else { defaults.removeObject(forKey: "workspace.v1") }
        }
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

    public static let quickCommandsDidChange = Notification.Name("CarTermQuickCommandsDidChange")

    public var quickCommands: [QuickCommand] {
        get { decode([QuickCommand].self, Self.quickKey) ?? [] }
        set {
            encode(newValue, Self.quickKey)
            NotificationCenter.default.post(name: Self.quickCommandsDidChange, object: nil)
        }
    }

    /// Bookmarked directories per host alias (`SettingsStore.localBookmarksKey` for this Mac),
    /// in the order they were added.
    public static let localBookmarksKey = "\u{0}local"

    /// Posted after bookmarks or the recent directories change (§6.4 收藏与最近).
    public static let placesDidChange = Notification.Name("CarTermPlacesDidChange")

    public func bookmarks(for host: String) -> [String] {
        bookmarkEntries(for: host).map(\.path)
    }

    /// The host's bookmarks, in the order the author keeps them.
    public func bookmarkEntries(for host: String) -> [Bookmark] {
        allBookmarks[host] ?? []
    }

    var allBookmarks: [String: [Bookmark]] {
        if let v2 = decode([String: [Bookmark]].self, Self.bookmarksV2Key) { return v2 }
        return (decode([String: [String]].self, Self.bookmarksKey) ?? [:]).mapValues { $0.map { Bookmark(path: $0) } }
    }

    private func saveBookmarks(_ all: [String: [Bookmark]]) {
        encode(all, Self.bookmarksV2Key)
        NotificationCenter.default.post(name: Self.placesDidChange, object: nil)
    }

    public func setBookmarks(_ list: [Bookmark], for host: String) {
        var all = allBookmarks
        all[host] = list.isEmpty ? nil : list
        saveBookmarks(all)
    }

    /// Adds `path` (or renames it when already there). An empty name means the folder's own.
    public func addBookmark(_ path: String, name: String? = nil, for host: String) {
        var list = bookmarkEntries(for: host)
        let n = name?.trimmingCharacters(in: .whitespaces)
        let b = Bookmark(path: path, name: (n?.isEmpty ?? true) ? nil : n)
        if let i = list.firstIndex(where: { $0.path == path }) { list[i] = b } else { list.append(b) }
        setBookmarks(list, for: host)
    }

    /// Adds or removes `path`; returns whether it is bookmarked afterwards.
    @discardableResult
    public func toggleBookmark(_ path: String, for host: String) -> Bool {
        var list = bookmarkEntries(for: host)
        let added: Bool
        if let i = list.firstIndex(where: { $0.path == path }) { list.remove(at: i); added = false }
        else { list.append(Bookmark(path: path)); added = true }
        setBookmarks(list, for: host)
        return added
    }

    // MARK: Recent directories (§6.4 收藏与最近)

    public static let recentLimit = 10
    /// A visit's weight halves every three days.
    public static let recentHalfLife: TimeInterval = 3 * 86400

    /// Most visited, most recently first.
    public func recentDirectories(now: Date = Date()) -> [RecentDirectory] {
        (decode([RecentDirectory].self, Self.recentKey) ?? [])
            .sorted { $0.score(at: now) > $1.score(at: now) }
    }

    /// One piece of work in `path` on `host` (the session-list name, or `localBookmarksKey`);
    /// `weight` 1, or `WorkActivity.homeWeight` in the home directory.
    public func recordVisit(host: String, path: String, weight: Double = 1, now: Date = Date()) {
        var list = decode([RecentDirectory].self, Self.recentKey) ?? []
        if let i = list.firstIndex(where: { $0.host == host && $0.path == path }) {
            list[i].points = list[i].score(at: now) + weight
            list[i].last = now
        } else {
            list.append(RecentDirectory(host: host, path: path, points: weight, last: now))
        }
        // Full: drop the weakest other entry, so the one just visited always stays.
        while list.count > Self.recentLimit,
              let weakest = list.indices.filter({ !(list[$0].host == host && list[$0].path == path) })
                  .min(by: { list[$0].score(at: now) < list[$1].score(at: now) }) {
            list.remove(at: weakest)
        }
        saveRecent(list)
    }

    public func removeRecent(host: String, path: String) {
        saveRecent((decode([RecentDirectory].self, Self.recentKey) ?? []).filter { !($0.host == host && $0.path == path) })
    }

    public func clearRecent() { saveRecent([]) }

    private func saveRecent(_ list: [RecentDirectory]) {
        encode(list, Self.recentKey)
        NotificationCenter.default.post(name: Self.placesDidChange, object: nil)
    }

    // MARK: Connections created in carTerm (technical-design.md §5.10)

    public static let savedHostsDidChange = Notification.Name("CarTermSavedHostsDidChange")

    public var savedHosts: [SavedHost] { decode([SavedHost].self, Self.savedHostsKey) ?? [] }

    /// Adds `host`, or replaces the one named `oldName`. A rename carries the host's
    /// settings (colour, forwards, …) and bookmarks over to the new name.
    public func saveHost(_ host: SavedHost, replacing oldName: String? = nil) {
        var list = savedHosts
        let old = oldName ?? host.name
        let position = list.firstIndex { $0.name == old } ?? list.firstIndex { $0.name == host.name }
        list.removeAll { $0.name == old || $0.name == host.name }
        list.insert(host, at: min(position ?? list.count, list.count))
        // Other connections name this one as a jump host by name (§5.10).
        if let oldName, oldName != host.name { list = list.map { $0.renamingJump(from: oldName, to: host.name) } }
        encode(list, Self.savedHostsKey)
        if let oldName, oldName != host.name {
            renameInTriggers { $0.map { $0 == oldName ? host.name : $0 } }
            var settings = allHostSettings
            if let s = settings.removeValue(forKey: oldName) { settings[host.name] = s; encode(settings, Self.hostsKey) }
            var marks = allBookmarks
            if let b = marks.removeValue(forKey: oldName) { marks[host.name] = b; saveBookmarks(marks) }
            let recent = decode([RecentDirectory].self, Self.recentKey) ?? []
            if recent.contains(where: { $0.host == oldName }) {
                saveRecent(recent.map { var r = $0; if r.host == oldName { r.host = host.name }; return r })
            }
            NotificationCenter.default.post(name: Self.hostSettingsDidChange, object: host.name)
        }
        NotificationCenter.default.post(name: Self.savedHostsDidChange, object: nil)
    }

    /// Removes the saved host and everything stored under its name.
    public func removeHost(named name: String) {
        encode(savedHosts.filter { $0.name != name }, Self.savedHostsKey)
        renameInTriggers { $0.filter { $0 != name } }
        var settings = allHostSettings
        if settings.removeValue(forKey: name) != nil { encode(settings, Self.hostsKey) }
        var marks = allBookmarks
        if marks.removeValue(forKey: name) != nil { saveBookmarks(marks) }
        let recent = decode([RecentDirectory].self, Self.recentKey) ?? []
        if recent.contains(where: { $0.host == name }) { saveRecent(recent.filter { $0.host != name }) }
        NotificationCenter.default.post(name: Self.hostSettingsDidChange, object: name)
        NotificationCenter.default.post(name: Self.savedHostsDidChange, object: nil)
    }

    private func renameInTriggers(_ change: ([String]) -> [String]) {
        guard let was = triggers else { return }
        let now = was.map { t in var t = t; t.rename(change); return t }
        if now != was { triggers = now }
    }

    /// At launch: what earlier versions wrote, in the form of today.
    public func unify(themes: [String: String], examples: [Trigger]) {
        let was = SettingsValues(self)
        var now = was
        now.unify(themes: themes, examples: examples)
        guard now != was else { return }
        if now.triggers != was.triggers { triggers = now.triggers }
        if now.profiles != was.profiles { profiles = now.profiles }
        replaceHosts(now)
    }

    var allHostSettings: [String: HostSettings] {
        decode([String: HostSettings].self, Self.hostsKey) ?? [:]
    }

    private func decode<T: Decodable>(_ t: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(t, from: $0) }
    }

    private func encode<T: Encodable>(_ v: T, _ key: String) {
        guard let d = try? JSONEncoder().encode(v) else { return }
        defaults.set(d, forKey: key)
        if Self.inFiles.contains(key) { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    private func remove(_ key: String) {
        defaults.removeObject(forKey: key)
        if Self.inFiles.contains(key) { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    // MARK: Settings files (technical-design.md §16.4)

    /// Posted when something that the settings files hold was set.
    public static let didChange = Notification.Name("CarTermSettingsDidChange")
    private static let inFiles: Set<String> = [prefsKey, hostsKey, quickKey, bookmarksV2Key, savedHostsKey, "shortcuts.v1", "profiles.v1", "triggers.v1"]

    /// Whether the files are used; nil: never said.
    public var usesFiles: Bool? {
        get { defaults.object(forKey: "settingsFiles") as? Bool }
        set { defaults.set(newValue, forKey: "settingsFiles") }
    }

    /// Puts hosts.json's connections, settings and bookmarks in place of the present ones.
    public func replaceHosts(_ v: SettingsValues) {
        let old = SettingsValues(self)
        if v.savedHosts != old.savedHosts {
            encode(v.savedHosts, Self.savedHostsKey)
            let gone = Set(old.savedHosts.map(\.name)).subtracting(v.savedHosts.map(\.name))
            let recent = decode([RecentDirectory].self, Self.recentKey) ?? []
            if recent.contains(where: { gone.contains($0.host) }) { saveRecent(recent.filter { !gone.contains($0.host) }) }
        }
        if v.hostSettings != old.hostSettings { encode(v.hostSettings, Self.hostsKey) }
        if v.bookmarks != old.bookmarks { saveBookmarks(v.bookmarks) }
        for alias in Set(v.hostSettings.keys).union(old.hostSettings.keys) where v.hostSettings[alias] != old.hostSettings[alias] {
            NotificationCenter.default.post(name: Self.hostSettingsDidChange, object: alias)
        }
        if v.savedHosts != old.savedHosts { NotificationCenter.default.post(name: Self.savedHostsDidChange, object: nil) }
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
    /// `kept`: the server has the service (§23.11); `again`: maybe this tab's program from before.
    /// `by`: another machine has it, and goes on to `target`, which is called `there` on it; `loggedIn`: what else this Mac wants
    /// of the target has its connection already. `folder`: where it begins on a machine without
    /// ssh, where nothing is run for that.
    public init(target: SSHTarget, controlPath: String, settings: HostSettings, exitStatusFile: String? = nil,
                sessionMarker: String? = nil, kept: Bool = false, again: Bool = false, by hub: SSHTarget? = nil, there: String? = nil, loggedIn: Bool = false, folder: String? = nil) {
        let lang = settings.remoteLang.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        var command = settings.remoteCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        if command?.isEmpty == true { command = nil }
        // Without ssh the service is all that there is (§23.13).
        let by = hub ?? target
        if by.page != nil || sessionMarker != nil && (hub != nil || again || kept && Self.canBeKept(target, settings)) {
            let id = sessionMarker ?? UUID().uuidString.lowercased()
            // The target's own program holds its terminals (§23.14 "断线后程序继续运行"): the one
            // that keeps the tab comes to the terminal through it, and finds the same one again.
            if hub != nil, target.page == nil, settings.keepsPrograms, Self.canBeKept(target, settings) {
                command = ServerService.shell(id: id, again: again, command: command).line
            }
            let its = ServerService.shell(id: id, again: again, in: folder, to: hub.map { _ in there ?? target.value }, command: command)
            command = by.page?.at(its.words).commandLine ?? its.line
        }
        var options = SSHCommandLine.TerminalOptions(remoteLang: lang, remoteCommand: command, sessionMarker: sessionMarker)
        // There is another way, which is offered then.
        if hub != nil { options.connectTimeout = 5 }
        if let c = target.container {
            // Container (§5.11): start it if needed, then a shell (or the remote command) in it.
            var env: [(String, String)] = [("TERM", "xterm-256color"), ("COLORTERM", "truecolor")]
            if let lang { env.append(("LANG", lang)) }
            if let m = sessionMarker, !m.isEmpty { env.append((SSHCommandLine.sessionMarkerVariable, m)) }
            let cmd = settings.remoteCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
            let script = Docker.terminalScript(c, environment: env, command: cmd?.isEmpty == false ? cmd : nil)
            let full = exitStatusFile.map { "\(script); echo $? > \(SSHCommandLine.shellQuote($0))" } ?? script
            self.command = "/bin/sh -c \(SSHCommandLine.shellQuote(full))"
            self.exitStatusFile = exitStatusFile
            environment = [:]
            return
        }
        let ssh = by.page != nil ? command ?? "" : SSHCommandLine.terminalCommand(by, controlPath: controlPath, options: options)
        if exitStatusFile != nil || hub != nil {
            // Both in one terminal: a password is asked for here, as ever. Where the target cannot
            // be reached from this Mac the session comes all the same. When attaching to an
            // existing remote tab (`again`), attach via the hub immediately without blocking on X (§25.5).
            let first = hub == nil || loggedIn || again || !target.isSSH ? "" : SSHCommandLine.login(target, controlPath: controlPath, options: options) + "; "
            let script = first + ssh + (exitStatusFile.map { "; echo $? > \(SSHCommandLine.shellQuote($0))" } ?? "")
            self.command = "/bin/sh -c \(SSHCommandLine.shellQuote(script))"
        } else {
            self.command = ssh
        }
        self.exitStatusFile = exitStatusFile
        environment = ChildEnvironment.terminalVariables(remoteLang: lang)
        // Sent with SendEnv from this ssh's own environment (§7.6).
        if let m = sessionMarker, !m.isEmpty { environment[SSHCommandLine.sessionMarkerVariable] = m }
    }

    /// Not tmux's own connection: the session is kept by tmux.
    public static func canBeKept(_ target: SSHTarget, _ settings: HostSettings) -> Bool {
        !target.isContainer && !TmuxLaunch.entersControlMode(settings.remoteCommand)
    }

    /// A new place for a status file.
    public static func newExitStatusFile() -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carTerm-exit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent(UUID().uuidString).path
    }

    /// Beside it: which kept passwords this launch has been given (§5.4).
    public static func answeredFile(beside status: String) -> String { status + ".asked" }

    /// Both, once the terminal is gone.
    public static func removeFiles(of status: String) {
        for p in [status, answeredFile(beside: status)] { try? FileManager.default.removeItem(atPath: p) }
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

/// A bookmarked folder (§6.4 收藏与最近); `name` replaces the folder's own name in the list.
public struct Bookmark: Codable, Equatable, Sendable {
    public var path: String
    public var name: String?

    public init(path: String, name: String? = nil) {
        self.path = path
        self.name = name
    }

    /// What the list shows.
    public var title: String { name ?? RemotePath.name(path) }
}

/// A directory worked in, on any host (§6.4 收藏与最近).
public struct RecentDirectory: Codable, Equatable, Sendable {
    /// The session-list name (alias, carTerm connection, `docker:<name>`), or
    /// `SettingsStore.localBookmarksKey` for this Mac.
    public var host: String
    public var path: String
    /// Visits, decayed to `last`.
    public var points: Double
    public var last: Date

    public init(host: String, path: String, points: Double, last: Date) {
        self.host = host; self.path = path; self.points = points; self.last = last
    }

    /// Points decayed to `now`.
    public func score(at now: Date) -> Double {
        points * pow(0.5, max(0, now.timeIntervalSince(last)) / SettingsStore.recentHalfLife)
    }
}
