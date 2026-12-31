import Foundation
import SSHControl
import Testing
import TestSupport
@testable import SessionCore

/// What one run of carTerm leaves for the next (technical-design.md §20.2).
@Suite struct RunStateTests {
    let base = testFolder.path + "/run-tests-\(UUID().uuidString.prefix(8))"

    func state(_ id: UUID, host: String?) -> RunState {
        var t = SavedTab(host: host, directory: "/srv")
        t.program = SavedProgram(id: id, title: "make", command: "ssh x", exitStatusFile: "/tmp/e")
        return RunState(workspace: SavedWorkspace(windows: [SavedWindow(frame: nil, groups: [SavedGroup(tabs: [t], active: 0)], layout: .group(0), focused: 0)]))
    }

    @Test func thereAndBack() throws {
        defer { try? FileManager.default.removeItem(atPath: base) }
        let f = try RunFolder.make(in: base, prefix: "run-")
        #expect(f.state == nil)
        var s = state(UUID(), host: "nas")
        s.workspace.windows[0].dock = SavedProgram(id: UUID())
        s.quickTerminal = SavedProgram(id: UUID(), title: "zsh")
        s.deviceTabs = [.init(tab: s.workspace.windows[0].tabs[0], columns: 54, rows: 52)]
        s.agents = [.init(socket: "/s", token: "t")]
        let route = HostRoute(address: HostAddress(host: "fe80::1", port: 2222), hostKeyAlias: "nas", connectTimeout: 5)
        s.routes = [.init(host: "nas", route), .init(host: "b", HostRoute(address: HostAddress(host: "10.0.0.1")))]
        s.forwards = ["nas": [.local(8080, 80)]]
        s.edits = [.init(host: "nas", remote: "/a", local: "/b", remoteTime: 1, remoteSize: 2, localTime: Date(timeIntervalSince1970: 3.25), localSize: 4)]
        try f.save(s)
        #expect(f.state == s)
        #expect(s.routes?.map(\.route) == [route, HostRoute(address: HostAddress(host: "10.0.0.1"))])
        #expect(s.programs.count == 4 && RunState.joined([s, s]).deviceTabs?.count == 2)
        for (name, mode) in [("", 0o700), ("/state.json", 0o600), ("/lock", 0o600)] {
            #expect(try FileManager.default.attributesOfItem(atPath: f.path + name)[.posixPermissions] as? Int == mode)
        }
    }

    /// What an older version wrote, and what a newer one added.
    @Test func otherVersions() throws {
        let old = #"{"workspace":{"windows":[]},"somethingNew":{"a":1}}"#
        #expect(try JSONDecoder().decode(RunState.self, from: Data(old.utf8)) == RunState())
    }

    @Test func onlyRunsThatAreGone() throws {
        defer { try? FileManager.default.removeItem(atPath: base) }
        var mine: RunFolder? = try RunFolder.make(in: base, prefix: "run-")
        let other = try RunFolder.make(in: base, prefix: "run-debug-")
        let id = UUID()
        try mine?.save(state(id, host: nil))
        #expect(RunFolder.left(in: base, prefix: "run-").isEmpty)
        let path = mine?.path
        mine = nil          // it ended
        // A process another test starts just now has the lock too, from its fork to its exec.
        var left = RunFolder.left(in: base, prefix: "run-")
        for _ in 0..<100 where left.isEmpty { usleep(10_000); left = RunFolder.left(in: base, prefix: "run-") }
        #expect(left.map(\.path) == [path])
        #expect(left.first?.state?.programs.map(\.id) == [id])
        // Ours now: someone else who starts at the same time does not get it.
        #expect(RunFolder.left(in: base, prefix: "run-").isEmpty)
        left.first?.remove()
        left = []
        #expect(RunFolder.left(in: base, prefix: "run-").isEmpty)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    /// What carTerm starts does not keep its folder locked.
    @Test func childrenDoNotHoldTheLock() throws {
        defer { try? FileManager.default.removeItem(atPath: base) }
        var f: RunFolder? = try RunFolder.make(in: base, prefix: "run-")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["20"]
        try p.run()
        defer { p.terminate() }
        #expect(f != nil)
        f = nil
        // Well within the child's 20 s; another test's child has it from its fork to its exec.
        var left = RunFolder.left(in: base, prefix: "run-")
        for _ in 0..<100 where left.isEmpty { usleep(10_000); left = RunFolder.left(in: base, prefix: "run-") }
        #expect(left.count == 1)
    }

    @Test func several() {
        let a = UUID(), b = UUID()
        var x = state(a, host: "a"), y = state(b, host: "b")
        x.attempts = 1
        y.quickTerminal = SavedProgram(id: a)
        x.forwards = ["h": [.local(1, 1)]]
        y.forwards = ["h": [.local(1, 1), .local(2, 2)]]
        let s = RunState.joined([x, y])
        #expect(s.workspace.windows.count == 2 && s.attempts == 1 && s.quickTerminal?.id == a)
        #expect(s.forwards == ["h": [.local(1, 1), .local(2, 2)]])
    }

    @Test func aLongHomeFolder() {
        #expect(RunFolder.base(home: "/Users/me", prefix: "run-") == "/Users/me/.carterm")
        #expect(RunFolder.base(home: "/" + String(repeating: "x", count: 90), prefix: "run-") == NSTemporaryDirectory() + "carterm")
    }

    /// Groups dropped, and everything else of the window kept.
    @Test func compactingKeepsTheRest() {
        var w = SavedWindow(frame: "f", groups: [SavedGroup(tabs: [], active: 0), SavedGroup(tabs: [SavedTab(host: nil)], active: 0)],
                            layout: .split(vertical: true, children: [.group(0), .group(1)], ratios: []), focused: 1)
        w.fullScreen = true
        w.background = true
        w.dock = SavedProgram(id: UUID())
        let c = w.compacted()
        #expect(c?.fullScreen == true && c?.background == true && c?.dock == w.dock && c?.layout == .group(0) && c?.focused == 0)
    }
}
