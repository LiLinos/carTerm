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
}
