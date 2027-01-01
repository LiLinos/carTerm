import Foundation

/// A colour a trigger highlights with, kept by name: its value follows the light or dark theme
/// (technical-design.md §17.4).
public enum TriggerColor: String, Codable, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, magenta, cyan

    /// 0xRRGGBB for text in this colour.
    public func foreground(dark: Bool) -> UInt32 {
        switch self {
        case .red: dark ? 0xf87171 : 0xdc2626
        case .orange: dark ? 0xfb923c : 0xc2410c
        case .yellow: dark ? 0xfacc15 : 0xa16207
        case .green: dark ? 0x4ade80 : 0x15803d
        case .blue: dark ? 0x60a5fa : 0x1d4ed8
        case .magenta: dark ? 0xe879f9 : 0xa21caf
        case .cyan: dark ? 0x22d3ee : 0x0e7490
        }
    }

    /// 0xRRGGBB for a background: deep on a dark theme, pale on a light one, so the text on it
    /// stays readable.
    public func background(dark: Bool) -> UInt32 {
        switch self {
        case .red: dark ? 0x7f1d1d : 0xfecaca
        case .orange: dark ? 0x7c2d12 : 0xfed7aa
        case .yellow: dark ? 0x713f12 : 0xfef08a
        case .green: dark ? 0x14532d : 0xbbf7d0
        case .blue: dark ? 0x1e3a8a : 0xbfdbfe
        case .magenta: dark ? 0x701a75 : 0xf5d0fe
        case .cyan: dark ? 0x164e63 : 0xa5f3fc
        }
    }
}

/// A rule on terminal output (technical-design.md §17): when a line matches `pattern`, the
/// actions that are set happen. There is one list, and each rule says which machines it is for.
public struct Trigger: Codable, Equatable, Identifiable, Sendable {
    public enum Notify: String, Codable, Sendable {
        /// Only when the tab is not what the user is looking at.
        case whenAway
        case always
    }

    public var id: UUID
    public var name: String
    /// ICU regular expression, matched against a line without its escape sequences.
    public var pattern: String
    public var ignoreCase: Bool
    /// Also matched on a line that has not ended (a prompt such as `Password:`).
    public var instant: Bool
    public var enabled: Bool
    /// Highlight: colours for the matched text (either, both, or neither).
    public var foreground: TriggerColor?
    public var background: TriggerColor?
    public var notify: Notify?
    public var markTab: Bool
    public var bell: Bool
    /// The command of a script (§24.6): its file, `/`, its name. It is given the line.
    public var run: String?
    /// The machines it is for, or all but these, by the names their settings go by, in order;
    /// neither: all of them.
    public var only: [String]?
    public var except: [String]?

    public init(id: UUID = UUID(), name: String = "", pattern: String = "", ignoreCase: Bool = false, instant: Bool = false,
                enabled: Bool = true, foreground: TriggerColor? = nil, background: TriggerColor? = nil, notify: Notify? = nil,
                markTab: Bool = false, bell: Bool = false, run: String? = nil, only: [String]? = nil, except: [String]? = nil) {
        self.id = id; self.name = name; self.pattern = pattern; self.ignoreCase = ignoreCase; self.instant = instant
        self.enabled = enabled; self.foreground = foreground; self.background = background; self.notify = notify
        self.markTab = markTab; self.bell = bell; self.run = run; self.only = only; self.except = except
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, pattern, ignoreCase, instant, enabled, foreground, background, notify, markTab, bell, run, only, except
    }

