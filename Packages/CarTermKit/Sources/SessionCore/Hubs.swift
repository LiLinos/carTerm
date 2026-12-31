import Foundation

/// The services that this Mac uses besides its own (technical-design.md §23.14 第 1 步), by the
/// names their machines have in the list, and who keeps the tabs of a machine that has none.
/// Before, there was one at most (§23.11).
public struct Hubs: Codable, Equatable, Sendable {
    /// Those that this Mac has joined, as they came.
    public private(set) var names: [String] = []
    /// The one of them that gives out the page for devices (§23.11), until each of them does
    /// (§23.14 第 2 步); nil: this Mac.
    public private(set) var page: String?
    /// The one whose service has the tabs of a machine without one; none: whoever opens them.
    public private(set) var keepers: [String: String] = [:]
    /// Those that this Mac has left, and that still have what was opened then: until that is over.
    public private(set) var before: [String] = []
    /// Those that this Mac has put there and that nobody else uses: they can be taken away from
    /// here.
    public private(set) var ours: Set<String> = []

    public init() {}

    /// As it was kept when there was one at most: `host` had the service and the page, and the
    /// tabs of the machines that were ticked for it.
    public init(host: String?, isOurs: Bool, before: [String], wanted: [String]) {
        self.before = before.filter { $0 != host }
        guard let host else { return }
        (names, page) = ([host], host)
        if isOurs { ours = [host] }
        for m in wanted where m != host { keepers[m] = host }
    }

    public func has(_ name: String) -> Bool { names.contains(name) }
    public func isOurs(_ name: String) -> Bool { ours.contains(name) }

    /// The first one to come has the page, as the only one had before.
    public mutating func add(_ name: String, isOurs: Bool) {
        if !names.contains(name) { names.append(name) }
        before.removeAll { $0 == name }
        if isOurs { ours.insert(name) } else { ours.remove(name) }
        if page == nil { page = name }
        keepers[name] = nil
    }

    /// `leaves`: something of this Mac's still runs there.
    public mutating func remove(_ name: String, leaves: Bool) {
        guard names.contains(name) else { return }
        names.removeAll { $0 == name }
        if leaves, !before.contains(name) { before.append(name) }
        if page == name { page = nil }
        keepers = keepers.filter { $0.value != name }
    }

    /// It says who uses it.
    public mutating func heard(_ name: String, isOurs: Bool) {
        guard names.contains(name) else { return }
        if isOurs { ours.insert(name) } else { ours.remove(name) }
    }

    /// Nothing of this Mac's is left on that one.
    public mutating func cleared(_ name: String) {
        before.removeAll { $0 == name }
        if !names.contains(name) { ours.remove(name) }
    }

    /// The machine goes by another name in the list.
    public mutating func rename(_ old: String, _ new: String) {
        guard old != new else { return }
        names = names.map { $0 == old ? new : $0 }
        before = before.map { $0 == old ? new : $0 }
        if page == old { page = new }
        if ours.remove(old) != nil { ours.insert(new) }
        if let k = keepers.removeValue(forKey: old) { keepers[new] = k }
        keepers = keepers.mapValues { $0 == old ? new : $0 }
    }

    /// `hub` nil: whoever opens them again. One that has a service keeps its own.
    public mutating func keep(_ machine: String, by hub: String?) {
        guard let hub else { keepers[machine] = nil; return }
        guard names.contains(hub), hub != machine, !names.contains(machine) else { return }
        keepers[machine] = hub
    }

    public func keeper(of machine: String) -> String? {
        guard !names.contains(machine), let k = keepers[machine], names.contains(k) else { return nil }
        return k
    }

    /// The machines whose tabs it has besides its own.
    public func kept(by hub: String) -> [String] { keepers.filter { $0.value == hub }.keys.sorted() }
}

/// What tells whose a tab is where several services are used (§23.14): the mark of the one that
/// keeps it, and the machine's name before the title where the mark does not say it.
public struct TabSign: Equatable, Sendable {
    /// The key of the machine whose mark the tab has.
    public var mark: String
    /// Written before the title.
    public var machine: String?

    /// `machine`: where the tab's program runs; `keeper`: whose service has its terminal, the
    /// same or another; `name`: what the machine is called. `alone`: this Mac uses no other
    /// service, and marks are the machines' own as ever (§13 主机记号).
    public init(machine: String, keeper: String, name: String, alone: Bool) {
        if alone || machine == keeper { (mark, self.machine) = (machine, nil) } else { (mark, self.machine) = (keeper, name) }
    }

    /// The title as it is written after the mark: the machine's name, then the rest. A title
    /// that begins with the name anyway does not get it twice.
    public func title(_ t: String) -> (machine: String?, rest: String) {
        guard let machine else { return (nil, t) }
        if t == machine { return (machine, "") }
        if t.hasPrefix(machine + " ") { return (machine, String(t.dropFirst(machine.count + 1))) }
        return (machine, t)
    }
}

/// How long one that is gone is left alone before the next try to reach it (§23.14 热插拔):
/// 2 s at first, longer each time, a minute at most.
public struct HubRetry: Equatable, Sendable {
    public private(set) var tries = 0
    public init() {}
    public mutating func next() -> TimeInterval {
        defer { tries += 1 }
        return min(60, 2 * pow(2, Double(min(tries, 6))))
    }
    /// It is there again, or something has changed: from the beginning.
    public mutating func reset() { tries = 0 }

    /// The time of the echo in what the system's ping printed: of "round-trip min/avg/max/stddev
    /// = 3.104/3.104/3.104/0.000 ms" the first number, in seconds. None: no answer came.
    public static func pinged(_ output: String) -> TimeInterval? {
        guard let line = output.split(separator: "\n").last(where: { $0.contains("min/avg/max") }), let numbers = line.split(separator: "=").last,
              let first = numbers.split(separator: "/").first, let ms = Double(first.trimmingCharacters(in: .whitespaces)), ms >= 0 else { return nil }
        return ms / 1000
    }
}
