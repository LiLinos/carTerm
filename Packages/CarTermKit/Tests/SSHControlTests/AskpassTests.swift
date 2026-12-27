import Foundation
import Testing
@testable import SSHControl

@Suite struct AskpassTests {
    /// What ssh and servers ask, and whose password that is.
    @Test func whoIsAsked() {
        for (q, who) in [("root@10.0.1.31's password: ", "root@10.0.1.31"), ("(deploy@web) Password: ", "deploy@web"), ("(a@b) Password:", "a@b"),
                         ("(a@b) password for a@b: ", "a@b"), ("(a@fd00::5) 密码：", "a@fd00::5")] {
            #expect(Askpass.account(in: q) == who, "\(q)")
        }
        for q in ["(a@b) Verification code: ", "Enter passphrase for key '/Users/x/.ssh/id_ed25519': ", "Password: ", "a@b's password", "",
                  "Enter a@b's new password: ", "Enter a@b's old password: ", "(a@b) New password: ", "(a@b) ",
                  "Are you sure you want to continue connecting (yes/no/[fingerprint])? "] {
            let who = Askpass.account(in: q)
            #expect(who == nil || who?.contains(" ") == true, "\(q): \(who ?? "")")
        }
        // A jump host's server asks its own question with the next host's under it.
        #expect(Askpass.account(in: "(me@jump) x\nroot@target's password: ") == nil)
        #expect(Askpass.account(in: "(me@jump) root@target's password: ") == "me@jump")
    }

    @Test func longAccountsAreCutBySSH() {
        let user = String(repeating: "u", count: 40), host = String(repeating: "h", count: 140)
        #expect(Askpass.isSame(user.prefix(30) + "@" + host.prefix(128), user + "@" + host))
        #expect(Askpass.isSame("a@b", "a@b") && !Askpass.isSame("a@c", "a@b") && !Askpass.isSame("a", "a@b"))
    }

    @Test func effectiveAccount() {
        #expect(SSHEffectiveConfig(sshGOutput: "user root\nhostname 10.0.1.31\nport 22\n").account == "root@10.0.1.31")
        #expect(SSHEffectiveConfig(sshGOutput: "user root\nhostname 100.64.0.5\nhostkeyalias nas.lan\n").account == "root@nas.lan")
        #expect(SSHEffectiveConfig(sshGOutput: "hostname x\n").account == nil)
    }

    @Test func whatSecurityPrints() {
        #expect(PasswordStore.password(in: "password: \"abc\"\n") == "abc")
        #expect(PasswordStore.password(in: "password: \"0x41\"\n") == "0x41")
        #expect(PasswordStore.password(in: "keychain: x\npassword: 0xE5AF86E7A081  \"\\345\"\n") == "密码")
        #expect(PasswordStore.password(in: "password: \n") == nil && PasswordStore.password(in: "") == nil)
    }

    /// With a keychain file of its own: saved, read back as typed, replaced, renamed, removed.
    /// The user's keychains are not touched.
    @Test func keptAndRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-kc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("test.keychain-db").path
        func security(_ a: String...) throws { let p = try Process.run(URL(fileURLWithPath: "/usr/bin/security"), arguments: a); p.waitUntilExit() }
        try security("create-keychain", "-p", "test", file)
        try security("unlock-keychain", "-p", "test", file)
        try #require(FileManager.default.fileExists(atPath: file), "without it everything below would go to the user's keychain")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PasswordStore(keychain: file)
        #expect(store.names().isEmpty)
        for p in ["simple", "with space ", " lead", "quote\"in", "back\\slash", "dollar$`x`'y'", "密码 1", "0x41", "-w", "\\\"", "é\u{1F511}", String(repeating: "x", count: 1000)] {
            try store.save(p, for: "deploy@web:2222")
            #expect(store.password(for: "deploy@web:2222") == p, "\(p)")
        }
        try store.save("second", for: "训练机")
        #expect(store.names() == ["deploy@web:2222", "训练机"])
        try store.rename("训练机", to: "gpu-1")
        #expect(store.password(for: "gpu-1") == "second" && store.password(for: "训练机") == nil)
        for bad in ["", "two\nlines", String(repeating: "x", count: 1001)] { #expect(throws: PasswordStore.Problem.unfit) { try store.save(bad, for: "gpu-1") } }

        // Given once in a launch; another account's question has no answer.
        let note = dir.appendingPathComponent("note").path
        let r = Askpass.Request(logins: [.init(account: "root@10.0.0.7", name: "gpu-1")], answered: note, keychain: file)
        #expect(Askpass.answer("root@10.0.0.8's password: ", r) == .none)
        #expect(Askpass.answer("(root@10.0.0.7) Verification code: ", r) == .none)
        #expect(Askpass.answer("root@10.0.0.7's password: ", r) == .kept("second"))
        #expect(Askpass.answer("(root@10.0.0.7) Password: ", r) == .refused)
        store.remove("gpu-1")
        try FileManager.default.removeItem(atPath: note)
        #expect(Askpass.answer("root@10.0.0.7's password: ", r) == .none, "deleted since: asked for, not called refused")
        #expect(store.names() == ["deploy@web:2222"])
        // A keychain file that is not there: nothing may reach the user's own.
        let nowhere = PasswordStore(keychain: dir.path + "/none.keychain-db")
        #expect(throws: PasswordStore.Problem.self) { try nowhere.save("x", for: "carterm-test-nowhere") }
        #expect(nowhere.password(for: "carterm-test-nowhere") == nil && nowhere.names().isEmpty)
        #expect(PasswordStore().names().contains("carterm-test-nowhere") == false)
    }

