import Foundation
import Testing
@testable import SessionCore

/// Reading tabs and typing into them (technical-design.md §14.7).
@Suite struct AgentTabsTests {
    @Test func namesAreWhatTheUserSees() {
        #expect(AgentTabs.name(host: "本机", title: "me@MacBook-Air:~/Documents/research/perfSim") == "本机 · ~/Documents/research/perfSim")
        #expect(AgentTabs.name(host: "本机", title: "◐ carTerm M0 技术验证") == "本机 · carTerm M0 技术验证")
        #expect(AgentTabs.name(host: "本机", title: "✳ 技术验证") == "本机 · 技术验证")
        #expect(AgentTabs.name(host: "nas", title: "nas") == "nas")
        #expect(AgentTabs.name(host: "nas", title: "") == "nas")
        #expect(AgentTabs.name(host: "nas", title: "a\tb\nc") == "nas · a b c")
        #expect(AgentTabs.name(host: "nas", title: "a\u{202E}b\u{200B}c") == "nas · abc")
        let long = AgentTabs.name(host: "nas", title: "/" + String(repeating: "d/", count: 60) + "end")
        #expect(long.hasSuffix("/end") && long.count < 70)
    }

    @Test func theEndOfTheTextIsKept() {
        #expect(AgentTabs.tail("a  \nb\n\n  \n", lines: 10) == "a\nb")
        #expect(AgentTabs.tail("1\n2\n3\n4\n", lines: 2) == "3\n4")
        #expect(AgentTabs.tail("", lines: 5) == "")
        let cut = AgentTabs.tail((1...2000).map { "第 \($0) 行" }.joined(separator: "\n"), lines: 2000, bytes: 1000)
        #expect(cut.hasPrefix("… [") && cut.hasSuffix("第 2000 行") && !cut.contains("\u{FFFD}") && cut.utf8.count < 1100)
    }

    @Test func whereSSHGoes() {
        func to(_ s: String) -> String? { AgentTabs.sshDestination(s.split(separator: " ").map(String.init)) }
        #expect(to("ssh prod") == "prod")
        #expect(to("/usr/bin/ssh -tt -p 22 -o A=b me@prod uptime") == "prod")
        #expect(to("ssh -p2222 -vvi key prod") == "prod")
        #expect(to("ssh ssh://me@prod:22/") == "prod")
        #expect(to("ssh -- prod") == "prod")
        #expect(to("ssh -V") == nil)
        #expect(to("scp a prod:") == nil)
        #expect(AgentTabs.sshDestination([]) == nil)
    }

    @Test func promptsThatWaitForTheUser() {
        for l in ["africar@192.168.8.234's password: ", "Enter passphrase for key '/Users/me/.ssh/id_ed25519': ",
                  "Are you sure you want to continue connecting (yes/no/[fingerprint])? ", "(me@host) Verification code:",
                  "Passcode or option (1-3): ", "Password:"] {
            #expect(AgentTabs.waitsForInput(l), "\(l)")
        }
        for l in ["ssh: connect to host 192.168.8.234 port 2222: Operation timed out", "Last login: Tue Dec  2 18:23:56 2026 from 100.1.2.3",
                  "africar@LinosPC:~$", "Permission denied (publickey).", "Warning: Permanently added 'x' (ED25519) to the list of known hosts.",
                  "Shopping list: ping"] {
            #expect(!AgentTabs.waitsForInput(l), "\(l)")
        }
    }

    @Test func paths() {
        #expect(AgentTabs.absolute("~/p/x", home: "/home/u") == "/home/u/p/x")
        #expect(AgentTabs.absolute("p/x", home: "/home/u") == "/home/u/p/x")
        #expect(AgentTabs.absolute("/etc/x", home: "/home/u") == "/etc/x")
        #expect(AgentTabs.absolute("~", home: "/home/u") == "/home/u")
        // On Windows: as its programs write them, Git's bash, and carTerm.
        for p in ["C:\\Users\\me\\a b.txt", "C:/Users/me/a b.txt", "/c/Users/me/a b.txt", "/C:/Users/me/a b.txt", "~/a b.txt", "a b.txt"] {
            #expect(AgentTabs.absolute(p, home: "/C:/Users/me") == "/C:/Users/me/a b.txt")
        }
        #expect(AgentTabs.absolute("/c/x", home: "/home/u") == "/c/x")
    }

    @Test func jsonLinesStayOnOneLine() {
        let v: JSONValue = ["text": "a\nb", "n": 3, "f": .number(1.5)]
        #expect(!v.line.contains("\n"))
        #expect(JSONValue.parse(v.line) == v)
        #expect(v.line.contains("\"n\":3"))
    }
}
