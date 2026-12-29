import Foundation
import Testing
@testable import SessionCore

/// What counts as work for 最近 (technical-design.md §6.4 收藏与最近).
@Suite struct WorkActivityTests {
    @Test func weightsByKind() {
        for c in ["zsh", "-bash", "fish", "ls", "tmux: client", "htop", "nvtop", "nvidia-smi", "less", "tail", "ssh",
                  "/usr/bin/top", "ranger", "yazi", "apt", "brew", "pip", "systemctl", "journalctl", "curl", "wget", "dig", "sleep", ""] {
            #expect(WorkActivity.weight(of: c) == 0, "\(c)")
        }
        for c in ["vim", "nvim", "nano", "claude", "codex", "make", "cargo", "npm", "pytest", "python3", "python3.11",
                  "node", "java", "lazygit", "tig", "docker", "jupyter-lab", "build.sh", "train.py"] {
            #expect(WorkActivity.weight(of: c) == 1, "\(c)")
        }
        for c in ["mytool", "ffmpeg", "rsync"] {
            #expect(WorkActivity.weight(of: c) == 0.5, "\(c)")
        }
    }

    @Test func wrappersShowWhatTheyRun() {
        func eff(_ args: [String]) -> String { WorkActivity.effective(command: (args[0] as NSString).lastPathComponent, args: args) }
        #expect(eff(["sudo", "vim", "/etc/hosts"]) == "vim")
        #expect(eff(["sudo", "-u", "root", "-E", "nvim", "x"]) == "nvim")
        #expect(eff(["/usr/bin/env", "FOO=1", "BAR=2", "nvim"]) == "nvim")
        #expect(eff(["nohup", "python3", "train.py"]) == "python3")
        #expect(eff(["timeout", "10", "cargo", "test"]) == "cargo")
        #expect(eff(["nice", "-n", "10", "make", "-j8"]) == "make")
        #expect(eff(["sudo", "env", "A=1", "sudo", "-u", "me", "claude"]) == "claude")
        #expect(eff(["sudo", "-i"]) == "sudo")                    // an interactive root shell: routine
        #expect(WorkActivity.weight(of: eff(["sudo", "-i"])) == 0)
    }

    @Test func shellsRunningScripts() {
        func eff(_ args: [String]) -> String { WorkActivity.effective(command: (args[0] as NSString).lastPathComponent, args: args) }
        #expect(eff(["bash", "build.sh"]) == "build.sh")
        #expect(eff(["/bin/sh", "-x", "./scripts/deploy.sh", "prod"]) == "deploy.sh")
        #expect(eff(["bash", "-c", "make test"]) == "make")
        #expect(eff(["-bash"]) == "bash")                         // a login shell, idle
        #expect(eff(["zsh", "-l"]) == "zsh")
        #expect(WorkActivity.weight(of: eff(["bash", "build.sh"])) == 1)
        // A comm-only sample (tmux) keeps the name.
        #expect(WorkActivity.effective(command: "vim", args: []) == "vim")
    }

