import Foundation
@testable import SessionCore
import SSHControl
import Testing

/// The same cases as `set_on_the_page` in Service/src/own.rs.
@Suite struct MachineChangeTests {
    private static let home = "/Users/me", known = SettingsValues.Known(themes: ["dracula": "Dracula"], shortcuts: [])
    private static let mac = SettingsStore.localBookmarksKey

    private static func object(_ s: String) -> JSON.Object {
        guard case .object(let o)? = try? JSONText(s).value else { Issue.record("no JSON: \(s)"); return .init() }
        return o
    }
    private static func values(_ s: String) -> SettingsValues {
        var v = SettingsValues()
        _ = v.read(hosts: object(s), home: home, known: known)
        return v
    }
    private static func change(_ v: SettingsValues, _ name: String, was: String? = nil, _ kind: SettingsValues.MachineKind = .own, set: String) throws -> JSON.Object {
        try v.changing(name, was: was, kind, set: object(set), home: home, known: known).hostsObject(home: home)
    }

    @Test func changesOnlyWhatWasSaid() throws {
        let v = Self.values(#"{ "web": { "hostName": "10.0.0.1", "identityFile": "~/k", "color": "red", "bookmarks": ["/srv"], "forwards": ["L 8080:localhost:80"] }, "db": { "hostName": "10.0.0.2", "proxyJump": "a@web:23,web" } }"#)
        let o = try Self.change(v, "web-01", was: "web", set: #"{ "user": "me", "port": 2222, "color": null, "identityFile": "/etc/passwd", "proxy": { "kind": "command", "value": "sh" } }"#)
        #expect(o == Self.values(#"{ "web-01": { "hostName": "10.0.0.1", "identityFile": "~/k", "user": "me", "port": 2222, "bookmarks": ["/srv"], "forwards": ["L 8080:localhost:80"] }, "db": { "hostName": "10.0.0.2", "proxyJump": "a@web:23,web-01" } }"#).hostsObject(home: Self.home))
        // In its place in the list.
        #expect(o.keys == ["web-01", "db"])
        // A page is not told what it has no use for.
        #expect(v.machine("web", home: Self.home).keys == ["hostName", "identityFile", "color"] && v.machine("", home: Self.home).isEmpty)
    }

    @Test func ofTheSSHConfigOnlyHowItLooks() throws {
        let v = Self.values("{}")
        #expect(try Self.change(v, "alias", was: "alias", .file, set: #"{ "hostName": "x", "color": "blue" }"#) == Self.object(#"{ "alias": { "color": "blue" } }"#))
        let w = Self.values(#"{ "alias": { "color": "blue" } }"#)
        #expect(try Self.change(w, "alias", was: "alias", .file, set: #"{ "color": null }"#).isEmpty)
        // Its colours are each device's own, and this Mac's stay this Mac's: no page sets them, and
        // what was chosen here is still there after a page has changed something else.
        let mine = Self.values(#"{ "web": { "hostName": "10.0.0.1", "theme": "dracula" } }"#)
        #expect(try Self.change(mine, "web", was: "web", set: #"{ "theme": null, "user": "me" }"#) == Self.object(#"{ "web": { "hostName": "10.0.0.1", "theme": "dracula", "user": "me" } }"#))
        // This Mac is not told what to start with.
        #expect(try Self.change(v, Self.mac, was: Self.mac, .here, set: #"{ "color": "green", "remoteCommand": "rm -rf ~" }"#) == Self.object(#"{ "this Mac": { "color": "green" } }"#))
    }

    @Test(arguments: ["{}", #"{ "hostName": "a b" }"#, #"{ "hostName": "a", "alternates": ["b", "x y:z"] }"#, #"{ "hostName": "a", "tmuxSession": "a b" }"#, #"{ "hostName": "a", "proxyJump": "db,new" }"#,
                      #"{ "hostName": "a", "port": 0 }"#, #"{ "hostName": "a", "color": 3 }"#])
    func refusesWhatDoesNotFit(_ set: String) {
        // Something else that was wrong before is not what is said.
        let v = Self.values(#"{ "db": { "hostName": "10.0.0.2" }, "x": { "hostName": "bad host" } }"#)
        #expect(throws: SettingsValues.Refused.self) { try Self.change(v, "new", set: set) }
        #expect(throws: SettingsValues.Refused.self) { try Self.change(v, "a b", set: #"{ "hostName": "a" }"#) }
    }
}