    /// Which kept passwords one connection takes along, by the way it really goes.
    @Test func loginsOnTheWay() async throws {
        // name or host: user, host, port, ProxyJump
        let hosts: [String: SSHEffectiveConfig] = [
            "web": .init(hostname: "10.0.1.31", user: "deploy", port: 22),
            "bastion": .init(hostname: "bastion.example.com", user: "ops", port: 22),
            "inner": .init(hostname: "10.0.2.5", user: "ops", port: 22, proxyJump: "bastion"),
            "db": .init(hostname: "10.0.3.9", user: "postgres", port: 22, proxyJump: "inner"),
            "gpu-1": .init(hostname: "10.0.4.1", user: "root", port: 2222, proxyJump: "bastion"),
            "gpu-2": .init(hostname: "10.0.4.1", user: "root", port: 2223, proxyJump: "bastion"),
            "box": .init(hostname: "10.0.4.1", user: "root", port: 22),
            "in-box": .init(hostname: "10.0.4.1", user: "root", port: 2222, proxyJump: "box"),
            "saved": .init(hostname: "10.0.5.5", user: "me", port: 22,
                           proxyCommand: SSHProxy.chain(proxy: nil, jumps: [.init(user: "ops", host: "bastion.example.com", port: 22)])),
            "bastion.example.com": .init(hostname: "bastion.example.com", user: "ops", port: 22),
            "loop": .init(hostname: "loop", user: "x", port: 22, proxyJump: "loop"),
            "lost": .init(hostname: "10.0.6.6", user: "x", port: 22, proxyJump: "nowhere"),
        ]
        var asked = 0
        func logins(_ name: String, kept: String...) async throws -> [String] {
            asked = 0
            return await Askpass.logins(to: try SSHTarget(name), kept: try kept.map { try SSHTarget($0) }) { asked += 1; return hosts[$0.value] }
                .map { "\($0.account)=\($0.name)" }
        }
        #expect(try await logins("web").isEmpty && asked == 0, "nothing kept: ssh is not even asked")
        #expect(try await logins("web", kept: "web", "bastion") == ["deploy@10.0.1.31=web"] && asked == 1)
        #expect(try await logins("web", kept: "bastion").isEmpty)
        #expect(try await logins("db", kept: "db", "bastion", "web") == ["ops@bastion.example.com=bastion", "postgres@10.0.3.9=db"])
        #expect(try await logins("db", kept: "inner") == ["ops@10.0.2.5=inner"])
        // Two containers of one machine, told apart by the port only: each takes its own.
        #expect(try await logins("gpu-1", kept: "gpu-2", "gpu-1", "bastion") == ["ops@bastion.example.com=bastion", "root@10.0.4.1=gpu-1"])
        #expect(try await logins("gpu-1", kept: "gpu-2").isEmpty)
        // The machine, then a container in it under the same account: ssh's question is the same.
        #expect(try await logins("in-box", kept: "box", "in-box").isEmpty)
        #expect(try await logins("saved", kept: "bastion", "saved") == ["ops@bastion.example.com=bastion", "me@10.0.5.5=saved"])
        #expect(try await logins("loop", kept: "loop").isEmpty && asked < 40)
        #expect(try await logins("lost", kept: "lost").isEmpty)
    }

    @Test func theEnvironmentHasNoPassword() {
        let e = Askpass.environment(for: [.init(account: "a@b", name: "web")], answered: "/tmp/x", store: PasswordStore(), program: "/Applications/CarTerm.app/Contents/MacOS/CarTerm")
        #expect(e["SSH_ASKPASS_REQUIRE"] == "force" && e["SSH_ASKPASS"]?.hasSuffix("CarTerm") == true && e[Askpass.variable]?.contains("a@b") == true)
        #expect(Askpass.environment(for: [], answered: "", store: PasswordStore(), program: "x").isEmpty)
        // Started as the app or as `--mcp`: not a question.
        #expect(Askpass.answerIfAsked(["CarTerm"], e) == nil && Askpass.answerIfAsked(["CarTerm", "x"], [:]) == nil)
        #expect(Askpass.answerIfAsked(["CarTerm", "--mcp"], e) == nil)
    }
}
