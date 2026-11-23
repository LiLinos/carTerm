import Foundation
import SSHControl

/// Opening a remote file in the user's editor (author: double-click = edit, in a new tab).
public enum RemoteEditor {
    /// Remote command for an editor tab. Runs the user's login shell interactively so
    /// `$VISUAL`/`$EDITOR` from ~/.profile or ~/.bashrc apply, falling back to vim; the path
    /// is passed as an argument, never spliced into shell code.
    public static func command(for path: String) -> String {
        #"exec "${SHELL:-/bin/sh}" -lic 'exec "${VISUAL:-${EDITOR:-vim}}" "$1"' carterm "#
            + SSHCommandLine.shellQuote(path)
    }
}
