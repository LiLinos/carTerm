import Foundation
import SFTPKit
import Testing
@testable import SessionCore

/// rsync transfers through the queue over real ssh (technical-design.md §6.3 rsync). Needs
/// the throwaway sshd that Scripts/dev/ssh-e2e.sh starts; skipped otherwise. The "server" is
/// this Mac (its openrsync); planning uses the local sftp-server on the same files.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CARTERM_RSYNC_E2E"] != nil))
struct RsyncEndToEndTests {
    let lab = ProcessInfo.processInfo.environment["CARTERM_RSYNC_E2E"] ?? ""
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rsync-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// ssh to the throwaway sshd, with its own key and known_hosts.
    var ssh: [String] { ["/usr/bin/ssh", "-F", lab + "/client_config", "-p", "22422", "--", NSUserName() + "@127.0.0.1"] }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var v = false
        var value: Bool { lock.withLock { v } }
        func set() { lock.withLock { v = true } }
    }

    func queue(_ route: @escaping @MainActor () -> RsyncRoute?) -> TransferQueue {
        let q = TransferQueue { try await SFTPClient.connect(ProcessTransport.localServer()) }
        q.rsyncRoute = { route() }
        return q
    }

    func tree(_ root: URL) throws {
        let fm = FileManager.default
        for d in ["a dir", "it's", "中文 目录"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
            for i in 0..<5 {
                try Data((0..<(i * 4099 + 17)).map { UInt8(truncatingIfNeeded: $0 &* (i + 3)) })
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

    @Test func uploadAndDownloadATree() async throws {
        let src = dir.appendingPathComponent("src tree")
        try tree(src)
        let remote = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        let q = queue { RsyncRoute(ssh: ssh) }

        let up = q.upload(src, toDirectory: remote.path)
        await up.wait()
        #expect(up.state == .done, "\(up.state)")
        #expect(up.bytesDone == up.totalBytes && up.filesDone == up.totalFiles && up.totalFiles == 15)
        #expect(try contents(src) == contents(remote.appendingPathComponent("src tree")))

        // Again with one file changed: the rest are skipped and carried.
        try Data("changed".utf8).write(to: src.appendingPathComponent("a dir/f 0.bin"))
        let again = q.upload(src, toDirectory: remote.path)
        await again.wait()
        #expect(again.state == .done)
        #expect(again.counter.carriedBytes > 0 && again.bytesDone == again.totalBytes)
        #expect(try contents(src) == contents(remote.appendingPathComponent("src tree")))

        let back = dir.appendingPathComponent("back")
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        let down = q.download(remote.appendingPathComponent("src tree").path, toDirectory: back, as: "copy 2")
        await down.wait()
        #expect(down.state == .done)
        #expect(try contents(src) == contents(back.appendingPathComponent("copy 2")))
        // A single file, renamed on the way down.
        let one = q.download(remote.appendingPathComponent("src tree/it's/f 3.bin").path, toDirectory: back, as: "one.bin")
        await one.wait()
        #expect(one.state == .done)
        #expect(try Data(contentsOf: back.appendingPathComponent("one.bin")) == Data(contentsOf: src.appendingPathComponent("it's/f 3.bin")))
    }

    @Test func aDroppedConnectionIsRetriedAndFinishes() async throws {
        let big = dir.appendingPathComponent("big.bin")
        try Data((0..<(120 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 13) }).write(to: big)
        let remote = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        // First attempt: slowed down, and its ssh killed after 1.5 s like a dropped link.
        let dropping = ["/bin/sh", "-c", "(sleep 1.5; kill $$) & exec \"$@\"", "sh"] + ssh
        var slow = true
        let q = queue { slow ? RsyncRoute(ssh: dropping, extraArguments: ["--bwlimit=20000"]) : RsyncRoute(ssh: ssh) }
        let first = q.upload(big, toDirectory: remote.path)
        await first.wait()
        guard case .failed = first.state else { Issue.record("expected an interruption, got \(first.state)"); return }
        #expect(first.interrupted)
        #expect(FileManager.default.fileExists(atPath: remote.appendingPathComponent(".carterm-partial/big.bin").path))

        slow = false
        q.retryInterrupted()
        let again = try #require(q.jobs.first)
        await again.wait()
        #expect(again.state == .done, "\(again.state)")
        #expect(try Data(contentsOf: remote.appendingPathComponent("big.bin")) == Data(contentsOf: big))
        #expect(!FileManager.default.fileExists(atPath: remote.appendingPathComponent(".carterm-partial").path))
    }

    @Test func noRsyncOnTheServerFallsBackToSFTP() async throws {
        let src = dir.appendingPathComponent("src tree")
        try tree(src)
        let remote = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        let gaveUp = Flag()
        let q = queue { RsyncRoute(ssh: ssh, extraArguments: ["--rsync-path=/nonexistent/rsync"], unusable: { gaveUp.set() }) }
        let up = q.upload(src, toDirectory: remote.path)
        await up.wait()
        #expect(up.state == .done, "\(up.state)")
        #expect(gaveUp.value)
        #expect(try contents(src) == contents(remote.appendingPathComponent("src tree")))
    }

    @Test func cancellingADownloadLeavesNoPartials() async throws {
        let big = dir.appendingPathComponent("big.bin")
        try Data(count: 120 << 20).write(to: big)
        let down = dir.appendingPathComponent("down")
        try FileManager.default.createDirectory(at: down, withIntermediateDirectories: true)
        let q = queue { RsyncRoute(ssh: ssh, extraArguments: ["--bwlimit=20000"]) }
        let job = q.download(big.path, toDirectory: down, as: "big.bin")
        while job.bytesDone < 4 << 20 && !job.state.isFinished { try await Task.sleep(for: .milliseconds(20)) }
        job.cancel()
        await job.wait()
        #expect(job.state == .cancelled)
        #expect(try FileManager.default.contentsOfDirectory(atPath: down.path).isEmpty)
    }
}
