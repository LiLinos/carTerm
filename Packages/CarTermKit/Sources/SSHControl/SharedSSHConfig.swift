import Foundation

/// An ssh config file for programs of the user's (technical-design.md §14.9): with
/// `ssh -F <file> pc`, and scp, rsync and git the same way, they go through carTerm's
/// connection to that host, at the address it uses. The user's own config is included, never
/// changed; for a host that is not connected, ssh logs in by itself as it would have.
public enum SharedSSHConfig {
    public struct Host {
        public var target: SSHTarget
        /// False: commands there need the user's word first (§14.4), so neither the connection
        /// nor what carTerm knows of the host is given out.
        public var shared: Bool
        public init(_ target: SSHTarget, shared: Bool) { self.target = target; self.shared = shared }
    }

    /// Hosts by name rather than `Host *`: a connection that is not lent is not reached by
    /// writing the address instead either.
    public static func text(_ hosts: [Host], controlPath: String, userConfig: String = "~/.ssh/config") -> String {
        var out = """
            # Written by carTerm for programs in its terminals; changes here are lost.
            # ssh -F <this file> <host> uses carTerm's connection to that host.


            """
        for h in hosts where !h.target.isContainer && !h.target.value.contains(where: { "*?!,\" \t".contains($0) }) {
            out += "Host \(h.target.value)\n"
            guard h.shared else { out += "  ControlPath none\n"; continue }
            // ssh takes the first value it reads: the address in use, then the host's own.
            for line in lines(HostRoutes.options(for: h.target) + h.target.options) { out += "  \(line)\n" }
            out += "  ControlPath \(controlPath.contains(" ") ? "\"\(controlPath)\"" : controlPath)\n"
                // A question for a password has nobody to answer it there.
                + "  ControlMaster no\n  BatchMode yes\n  ConnectTimeout 10\n  RemoteCommand none\n  RequestTTY auto\n"
        }
        // With -F ssh reads neither of these by itself.
        return out + "\nHost *\n  Include \(userConfig)\n  Include /etc/ssh/ssh_config\n"
    }

    /// `-o Key=Value` pairs as lines of a config file; ssh reads both the same way.
    static func lines(_ options: [String]) -> [String] {
        zip(options, options.dropFirst()).filter { $0.0 == "-o" }.map { _, o in
            guard let eq = o.firstIndex(of: "=") else { return o }
            return o[..<eq] + " " + o[o.index(after: eq)...]
        }
    }
}
