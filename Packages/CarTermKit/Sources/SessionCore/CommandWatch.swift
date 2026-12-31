import Foundation

/// Long commands that finish while their tab is out of sight (technical-design.md §13
/// 长命令结束通知). The shell's own end-of-command mark (OSC 133 D, with exit code and
/// duration) is the main signal; this follows the tab's foreground program to name the
/// command, and, where the shell sends no marks (no server integration, tmux), to notice
/// that it ended at all.
public struct CommandWatch: Sendable {
    /// The program in the foreground, as samples last showed it.
    public struct Run: Equatable, Sendable {
        /// What it really runs (`sudo make` → make; WorkActivity.effective).
        public var name: String
        /// The raw command name and pid: a different one is a different run.
        public var command: String
        public var pid: Int32?
        public var since: Date
        /// `since` is when it started (give or take a sample), not merely when it was first seen.
        public var exact: Bool
        public var isShell: Bool
    }

    public enum Outcome: Equatable, Sendable {
        /// A program (not a shell) gave way to another, or to the shell.
        case finished(program: String, seconds: Double, exact: Bool)
    }

    /// Samples further apart than this did not see the program start.
    public static let sampleGap: TimeInterval = 10
    /// Notify after this long by default; the choices offered.
    public static let defaultThreshold = 30
    public static let thresholdChoices = [10, 30, 60, 300]

    public private(set) var current: Run?
    private var lastSample: Date?

    public init() {}

    /// A sample of the foreground program (nil: the probe failed, which changes nothing).
    public mutating func sample(command: String?, args: [String] = [], pid: Int32?, now: Date = Date()) -> Outcome? {
        guard let command else { return nil }
        defer { lastSample = now }
        if let c = current, c.command == command, c.pid == pid { return nil }
        let name = WorkActivity.effective(command: command, args: args)
        let saw = lastSample.map { now.timeIntervalSince($0) < Self.sampleGap } ?? false
        let ended = current.flatMap { c -> Outcome? in
            c.isShell ? nil : .finished(program: c.name, seconds: now.timeIntervalSince(c.since), exact: c.exact)
        }
        current = Run(name: name, command: command, pid: pid, since: now, exact: saw, isShell: Self.isShell(command))
        return ended
    }

    /// The shell marked the end of a command that ran `seconds`: the program it was, if a
    /// sample saw one start within it. The watch then expects the shell.
    public mutating func commandFinished(seconds: Double, now: Date = Date()) -> String? {
        defer { current = nil }
        guard let c = current, !c.isShell else { return nil }
        // Seen after the command began (a little slack for the sample's own delay).
        guard c.since >= now.addingTimeInterval(-seconds - 3) else { return nil }
        return c.name
    }

    /// Something other than a shell is in the foreground.
    public var isBusy: Bool { current.map { !$0.isShell } ?? false }

    public static func isShell(_ command: String) -> Bool {
        let n = WorkActivity.normalize(command)
        return WorkActivity.shells.contains(n) || ["tcsh", "csh", "nu", "xonsh", "pwsh", "powershell", "cmd", "login", "tmux"].contains(n)
    }

    /// The notification's text: what ended, how, and after how long.
    public static func message(program: String?, exitCode: Int?, seconds: Double, exact: Bool = true) -> String {
        let d = duration(seconds)
        guard let what = program else {
            switch exitCode {
            case 0?: return L("命令已完成，用时 \(d)")
            case let code?: return L("命令失败（退出码 \(code)），用时 \(d)")
            case nil: return exact ? L("命令已结束，用时约 \(d)") : L("命令已结束，至少运行了 \(d)")
            }
        }
        switch exitCode {
        case 0?: return L("\(what) 已完成，用时 \(d)")
        case let code?: return L("\(what) 失败（退出码 \(code)），用时 \(d)")
        case nil: return exact ? L("\(what) 已结束，用时约 \(d)") : L("\(what) 已结束，至少运行了 \(d)")
        }
    }

    /// 45 秒, 3 分 05 秒, 2 小时 03 分.
    public static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return L("\(s) 秒") }
        if s < 3600 { return L("\(s / 60) 分 \(String(format: "%02d", s % 60)) 秒") }
        return L("\(s / 3600) 小时 \(String(format: "%02d", s % 3600 / 60)) 分")
    }
}