    @Test func eachRunCountsOnceAndLongRunsGetABonus() {
        var t = WorkTracker()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(t.sample(command: "zsh", pid: 100, directory: "/home/me", now: t0).isEmpty)
        #expect(t.sample(command: "claude", pid: 200, directory: "/srv/app", now: t0) == [WorkEvent(directory: "/srv/app", weight: 1)])
        #expect(t.sample(command: "claude", pid: 200, directory: "/srv/app", now: t0 + 60).isEmpty)
        // Half an hour on: +0.5, for the folder it started in.
        #expect(t.sample(command: "claude", pid: 200, directory: "/srv/app/sub", now: t0 + 40 * 60) == [WorkEvent(directory: "/srv/app", weight: 0.5)])
        // A failed probe in between changes nothing.
        #expect(t.sample(command: nil, pid: nil, directory: nil, now: t0 + 50 * 60).isEmpty)
        // An hour: another +0.5, which makes twice the weight, the most a run gets.
        #expect(t.sample(command: "claude", pid: 200, directory: "/srv/app", now: t0 + 70 * 60) == [WorkEvent(directory: "/srv/app", weight: 0.5)])
        #expect(t.sample(command: "claude", pid: 200, directory: "/srv/app", now: t0 + 300 * 60).isEmpty)
        // Samples missed while carTerm was in the background are made up at once.
        var u = WorkTracker()
        _ = u.sample(command: "vim", pid: 9, directory: "/x", now: t0)
        #expect(u.sample(command: "vim", pid: 9, directory: "/x", now: t0 + 65 * 60) == [WorkEvent(directory: "/x", weight: 1)])
        // Back to the shell, then a new run.
        #expect(t.sample(command: "zsh", pid: 100, directory: "/srv/app", now: t0 + 301 * 60).isEmpty)
        #expect(t.sample(command: "vim", pid: 230, directory: "/srv/app", now: t0 + 302 * 60) == [WorkEvent(directory: "/srv/app", weight: 1)])
        // Something unknown counts a half; routine nothing.
        #expect(t.sample(command: "mytool", pid: 240, directory: "/srv", now: t0 + 303 * 60) == [WorkEvent(directory: "/srv", weight: 0.5)])
        #expect(t.sample(command: "ls", pid: 250, directory: "/srv", now: t0 + 304 * 60).isEmpty)
        // sudo vim: the probe sees sudo, the command line says vim.
        #expect(t.sample(command: "sudo", args: ["sudo", "vim", "/etc/hosts"], pid: 260, directory: "/etc", now: t0 + 305 * 60)
            == [WorkEvent(directory: "/etc", weight: 1)])
    }

    @Test func insideTmuxAChangeOfProgramCounts() {
        var t = WorkTracker()
        #expect(t.sample(command: "bash", pid: nil, directory: "/srv").isEmpty)
        #expect(t.sample(command: "claude", pid: nil, directory: "/srv/carTerm") == [WorkEvent(directory: "/srv/carTerm", weight: 1)])
        #expect(t.sample(command: "claude", pid: nil, directory: "/srv/carTerm").isEmpty)
        #expect(t.sample(command: "bash", pid: nil, directory: "/srv/carTerm").isEmpty)
        #expect(t.sample(command: "claude", pid: nil, directory: "/srv/carTerm") == [WorkEvent(directory: "/srv/carTerm", weight: 1)])
    }

    @Test func probeOutput() {
        #expect(DirectoryProbe.parse("/srv/my app\tvim\t4242\tvim\u{1F}main.py\n")
            == .init(path: "/srv/my app", command: "vim", pid: 4242, args: ["vim", "main.py"]))
        #expect(DirectoryProbe.parse("/srv\tclaude\t\n") == .init(path: "/srv", command: "claude", pid: nil))   // tmux
        #expect(DirectoryProbe.parse("/root\n") == .init(path: "/root", command: nil, pid: nil))
        #expect(DirectoryProbe.parse("not a path") == nil)
        #expect(DirectoryProbe.parse("/srv\tclaude\t\n")?.isInTmux == true && DirectoryProbe.parse("/srv\tvim\t42\tvim\n")?.isInTmux == false && DirectoryProbe.parse("/root\n")?.isInTmux == false)
        let ask = DirectoryProbe.script(marker: "0a", tty: "ttys001"), leave = DirectoryProbe.script(marker: "0a", tty: "ttys001", purpose: .leaveTmux)
        #expect(ask.components(separatedBy: "tmux -u display-message -p -c").count == 3 && !ask.contains("detach-client"))
        #expect(leave.components(separatedBy: "tmux detach-client -t").count == 3 && !leave.contains("display-message"))
        let front = DirectoryProbe.script(marker: "0a", purpose: .front(then: "said"))
        #expect(front.components(separatedBy: "'#{pane_pid} #{pane_id}'").count == 3 && front.components(separatedBy: "said \"$fg\"; exit").count == 3 && !ask.contains("said"))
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
