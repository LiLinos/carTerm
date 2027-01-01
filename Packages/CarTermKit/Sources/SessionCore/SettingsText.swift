import Foundation
import SSHControl

/// Everything the settings files hold (technical-design.md §16.4): how carTerm looks and
/// behaves in settings.json, the connections in hosts.json, so that the first can be in a
/// public repository without the second.
public struct SettingsValues: Equatable, Sendable {
    public var preferences = AppPreferences()
    public var shortcuts = ShortcutMap()
    /// nil: never set (the app then shows its examples).
    public var triggers: [Trigger]?
    public var profiles: [Profile] = []
    public var quickCommands: [QuickCommand] = []
    public var savedHosts: [SavedHost] = []
    public var hostSettings: [String: HostSettings] = [:]
    public var bookmarks: [String: [Bookmark]] = [:]

    public init() {}

    /// What only the app knows: the names a file may use.
    public struct Known: Sendable {
        /// By their ids, what they are called.
        public var themes: [String: String]
        public var shortcuts: Set<String>
        /// The triggers shown while none were ever set.
        public var examples: [Trigger]
        public init(themes: [String: String], shortcuts: Set<String>, examples: [Trigger] = []) { self.themes = themes; self.shortcuts = shortcuts; self.examples = examples }
    }

    // MARK: Names

    /// The preferences in the order they are written; every one but those of `ofThisMac`.
    static let order = [
        "theme", "font", "chineseFont", "fontSize", "ligatures", "cursorShape", "cursorBlink", "outputHighlighting", "highlightFullScreen", "showLineGutter", "showServerLoad",
        "optionAsAlt", "copyOnSelect", "rightClickPaste", "pasteProtection", "swipeBetweenTabs", "horizontalScrollToMouseApps",
        "bellSound", "historyMB",
        "closeTabOnCleanExit", "confirmCloseRunning", "restoreWorkspace", "openLocalOnLaunch", "notifyLongCommands", "longCommandSeconds",
        "stopStartedContainers", "downloadDirectory", "openRules", "previewMaxMB", "editorConveniences", "gitMarks", "useRsync",
        "separateTransferConnection",
    ]
    /// A preference's name in the file, where it differs from the one in `AppPreferences`.
    static let internalNames = ["theme": "themeID", "font": "fontFamily", "chineseFont": "cjkFontFamily"]
    /// Of earlier versions, and still in people's files.
    static let former = ["keepProgramsOnQuit"]
    /// Decided on each Mac itself: whether programs may act on servers through carTerm, and
    /// what they must ask for (§14.4), and which links open without asking. A program could
    /// otherwise write itself a permission.
    static let ofThisMac: Set<String> = ["agentEnabled", "agentConfirm", "openedSchemes"]
    /// Words a preference takes.
    static let choices: [String: Set<String>] = [
        "optionAsAlt": ["false", "true", "left", "right"], "pasteProtection": ["unsafe", "multiline", "off"],
        "cursorShape": ["block", "bar", "underline"],
    ]
    /// This Mac among the hosts; no alias has a blank.
    static let thisMac = "this Mac"

    /// `menu.newTab:` is `newTab` in the file; `terminal.clear_screen` stays.
    public static func shortcutName(_ id: String) -> String {
        guard id.hasPrefix("menu."), let colon = id.firstIndex(of: ":") else { return id }
        return String(id[id.index(id.startIndex, offsetBy: 5)..<colon] + id[id.index(after: colon)...])
    }

    static func shortcutID(_ name: String) -> String {
        guard !["terminal.", "menu.", "script."].contains(where: name.hasPrefix) else { return name }
        let parts = name.split(separator: "#", maxSplits: 1)
        return "menu.\(parts.first ?? ""):" + (parts.count > 1 ? "#\(parts[1])" : "")
    }

