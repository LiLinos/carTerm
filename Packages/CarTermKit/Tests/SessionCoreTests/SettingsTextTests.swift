import Foundation
import SSHControl
import Testing
import TestSupport
@testable import SessionCore

@Suite struct SettingsTextTests {
    let known = SettingsValues.Known(themes: ["carterm": "carTerm", "carterm-dark": "carTerm Dark", "carterm-light": "carTerm Light"],
                                     shortcuts: ["menu.newTab:", "menu.close:#2", "terminal.clear_screen"])
    let home = "/Users/me"

    func object(_ s: String) throws -> JSON.Object {
        guard case .object(let o) = try JSONText(s).value else { return .init() }
        return o
    }

    /// Something of everything.
    func sample() -> SettingsValues {
        var v = SettingsValues()
        v.preferences.themeID = "carterm-dark"
        v.preferences.cjkFontFamily = ""
        v.preferences.fontSize = 14.5
        v.preferences.optionAsAlt = "left"
        v.preferences.downloadDirectory = "/Users/me/Work/下载"
        v.preferences.openRules = [OpenRule(suffix: "md", action: .app("/Applications/Typora.app"), syncBack: true), OpenRule(suffix: "log", action: .editor),
                                   OpenRule(suffix: "png", action: .defaultApp)]
        v.shortcuts.overrides = ["menu.newTab:": KeyCombo("t", command: true, control: true), "menu.close:#2": .unset, "terminal.clear_screen": KeyCombo("+", command: true),
                                "script.work.lua/go on": KeyCombo("7", command: true)]
        let prod = Profile(name: "生产", themeID: "carterm-light", fontSize: 15)
        v.profiles = [prod, Profile(name: "空")]
        v.triggers = [Trigger(name: "", pattern: "Password:", instant: true, enabled: false, bell: true),
                      Trigger(name: "错误", pattern: #"\berror\b"#, foreground: .red, notify: .whenAway, only: [SettingsStore.localBookmarksKey, "web-01"]),
                      Trigger(pattern: "warn", markTab: true, except: ["docker:db", "gate"])]
        v.quickCommands = [QuickCommand(name: "磁盘", command: "df -h"), QuickCommand(name: "日志", command: "tail -f \"$F\"\nls", pressReturn: false)]
        v.savedHosts = [SavedHost(name: "web-01", hostName: "10.0.1.31", user: "deploy", port: 2222, identityFile: "/Users/me/.ssh/id_work", proxyJump: "gate",
                                  proxy: SSHProxy(.socks5, "127.0.0.1:7890")), SavedHost(name: "gate", hostName: "gate.example.com")]
        var s = HostSettings(remoteCommand: "zsh -l", remoteLang: nil, color: .red, forwards: [SavedForward(.local(5432, 5432), autoStart: true),
                             SavedForward(PortForward(kind: .dynamic, listenPort: 1080)), SavedForward(PortForward(kind: .remote, listenPort: 9000, host: "fd00::5", hostPort: 80))], profile: prod.id)
        s.alternates = ["192.168.1.20", "nas.example.com:2222"]
        v.hostSettings = ["web-01": s, "alias": HostSettings(tmuxSession: "main"), SettingsStore.localBookmarksKey: HostSettings(profile: prod.id)]
        v.bookmarks = [SettingsStore.localBookmarksKey: [Bookmark(path: "/Users/me/proj", name: "项目"), Bookmark(path: "/etc")], "docker:db": [Bookmark(path: "/srv")]]
        return v
    }

    @Test func everythingComesBack() throws {
        let v = sample()
        var back = v                        // keeps the ids it knows
        #expect(back.read(settings: v.settingsObject(home: home), home: home, known: known) == [])
        #expect(back.read(hosts: v.hostsObject(home: home), home: home, known: known) == [])
        var want = v
        want.savedHosts[0].identityFile = "~/.ssh/id_work"      // ssh reads it so
        #expect(back == want)
        // On another Mac, with another home: the same files.
        var other = SettingsValues()
        #expect(other.read(settings: v.settingsObject(home: home), home: "/Users/you", known: known) == [])
        #expect(other.read(hosts: v.hostsObject(home: home), home: "/Users/you", known: known) == [])
        #expect(other.settingsObject(home: "/Users/you") == v.settingsObject(home: home))
        #expect(other.hostsObject(home: "/Users/you") == v.hostsObject(home: home))
        #expect(other.preferences.downloadDirectory == "/Users/you/Work/下载")
        #expect(other.hostSettings["web-01"]?.profile == other.profiles.first?.id)
        #expect(SettingsValues().settingsObject(home: home).isEmpty && SettingsValues().hostsObject(home: home).isEmpty)
    }

    /// "断线后程序继续运行" (§23.14): written only where it is on.
    @Test func itsOwnProgramHoldsItsTerminals() throws {
        var v = SettingsValues(), s = HostSettings()
        s.keepsPrograms = true
        v.hostSettings = ["build-box": s, "web-prod": HostSettings(color: .red)]
        let o = v.hostsObject(home: home)
        #expect(o.object("build-box")?["keepsPrograms"] == .bool(true))
        #expect(o.object("web-prod")?["keepsPrograms"] == nil)
        var back = SettingsValues()
        #expect(back.read(hosts: o, home: home, known: known) == [])
        #expect(back.hostSettings["build-box"]?.keepsPrograms == true && back.hostSettings["web-prod"]?.keepsPrograms == false)
        // As carTerm keeps it for itself: an earlier one reads back what it wrote.
        let kept = try JSONEncoder().encode(HostSettings(color: .red))
        #expect(!String(decoding: kept, as: UTF8.self).contains("keepsPrograms"))
        #expect(try JSONDecoder().decode(HostSettings.self, from: kept) == HostSettings(color: .red))
        #expect(try JSONDecoder().decode(HostSettings.self, from: JSONEncoder().encode(s)) == s)
        // What stood there before this was known.
        #expect(try JSONDecoder().decode(HostSettings.self, from: Data(#"{"remoteLang":"C.UTF-8","forwards":[],"alternates":[]}"#.utf8)) == HostSettings())
    }

    @Test func theFilesAsTheyLook() throws {
        #expect(JSONText(new: sample().settingsObject(home: home)).text == #"""
            {
              "theme": "carterm-dark",
              "chineseFont": "",
              "fontSize": 14.5,
              "optionAsAlt": "left",
              "downloadDirectory": "~/Work/下载",
              "openRules": [
                { "suffix": "md", "open": "/Applications/Typora.app", "syncBack": true },
                { "suffix": "log", "open": "editor" },
                { "suffix": "png", "open": "default" }
              ],
              "shortcuts": {
                "close#2": "",
                "newTab": "ctrl+cmd+t",
                "script.work.lua/go on": "cmd+7",
                "terminal.clear_screen": "cmd++"
              },
              "triggers": [
                { "pattern": "Password:", "bell": true, "enabled": false, "instant": true },
                {
                  "name": "错误",
                  "pattern": "\\berror\\b",
                  "foreground": "red",
                  "notify": "whenAway",
                  "only": ["this Mac", "web-01"]
                },
                { "pattern": "warn", "markTab": true, "except": ["docker:db", "gate"] }
              ],
              "profiles": [
                { "name": "生产", "theme": "carterm-light", "fontSize": 15 },
                { "name": "空" }
              ],
              "quickCommands": [
                { "name": "磁盘", "command": "df -h" },
                { "name": "日志", "command": "tail -f \"$F\"\nls", "pressReturn": false }
              ]
            }

            """#)
        #expect(JSONText(new: sample().hostsObject(home: home)).text == #"""
            {
              "this Mac": {
                "profile": "生产",
                "bookmarks": [
                  { "name": "项目", "path": "~/proj" },
                  "/etc"
                ]
              },
              "web-01": {
                "hostName": "10.0.1.31",
                "user": "deploy",
                "port": 2222,
                "identityFile": "~/.ssh/id_work",
                "proxyJump": "gate",
                "proxy": { "kind": "socks5", "value": "127.0.0.1:7890" },
                "color": "red",
                "profile": "生产",
                "remoteCommand": "zsh -l",
                "remoteLang": "",
                "alternates": ["192.168.1.20", "nas.example.com:2222"],
                "forwards": [
                  { "forward": "-L 5432:localhost:5432", "autoStart": true },
                  "-D 1080",
                  "-R 9000:[fd00::5]:80"
                ]
              },
              "gate": {
                "hostName": "gate.example.com"
              },
              "alias": {
                "tmuxSession": "main"
              },
              "docker:db": {
                "bookmarks": ["/srv"]
              }
            }

            """#)
    }

    /// Every preference is in the file, or said to be this Mac's own; the reference lists it.
    @Test func noPreferenceIsForgotten() throws {
        var p = AppPreferences()
        p.fontFamily = "x"; p.downloadDirectory = "x"
        guard case .object(let all) = try JSON(encoding: p) else { return }
        let written = Set(SettingsValues.order.map { SettingsValues.internalNames[$0] ?? $0 })
        #expect(written.union(SettingsValues.ofThisMac) == Set(all.keys))
        let doc = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../docs/settings-file.md"), encoding: .utf8)
        for name in SettingsValues.order { #expect(doc.contains("| `\(name)` |"), "\(name)") }
    }

    @Test func whatDoesNotFitIsSaidAndLeftOut() throws {
        var v = SettingsValues()
        let said = v.read(settings: try object("""
            {"fontsize": 15, "fontSize": "big", "theme": "solarised", "useRsync": false, "optionAsAlt": true, "pasteProtection": "never", "previewMaxMB": 90000,
             "agentConfirm": "never", "shortcuts": {"newTab": "t", "fly": "cmd+t", "terminal.clear_screen": "hyper+k"},
             "triggers": [{"name": "x"}, {"pattern": "y", "foreground": "mauve"}], "quickCommands": [{"command": "ls", "key": 1}, 5]}
            """), home: home, known: known)
        #expect(said.count == 12)
        for word in ["fontsize", "fontSize", "solarised", "pasteProtection", "agentConfirm", "shortcuts.newTab", "fly", "hyper+k", "pattern", "mauve", "key", "5"] {
            #expect(said.contains { $0.contains(word) }, "\(word) in \(said)")
        }
        #expect(v.preferences.fontSize == 13 && v.preferences.themeID == "carterm" && !v.preferences.useRsync && v.preferences.optionAsAlt == "true")
        #expect(v.preferences.agentConfirm == "production" && v.preferences.previewMaxMB == 10_000)
        #expect(v.read(settings: try object(#"{"cursorShape": "blob", "historyMB": 5000, "cursorBlink": false}"#), home: home, known: known).count == 1)
        #expect(v.preferences.cursorShape == "block" && v.preferences.historyMB == 1000 && !v.preferences.cursorBlink)
        _ = v.read(settings: try object(#"{"triggers": [{"pattern": "y"}], "quickCommands": [{"command": "ls"}]}"#), home: home, known: known)
        // Of earlier versions: neither used nor complained about.
        #expect(v.read(settings: try object(#"{"keepProgramsOnQuit": true}"#), home: home, known: known) == [])
        _ = v.read(settings: try object(#"{"triggers": [{"pattern": "y"}], "quickCommands": [{"command": "ls"}]}"#), home: home, known: known)
        #expect(v.triggers?.map(\.pattern) == ["y"] && v.quickCommands.map(\.name) == ["ls"])

        let hosts = v.read(hosts: try object("""
            {"-oProxyCommand=x": {"hostName": "a"}, "ok": {"hostName": "a b"}, "far": {"hostName": "a", "proxyJump": "ok"}, "red": {"color": "pink", "colour": "red"},
             "fwd": {"forwards": ["-L 1:2", "-L 80:a:90000", "-D 1080"], "profile": "none", "theme": "solarised"}, "n": 1}
            """), home: home, known: known)
        #expect(v.savedHosts.map(\.name) == ["far"])
        #expect(v.hostSettings.mapValues(\.forwards.count) == ["fwd": 1])
        for word in ["-oProxyCommand", "“ok”", "pink", "colour", "1:2", "90000", "none", "solarised", "“n”"] { #expect(hosts.contains { $0.contains(word) }, "\(word) in \(hosts)") }
    }

    @Test func shortcutsAsText() {
        for c in [KeyCombo("t", command: true, control: true, option: true, shift: true), KeyCombo("left", command: true), KeyCombo("+", command: true), KeyCombo("f5"), .unset] {
            #expect(KeyCombo(text: c.text) == c, "\(c.text)")
        }
        #expect(KeyCombo(text: "Command+Alt+T") == KeyCombo("t", command: true, option: true))
        for bad in ["t", "shift+t", "cmd", "cmd+", "cmd+foo", "win+t", "f99"] { #expect(KeyCombo(text: bad) == nil, "\(bad)") }
        for id in ["menu.newTab:", "menu.close:#2", "terminal.goto_split:left"] { #expect(SettingsValues.shortcutID(SettingsValues.shortcutName(id)) == id) }
    }

    // MARK: Following

    final class Folder {
        let url = testFolder.appendingPathComponent("carterm-settings-\(UUID().uuidString)")
        deinit { try? FileManager.default.removeItem(at: url) }
        subscript(f: String) -> String {
            get { (try? String(contentsOf: url.appendingPathComponent(f), encoding: .utf8)) ?? "" }
            set { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); try? Data(newValue.utf8).write(to: url.appendingPathComponent(f)) }
        }
    }

    @Test func bothSidesFollow() throws {
        let d = Folder()
        var sync = SettingsSync(folder: d.url, home: home, known: known)
        var r = sync.run(sample(), .join)
        #expect(r.written == [.settings, .hosts] && r.problems == [])
        var v = r.values
        // Nothing new: nothing written.
        #expect(sync.run(v, .there).written == [])
        // Set in the app: one line.
        let before = d["settings.json"]
        v.preferences.fontSize = 16
        r = sync.run(v, .here)
        #expect(r.written == [.settings] && r.values == v)
        #expect(d["settings.json"] == before.replacingOccurrences(of: "14.5", with: "16"))
        // Changed in the file, with a comment; then in the app: both stay.
        d["settings.json"] = d["settings.json"].replacingOccurrences(of: "\"optionAsAlt\": \"left\",", with: "\"optionAsAlt\": \"right\", // for é")
        r = sync.run(v, .there)
        #expect(r.values.preferences.optionAsAlt == "right" && r.written == [])
        v = r.values
        v.preferences.useRsync = false
        r = sync.run(v, .here)
        #expect(d["settings.json"].contains("\"right\", // for é"))
        #expect(try object(d["settings.json"])["useRsync"] == .bool(false))
        // Both at once: each its own; the same setting: the app's.
        d["settings.json"] = d["settings.json"].replacingOccurrences(of: "\"fontSize\": 16", with: "\"fontSize\": 20").replacingOccurrences(of: "carterm-dark", with: "carterm-light")
        v.preferences.fontSize = 11
        r = sync.run(v, .here)
        #expect(r.values.preferences.fontSize == 11 && r.values.preferences.themeID == "carterm-light")
        #expect(try object(d["settings.json"])["fontSize"] == .number(11))
        v = r.values
        // Broken by a merge: left alone, and what was set meanwhile comes in once it is right.
        let good = d["settings.json"]
        d["settings.json"] = "<<<<<<< HEAD\n" + good
        v.preferences.gitMarks = false
        r = sync.run(v, .here)
        #expect(r.problems.count == 1 && r.written == [] && r.values == v && d["settings.json"].hasPrefix("<<<"))
        d["settings.json"] = good.replacingOccurrences(of: "\"theme\": \"carterm-light\"", with: "\"theme\": \"carterm\"")
        r = sync.run(v, .there)
        #expect(!r.values.preferences.gitMarks && r.values.preferences.themeID == "carterm" && r.problems == [])
        #expect(try object(d["settings.json"])["gitMarks"] == .bool(false))
        // Taken away (another branch): nothing changes, and it is not put back.
        try FileManager.default.removeItem(at: d.url.appendingPathComponent("hosts.json"))
        v = r.values
        r = sync.run(v, .there)
        #expect(r.values == v && d["hosts.json"].isEmpty)
        #expect(sync.run(v, .here).written == [.hosts])
    }

    @Test func atLaunchTheFilesCount() throws {
        let d = Folder()
        var sync = SettingsSync(folder: d.url, home: home, known: known)
        _ = sync.run(sample(), .join)
        d["settings.json"] = "{\n  \"fontSize\": 18\n}\n"
        var next = SettingsSync(folder: d.url, home: home, known: known)
        let r = next.run(sample(), .launch)
        #expect(r.values.preferences.fontSize == 18 && r.values.preferences.themeID == "carterm" && r.values.triggers == nil && r.values.quickCommands.isEmpty)
        #expect(r.values.savedHosts.map(\.name) == ["web-01", "gate"] && r.written == [] )
        // The profile it had is gone with the settings: said, and the file left as it is.
        #expect(r.problems.count == 2 && d["hosts.json"].contains("生产"))
    }

    /// Files as an earlier version wrote them: rules in the profiles, a look on the machine.
    @Test func filesOfBefore() throws {
        let d = Folder()
        d["settings.json"] = #"""
            { // mine
              "triggers": [{ "name": "a", "pattern": "a" }],
              "profiles": [{ "name": "生产", "theme": "carterm-light", "triggers": [{ "name": "b", "pattern": "b" }] }]
            }
            """#
        d["hosts.json"] = #"{ "web-01": { "hostName": "10.0.1.31", "profile": "生产" }, "db": { "hostName": "10.0.1.32", "theme": "carterm-dark", "font": "Menlo" } }"#
        var sync = SettingsSync(folder: d.url, home: home, known: known)
        var r = sync.run(SettingsValues(), .launch)
        #expect(r.problems == [] && r.written == [])
        #expect(r.values.triggers?.map(\.name) == ["b", "a"] && r.values.triggers?.map(\.only) == [["web-01"], nil] && r.values.triggers?.map(\.except) == [nil, ["web-01"]])
        #expect(r.values.profiles.map(\.name) == ["生产", "carTerm Dark"] && r.values.profiles.last?.fontFamily == "Menlo")
        // With the next change here the files say it in the new way, and keep what else is in them.
        var v = r.values
        v.preferences.fontSize = 15
        r = sync.run(v, .here)
        #expect(r.values == v && r.written == [.settings, .hosts])
        #expect(d["settings.json"].contains("// mine"))
        let p = try object(d["settings.json"])["profiles"]
        #expect(p == v.settingsObject(home: home)["profiles"])
        #expect(try object(d["hosts.json"]).object("db") == object(#"{"hostName": "10.0.1.32", "profile": "carTerm Dark"}"#))
        #expect(sync.run(v, .there).values == v)
    }

    /// A Mac with settings of its own meets the files of another: nothing is lost.
    @Test func twoThatNeverMet() throws {
        let d = Folder()
        d["settings.json"] = #"{ "fontSize": 18, "quickCommands": [{ "name": "磁盘", "command": "df" }] } // from the other Mac"#
        d["hosts.json"] = #"{"web-01": {"hostName": "10.9.9.9", "bookmarks": ["/a"]}, "nas": {"hostName": "nas"}}"#
        var mine = sample()
        mine.bookmarks["web-01"] = [Bookmark(path: "/b")]
        var sync = SettingsSync(folder: d.url, home: home, known: known)
        let r = sync.run(mine, .join)
        #expect(r.values.preferences.fontSize == 18 && r.values.preferences.themeID == "carterm-dark")
        #expect(r.values.quickCommands.map(\.command) == ["df", "tail -f \"$F\"\nls"])
        #expect(r.values.savedHosts.map(\.name) == ["web-01", "nas", "gate"])
        #expect(r.values.savedHosts.first?.hostName == "10.9.9.9" && r.values.savedHosts.first?.user == "deploy")
        #expect(r.values.bookmarks["web-01"]?.map(\.path) == ["/a", "/b"])
        #expect(d["settings.json"].hasSuffix("// from the other Mac"))
    }

    @Test func aLinkedFileStaysALink() throws {
        let d = Folder(), repo = Folder()
        repo["settings.json"] = "{\n  \"fontSize\": 18\n}\n"
        try FileManager.default.createDirectory(at: d.url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: repo.url.appendingPathComponent("settings.json").path)
        try FileManager.default.createSymbolicLink(at: d.url.appendingPathComponent("settings.json"), withDestinationURL: repo.url.appendingPathComponent("settings.json"))
        var sync = SettingsSync(folder: d.url, home: home, known: known)
        var v = sync.run(SettingsValues(), .launch).values
        v.preferences.fontSize = 12
        #expect(sync.run(v, .here).written == [.settings])
        #expect(repo["settings.json"].contains("12"))
        #expect((try FileManager.default.attributesOfItem(atPath: d.url.appendingPathComponent("settings.json").path))[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect((try FileManager.default.attributesOfItem(atPath: repo.url.appendingPathComponent("settings.json").path))[.posixPermissions] as? Int == 0o600)
    }

    @Test func theStoreTakesItOver() throws {
        let name = "carterm-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults), v = sample()
        store.saveHost(SavedHost(name: "old", hostName: "old"))
        store.recordVisit(host: "old", path: "/x")
        store.replaceHosts(v)
        #expect(store.savedHosts == v.savedHosts && store.bookmarkEntries(for: "docker:db").map(\.path) == ["/srv"])
        #expect(store.hostSettings(for: "web-01").color == .red && store.recentDirectories().isEmpty)
    }
}
