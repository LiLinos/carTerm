import Testing
@testable import SessionCore

@Suite struct ForegroundProgramTests {
    func shows(_ names: [String], alt: Bool = false) -> Bool { ForegroundProgram.showsGutter(names: names, alternateScreen: alt) }

    @Test func shellsAndMultiplexersShowIt() {
        #expect(shows(["-zsh"]))
        #expect(shows(["bash"]))
        #expect(shows(["tmux: client"], alt: true))
        #expect(shows(["tmux"], alt: true))
        #expect(shows(["screen"], alt: true))
    }

    @Test func fullScreenProgramsHideIt() {
        #expect(!shows(["vim"], alt: true))
        #expect(!shows(["nvim"], alt: true))
        #expect(!shows(["less"], alt: true))
        #expect(!shows(["htop"], alt: true))
        // Claude Code: its binary is named after its version; the path says claude.
        #expect(!shows(["2.1.331", "Users", "a", ".local", "share", "claude", "versions", "2.1.331"]))
        #expect(!shows(["node", "claude"]))
    }

    @Test func ordinaryCommandsAndUnknowns() {
        #expect(shows(["ls"]))
        #expect(shows(["make"]))
        #expect(shows([]))                       // unknown, normal screen
        #expect(!shows([], alt: true))           // unknown, full screen
        #expect(!shows(["someTUI"], alt: true))
    }
}
