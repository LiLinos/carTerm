import Foundation

/// Whether the timestamp column fits the program in the foreground (technical-design.md §4.9):
/// shells, multiplexers and ordinary commands write lines; editors, pagers, monitors and
/// agent CLIs (vim, less, htop, Claude Code) draw a screen of their own.
public enum ForegroundProgram {
    static let multiplexers: Set<String> = ["tmux", "screen", "zellij", "byobu"]
    static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "ksh", "mksh", "tcsh", "csh",
                                      "nu", "xonsh", "elvish", "pwsh", "login", "ssh", "mosh-client"]
    static let fullScreen: Set<String> = [
        "vim", "nvim", "vi", "view", "vimdiff", "gvim", "nano", "pico", "micro", "emacs", "hx", "helix", "kak", "joe", "ne",
        "less", "more", "most", "man", "htop", "btop", "top", "atop", "glances", "nmon", "iotop", "nethogs", "bmon",
        "mc", "ranger", "lf", "nnn", "yazi", "tig", "lazygit", "lazydocker", "k9s", "watch", "fzf", "ncdu", "cmus",
        "claude", "codex", "gemini", "aider", "opencode", "cursor-agent", "copilot",
    ]

    /// `names`: what is known about the foreground process (process name, executable path
    /// components, argv[0]); empty when unknown.
    public static func showsGutter(names: [String], alternateScreen: Bool) -> Bool {
        let n = names.map(normalise).filter { !$0.isEmpty }
        if n.contains(where: multiplexers.contains) { return true }
        if n.contains(where: fullScreen.contains) { return false }
        if n.contains(where: shells.contains) { return true }
        // Unknown programs: a full-screen one is on the alternate screen.
        return !alternateScreen
    }

    /// "-zsh" → "zsh", "tmux: client" → "tmux", "/usr/bin/vim" → "vim", "Vim" → "vim".
    static func normalise(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if let colon = t.firstIndex(of: ":") { t = String(t[..<colon]) }
        t = (t as NSString).lastPathComponent
        while t.hasPrefix("-") { t.removeFirst() }
        return t.lowercased()
    }
}
