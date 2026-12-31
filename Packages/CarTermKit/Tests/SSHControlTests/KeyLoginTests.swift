import Foundation
import Testing
import TestSupport
@testable import SSHControl

/// §5.4 以后免密登录.
@Suite struct KeyLoginTests {
    let blob = "AAAAC3NzaC1lZDI1NTE5AAAAIExampleExampleExampleExampleExample1"

    @Test func passwordPrompts() {
        for yes in ["root@10.0.0.5's password: ", "(alice@build-01) Password: ", "Password:", "Password for alice:",
                    "密码：", "(bob@nas) 密码:", "  demo@127.0.0.1's password:\r"] {
            #expect(KeyLogin.isPasswordPrompt(yes), "\(yes)")
        }
        for no in ["Enter passphrase for key '/Users/a/.ssh/id_ed25519': ", "[sudo] password for alice: ",
                   "New password:", "Current password:", "Retype new password:", "Verification code:",
                   "your password: was changed", "echo password:", "Permission denied, please try again.",
                   "Last login: Mon Dec  7 10:00:00 2026 from 10.0.0.2"] {
            #expect(!KeyLogin.isPasswordPrompt(no), "\(no)")
        }
        #expect(KeyLogin.askedForPassword("Warning: Permanently added\nroot@h's password: \nLast login: today"))
        #expect(!KeyLogin.askedForPassword("Last login: today\n$ "))
    }

    @Test func publicKeyFiles() {
        let k = KeyLogin.PublicKey(path: "/k.pub", text: "ssh-ed25519 \(blob) alice@mac  \n")
        #expect(k?.type == "ssh-ed25519")
        #expect(k?.comment == "alice@mac")
        #expect(k?.line == "ssh-ed25519 \(blob) alice@mac")
        #expect(KeyLogin.PublicKey(path: "/k.pub", text: "ssh-rsa \(blob)")?.line == "ssh-rsa \(blob)")
        #expect(KeyLogin.PublicKey(path: "/k.pub", text: "-----BEGIN OPENSSH PRIVATE KEY-----") == nil)
        #expect(KeyLogin.PublicKey(path: "/k.pub", text: "ssh-ed25519 not;base64 x") == nil)
        #expect(KeyLogin.PublicKey(path: "/k.pub", text: "") == nil)
    }

    @Test func firstKeyInSSHOrder() {
        let files = ["~/.ssh/id_rsa", "~/.ssh/id_ecdsa", "%d/.ssh/id_ed25519", "/opt/keys/work"]
        let on: [String: String] = ["/Users/a/.ssh/id_ed25519.pub": "ssh-ed25519 \(blob) e", "/opt/keys/work.pub": "ssh-rsa \(blob) w"]
        let k = KeyLogin.publicKey(identityFiles: files, home: "/Users/a") { on[$0] }
        #expect(k?.path == "/Users/a/.ssh/id_ed25519.pub")
        #expect(KeyLogin.publicKey(identityFiles: ["~/.ssh/id_rsa"], home: "/Users/a") { on[$0] } == nil)
        #expect(SSHEffectiveConfig(sshGOutput: "user a\nidentityfile ~/.ssh/id_rsa\nidentityfile ~/.ssh/id_ed25519\n").identityFiles
                == ["~/.ssh/id_rsa", "~/.ssh/id_ed25519"])
    }

    /// The install script run by /bin/sh in a scratch home, as the server would.
    func install(_ key: KeyLogin.PublicKey, home: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The remote command as the login shell gets it: `exec /bin/sh -c '…' sh '<line>' '<blob>'`.
        p.arguments = ["-c", KeyLogin.installCommand(key)]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func mode(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? Int) ?? -1 }

    @Test func installsOnceWithSafeModes() throws {
        let fm = FileManager.default
        let home = testFolder.appendingPathComponent("keylogin-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let key = try #require(KeyLogin.PublicKey(path: "/k.pub", text: "ssh-ed25519 \(blob) it's \"me\" \\ $HOME `x`"))
        let ak = home.appendingPathComponent(".ssh/authorized_keys")

        #expect(try install(key, home: home) == "added")
        #expect(try String(contentsOf: ak, encoding: .utf8) == key.line + "\n")
        #expect(mode(home.appendingPathComponent(".ssh")) == 0o700)
        #expect(mode(ak) == 0o600)
        #expect(try install(key, home: home) == "present")
        #expect(try String(contentsOf: ak, encoding: .utf8) == key.line + "\n")

        // An existing file without a final newline, group-readable: the line goes on a line
        // of its own; the mode stays.
        try "ssh-rsa OTHERKEYOTHERKEYOTHERKEY old".write(to: ak, atomically: false, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: ak.path)
        #expect(try install(key, home: home) == "added")
        #expect(try String(contentsOf: ak, encoding: .utf8) == "ssh-rsa OTHERKEYOTHERKEYOTHERKEY old\n" + key.line + "\n")
        #expect(mode(ak) == 0o640)
        // The same key with another comment, or options in front: present.
        try "from=\"10.0.0.0/8\" ssh-ed25519 \(blob) laptop\n".write(to: ak, atomically: false, encoding: .utf8)
        #expect(try install(key, home: home) == "present")
    }

    /// The script goes inside quotes on one line (csh allows no newline there), and what it
    /// said is read past whatever the account's startup files printed first.
    @Test func oneLineAndAnsweredOnTheLastLine() {
        #expect(!KeyLogin.installScript.contains("\n"))
        #expect(KeyLogin.installAnswer("added\n") == "added")
        #expect(KeyLogin.installAnswer("Welcome to nas\r\nLast login: today\npresent\n") == "present")
        #expect(KeyLogin.installAnswer("") == "")
        #expect(KeyLogin.installAnswer("Welcome\n") == "Welcome")
    }

    @Test func verifyAsksNothingAndSkipsTheMaster() throws {
        let t = try SSHTarget("build-01")
        let a = KeyLogin.verifyArguments(t)
        #expect(a.contains("BatchMode=yes") && a.contains("ControlPath=none") && a.contains("PreferredAuthentications=publickey"))
        #expect(Array(a.suffix(3)) == ["--", "build-01", "true"])
    }
}
