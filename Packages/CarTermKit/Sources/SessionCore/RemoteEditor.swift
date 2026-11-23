import Foundation
import SSHControl

/// Opening a remote file in the user's editor (author: double-click = edit, in a new tab).
public enum RemoteEditor {
    /// Remote command for an editor tab. Runs the user's login shell interactively so
    /// `$VISUAL`/`$EDITOR` from ~/.profile or ~/.bashrc apply, falling back to vim; the path
    /// is passed as an argument, never spliced into shell code.
    public static func command(for path: String) -> String {
        "exec " + localCommand(for: path)
    }

    /// Same, for a local tab. libghostty already wraps commands in `exec -l`, so this one
    /// must not start with `exec` (S1 finding).
    public static func localCommand(for path: String) -> String {
        #""${SHELL:-/bin/sh}" -lic 'exec "${VISUAL:-${EDITOR:-vim}}" "$1"' carterm "#
            + SSHCommandLine.shellQuote(path)
    }

    /// `mv` on the server, for moves SFTP rename cannot do (across filesystems, e.g. into a
    /// symlinked directory on another disk — M4 finding).
    public static func moveCommand(from: String, to: String) -> String {
        "mv -- \(SSHCommandLine.shellQuote(from)) \(SSHCommandLine.shellQuote(to))"
    }
}