    /// Missing fields take their defaults: a list saved by an older version still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pattern = try c.decodeIfPresent(String.self, forKey: .pattern) ?? ""
        ignoreCase = try c.decodeIfPresent(Bool.self, forKey: .ignoreCase) ?? false
        instant = try c.decodeIfPresent(Bool.self, forKey: .instant) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        foreground = try? c.decodeIfPresent(TriggerColor.self, forKey: .foreground)
        background = try? c.decodeIfPresent(TriggerColor.self, forKey: .background)
        notify = try? c.decodeIfPresent(Notify.self, forKey: .notify)
        markTab = try c.decodeIfPresent(Bool.self, forKey: .markTab) ?? false
        bell = try c.decodeIfPresent(Bool.self, forKey: .bell) ?? false
        run = try? c.decodeIfPresent(String.self, forKey: .run)
        only = try? c.decodeIfPresent([String].self, forKey: .only)
        except = try? c.decodeIfPresent([String].self, forKey: .except)
    }

    /// Most rules that can be added.
    public static let limit = 200

    public func isFor(_ machine: String) -> Bool { only?.contains(machine) ?? !(except?.contains(machine) ?? false) }
    /// The machines named in it are these from now on.
    mutating func rename(_ change: ([String]) -> [String]) {
        only = only.map { change($0).sorted() }
        except = except.map(change).flatMap { $0.isEmpty ? nil : $0.sorted() }
    }
    /// No longer for these.
    fileprivate mutating func leave(_ machines: Set<String>) {
        guard !machines.isEmpty else { return }
        if let o = only { only = o.filter { !machines.contains($0) } } else { except = machines.union(except ?? []).sorted() }
    }
    /// For these as well.
    fileprivate mutating func take(_ machines: Set<String>) {
        if let o = only { only = machines.union(o).sorted() } else { rename { $0.filter { !machines.contains($0) } } }
    }
    /// The same rule, whichever machines it is for.
    fileprivate func says(_ t: Trigger) -> Bool {
        var t = t
        (t.id, t.only, t.except) = (id, only, except)
        return t == self
    }

    /// Colours the matched text.
    public var highlights: Bool { foreground != nil || background != nil }
    /// Does something beyond colouring: needs whole lines matched off the reader thread.
    public var acts: Bool { notify != nil || markTab || bell || run != nil }

    public func regex() throws -> NSRegularExpression {
        try NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }

    /// Why the pattern cannot be used, or nil.
    public var patternProblem: String? {
        if pattern.isEmpty { return "empty" }
        do { _ = try regex(); return nil } catch { return (error as NSError).localizedDescription }
    }

    /// The range `pattern` matches in `line` (the form's 试一行).
    public func firstMatch(in line: String) -> Range<String.Index>? {
        guard let re = try? regex(),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return Range(m.range, in: line)
    }

    /// Shipped switched off, to turn on or to copy from (§17.2). Names are set by the app, in
    /// the interface's language.
    public static func examples(names: (errors: String, password: String, build: String)) -> [Trigger] {
        [
            Trigger(name: names.errors, pattern: #"\b(error|fatal|panic)\b"#, ignoreCase: true, enabled: false, markTab: true),
            Trigger(name: names.password, pattern: #"\[sudo\] password for|[Pp]assword:"#, instant: true, enabled: false, notify: .whenAway),
            Trigger(name: names.build, pattern: #"build (succeeded|failed)"#, ignoreCase: true, enabled: false, notify: .whenAway),
        ]
    }
}

/// A trigger matched a line: what is to happen (the highlight is done in the output stream).
public struct TriggerFiring: Equatable, Sendable {
    public var trigger: UUID
    public var name: String
    public var line: String
    /// Nil when the rule has no notification, or it is within its quiet time.
    public var notify: Trigger.Notify?
    public var markTab: Bool
    public var bell: Bool
    public var run: String?
    /// Matches since the last notification, bell or script that were kept quiet ("另有 N 次").
    public var alsoMatched: Int
}

/// Matches the lines of one terminal against the rules that act (§17.3). Not thread-safe: one
/// per terminal, used from its `TriggerRunner`'s queue.
public final class TriggerMatcher {
    /// A rule's notifications, bells and scripts: one per this many seconds.
    public static let quiet: TimeInterval = 10
    /// A rule that takes longer than this on one line is switched off for this terminal.
    public static let slow: TimeInterval = 0.1
    /// Longest text of a line shown in a notification or the log.
    public static let shownLength = 200

    private struct Rule {
        let trigger: Trigger
        let regex: NSRegularExpression
        var lastAlert: Date?
        var kept = 0
        /// Fired on this line while it was unfinished: not again when it ends.
        var firedOnPartial = false
        var disabled = false
    }
    private var rules: [Rule]
    /// Rules switched off here for being slow, to report once.
    public private(set) var slowRules: [Trigger] = []
    private let clock: () -> Date

    public init(triggers: [Trigger], clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        rules = triggers.filter { $0.enabled && $0.acts }.compactMap { t in (try? t.regex()).map { Rule(trigger: t, regex: $0) } }
    }

    /// Whether any rule is matched on unfinished lines.
    public var wantsPartial: Bool { rules.contains { $0.trigger.instant && !$0.disabled } }
    public var isEmpty: Bool { rules.allSatisfy(\.disabled) }

    /// A line ended.
    public func line(_ text: String) -> [TriggerFiring] {
        let out = match(text, partial: false)
        for i in rules.indices { rules[i].firedOnPartial = false }
        return out
    }

    /// The output paused on an unfinished line.
    public func partial(_ text: String) -> [TriggerFiring] { match(text, partial: true) }

    private func match(_ text: String, partial: Bool) -> [TriggerFiring] {
        guard !text.isEmpty else { return [] }
        var out: [TriggerFiring] = []
        let range = NSRange(text.startIndex..., in: text)
        for i in rules.indices where !rules[i].disabled {
            if partial ? (!rules[i].trigger.instant || rules[i].firedOnPartial) : rules[i].firedOnPartial { continue }
            let start = clock()
            let hit = rules[i].regex.firstMatch(in: text, range: range) != nil
            if clock().timeIntervalSince(start) > Self.slow {
                rules[i].disabled = true
                slowRules.append(rules[i].trigger)
                continue
            }
            guard hit else { continue }
            if partial { rules[i].firedOnPartial = true }
            let t = rules[i].trigger
            var firing = TriggerFiring(trigger: t.id, name: t.name, line: String(text.prefix(Self.shownLength)), notify: nil,
                                       markTab: t.markTab, bell: false, alsoMatched: 0)
            if t.notify != nil || t.bell || t.run != nil {
                let now = clock()
                if let last = rules[i].lastAlert, now.timeIntervalSince(last) < Self.quiet {
                    rules[i].kept += 1
                } else {
                    firing.notify = t.notify
                    firing.bell = t.bell
                    firing.run = t.run
                    firing.alsoMatched = rules[i].kept
                    rules[i].kept = 0
                    rules[i].lastAlert = now
                }
            }
            out.append(firing)
        }
        return out
    }
}

/// Takes one terminal's lines from its reader thread and matches them elsewhere (§17.3): the
/// terminal is never slowed by matching, and a flood beyond the backlog is dropped and counted.
public final class TriggerRunner: @unchecked Sendable {
    /// Lines that may wait; more are dropped.
    public static let backlog = 20_000
    /// How long the output has to pause before an unfinished line is matched.
    public static let partialDelay: TimeInterval = 0.15

    private let lock = NSLock()
    private let queue: DispatchQueue
    private var matcher: TriggerMatcher
    private var waiting = 0
    private var droppedCount = 0
    private var sequence = 0
    private var active: Bool
    private var partialWanted: Bool
    private let onFiring: @Sendable ([TriggerFiring]) -> Void
    private let onSlow: @Sendable (Trigger) -> Void
    private let partialDelay: TimeInterval
    private let limit: Int

    /// `onFiring` and `onSlow` are called on the runner's own queue.
    public init(triggers: [Trigger], partialDelay: TimeInterval = TriggerRunner.partialDelay, backlog: Int = TriggerRunner.backlog,
                onFiring: @escaping @Sendable ([TriggerFiring]) -> Void, onSlow: @escaping @Sendable (Trigger) -> Void = { _ in }) {
        queue = DispatchQueue(label: "dev.carterm.triggers", qos: .utility)
        matcher = TriggerMatcher(triggers: triggers)
        active = !matcher.isEmpty
        partialWanted = matcher.wantsPartial
        self.partialDelay = partialDelay
        self.limit = backlog
        self.onFiring = onFiring
        self.onSlow = onSlow
    }

    /// The rules changed.
    public func update(_ triggers: [Trigger]) {
        queue.async { [self] in
            let m = TriggerMatcher(triggers: triggers)
            lock.withLock { matcher = m; active = !m.isEmpty; partialWanted = m.wantsPartial }
        }
    }

    /// Lines dropped because too many were waiting.
    public var dropped: Int { lock.withLock { droppedCount } }

    /// What one read of the terminal produced: the lines that ended in it, and what stands
    /// unfinished at its end (nil unless some rule asks). Bytes as they came; decoded here,
    /// off the caller's thread. Any thread; returns at once, with one hand-over per read
    /// however many lines it holds — a flood of output is a flood of lines.
    public func submit(lines: [[UInt8]], unfinished: [UInt8]?) {
        let (take, seq, wantsUnfinished): (Int, Int, Bool) = lock.withLock {
            guard active else { return (0, 0, false) }
            sequence += 1
            let room = max(0, limit - waiting)
            let take = min(room, lines.count)
            droppedCount += lines.count - take
            waiting += take
            return (take, sequence, partialWanted && unfinished != nil)
        }
        if take > 0 {
            queue.async { [self] in
                let m = lock.withLock { matcher }
                var firings: [TriggerFiring] = []
                for l in lines.prefix(take) {
                    if let text = String(validating: l, as: UTF8.self) { firings += m.line(text) }
                }
                lock.withLock { waiting -= take }
                report(firings, m)
            }
        }
        if wantsUnfinished, let unfinished {
            // Only if nothing more arrived meanwhile: the line really is standing there.
            queue.asyncAfter(deadline: .now() + partialDelay) { [self] in
                let m: TriggerMatcher? = lock.withLock { sequence == seq ? matcher : nil }
                if let m, let text = String(validating: unfinished, as: UTF8.self) { report(m.partial(text), m) }
            }
        }
    }

    /// One line: `complete` when it ended, false for an unfinished one.
    public func submit(_ text: String, complete: Bool) {
        if complete { submit(lines: [Array(text.utf8)], unfinished: nil) } else { submit(lines: [], unfinished: Array(text.utf8)) }
    }

    private func report(_ firings: [TriggerFiring], _ m: TriggerMatcher) {
        if !firings.isEmpty { onFiring(firings) }
        if let last = m.slowRules.last, lock.withLock({ reported.insert(last.id).inserted }) {
            onSlow(last)
            lock.withLock { active = !m.isEmpty; partialWanted = m.wantsPartial }
        }
    }
    private var reported: Set<UUID> = []

    /// Lines waiting to be matched (tests).
    public var waitingForTests: Int { lock.withLock { waiting } }

    /// Waits until everything submitted so far has been matched (tests).
    public func drain() { queue.sync {} }
}

/// A look for some of the machines (technical-design.md §18). That of all the others is in the
/// preferences.
public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Each nil: as the preferences have it.
    public var themeID: String?
    public var fontFamily: String?
    public var fontSize: Double?
    /// Only in what an earlier version wrote: there the rules belonged to a profile, and a host
    /// with one went by those alone. `SettingsValues.unify` puts them into the one list.
    public var triggers: [Trigger]?

    /// Most that can be added.
    public static let limit = 20

    public init(id: UUID = UUID(), name: String, themeID: String? = nil, fontFamily: String? = nil, fontSize: Double? = nil,
                triggers: [Trigger]? = nil) {
        self.id = id; self.name = name; self.themeID = themeID; self.fontFamily = fontFamily; self.fontSize = fontSize
        self.triggers = triggers
    }

    private enum CodingKeys: String, CodingKey { case id, name, themeID, fontFamily, fontSize, triggers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        themeID = try c.decodeIfPresent(String.self, forKey: .themeID)
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize)
        triggers = try c.decodeIfPresent([Trigger].self, forKey: .triggers)
    }

    /// Changes how a terminal looks.
    public var changesLook: Bool { themeID != nil || fontFamily != nil || fontSize != nil }
}

