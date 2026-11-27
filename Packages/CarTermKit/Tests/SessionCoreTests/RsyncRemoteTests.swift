import Foundation
import SFTPKit
import SSHControl
import Testing
@testable import SessionCore

/// rsync against a real server's rsync (technical-design.md §6.3 rsync): openrsync on this
/// Mac with GNU rsync over there. Needs a ControlMaster already up:
///   CARTERM_RSYNC_REMOTE=<alias> CARTERM_RSYNC_CONTROL=<ControlPath with %C>
/// Everything happens in a fresh /tmp/carterm-rsync-test-<random> on the server, removed at
/// the end; nothing else there is touched.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CARTERM_RSYNC_REMOTE"] != nil))
struct RsyncRemoteTests {
    let env = ProcessInfo.processInfo.environment
    var target: SSHTarget { try! SSHTarget(env["CARTERM_RSYNC_REMOTE"] ?? "x") }
    var controlPath: String { env["CARTERM_RSYNC_CONTROL"] ?? "" }
    let local: URL
    let remoteBase = "/tmp/carterm-rsync-test-\(UUID().uuidString.prefix(8).lowercased())"

    init() throws {
        local = FileManager.default.temporaryDirectory.appendingPathComponent("rsync-remote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    }

    var rsh: [String] { [SSHCommandLine.sshPath] + SSHCommandLine.rsyncShellArguments(target, controlPath: controlPath, separate: false) }

    func sftp() async throws -> SFTPClient {
        try await SFTPClient.connect(ProcessTransport(executable: SSHCommandLine.sshPath,
                                                      arguments: SSHCommandLine.sftpArguments(target, controlPath: controlPath)))
    }

    func exec(_ command: String) async -> SSHRunResult {
        await ProcessSSHRunner().run(SSHCommandLine.exec(target, controlPath: controlPath, command: command))
    }

    func queue(_ route: @escaping @MainActor () -> RsyncRoute?) -> TransferQueue {
        let q = TransferQueue { try await self.sftp() }
        q.rsyncRoute = { route() }
        return q
    }

    func tree(_ root: URL) throws {
        let fm = FileManager.default
        for d in ["a dir", "it's", "中文 目录"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
            for i in 0..<5 {
                try Data((0..<(i * 40_009 + 17)).map { UInt8(truncatingIfNeeded: $0 &* (i + 3)) })
                    .write(to: root.appendingPathComponent(d).appendingPathComponent("f \(i).bin"))
            }
        }
    }

    func contents(_ root: URL) throws -> [String: Data] {
        let base = root.resolvingSymlinksInPath().path
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let u as URL in e where (try u.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            out[String(u.resolvingSymlinksInPath().path.dropFirst(base.count))] = try Data(contentsOf: u)
        }
        return out
    }

    /// One remote file's sha256 (`sha256sum`), to compare without downloading through rsync.
    func remoteSum(_ path: String) async -> String {
        let r = await exec("sha256sum -- \(SSHCommandLine.shellQuote(path))")
        return String(r.stdout.prefix(64))
    }

    func localSum(_ url: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        p.arguments = ["-a", "256", url.path]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        return String(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).prefix(64))
    }

    func cleanUp() async {
        // Only the folder this run made.
        _ = await exec("rm -rf -- \(SSHCommandLine.shellQuote(remoteBase))")
        try? FileManager.default.removeItem(at: local)
    }

    @Test func gnuRsyncRoundTrip() async throws {
        let mk = await exec("mkdir -m 700 -- \(SSHCommandLine.shellQuote(remoteBase)) && rsync --version | head -1")
        #expect(mk.status == 0, "\(mk.stderr)")
        print("REMOTE \(mk.stdout.trimmingCharacters(in: .whitespacesAndNewlines))")
        let probe = await exec("command -v rsync >/dev/null 2>&1 && echo yes")
        #expect(probe.stdout.contains("yes"))

        let src = local.appendingPathComponent("src tree")
        try tree(src)
        let q = queue { RsyncRoute(ssh: rsh) }

        // Upload a tree with spaces, a quote and Chinese in its names.
        let up = q.upload(src, toDirectory: remoteBase)
        await up.wait()
        #expect(up.state == .done, "\(up.state)")
        #expect(up.bytesDone == up.totalBytes && up.totalFiles == 15)
        for rel in ["a dir/f 4.bin", "it's/f 2.bin", "中文 目录/f 3.bin"] {
            #expect(await remoteSum(remoteBase + "/src tree/" + rel) == (try localSum(src.appendingPathComponent(rel))), "\(rel)")
        }

        // Again with one file changed: only it is sent; the rest are carried.
        try Data("changed".utf8).write(to: src.appendingPathComponent("a dir/f 0.bin"))
        let again = q.upload(src, toDirectory: remoteBase)
        await again.wait()
        #expect(again.state == .done)
        #expect(again.counter.carriedBytes > 0)
        #expect(await remoteSum(remoteBase + "/src tree/a dir/f 0.bin") == (try localSum(src.appendingPathComponent("a dir/f 0.bin"))))

        // Download it back under another name, and one file on its own.
        let back = local.appendingPathComponent("back")
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        let down = q.download(remoteBase + "/src tree", toDirectory: back, as: "copy 2")
        await down.wait()
        #expect(down.state == .done, "\(down.state)")
        #expect(try contents(src) == contents(back.appendingPathComponent("copy 2")))
        let one = q.download(remoteBase + "/src tree/it's/f 3.bin", toDirectory: back, as: "one.bin")
        await one.wait()
        #expect(one.state == .done)
        #expect(try Data(contentsOf: back.appendingPathComponent("one.bin")) == Data(contentsOf: src.appendingPathComponent("it's/f 3.bin")))
        await cleanUp()
    }

    @Test func interruptedBothWaysThenRetried() async throws {
        #expect(await exec("mkdir -m 700 -- \(SSHCommandLine.shellQuote(remoteBase))").status == 0)
        let big = local.appendingPathComponent("big.bin")
        try Data((0..<(48 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 13) }).write(to: big)
        let dropping = ["/bin/sh", "-c", "(sleep 2; kill $$) & exec \"$@\"", "sh"] + rsh
        var slow = true
        let q = queue { slow ? RsyncRoute(ssh: dropping, extraArguments: ["--bwlimit=5000"]) : RsyncRoute(ssh: rsh) }

        let first = q.upload(big, toDirectory: remoteBase)
        await first.wait()
        guard case .failed = first.state else { Issue.record("expected an interruption, got \(first.state)"); await cleanUp(); return }
        #expect(first.interrupted)
        let partial = await exec("stat -c %s -- \(SSHCommandLine.shellQuote(remoteBase + "/.carterm-partial/big.bin"))")
        print("REMOTE partial after the drop: \(partial.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) bytes")
        #expect(partial.status == 0)

        slow = false
        q.retryInterrupted()
        let again = try #require(q.jobs.first)
        await again.wait()
        #expect(again.state == .done, "\(again.state)")
        #expect(await remoteSum(remoteBase + "/big.bin") == (try localSum(big)))
        #expect(await exec("test -e \(SSHCommandLine.shellQuote(remoteBase + "/.carterm-partial"))").status != 0)

        // Down, cut, retried.
        slow = true
        let down = local.appendingPathComponent("down")
        try FileManager.default.createDirectory(at: down, withIntermediateDirectories: true)
        let d1 = q.download(remoteBase + "/big.bin", toDirectory: down, as: "big.bin")
        await d1.wait()
        guard case .failed = d1.state else { Issue.record("expected an interruption, got \(d1.state)"); await cleanUp(); return }
        #expect(d1.interrupted)
        slow = false
        q.retryInterrupted()
        let d2 = try #require(q.jobs.last)
        await d2.wait()
        #expect(d2.state == .done, "\(d2.state)")
        #expect(try localSum(down.appendingPathComponent("big.bin")) == localSum(big))
        #expect(!FileManager.default.fileExists(atPath: down.appendingPathComponent(".carterm-partial").path))
        await cleanUp()
    }

    @Test func missingRsyncFallsBackToSFTP() async throws {
        #expect(await exec("mkdir -m 700 -- \(SSHCommandLine.shellQuote(remoteBase))").status == 0)
        let src = local.appendingPathComponent("src tree")
        try tree(src)
        var gaveUp = false
        let q = queue { RsyncRoute(ssh: rsh, extraArguments: ["--rsync-path=/nonexistent/rsync"], unusable: { gaveUp = true }) }
        let up = q.upload(src, toDirectory: remoteBase)
        await up.wait()
        #expect(up.state == .done, "\(up.state)")
        #expect(gaveUp)
        #expect(await remoteSum(remoteBase + "/src tree/中文 目录/f 4.bin") == (try localSum(src.appendingPathComponent("中文 目录/f 4.bin"))))
        await cleanUp()
    }
}
