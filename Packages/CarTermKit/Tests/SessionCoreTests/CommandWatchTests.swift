import Foundation
import Testing
@testable import SessionCore

/// Long commands finishing out of sight (technical-design.md §13 长命令结束通知).
@Suite struct CommandWatchTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A shell of Windows with what starts it is one that waits, not a program that runs.
    @Test func shellsOfWindows() {
        for c in ["powershell", "pwsh", "cmd", "bash"] { #expect(CommandWatch.isShell(WorkActivity.effective(command: c, args: ["C:\\Windows\\\(c).exe", "-NoLogo", "-NoExit"]))) }
        #expect(!CommandWatch.isShell(WorkActivity.effective(command: "ping", args: ["ping", "-t", "127.0.0.1"])))
    }

    @Test func probesSeeARunEnd() {
        var w = CommandWatch()
        #expect(w.sample(command: "-bash", pid: 10, now: t0) == nil)
        #expect(w.sample(command: "make", args: ["make", "-j8"], pid: 20, now: t0 + 3) == nil)
        #expect(w.isBusy)
        #expect(w.sample(command: "make", pid: 20, now: t0 + 60) == nil)        // still going
        #expect(w.sample(command: nil, pid: nil, now: t0 + 65) == nil)           // a failed probe
        #expect(w.sample(command: "bash", pid: 10, now: t0 + 125)
            == .finished(program: "make", seconds: 122, exact: true))
        #expect(!w.isBusy)
    }

    @Test func aRunFirstSeenLateIsALowerBound() {
        var w = CommandWatch()
        #expect(w.sample(command: "sudo", args: ["sudo", "apt", "upgrade"], pid: 5, now: t0) == nil)
        #expect(w.current?.name == "apt")
        #expect(w.sample(command: "zsh", pid: 1, now: t0 + 300) == .finished(program: "apt", seconds: 300, exact: false))
        // A shell giving way to a program is not an end.
        var v = CommandWatch()
        _ = v.sample(command: "zsh", pid: 1, now: t0)
        #expect(v.sample(command: "vim", pid: 2, now: t0 + 1) == nil)
    }

    @Test func insideTmuxThereIsNoPid() {
        var w = CommandWatch()
        _ = w.sample(command: "bash", pid: nil, now: t0)
        _ = w.sample(command: "python3", pid: nil, now: t0 + 2)
        #expect(w.sample(command: "python3", pid: nil, now: t0 + 40) == nil)
        #expect(w.sample(command: "bash", pid: nil, now: t0 + 42) == .finished(program: "python3", seconds: 40, exact: true))
    }

    @Test func theShellsMarkNamesTheCommand() {
        var w = CommandWatch()
        _ = w.sample(command: "zsh", pid: 1, now: t0)
        _ = w.sample(command: "cargo", pid: 2, now: t0 + 2)
        #expect(w.commandFinished(seconds: 95, now: t0 + 96) == "cargo")
        #expect(w.current == nil)
        // A program seen before the command began is not this command.
        var v = CommandWatch()
        _ = v.sample(command: "vim", pid: 3, now: t0)
        #expect(v.commandFinished(seconds: 40, now: t0 + 600) == nil)
        // A shell in the foreground: nothing to name.
        var u = CommandWatch()
        _ = u.sample(command: "bash", pid: 1, now: t0)
        #expect(u.commandFinished(seconds: 40, now: t0 + 50) == nil)
    }

    @Test func messages() {
        #expect(CommandWatch.message(program: "make", exitCode: 0, seconds: 133) == "make 已完成，用时 2 分 13 秒")
        #expect(CommandWatch.message(program: nil, exitCode: 2, seconds: 45) == "命令失败（退出码 2），用时 45 秒")
        #expect(CommandWatch.message(program: "apt", exitCode: nil, seconds: 300, exact: false) == "apt 已结束，至少运行了 5 分 00 秒")
        #expect(CommandWatch.message(program: "rsync", exitCode: nil, seconds: 61) == "rsync 已结束，用时约 1 分 01 秒")
        #expect(CommandWatch.duration(7384) == "2 小时 03 分")
    }
}