    static func short(_ path: String, home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func full(_ path: String, home: String) -> String {
        path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }

    // MARK: Writing

    /// settings.json: what differs from the defaults.
    public func settingsObject(home: String) -> JSON.Object {
        var out = JSON.Object()
        if case .object(let mine)? = try? JSON(encoding: preferences), case .object(let usual)? = try? JSON(encoding: AppPreferences()) {
            for name in Self.order where name != "openRules" {
                let k = Self.internalNames[name] ?? name
                if mine[k] != usual[k] { out[name] = mine[k] }
            }
        }
        if let d = preferences.downloadDirectory { out["downloadDirectory"] = .string(Self.short(d, home: home)) }
        if !preferences.openRules.isEmpty {
            out["openRules"] = .array(preferences.openRules.map { r in
                let app = switch r.action { case .editor: "editor"; case .defaultApp: "default"; case .app(let path): Self.short(path, home: home) }
                return .object(.init([("suffix", .string(r.suffix)), ("open", .string(app)), ("syncBack", r.syncBack ? .bool(true) : nil)]))
            })
        }
        if !shortcuts.overrides.isEmpty {
            out["shortcuts"] = .object(.init(shortcuts.overrides.map { (Self.shortcutName($0), JSON.string($1.text)) }.sorted { $0.0 < $1.0 }))
        }
        if let triggers { out["triggers"] = .array(triggers.map(Self.json)) }
        if !profiles.isEmpty {
            let names = profileNames
            out["profiles"] = .array(profiles.map { p in
                .object(.init([("name", .string(names[p.id] ?? p.name)), ("theme", p.themeID.map(JSON.string)), ("font", p.fontFamily.map(JSON.string)),
                               ("fontSize", p.fontSize.map(JSON.number)), ("triggers", p.triggers.map { .array($0.map(Self.json)) })]))
            })
        }
        if !quickCommands.isEmpty {
            out["quickCommands"] = .array(quickCommands.map {
                .object(.init([("name", .string($0.name)), ("command", .string($0.command)), ("pressReturn", $0.pressReturn ? nil : .bool(false))]))
            })
        }
        return out
    }

    /// Hosts name their profile: no two alike.
    private var profileNames: [UUID: String] {
        var used: Set<String> = [], out: [UUID: String] = [:]
        for p in profiles {
            var n = p.name, i = 2
            while !used.insert(n).inserted { n = "\(p.name) \(i)"; i += 1 }
            out[p.id] = n
        }
        return out
    }

    private static func json(_ t: Trigger) -> JSON {
        guard case .object(let o)? = try? JSON(encoding: t), case .object(let usual)? = try? JSON(encoding: Trigger()) else { return .null }
        var out = JSON.Object([("name", t.name.isEmpty ? nil : .string(t.name)), ("pattern", .string(t.pattern))])
        for k in o.keys where !["id", "name", "pattern", "only", "except"].contains(k) && o[k] != usual[k] { out[k] = o[k] }
        for (k, machines) in [("only", t.only), ("except", t.except)] {
            out[k] = machines.map { .array($0.map { .string($0 == SettingsStore.localBookmarksKey ? thisMac : $0) }) }
        }
        return .object(out)
    }

    /// hosts.json: one entry a host, whether made in carTerm (with `hostName`) or an alias of
    /// ~/.ssh/config that has settings or bookmarks here.
    public func hostsObject(home: String) -> JSON.Object {
        var out = JSON.Object()
        let names = profileNames, saved = Dictionary(savedHosts.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let others = Set(hostSettings.keys).union(bookmarks.keys).subtracting(saved.keys).sorted()
        // This Mac's own key sorts first.
        for n in others.prefix { $0 == SettingsStore.localBookmarksKey } + savedHosts.map(\.name) + others.drop(while: { $0 == SettingsStore.localBookmarksKey }) {
            let isLocal = n == SettingsStore.localBookmarksKey
            var o = JSON.Object()
            if let h = saved[n] {
                o = .init([("hostName", .string(h.hostName)), ("user", h.user.map(JSON.string)), ("port", h.port.map { .number(Double($0)) }),
                           ("identityFile", h.identityFile.map { .string(Self.short($0, home: home)) }), ("proxyJump", h.proxyJump.map(JSON.string)),
                           ("proxy", h.proxy.map { .object(.init([("kind", .string($0.kind.rawValue)), ("value", .string($0.value))])) }), ("service", h.service.map(JSON.string))])
            }
            if let s = hostSettings[n] {
                o["color"] = s.color.map { .string($0.rawValue) }
                o["theme"] = s.themeID.map(JSON.string)
                o["font"] = s.fontFamily.map(JSON.string)
                o["profile"] = s.profile.flatMap { names[$0] }.map(JSON.string)
                o["tmuxSession"] = s.tmuxSession.map(JSON.string)
                o["remoteCommand"] = s.remoteCommand.map(JSON.string)
                if s.remoteLang != HostSettings().remoteLang { o["remoteLang"] = .string(s.remoteLang ?? "") }
                if !s.alternates.isEmpty { o["alternates"] = .array(s.alternates.map(JSON.string)) }
                if s.keepsPrograms { o["keepsPrograms"] = .bool(true) }
                if !s.forwards.isEmpty {
                    o["forwards"] = .array(s.forwards.map { f in
                        f.autoStart ? .object(.init([("forward", .string(f.forward.text)), ("autoStart", .bool(true))])) : .string(f.forward.text)
                    })
                }
            }
            if let b = bookmarks[n], !b.isEmpty {
                o["bookmarks"] = .array(b.map { b in
                    let path = JSON.string(isLocal ? Self.short(b.path, home: home) : b.path)
                    return b.name.map { .object(.init([("name", .string($0)), ("path", path)])) } ?? path
                })
            }
            if !o.isEmpty { out[isLocal ? Self.thisMac : n] = .object(o) }
        }
        return out
    }

    // MARK: Reading

    /// Takes over what settings.json says; what it leaves out is the default. Returns what
    /// does not fit, which counts as left out.
    public mutating func read(settings o: JSON.Object, home: String, known: Known) -> [String] {
        var f = Fields(o, at: "")
        var p = JSON.Object()
        for name in Self.order where name != "openRules" {
            guard var v = f.take(name) else { continue }
            let k = Self.internalNames[name] ?? name
            if name == "optionAsAlt", case .bool(let b) = v { v = .string(b ? "true" : "false") }
            if case .number(let n) = v, name == "fontSize" { v = .number(min(72, max(6, n))) }
            if case .number(let n) = v, name == "previewMaxMB" { v = .number(min(10_000, max(1, n))) }
            if case .number(let n) = v, name == "historyMB" { v = .number(min(Double(AppPreferences.historyRange.upperBound), max(Double(AppPreferences.historyRange.lowerBound), n.rounded()))) }
            if case .string(let s) = v {
                if let words = Self.choices[name] ?? (name == "theme" ? Set(known.themes.keys) : nil), !words.contains(s) { f.wrong(name, v); continue }
                if name == "downloadDirectory" { v = .string(Self.full(s, home: home)) }
            }
            if v == .null || (try? JSON.object(.init([(k, v)])).decode(AppPreferences.self)) == nil { f.wrong(name, v) } else { p[k] = v }
        }
        var next = (try? JSON.object(p).decode(AppPreferences.self)) ?? AppPreferences()
        next.agentEnabled = preferences.agentEnabled
        next.agentConfirm = preferences.agentConfirm
        next.openedSchemes = preferences.openedSchemes

        var rules = preferences.openRules
        next.openRules = f.list("openRules") { r in
            guard let suffix = r.string("suffix"), !suffix.isEmpty, let open = r.string("open"), !open.isEmpty else { return r.missing("suffix, open") }
            let action: OpenRule.Action = open == "editor" ? .editor : open == "default" ? .defaultApp : .app(Self.full(open, home: home))
            let old = rules.firstIndex { $0.suffix == suffix }.map { rules.remove(at: $0) }
            return OpenRule(id: old?.id ?? UUID(), suffix: suffix, action: action, syncBack: r.bool("syncBack") ?? false)
        }
        preferences = next

        var map = ShortcutMap()
        if let v = f.take("shortcuts") {
            if case .object(let s) = v {
                for name in s.keys {
                    let id = Self.shortcutID(name)
                    // The scripts come later, and from other machines.
                    guard known.shortcuts.contains(id) || id.hasPrefix("script.") else { f.problems.append(L("shortcuts 里没有 \(name) 这个命令")); continue }
                    guard case .string(let t)? = s[name], let c = KeyCombo(text: t) else { f.wrong("shortcuts.\(name)", s[name]!); continue }
                    map.overrides[id] = c
                }
            } else { f.wrong("shortcuts", v) }
        }
        shortcuts = map

        let had = f.left["triggers"] != nil
        let list = Self.triggers(&f, like: triggers ?? [])
        triggers = had ? list : nil

        var olds = profiles
        profiles = f.list("profiles") { r -> Profile? in
            guard let name = r.string("name"), !name.isEmpty else { return r.missing("name") }
            let old = olds.firstIndex { $0.name == name }.map { olds.remove(at: $0) }
            var p = Profile(id: old?.id ?? UUID(), name: name)
            if let t = r.string("theme") { if known.themes[t] != nil { p.themeID = t } else { r.wrong("theme", .string(t)) } }
            p.fontFamily = r.string("font")
            p.fontSize = r.number("fontSize").map { min(72, max(6, $0)) }
            // As earlier versions had it: `unify`.
            if r.left["triggers"] != nil { p.triggers = Self.triggers(&r, like: old?.triggers ?? []) }
            return p
        }

        var commands = quickCommands
        quickCommands = f.list("quickCommands") { r in
            guard let command = r.string("command") else { return r.missing("command") }
            let name = r.string("name") ?? command
            let old = commands.firstIndex { $0.name == name }.map { commands.remove(at: $0) }
            return QuickCommand(id: old?.id ?? UUID(), name: name, command: command, pressReturn: r.bool("pressReturn") ?? true)
        }
        for k in Self.former { _ = f.take(k) }
        for k in Self.ofThisMac.sorted() where f.take(k) != nil { f.problems.append(L("\(k) 只能在每台 Mac 的设置窗口里改")) }
        return f.end()
    }

    private static func triggers(_ f: inout Fields, like present: [Trigger]) -> [Trigger] {
        var olds = present
        return f.list("triggers") { r -> Trigger? in
            guard let pattern = r.string("pattern") else { return r.missing("pattern") }
            var t = Trigger(name: r.string("name") ?? "", pattern: pattern, ignoreCase: r.bool("ignoreCase") ?? false, instant: r.bool("instant") ?? false,
                            enabled: r.bool("enabled") ?? true, foreground: r.word("foreground"), background: r.word("background"),
                            notify: r.word("notify"), markTab: r.bool("markTab") ?? false, bell: r.bool("bell") ?? false, run: r.string("run"))
            func machines(_ k: String) -> [String]? { r.left[k] == nil ? nil : r.strings(k).map { $0 == Self.thisMac ? SettingsStore.localBookmarksKey : $0 }.sorted() }
            t.only = machines("only")
            t.except = machines("except").flatMap { $0.isEmpty ? nil : $0 }
            if let i = olds.firstIndex(where: { $0.name == t.name && $0.pattern == t.pattern }) { t.id = olds.remove(at: i).id }
            return t
        }
    }

    /// Takes over what hosts.json says, all of it: a host it lacks is gone. After the
    /// settings, whose profiles the hosts name.
    public mutating func read(hosts o: JSON.Object, home: String, known: Known) -> [String] {
        var problems: [String] = [], entries: [SavedHost] = []
        hostSettings = [:]
        bookmarks = [:]
        let profiles = Dictionary(profileNames.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        for name in o.keys {
            guard case .object(let entry)? = o[name] else { problems.append(L("“\(name)”应是 { … }")); continue }
            let isLocal = name == Self.thisMac, key = isLocal ? SettingsStore.localBookmarksKey : name
            guard isLocal || name.hasPrefix(ContainerRef.namePrefix) || (try? SSHTarget(name)) != nil else {
                problems.append(Fields.place(name) + SavedHost.Problem.badName.description); continue
            }
            var f = Fields(entry, at: name)
            if !isLocal, let host = f.string("hostName") {
                var proxy: SSHProxy?
                if let v = f.take("proxy") { proxy = try? v.decode(SSHProxy.self); if proxy == nil { f.wrong("proxy", v) } }
                entries.append(SavedHost(name: name, hostName: host, user: f.string("user"), port: f.number("port").map { Int($0) },
                                         identityFile: f.string("identityFile"), proxyJump: f.string("proxyJump"), proxy: proxy, service: f.string("service")).normalized)
            }
            var s = HostSettings(remoteCommand: f.string("remoteCommand"), color: f.word("color"), tmuxSession: f.string("tmuxSession"))
            if let lang = f.string("remoteLang") { s.remoteLang = lang.isEmpty ? nil : lang }
            if let p = f.string("profile") { s.profile = profiles[p]; if s.profile == nil { f.problems.append(Fields.place(name) + L("没有叫“\(p)”的外观")) } }
            s.alternates = f.strings("alternates")
            s.keepsPrograms = f.bool("keepsPrograms") ?? false
            if let t = f.string("theme") { if known.themes[t] != nil { s.themeID = t } else { f.wrong("theme", .string(t)) } }
            s.fontFamily = f.string("font")
            s.forwards = f.items("forwards").compactMap { v in
                var text: String?, auto = false
                switch v {
                case .string(let t): text = t
                case .object(let o):
                    if case .string(let t)? = o["forward"] { text = t }
                    auto = o["autoStart"] == .bool(true)
                default: break
                }
                guard let p = text.flatMap(PortForward.init(text:)) else { f.wrong("forwards", v); return nil }
                return SavedForward(p, autoStart: auto)
            }
            if s != HostSettings() { hostSettings[key] = s }
            let marks: [Bookmark] = f.items("bookmarks").compactMap { v in
                switch v {
                case .string(let p): return Bookmark(path: isLocal ? Self.full(p, home: home) : p)
                case .object(let o):
                    guard case .string(let p)? = o["path"] else { break }
                    var b = Bookmark(path: isLocal ? Self.full(p, home: home) : p)
                    if case .string(let n)? = o["name"], !n.isEmpty { b.name = n }
                    return b
                default: break
                }
                f.wrong("bookmarks", v)
                return nil
            }
            if !marks.isEmpty { bookmarks[key] = marks }
            problems += f.end()
        }
        // Checked together: a jump host may be another of them.
        savedHosts = entries.filter { h in
            do throws(SavedHost.Problem) { try h.validate(savedHosts: entries.filter { $0.name != h.name }); return true }
            catch { problems.append(Fields.place(h.name) + error.description); return false }
        }
        return problems
    }
}

/// Takes an object apart, noting what does not fit and what is left.
private struct Fields {
    var left: JSON.Object
    var problems: [String] = []
    private let place: String

    init(_ o: JSON.Object, at place: String) { self.init(o, in: place.isEmpty ? "" : Self.place(place)) }
    static func place(_ name: String) -> String { L("“\(name)”：") }
    private init(_ o: JSON.Object, in place: String) { left = o; self.place = place }

    mutating func take(_ k: String) -> JSON? {
        defer { left[k] = nil }
        return left[k]
    }

    mutating func wrong(_ k: String, _ v: JSON) { problems.append(place + L("\(k) 不能是 \(v.flat)")) }
    /// For the caller to return: without it the entry means nothing.
    mutating func missing<T>(_ k: String) -> T? { problems.append(place + L("少了 \(k)")); left = .init(); return nil }

    mutating func string(_ k: String) -> String? {
        guard let v = take(k) else { return nil }
        if case .string(let s) = v { return s }
        wrong(k, v)
        return nil
    }

    mutating func bool(_ k: String) -> Bool? {
        guard let v = take(k) else { return nil }
        if case .bool(let b) = v { return b }
        wrong(k, v)
        return nil
    }

    mutating func number(_ k: String) -> Double? {
        guard let v = take(k) else { return nil }
        if case .number(let n) = v, abs(n) < 1e9 { return n }
        wrong(k, v)
        return nil
    }

    mutating func word<T: RawRepresentable>(_ k: String) -> T? where T.RawValue == String {
        guard let s = string(k) else { return nil }
        if let w = T(rawValue: s) { return w }
        wrong(k, .string(s))
        return nil
    }

    mutating func items(_ k: String) -> [JSON] {
        guard let v = take(k) else { return [] }
        if case .array(let a) = v { return a }
        wrong(k, v)
        return []
    }

    mutating func strings(_ k: String) -> [String] {
        items(k).compactMap { if case .string(let s) = $0 { return s }; wrong(k, $0); return nil }
    }

    /// The objects of a list, each taken apart by `body`.
    mutating func list<T>(_ k: String, _ body: (inout Fields) -> T?) -> [T] {
        var out: [T] = []
        for (i, v) in items(k).enumerated() {
            guard case .object(let o) = v else { wrong(k, v); continue }
            var f = Fields(o, in: place + L("\(k) 第 \(i + 1) 项："))
            if let t = body(&f) { out.append(t) }
            problems += f.end()
        }
        return out
    }

    mutating func end() -> [String] {
        for k in left.keys { problems.append(place + L("不认识 \(k)")) }
        left = .init()
        return problems
    }
}

// MARK: Following each other

extension JSON.Object {
    /// Both sides' changes since `base`; where both changed the same, `mine`.
    static func merge(base: JSON.Object, mine: JSON.Object, theirs: JSON.Object) -> JSON.Object {
        var out = theirs
        for k in base.keys + mine.keys where mine[k] != base[k] {
            if case .object(let b)? = base[k], case .object(let m)? = mine[k], case .object(let t)? = theirs[k] {
                out[k] = .object(merge(base: b, mine: m, theirs: t))
            } else { out[k] = mine[k] }
        }
        return out
    }

    /// Two that never met: `theirs`, and what only `mine` has, so that nothing is lost.
    static func join(mine: JSON.Object, theirs: JSON.Object) -> JSON.Object {
        var out = theirs
        for k in mine.keys {
            switch (mine[k], theirs[k]) {
            case (let m?, nil): out[k] = m
            case (.object(let m)?, .object(let t)?): out[k] = .object(join(mine: m, theirs: t))
            case (.array(let m)?, .array(let t)?):
                func name(_ v: JSON) -> JSON { if case .object(let o) = v { o["name"] ?? o["suffix"] ?? o["path"] ?? v } else { v } }
                let has = t.map(name)
                out[k] = .array(t + m.filter { !has.contains(name($0)) })
            default: break
            }
        }
        return out
    }
}

/// Keeps the app's settings and the two files alike (§16.4).
public struct SettingsSync: Sendable {
    public enum File: String, CaseIterable, Sendable { case settings = "settings.json", hosts = "hosts.json" }

    public enum Cause: Sendable {
        /// The files are used for the first time here: both sides have settings of their own.
        case join
        /// The app starts: the files are what counts.
        case launch
        /// Something was set in the app.
        case here
        /// A file changed.
        case there
    }

    public struct Place: Equatable, Sendable {
        public var file: File
        public var line: Int
    }

    public struct Result: Sendable {
        public var values: SettingsValues
        /// What is wrong with the files, a line each.
        public var problems: [String] = []
        /// Where the first of them is, when that is a line that cannot be read.
        public var place: Place?
        /// Files carTerm wrote.
        public var written: [File] = []
    }

    public let folder: URL
    private let home: String
    private let known: SettingsValues.Known
    /// What both sides said when they last agreed.
    private var base: [File: JSON.Object] = [:]

    public init(folder: URL, home: String, known: SettingsValues.Known) { self.folder = folder; self.home = home; self.known = known }

    public static func exist(in folder: URL) -> Bool {
        File.allCases.contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.rawValue).path) }
    }

