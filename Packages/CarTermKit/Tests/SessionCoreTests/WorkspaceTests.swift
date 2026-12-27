import Foundation
import Testing
@testable import SessionCore

/// Windows and tabs saved at quit (technical-design.md §13 恢复窗口和标签).
@Suite struct WorkspaceTests {
    let three = PaneLayout.split(vertical: true, children: [
        .group(0), .split(vertical: false, children: [.group(1), .group(2)], ratios: [0.3, 0.7]),
    ], ratios: [0.5, 0.5])

    @Test func layoutsCheckEveryGroupOnceInOrder() {
        #expect(three.isValid(groupCount: 3))
        #expect(PaneLayout.group(0).isValid(groupCount: 1))
        #expect(!three.isValid(groupCount: 2))
        #expect(!PaneLayout.split(vertical: true, children: [.group(1), .group(0)], ratios: []).isValid(groupCount: 2))
        #expect(!PaneLayout.split(vertical: true, children: [.group(0), .split(vertical: false, children: [], ratios: [])], ratios: []).isValid(groupCount: 1))
    }

    @Test func emptyGroupsDropOut() {
        let tab = SavedTab(host: "nas", directory: "/srv")
        let w = SavedWindow(frame: nil, groups: [SavedGroup(tabs: [tab], active: 0), SavedGroup(tabs: [], active: 0),
                                                 SavedGroup(tabs: [tab, SavedTab(host: nil)], active: 1)],
                            layout: three, focused: 2)
        let c = w.compacted()
        #expect(c?.groups.count == 2)
        #expect(c?.layout == .split(vertical: true, children: [.group(0), .group(1)], ratios: [0.5, 0.5]))
        #expect(c?.focused == 1)
        #expect(c?.layout.isValid(groupCount: 2) == true)
        #expect(SavedWindow(frame: nil, groups: [SavedGroup(tabs: [], active: 0)], layout: .group(0), focused: 0).compacted() == nil)
    }

    @Test func savedAndReadBack() {
        let s = SettingsStore(defaults: InMemoryDefaults())
        #expect(s.savedWorkspace == nil)
        let ws = SavedWorkspace(windows: [SavedWindow(frame: "{{10, 20}, {800, 600}}",
                                                      groups: [SavedGroup(tabs: [SavedTab(host: nil, directory: "/Users/me/proj"),
                                                                                 SavedTab(host: "docker:web", editing: "/srv/app.py")], active: 1)],
                                                      layout: .group(0), focused: 0)])
        s.savedWorkspace = ws
        #expect(s.savedWorkspace == ws)
        // Splits survive the round trip too.
        let split = SavedWorkspace(windows: [SavedWindow(frame: nil, groups: [SavedGroup(tabs: [SavedTab(host: nil)], active: 0),
                                                                              SavedGroup(tabs: [SavedTab(host: nil)], active: 0),
                                                                              SavedGroup(tabs: [SavedTab(host: nil)], active: 0)],
                                                         layout: three, focused: 1)])
        s.savedWorkspace = split
        #expect(s.savedWorkspace == split)
        s.savedWorkspace = nil
        #expect(s.savedWorkspace == nil)
    }

