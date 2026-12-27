import Darwin
import Foundation

/// The light/dark reports a terminal sends programs (technical-design.md §4.10): the answer
/// to `CSI ? 996 n`, and with mode 2031 on, a notice each time the config changes.
/// libghostty takes the value from its config's light/dark condition, which only a
/// `theme = light:…,dark:…` line brings in; carTerm writes colours, so it always says light.
enum SchemeReport {
    static let dark = Data("\u{1B}[?997;1n".utf8)
    static let light = Data("\u{1B}[?997;2n".utf8)

    static func contains(_ d: Data) -> Bool { d.range(of: dark) != nil || d.range(of: light) != nil }

    /// `d` without the reports (`which`: only those).
    static func strip(_ d: Data, _ which: [Data] = [dark, light]) -> Data {
        var out = d
        for r in which {
            while let range = out.range(of: r) { out.removeSubrange(range) }
        }
        return out
    }

    /// `d` with every report saying `dark` or light.
    static func setting(_ d: Data, dark isDark: Bool) -> Data {
        let wanted = isDark ? dark : light
        var out = d
        if let range = out.range(of: isDark ? light : dark) {
            out.replaceSubrange(range, with: wanted)
            return setting(out, dark: isDark)
        }
        return out
    }

    /// Process names of shells: one alone in the foreground is at its prompt.
    static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "ksh", "mksh", "tcsh", "csh", "ash", "nu", "xonsh", "elvish"]

    /// Whether the process group `pgid` is a lone shell (no program it started in front).
    static func isLoneShell(_ pgid: pid_t) -> Bool {
        var pids = [pid_t](repeating: 0, count: 16)
        _ = pids.withUnsafeMutableBytes { proc_listpgrppids(pgid, $0.baseAddress, Int32($0.count)) }
        return pids.filter({ $0 > 0 }).count == 1 && isShell(pgid)
    }

    static func isShell(_ pid: pid_t) -> Bool {
        var name = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return false }
        return shells.contains(String(cString: name))
    }
}
