import Foundation
import Testing
@testable import SessionCore

/// What counts as work for 最近 (technical-design.md §6.4 收藏与最近).
@Suite struct WorkActivityTests {
    @Test func everydayProgramsDoNotCount() {
        for c in ["zsh", "-bash", "bash", "fish", "ls", "tmux: client", "tmux", "htop", "less", "ssh", "/usr/bin/top", "sudo", "tail", ""] {
            #expect(WorkActivity.isRoutine(c), "\(c)")
        }
        for c in ["vim", "nvim", "claude", "node", "python3", "make", "cargo", "git", "docker"] {
            #expect(!WorkActivity.isRoutine(c), "\(c)")
        }
    }

    @Test func eachNewProgramCountsOnce() {
        var t = WorkTracker()
        #expect(t.sample(command: "zsh", pid: 100, directory: "/home/me") == nil)          // idle shell
        #expect(t.sample(command: "vim", pid: 200, directory: "/srv/app") == "/srv/app")   // started
        #expect(t.sample(command: "vim", pid: 200, directory: "/srv/app") == nil)          // still the same one
        #expect(t.sample(command: "zsh", pid: 100, directory: "/srv/app") == nil)
        #expect(t.sample(command: "vim", pid: 230, directory: "/srv/app") == "/srv/app")   // a second run
        #expect(t.sample(command: "ls", pid: 240, directory: "/srv") == nil)               // routine
        #expect(t.sample(command: nil, pid: nil, directory: nil) == nil)                    // probe failed
    }

    @Test func insideTmuxAChangeOfProgramCounts() {
        var t = WorkTracker()
        #expect(t.sample(command: "bash", pid: nil, directory: "/srv") == nil)
        #expect(t.sample(command: "claude", pid: nil, directory: "/srv/carTerm") == "/srv/carTerm")
        #expect(t.sample(command: "claude", pid: nil, directory: "/srv/carTerm") == nil)
        #expect(t.sample(command: "bash", pid: nil, directory: "/srv/carTerm") == nil)
        #expect(t.sample(command: "claude", pid: nil, directory: "/srv/carTerm") == "/srv/carTerm")
    }

    @Test func probeOutput() {
        #expect(DirectoryProbe.parse("/srv/my app\tvim\t4242\n") == .init(path: "/srv/my app", command: "vim", pid: 4242))
        #expect(DirectoryProbe.parse("/srv\tclaude\t\n") == .init(path: "/srv", command: "claude", pid: nil))   // tmux
        #expect(DirectoryProbe.parse("/root\n") == .init(path: "/root", command: nil, pid: nil))
        #expect(DirectoryProbe.parse("not a path") == nil)
    }

    @Test func homeCountsAQuarter() {
        let s = SettingsStore(defaults: InMemoryDefaults())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<3 { s.recordVisit(host: "h", path: "/home/me", weight: WorkActivity.homeWeight, now: now) }
        s.recordVisit(host: "h", path: "/srv/app", now: now)
        // Three runs at home (0.75) stay below one elsewhere.
        #expect(s.recentDirectories(now: now).map(\.path) == ["/srv/app", "/home/me"])
    }
}
