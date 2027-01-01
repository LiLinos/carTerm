import Foundation
import SSHControl

/// What a page changes of a machine (technical-design.md §23.12), by the names of hosts.json.
/// The service of a server does the same to its own file (`own::keep`).
extension SettingsValues {
    public enum MachineKind: Sendable { case own, file, here }
    /// How it is reached: of one in ~/.ssh/config that file says so.
    private static let address: Set<String> = ["hostName", "user", "port", "proxyJump"]
    /// What this Mac itself starts with is never taken from elsewhere; and its colours are each
    /// device's own (§23.14).
    static func settable(_ k: MachineKind) -> Set<String> {
        let more: Set<String> = ["alternates", "color", "tmuxSession", "remoteCommand", "remoteLang"]
        return switch k { case .own: address.union(more); case .file: more; case .here: ["color"] }
    }
    private static func key(_ name: String) -> String { name == SettingsStore.localBookmarksKey ? thisMac : name }

    /// As the file has it, but for what no page needs.
    public func machine(_ name: String, home: String) -> JSON.Object {
        guard case .object(var o)? = hostsObject(home: home)[Self.key(name)] else { return .init() }
        for k in ["bookmarks", "forwards"] { o[k] = nil }
        return o
    }

    public struct Refused: Error, Equatable { public var why: String }

    /// All of it with that done to one machine; `was`: its name until now, nil: a new one.
    public func changing(_ name: String, was: String?, _ kind: MachineKind, set: JSON.Object, home: String, known: Known) throws(Refused) -> SettingsValues {
        let all = hostsObject(home: home), new = Self.key(name)
        var entry = JSON.Object()
        if let was, case .object(let o)? = all[Self.key(was)] { entry = o }
        for k in set.keys where Self.settable(kind).contains(k) {
            let v = set[k]
            entry[k] = v == .null || v == .string("") && k != "remoteLang" || v == .array([]) ? nil : v
        }
        if kind == .own, entry["hostName"] == nil { throw Refused(why: SavedHost.Problem.missingHost.description) }
        if case .string(let t)? = entry["tmuxSession"], !TmuxCommand.isValidSessionName(t) { throw Refused(why: L("会话名只能用字母、数字、- 和 _")) }
        if case .array(let l)? = entry["alternates"] {
            let bad = HostAddress.parseList(l.map { if case .string(let s) = $0 { s } else { "?" } }.joined(separator: " ")).invalid
            if !bad.isEmpty { throw Refused(why: L("备用地址无效：\(bad.joined(separator: "  "))")) }
        }
        // In its place.
        var out = JSON.Object()
        for k in all.keys where k != new || k == was.map(Self.key) {
            if k == was.map(Self.key) { if !entry.isEmpty { out[new] = .object(entry) } } else { out[k] = all[k] }
        }
        if out[new] == nil, !entry.isEmpty { out[new] = .object(entry) }
        if let was, was != name {
            for k in out.keys { if case .object(var o)? = out[k], case .string(let j)? = o["proxyJump"] {
                o["proxyJump"] = .string(j.split(separator: ",", omittingEmptySubsequences: false).map { $0 == was ? name : String($0) }.joined(separator: ","))
                out[k] = .object(o)
            } }
        }
        var before = self, after = self
        let old = Set(before.read(hosts: all, home: home, known: known)), wrong = after.read(hosts: out, home: home, known: known).first { !old.contains($0) }
        if let wrong {
            let place = L("“\(name)”：")
            throw Refused(why: wrong.hasPrefix(place) ? String(wrong.dropFirst(place.count)) : wrong)
        }
        return after
    }
}