    /// Where a file really is: a repository's, linked here.
    public func location(_ f: File) -> URL { folder.appendingPathComponent(f.rawValue).resolvingSymlinksInPath() }

    private func object(_ v: SettingsValues, _ f: File) -> JSON.Object {
        f == .settings ? v.settingsObject(home: home) : v.hostsObject(home: home)
    }

    private func read(_ o: JSON.Object, _ f: File, into v: inout SettingsValues) -> [String] {
        f == .settings ? v.read(settings: o, home: home, known: known) : v.read(hosts: o, home: home, known: known)
    }

    public mutating func run(_ mine: SettingsValues, _ cause: Cause) -> Result {
        var r = Result(values: mine)
        for f in File.allCases {
            let url = location(f), m = object(r.values, f)
            var text: JSONText
            do {
                guard let t = try Self.contents(url) else {
                    // Not there: written with the next change here. (A repository switching
                    // branches takes files away.)
                    if cause == .there { continue }
                    if f == .settings || !m.isEmpty { write(JSONText(new: m).text, f, url, &r) }
                    base[f] = m
                    continue
                }
                text = try JSONText(t)
            } catch let p as JSONText.Problem {
                r.problems.insert(L("\(f.rawValue) 第 \(p.line) 行：\(p.message)"), at: 0)        // the worst first
                r.place = Place(file: f, line: p.line)
                continue        // left alone until it is right again; `base` stays
            } catch {
                r.problems.append(L("读不了 \(f.rawValue)：\(error.localizedDescription)"))
                continue
            }
            guard case .object(let o) = text.value else { continue }
            var v = r.values
            r.problems += read(o, f, into: &v).map { L("\(f.rawValue)：\($0)") }
            let theirs = object(v, f)
            let merged = cause == .join ? .join(mine: m, theirs: theirs) : JSON.Object.merge(base: base[f] ?? m, mine: m, theirs: theirs)
            if merged != theirs {
                text.change(from: theirs, to: merged)
                write(text.text, f, url, &r)
                v = r.values
                _ = read(merged, f, into: &v)
            }
            if merged != m { r.values = v }
            base[f] = merged
        }
        r.values.unify(themes: known.themes, examples: known.examples)
        return r
    }

    /// nil: no such file.
    private static func contents(_ url: URL) throws -> String? {
        do { return String(decoding: try Data(contentsOf: url), as: UTF8.self) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func write(_ text: String, _ f: File, _ url: URL, _ r: inout Result) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            r.written.append(f)
        } catch { r.problems.append(L("写不了 \(f.rawValue)：\(error.localizedDescription)")) }
    }
}

extension SettingsValues {
    /// As the app has them now.
    public init(_ store: SettingsStore) {
        preferences = store.preferences
        shortcuts = store.shortcuts
        triggers = store.triggers
        profiles = store.profiles
        quickCommands = store.quickCommands
        savedHosts = store.savedHosts
        hostSettings = store.allHostSettings
        bookmarks = store.allBookmarks.filter { !$0.value.isEmpty }
    }
}
