import Foundation

/// 以后免密登录 (technical-design.md §5.4): this Mac's public key into the server's
/// `~/.ssh/authorized_keys` over the master, then a key-only login to check it works.
public enum KeyLogin {
    /// A public key file: `type base64 [comment]`.
    public struct PublicKey: Equatable, Sendable {
        public var path: String
        public var type: String
        public var blob: String
        public var comment: String
        /// The line that goes into `authorized_keys`.
        public var line: String { comment.isEmpty ? "\(type) \(blob)" : "\(type) \(blob) \(comment)" }

        public init?(path: String, text: String) {
            guard let first = text.split(whereSeparator: \.isNewline).first else { return nil }
            let parts = first.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2,
                  parts[0].hasPrefix("ssh-") || parts[0].hasPrefix("ecdsa-") || parts[0].hasPrefix("sk-"),
                  parts[1].count >= 16, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) })
            else { return nil }
            self.path = path
            type = parts[0]
            blob = parts[1]
            comment = parts.count > 2 ? parts[2].trimmingCharacters(in: .whitespaces) : ""
        }
    }

    /// ssh's own prompt for the account's password: `user@host's password:`,
    /// `(user@host) Password:`, `Password:`, `Password for user:` (and `密码：`). Not a key's
    /// passphrase, sudo's prompt, or a password change.
    public static func isPasswordPrompt(_ line: String) -> Bool {
        let l = line.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).lowercased()
        guard l.hasSuffix(":") || l.hasSuffix("：") else { return false } // l10n: ignore (a server's prompt)
        return l.range(of: #"^(\S+'s password|(\(\S+\) )?(password|密码)( for \S+)?)[:：]$"#, options: .regularExpression) != nil // l10n: ignore
    }

    /// Whether this login asked for a password: any line of what the terminal showed.
    public static func askedForPassword(_ screen: String) -> Bool {
        screen.split(whereSeparator: \.isNewline).contains { isPasswordPrompt(String($0)) }
    }

    /// The identity files ssh tries (`ssh -G`'s `identityfile` lines), with `~` and `%d` as
    /// this user's home.
    public static func expand(_ path: String, home: String) -> String {
        var p = path
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
        return p.replacingOccurrences(of: "%d", with: home).replacingOccurrences(of: "%%", with: "%")
    }

    /// The first identity file, in ssh's order, that has a `.pub` beside it. Only the public
    /// halves are read.
    public static func publicKey(identityFiles: [String], home: String, read: (String) -> String?) -> PublicKey? {
        for f in identityFiles {
            let pub = expand(f, home: home) + ".pub"
            if let text = read(pub), let k = PublicKey(path: pub, text: text) { return k }
        }
        return nil
    }

    /// Run by `/bin/sh` on the server with `$1` the line, `$2` the key's base64. Appends the
    /// line unless that key is there already; new `~/.ssh` 700, new file 600; existing modes
    /// untouched. Prints `added` or `present` as its last line. One line, statements joined
    /// by `;`: csh does not allow a newline inside quotes.
    public static let installScript = installLines.split(separator: "\n").joined(separator: "; ")

    private static let installLines = """
        umask 077
        cd || exit 1
        [ -d .ssh ] || mkdir .ssh || exit 1
        f=.ssh/authorized_keys
        if [ -f "$f" ] && grep -qF -- "$2" "$f"; then echo present; exit 0; fi
        if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then echo >> "$f" || exit 1; fi
        printf '%s\\n' "$1" >> "$f" || exit 1
        command -v restorecon >/dev/null 2>&1 && restorecon -F .ssh "$f" >/dev/null 2>&1
        echo added
        """

    /// The remote command (any login shell, §5.1): the key as arguments, not in the script.
    public static func installCommand(_ key: PublicKey) -> String {
        SSHCommandLine.shCommand(installScript) + " sh " + SSHCommandLine.portableQuote(key.line) + " " + SSHCommandLine.portableQuote(key.blob)
    }

    /// What the script said: its last line. An account whose startup files print something
    /// for every command (a banner in `.zshenv`, a `.bashrc` without an interactive guard)
    /// puts that before it.
    public static func installAnswer(_ stdout: String) -> String {
        stdout.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// A login of its own, keys only, asking nothing: does the key work now?
    public static func verifyArguments(_ target: SSHTarget) -> [String] {
        ["-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "BatchMode=yes",
         "-o", "PreferredAuthentications=publickey", "-o", "ConnectTimeout=10",
         "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no"]
            + SSHCommandLine.backgroundOptions + ["-T"] + target.destination + ["true"]
    }
}
