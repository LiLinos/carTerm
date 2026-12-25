import Foundation
import Testing
@testable import SSHControl

/// The config file that lends carTerm's connections to other programs (§14.9), read back by
/// ssh itself.
@Suite struct SharedSSHConfigTests {
    private func resolve(_ file: URL, _ host: String) throws -> [String: String] {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-G", "-F", file.path, host]
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return Dictionary(String(decoding: d, as: UTF8.self).split(separator: "\n").map { l in
            let f = l.split(separator: " ", maxSplits: 1).map(String.init)
            return (f[0], f.count > 1 ? f[1] : "")
        }, uniquingKeysWith: { a, _ in a })
    }

    @Test func hostsAreLentTheirConnection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carterm shared \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let user = dir.appendingPathComponent("user"), shared = dir.appendingPathComponent("shared")
        try """
            Host shared-plain
              HostName 10.0.0.5
              User ada
              ControlMaster auto
              ControlPath /tmp/other-%C
            Host shared-red
              HostName 10.0.0.6
              ControlPath /tmp/other-%C
            Host *
              ServerAliveInterval 17

            """.write(to: user, atomically: true, encoding: .utf8)
        let plain = try SSHTarget("shared-plain")
        HostRoutes.set(HostRoute(address: HostAddress(host: "100.1.2.3", port: 2222), hostKeyAlias: "10.0.0.5"), for: plain)
        defer { HostRoutes.set(nil, for: plain) }
        let made = try SavedHost(name: "shared-made", hostName: "db.example.com", user: "root", port: 2200, identityFile: "/keys/my key",
                                 proxy: SSHProxy(.http, "127.0.0.1:7890")).target()
        let text = SharedSSHConfig.text([.init(plain, shared: true), .init(try SSHTarget("shared-red"), shared: false), .init(made, shared: true)],
                                        controlPath: "/tmp/mycm/%C", userConfig: "\"\(user.path)\"")
        try text.write(to: shared, atomically: true, encoding: .utf8)

        let p = try resolve(shared, "shared-plain")
        #expect(p["hostname"] == "100.1.2.3" && p["port"] == "2222" && p["hostkeyalias"] == "10.0.0.5" && p["user"] == "ada", "\(p)")
        #expect(p["controlpath"]?.hasPrefix("/tmp/mycm/") == true && p["controlmaster"] == "false" && p["batchmode"] == "yes")
        #expect(p["serveraliveinterval"] == "17", "the user's own settings still apply")
        // One that needs the user's word: its own login, and never a master of the user's either.
        let r = try resolve(shared, "shared-red")
        #expect(r["hostname"] == "10.0.0.6" && r["controlpath"] == nil, "\(r["controlpath"] ?? "")")
        // One made in carTerm that needs it: its address and login are not given out.
        #expect(!SharedSSHConfig.text([.init(made, shared: false)], controlPath: "/x/%C").contains("db.example.com"))
        let m = try resolve(shared, "shared-made")
        #expect(m["hostname"] == "db.example.com" && m["port"] == "2200" && m["user"] == "root" && m["identityfile"] == "/keys/my key", "\(m)")
        #expect(m["proxycommand"]?.contains("127.0.0.1:7890") == true, "\(m["proxycommand"] ?? "nil")")
        // By its address nothing is lent.
        #expect(try resolve(shared, "10.0.0.6")["controlpath"] == nil)
        // The same socket as the terminal's own (%C is made of the same parts).
        let master = MasterSocket.path(for: made, pattern: "/tmp/mycm/%C")
        #expect(m["controlpath"] == master, "\(m["controlpath"] ?? "") \(master)")
    }
}