extension SettingsValues {
    /// Brings what earlier versions wrote into the form of today; nothing else is changed.
    /// Each machine keeps the rules it had, in their order, and its look.
    ///
    /// Before, a machine with a profile went by the rules of that one, all others by the
    /// list of the default one; and a machine could have a theme and a font of its own besides.
    /// `examples`: the rules shown while none were ever set.
    public mutating func unify(themes: [String: String], examples: [Trigger]) {
        let old = profiles.filter { $0.triggers != nil }
        if !old.isEmpty {
            let machines = { [hostSettings] (p: Profile) in Set(hostSettings.filter { $0.value.profile == p.id }.keys) }
            var all = triggers ?? examples
            let others = old.reduce(into: Set()) { $0.formUnion(machines($1)) }
            for i in all.indices { all[i].leave(others) }
            for p in old {
                // A rule that stands in both lists becomes one again; the others go to where
                // they stood among those.
                var at = 0
                for var t in p.triggers ?? [] {
                    if let i = all[at...].firstIndex(where: { $0.says(t) }) {
                        all[i].take(machines(p))
                        at = i + 1
                    } else {
                        (t.only, t.except) = (machines(p).sorted(), nil)
                        all.insert(t, at: at)
                        at += 1
                    }
                }
            }
            triggers = all
        }
        for (name, s) in hostSettings.sorted(by: { $0.key < $1.key }) where s.themeID != nil || s.fontFamily != nil {
            let had = profiles.first { $0.id == s.profile }
            let look = Profile(name: [s.themeID.map { themes[$0] ?? $0 }, s.themeID == nil ? s.fontFamily : nil].compactMap { $0 }.joined(),
                               themeID: s.themeID ?? had?.themeID, fontFamily: s.fontFamily ?? had?.fontFamily, fontSize: had?.fontSize)
            let same = profiles.first { ($0.themeID, $0.fontFamily, $0.fontSize) == (look.themeID, look.fontFamily, look.fontSize) }
            if same == nil { profiles.append(look) }
            var s = s
            (s.profile, s.themeID, s.fontFamily) = ((same ?? look).id, nil, nil)
            hostSettings[name] = s
        }
        // With its rules in the list, one that changes no look has nothing left in it.
        let empty = Set(old.filter { !$0.changesLook }.map(\.id))
        profiles.removeAll { empty.contains($0.id) }
        for i in profiles.indices { profiles[i].triggers = nil }
        for (name, s) in hostSettings where s.profile.map(empty.contains) == true { hostSettings[name]?.profile = nil }
    }
}