    @Test func tmuxSessionsAreSavedAndOlderFilesStillRead() throws {
        let tab = SavedTab(host: "debian", tmux: "main")
        let data = try JSONEncoder().encode(tab)
        #expect(try JSONDecoder().decode(SavedTab.self, from: data) == tab)
        // Written before the field existed.
        let old = try JSONDecoder().decode(SavedTab.self, from: Data(#"{"host":"debian","directory":"/srv"}"#.utf8))
        #expect(old == SavedTab(host: "debian", directory: "/srv"))
        #expect(old.tmux == nil)
    }

    @Test func aWindowKeepsItsPanels() throws {
        let panels = SavedPanels(filesHidden: false, sessionsHidden: true, dockHidden: true, zoom: "terminal")
        let w = SavedWindow(frame: nil, groups: [SavedGroup(tabs: [], active: 0), SavedGroup(tabs: [SavedTab(host: nil)], active: 0)],
                            layout: .split(vertical: true, children: [.group(0), .group(1)], ratios: []), focused: 1, panels: panels)
        // Dropping the empty group keeps them.
        #expect(w.compacted()?.panels == panels)
        let again = try JSONDecoder().decode(SavedWindow.self, from: JSONEncoder().encode(w))
        #expect(again.panels == panels)
        // Saved before panels were kept.
        let old = try JSONDecoder().decode(SavedWindow.self, from: Data(#"{"groups":[{"tabs":[{}],"active":0}],"layout":{"group":{"_0":0}},"focused":0}"#.utf8))
        #expect(old.panels == nil)
    }

    /// Several workspaces in a window (§13 工作区).
    @Test func workspacesAreKeptInOrder() throws {
        func space(_ name: String?, _ tabs: [SavedTab], number: Int = 1) -> SavedSpace {
            SavedSpace(groups: [SavedGroup(tabs: tabs, active: 0)], layout: .group(0), focused: 0, name: name, number: number)
        }
        let a = space("a", [SavedTab(host: nil)]), b = space(nil, [SavedTab(host: "nas"), SavedTab(host: "web")], number: 2)
        let c = SavedSpace(groups: [SavedGroup(tabs: [SavedTab(host: "x")], active: 0), SavedGroup(tabs: [], active: 0), SavedGroup(tabs: [SavedTab(host: "y")], active: 0)],
                           layout: three, focused: 2, name: "c", number: 3)
        for front in 0..<3 {
            let w = try #require(SavedWindow(frame: "f", spaces: [a, b, c], front: front))
            #expect(w.front == front)
            #expect(w.spaces.map(\.name) == ["a", nil, "c"])
            #expect(w.spaces[2].focused == 1 && w.spaces[2].groups.count == 2)
            #expect(w.tabs.map(\.host) == [nil, "nas", "web", "x", "y"])
            // What carTerm before workspaces reads: the one in front.
            #expect(w.groups == w.spaces[front].groups)
            #expect(try JSONDecoder().decode(SavedWindow.self, from: JSONEncoder().encode(w)) == w)
            #expect(w.compacted() == w)
        }
        // One alone is saved as it was before there were several.
        let one = try #require(SavedWindow(frame: nil, spaces: [a, space("empty", [])], front: 1))
        #expect(one.others == nil && one.position == nil && one.name == "a")
        #expect(SavedWindow(frame: nil, spaces: [space("empty", [])], front: 0) == nil)
        // The one in front goes with its last tab: the next is, or the one before it.
        let w = try #require(SavedWindow(frame: nil, spaces: [a, b, c], front: 1))
        #expect(w.keeping { !["nas", "web"].contains($0.host) }?.name == "c")
        #expect(SavedWindow(frame: nil, spaces: [a, b], front: 1)?.keeping { $0.host == nil }?.name == "a")
        // A file with a place that is not there.
        var odd = w
        odd.position = 9
        #expect(odd.front == 2 && odd.spaces.count == 3)
    }

    @Test func aFilteredGroupKeepsItsTabInFront() {
        let w = SavedWindow(frame: nil, groups: [SavedGroup(tabs: [SavedTab(host: "a"), SavedTab(host: "b"), SavedTab(host: "c")], active: 2)], layout: .group(0), focused: 0,
                            panels: SavedPanels(filesHidden: true, sessionsHidden: false, dockHidden: true))
        let k = w.keeping { $0.host != "a" }
        #expect(k?.groups[0].active == 1 && k?.panels == w.panels)
        #expect(w.keeping { $0.host != "c" }?.groups[0].active == 0)
    }

    /// A tab's own name (§13 标签改名): one short line, kept with the tab; absent in what
    /// earlier versions wrote.
    @Test func tabNames() throws {
        #expect(SavedTab.cleanedName("  训练 第 3 轮\n") == "训练 第 3 轮")
        #expect(SavedTab.cleanedName("a\tb\r\nc\u{1b}[31m") == "a b c[31m")
        #expect(SavedTab.cleanedName(" \n\t ") == nil && SavedTab.cleanedName("") == nil)
        #expect(SavedTab.cleanedName(String(repeating: "长", count: 200))?.count == 80)
        var tab = SavedTab(host: "nas", directory: "/srv")
        tab.name = "日志"
        #expect(try JSONDecoder().decode(SavedTab.self, from: JSONEncoder().encode(tab)).name == "日志")
        #expect(try JSONDecoder().decode(SavedTab.self, from: Data(#"{"host":"nas","directory":"/srv"}"#.utf8)).name == nil)
    }
}
