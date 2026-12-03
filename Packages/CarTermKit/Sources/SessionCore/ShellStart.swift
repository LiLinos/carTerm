import Foundation
import SSHControl

/// The remote command of a tab opened in a given directory ("在此处打开新终端",
/// technical-design.md §6.4). The directory is quoted, never spliced into code unquoted.
public enum ShellStart {
    /// SSH: the user's login shell; a container: its shell pick (§5.11). If the directory
    /// cannot be entered the shell still starts, after saying so.
    public static func command(in dir: String, container: Bool) -> String {
        let q = SSHCommandLine.shellQuote(dir)
        let cd = "cd -- \(q) || printf '%s\\n' \(SSHCommandLine.shellQuote(L("carTerm: 无法进入 \(dir)"))) >&2; "
        // Through /bin/sh: the login shell may be fish or csh (§5.1).
        return container ? cd + Docker.shellScript : SSHCommandLine.shCommand(cd + #"exec "${SHELL:-/bin/sh}" -l"#)
    }
}
