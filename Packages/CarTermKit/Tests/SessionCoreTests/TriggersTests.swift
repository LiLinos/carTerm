import Foundation
import Testing
@testable import SessionCore
import SSHControl

/// Triggers (technical-design.md §17): the rule, matching with its quiet time, and the runner.
@Suite struct TriggersTests {
    /// A clock the test moves.
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_000_000)
        /// Seconds added by every reading (a slow regex, as the matcher measures it).
        var step: TimeInterval = 0
        func read() -> Date { now += step; return now }
    }

    @Test func rulesSurviveSavingAndOlderLists() throws {
        let t = Trigger(name: "errors", pattern: #"\berror\b"#, ignoreCase: true, instant: true, foreground: .red, background: .yellow,
                        notify: .always, markTab: true, bell: true)
        let back = try JSONDecoder().decode([Trigger].self, from: JSONEncoder().encode([t]))
        #expect(back == [t])
        // A list written before a field existed, and a colour this version does not know.
        let old = try JSONDecoder().decode(Trigger.self, from: Data(#"{"pattern":"x","foreground":"teal","notify":"whenAway"}"#.utf8))
        #expect(old.pattern == "x" && old.enabled && old.foreground == nil && old.notify == .whenAway && !old.markTab)
    }

    @Test func patternsAreChecked() {
        #expect(Trigger(pattern: #"\d+ errors?"#).patternProblem == nil)
        #expect(Trigger(pattern: "").patternProblem != nil)
        #expect(Trigger(pattern: "(unclosed").patternProblem != nil)
        let t = Trigger(pattern: "BUILD (ok|failed)", ignoreCase: true)
        let line = "12:00 build failed in 3s"
        #expect(t.firstMatch(in: line).map { String(line[$0]) } == "build failed")
        #expect(t.firstMatch(in: "nothing here") == nil)
        #expect(Trigger(pattern: "x", foreground: .red).highlights && !Trigger(pattern: "x", foreground: .red).acts)
        #expect(Trigger(pattern: "x", bell: true).acts && !Trigger(pattern: "x", bell: true).highlights)
    }

    @Test func examplesAreOffAndValid() {
        let e = Trigger.examples(names: ("a", "b", "c"))
        #expect(e.count == 3 && e.allSatisfy { !$0.enabled && $0.patternProblem == nil && $0.acts })
        #expect(e[1].instant && e[1].firstMatch(in: "[sudo] password for ops: ") != nil && e[1].firstMatch(in: "Password:") != nil)
        #expect(e[0].firstMatch(in: "FATAL: disk full") != nil && e[0].firstMatch(in: "terror") == nil)
    }

    @Test func aLineFiresTheRulesThatMatch() {
        let mark = Trigger(name: "mark", pattern: "error", markTab: true)
        let note = Trigger(name: "note", pattern: "done", notify: .whenAway)
        let off = Trigger(name: "off", pattern: "error", enabled: false, bell: true)
        let colourOnly = Trigger(name: "colour", pattern: "error", foreground: .red)
        let m = TriggerMatcher(triggers: [mark, note, off, colourOnly])
        let f = m.line("an error here")
        #expect(f.map(\.name) == ["mark"] && f[0].markTab && f[0].notify == nil && !f[0].bell && f[0].line == "an error here")
        #expect(m.line("all done").map(\.notify) == [.whenAway])
        #expect(m.line("nothing").isEmpty && m.line("").isEmpty)
        #expect(m.line(String(repeating: "error ", count: 100))[0].line.count == TriggerMatcher.shownLength)
    }

    @Test func notificationsKeepQuietForAWhile() {
        let clock = Clock()
        let m = TriggerMatcher(triggers: [Trigger(name: "n", pattern: "boom", notify: .always, markTab: true, bell: true)], clock: clock.read)
        let first = m.line("boom 1")[0]
        #expect(first.notify == .always && first.bell && first.alsoMatched == 0)
        clock.now += 3
        // Within the quiet time: the tab is still marked, nothing pops up or rings.
        let second = m.line("boom 2")[0]
        #expect(second.notify == nil && !second.bell && second.markTab)
        clock.now += 3
        _ = m.line("boom 3")
        clock.now += TriggerMatcher.quiet
        let later = m.line("boom 4")[0]
        #expect(later.notify == .always && later.bell && later.alsoMatched == 2)
        clock.now += TriggerMatcher.quiet + 1
        #expect(m.line("boom 5")[0].alsoMatched == 0)
    }

    @Test func aScriptRunsOnceInAWhile() throws {
        let t = Trigger(pattern: "boom", run: "work.lua/go")
        #expect(t.acts && !t.highlights)
        #expect(try JSONDecoder().decode(Trigger.self, from: JSONEncoder().encode(t)) == t)
        let m = TriggerMatcher(triggers: [t])
        #expect(m.line("boom 1").map(\.run) == ["work.lua/go"] && m.line("boom 2").map(\.run) == [nil])
    }

    @Test func anUnfinishedLineFiresOnce() {
        let prompt = Trigger(name: "p", pattern: "Password:", instant: true, notify: .always)
        let whole = Trigger(name: "w", pattern: "Password:", markTab: true)
        let m = TriggerMatcher(triggers: [prompt, whole])
        #expect(m.wantsPartial)
        // Only the rule that asked for it sees the unfinished line.
        #expect(m.partial("Password:").map(\.name) == ["p"])
        #expect(m.partial("Password:").isEmpty)                       // the same line, asked again
        // The line ends: not again for the rule that already fired; the other one now.
        #expect(m.line("Password:").map(\.name) == ["w"])
        // A new line starts fresh.
        #expect(m.partial("Password:").map(\.name) == ["p"])
        #expect(!TriggerMatcher(triggers: [whole]).wantsPartial)
    }

    @Test func aSlowRuleIsSwitchedOff() {
        let clock = Clock()
        let slow = Trigger(name: "slow", pattern: "x", markTab: true)
        let m = TriggerMatcher(triggers: [slow], clock: clock.read)
        #expect(m.line("x").count == 1)
        clock.step = TriggerMatcher.slow + 0.05            // each reading of the clock: the match "took" that long
        #expect(m.line("x").isEmpty)
        #expect(m.slowRules.map(\.name) == ["slow"] && m.isEmpty)
        clock.step = 0
        #expect(m.line("x").isEmpty)                       // stays off
    }

    /// Collects what a runner reports.
    final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ f: [TriggerFiring]) { lock.withLock { names += f.map(\.name) } }
        var all: [String] { lock.withLock { names } }
    }

    @Test func theRunnerMatchesOffTheCallersThread() {
        let sink = Sink()
        let r = TriggerRunner(triggers: [Trigger(name: "e", pattern: "error", markTab: true)], onFiring: sink.add)
        for i in 0..<200 { r.submit(i % 50 == 0 ? "error \(i)" : "fine \(i)", complete: true) }
        r.drain()
        #expect(sink.all.count == 4 && r.dropped == 0)
        r.update([Trigger(name: "f", pattern: "fine", markTab: true)])
        r.submit("fine now", complete: true)
        r.submit("error now", complete: true)
        r.drain()
        #expect(sink.all.suffix(1) == ["f"] && sink.all.count == 5)
    }

    @Test func aFloodBeyondTheBacklogIsDroppedAndCounted() {
        let sink = Sink()
        let gate = DispatchSemaphore(value: 0)
        // The first line holds the queue until the test lets go.
        let r = TriggerRunner(triggers: [Trigger(name: "e", pattern: "x", markTab: true)], backlog: 10,
                              onFiring: { f in sink.add(f); if f.first?.line == "x hold" { gate.wait() } })
        r.submit("x hold", complete: true)
        Thread.sleep(forTimeInterval: 0.05)
        for i in 0..<30 { r.submit("x \(i)", complete: true) }
        #expect(r.dropped == 20)
        gate.signal()
        r.drain()
        #expect(sink.all.count == 11)
    }

    @Test func anUnfinishedLineWaitsForAPause() {
        let sink = Sink()
        let r = TriggerRunner(triggers: [Trigger(name: "p", pattern: "ssword:", instant: true, notify: .always)], partialDelay: 0.05,
                              onFiring: sink.add)
        // More output follows at once: the first unfinished line was not standing there.
        r.submit("Pa", complete: false)
        r.submit("Password:", complete: false)
        Thread.sleep(forTimeInterval: 0.2)
        r.drain()
        #expect(sink.all == ["p"])
        // The prompt's line ends (the Return after the password): not reported a second time.
        r.submit("Password:", complete: true)
        r.drain()
        #expect(sink.all == ["p"])
        // An unfinished line that is completed before the pause: matched as a line, once.
        r.submit("New password:", complete: false)
        r.submit("New password:", complete: true)
        Thread.sleep(forTimeInterval: 0.2)
        r.drain()
        #expect(sink.all == ["p", "p"])
        // No rule asks for unfinished lines: they are not even queued.
        let plain = TriggerRunner(triggers: [Trigger(name: "w", pattern: "ssword:", markTab: true)], partialDelay: 0.01, onFiring: sink.add)
        plain.submit("Password:", complete: false)
        Thread.sleep(forTimeInterval: 0.1)
        plain.drain()
        #expect(sink.all.count == 2)
    }

    // MARK: Profiles (technical-design.md §18.1)

    @Test func profilesAreStoredAndHostsAssigned() throws {
        let suite = "carterm-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: d)
        #expect(store.profiles.isEmpty && store.profile(forHost: "web") == nil)
        let prod = Profile(name: "prod", themeID: "solarized-light", fontSize: 15)
        let plain = Profile(name: "plain")
        store.profiles = [prod, plain]
        #expect(store.profiles == [prod, plain] && prod.changesLook && !plain.changesLook)
        store.setProfile(prod.id, forHost: "web")
        store.setProfile(prod.id, forHost: SettingsStore.localBookmarksKey)
        store.setProfile(plain.id, forHost: "db")
        #expect(store.profile(forHost: "web") == prod && store.profile(forHost: SettingsStore.localBookmarksKey) == prod)
        #expect(store.hosts(usingProfile: prod.id) == ["web", SettingsStore.localBookmarksKey])
        // A host has one profile: assigning another moves it.
        store.setProfile(plain.id, forHost: "web")
        #expect(store.hosts(usingProfile: prod.id) == [SettingsStore.localBookmarksKey] && store.profile(forHost: "web") == plain)
        // The host's other settings are untouched by the assignment.
        var h = store.hostSettings(for: "db")
        h.remoteCommand = "htop"
        store.setHostSettings(h, for: "db")
        store.setProfile(nil, forHost: "db")
        #expect(store.hostSettings(for: "db").remoteCommand == "htop" && store.profile(forHost: "db") == nil)
        // A removed profile's hosts are back on the default.
        store.removeProfile(plain.id)
        #expect(store.profiles == [prod] && store.profile(forHost: "web") == nil && store.hostSettings(for: "web").profile == nil)
        // Saved by a version without a field.
        let old = try JSONDecoder().decode(Profile.self, from: Data(#"{"name":"old"}"#.utf8))
        #expect(old.name == "old" && old.triggers == nil && !old.changesLook)
    }

    // MARK: What earlier versions wrote

    /// Each machine keeps the rules it had, in their order; those that stood in both lists are
    /// one rule again.
    @Test func rulesOfProfilesBecomeOneList() throws {
        func rule(_ n: String) -> Trigger { Trigger(name: n, pattern: n, markTab: true) }
        var v = SettingsValues()
        // As it was made: a copy of the default's, one rule taken out, two put in.
        let prod = Profile(name: "prod", themeID: "light", triggers: [rule("new"), rule("a"), rule("c"), rule("last")])
        let bare = Profile(name: "bare", triggers: []), unused = Profile(name: "unused", fontSize: 20, triggers: [rule("b"), rule("lonely")])
        v.triggers = [rule("a"), rule("b"), rule("c")]
        v.profiles = [prod, bare, unused]
        v.hostSettings = ["web": HostSettings(profile: prod.id), "db": HostSettings(profile: prod.id), "quiet": HostSettings(color: .red, profile: bare.id), "nas": HostSettings()]
        v.unify(themes: [:], examples: [])
        let all = try #require(v.triggers)
        func of(_ m: String) -> [String] { all.filter { $0.isFor(m) }.map(\.name) }
        #expect(of("web") == ["new", "a", "c", "last"] && of("db") == of("web"))
        #expect(of("nas") == ["a", "b", "c"] && of("one that comes later") == ["a", "b", "c"] && of(SettingsStore.localBookmarksKey) == ["a", "b", "c"])
        #expect(of("quiet") == [])
        #expect(all.count == 6 && Set(all.map(\.id)).count == 6)
        #expect(all.first { $0.name == "lonely" }?.only == [])
        // One that had only rules has nothing left in it.
        #expect(v.profiles.map(\.name) == ["prod", "unused"] && v.profiles.allSatisfy { $0.triggers == nil })
        #expect(v.hostSettings["quiet"]?.profile == nil && v.hostSettings["quiet"]?.color == .red && v.hostSettings["web"]?.profile == prod.id)
        // Once is enough.
        let once = v
        v.unify(themes: [:], examples: [])
        #expect(v == once)

        // The usual case: every list is the same copy. One list for all, as if nothing had been.
        var w = SettingsValues()
        let same = Profile(name: "p", themeID: "x", triggers: Trigger.examples(names: ("1", "2", "3")))
        w.profiles = [same]
        w.hostSettings = ["web": HostSettings(profile: same.id)]
        w.unify(themes: [:], examples: Trigger.examples(names: ("1", "2", "3")))
        #expect(w.triggers?.count == 3 && w.triggers?.allSatisfy { $0.only == nil && $0.except == nil } == true)

        // Nothing of before: nothing changes, also where no rule was ever set.
        var n = SettingsValues()
        n.profiles = [Profile(name: "x", themeID: "y")]
        let was = n
        n.unify(themes: [:], examples: [rule("e")])
        #expect(n == was)
    }

    @Test func aLookOfItsOwnBecomesOneThatMachinesShare() {
        var v = SettingsValues()
        let big = Profile(name: "big", fontSize: 18), nord = Profile(name: "blue", themeID: "nord")
        func host(_ theme: String?, _ font: String?, _ p: Profile? = nil) -> HostSettings { var s = HostSettings(profile: p?.id); (s.themeID, s.fontFamily) = (theme, font); return s }
        v.profiles = [big, nord]
        v.hostSettings = ["a": host("light", nil), "b": host("light", nil), "c": host(nil, "Menlo"), "d": host("light", nil, big), "e": host("nord", nil), "f": host(nil, nil, big)]
        v.unify(themes: ["light": "Light"], examples: [])
        func look(_ m: String) -> [String] { let p = v.profiles.first { $0.id == v.hostSettings[m]?.profile }; return [p?.name ?? "-", p?.themeID ?? "-", p?.fontFamily ?? "-", p?.fontSize.map { "\($0)" } ?? "-"] }
        #expect(look("a") == ["Light", "light", "-", "-"] && v.hostSettings["a"]?.profile == v.hostSettings["b"]?.profile)
        #expect(look("c") == ["Menlo", "-", "Menlo", "-"])
        // With what the profile it had says besides.
        #expect(look("d") == ["Light", "light", "-", "18.0"])
        #expect(look("e") == ["blue", "nord", "-", "-"] && look("f") == ["big", "-", "-", "18.0"])
        #expect(v.profiles.count == 5 && v.hostSettings.values.allSatisfy { $0.themeID == nil && $0.fontFamily == nil })
    }

    /// A machine that is called otherwise, and one that is deleted.
    @Test func rulesFollowTheMachines() throws {
        let suite = "carterm-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: d)
        store.saveHost(SavedHost(name: "web", hostName: "10.0.0.1"))
        store.saveHost(SavedHost(name: "db", hostName: "10.0.0.2"))
        store.triggers = [Trigger(pattern: "a", only: ["db", "web"]), Trigger(pattern: "b", except: ["web"]), Trigger(pattern: "c")]
        store.saveHost(SavedHost(name: "a-web", hostName: "10.0.0.1"), replacing: "web")
        #expect(store.triggers?.map(\.only) == [["a-web", "db"], nil, nil] && store.triggers?.map(\.except) == [nil, ["a-web"], nil])
        store.removeHost(named: "a-web")
        #expect(store.triggers?.map(\.only) == [["db"], nil, nil] && store.triggers?.map(\.except) == [nil, nil, nil])
        store.removeHost(named: "db")
        #expect(store.triggers?.map { $0.isFor("x") } == [false, true, true])
        // As it is kept, and as an earlier version left it.
        #expect(SettingsStore(defaults: d).triggers == store.triggers)
        #expect(try JSONDecoder().decode(Trigger.self, from: Data(#"{"pattern":"x"}"#.utf8)).isFor("anything"))
    }
}
