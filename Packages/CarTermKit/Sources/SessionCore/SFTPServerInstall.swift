import Foundation
import SSHControl

/// A server without `sftp-server` (technical-design.md §6.5 第 2 层): what it runs, and the
/// command that installs the program with its own package manager. Nothing here runs it;
/// the user confirms and it runs in a terminal tab.
public enum SFTPServerInstall {
    /// What the server said about itself.
    public struct Probe: Equatable, Sendable {
        /// `ID` and `ID_LIKE` of /etc/os-release.
        public var os = ""
        public var like: [String] = []
        public var openWrt = false
        public var root = false
        public var sudo = false
        /// The package managers found, as `command -v` names them ("/opt/bin/opkg" for Entware).
        public var managers: [String] = []

        public init(os: String = "", like: [String] = [], openWrt: Bool = false, root: Bool = false, sudo: Bool = false, managers: [String] = []) {
            self.os = os
            self.like = like
            self.openWrt = openWrt
            self.root = root
            self.sudo = sudo
            self.managers = managers
        }
    }

    /// One line for `exec /bin/sh -c`; `key=value` lines out.
    public static let probeScript = [
        "[ -r /etc/os-release ] && . /etc/os-release",
        #"echo "id=$ID""#,
        #"echo "like=$ID_LIKE""#,
        "[ -f /etc/openwrt_release ] && echo openwrt=1",
        #"echo "uid=$(id -u)""#,
        "command -v sudo >/dev/null 2>&1 && echo sudo=1",
        #"for m in apt-get dnf yum apk zypper pacman opkg; do command -v "$m" >/dev/null 2>&1 && echo "pm=$m"; done"#,
        "[ -x /opt/bin/opkg ] && echo pm=/opt/bin/opkg",
        "true",
    ].joined(separator: "; ")

    public static func parse(_ out: String) -> Probe {
        var p = Probe()
        for line in out.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq], value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "id": p.os = value
            case "like": p.like = value.split(separator: " ").map(String.init)
            case "openwrt": p.openWrt = value == "1"
            case "uid": p.root = value == "0"
            case "sudo": p.sudo = value == "1"
            case "pm": if !p.managers.contains(value) { p.managers.append(value) }
            default: break
            }
        }
        return p
    }

    public enum Privilege: Equatable, Sendable {
        case root, sudo, su
    }

    public struct Plan: Equatable, Sendable {
        /// The package manager, as found ("apt-get", "/opt/bin/opkg").
        public var manager: String
        public var privilege: Privilege
        /// What runs, as the user reads it in the confirmation and the tab.
        public var command: String
    }

    /// The manager's steps, without privilege.
    static func steps(_ manager: String) -> [String]? {
        switch (manager as NSString).lastPathComponent {
        case "apt-get": ["\(manager) update", "\(manager) install -y openssh-sftp-server"]
        case "apk": ["\(manager) add openssh-sftp-server"]
        case "opkg": ["\(manager) update", "\(manager) install openssh-sftp-server"]
        case "dnf", "yum": ["\(manager) install -y openssh-server"]
        case "zypper": ["\(manager) --non-interactive install openssh-server"]
        case "pacman": ["\(manager) -S --needed --noconfirm openssh"]
        default: nil
        }
    }

    static let order = ["apt-get", "dnf", "yum", "apk", "zypper", "pacman", "opkg", "/opt/bin/opkg"]

    /// The command for this server, or nil when it has no package manager carTerm knows.
    public static func plan(_ p: Probe) -> Plan? {
        let manager: String?
        if p.openWrt, p.managers.contains("opkg") {
            manager = "opkg"
        } else {
            manager = order.first { p.managers.contains($0) }
        }
        guard let manager, let steps = steps(manager) else { return nil }
        if p.root { return Plan(manager: manager, privilege: .root, command: steps.joined(separator: " && ")) }
        if p.sudo { return Plan(manager: manager, privilege: .sudo, command: steps.map { "sudo " + $0 }.joined(separator: " && ")) }
        return Plan(manager: manager, privilege: .su, command: "su -c " + SSHCommandLine.shellQuote(steps.joined(separator: " && ")))
    }
}

/// What a terminal tab runs for a command the user started from a panel (git's pull and
/// push, installing `sftp-server`): the command as typed, its output, then whether it worked;
/// Return closes the tab.
public enum TabCommand {
    public static func runner(_ command: String, shown: String, done: String, failed: String) -> String {
        let q = SSHCommandLine.shellQuote
        let script = #"printf '\033[2m$ %s\033[0m\n' "# + q(shown) + "; " + command
            + #"; s=$?; if [ "$s" -eq 0 ]; then printf '\n\033[2m%s\033[0m' "# + q(done)
            + #"; else printf '\n\033[31m%s (%s)\033[0m' "# + q(failed) + #" "$s"; fi; read -r _"#
        return "/bin/sh -c " + SSHCommandLine.portableQuote(script)
    }
}
