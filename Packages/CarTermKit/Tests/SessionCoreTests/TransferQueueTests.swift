import Foundation
import SFTPKit
import Testing
@testable import SessionCore

@MainActor @Suite(.serialized) struct TransferQueueTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func queue() -> TransferQueue {
        TransferQueue { try await SFTPClient.connect(ProcessTransport.localServer()) }
    }

    func tree(_ root: URL, files: Int) throws {
        for i in 0..<files {
            let sub = root.appendingPathComponent("d\(i % 7)")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data((0..<(i * 997 % 20_000)).map { UInt8(truncatingIfNeeded: $0 &* i) })
                .write(to: sub.appendingPathComponent("f\(i).bin"))
        }
    }

    /// Relative path → bytes. Paths are resolved first: /var is a symlink to /private/var.
    func contents(_ root: URL) throws -> [String: Data] {
        let base = root.resolvingSymlinksInPath().path
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let u as URL in e where (try u.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            out[String(u.resolvingSymlinksInPath().path.dropFirst(base.count))] = try Data(contentsOf: u)
        }
        return out
    }

    @Test func uploadThenDownloadTree() async throws {
        let src = dir.appendingPathComponent("src")
        try tree(src, files: 60)
        let remoteDir = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        let q = queue()

        let up = q.upload(src, toDirectory: remoteDir.path)
        await up.wait()
        #expect(up.state == .done)
        #expect(up.totalFiles == 60 && up.filesDone == 60)
        #expect(up.bytesDone == up.totalBytes)

        let back = dir.appendingPathComponent("back")
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        let down = q.download(remoteDir.appendingPathComponent("src").path, toDirectory: back, as: "renamed")
        await down.wait()
        #expect(down.state == .done)
        #expect(down.resultURL?.lastPathComponent == "renamed")
        let a = try contents(src), b = try contents(back.appendingPathComponent("renamed"))
        #expect(a.count == 60)
        #expect(Set(a.keys) == Set(b.keys))
        #expect(a == b)
    }

    @Test func cancelStopsAndLeavesNoPartFiles() async throws {
        let big = dir.appendingPathComponent("big.bin")
        try Data(count: 64 << 20).write(to: big)
        let q = queue()
        let job = q.download(big.path, toDirectory: dir, as: "copy.bin")
        while job.bytesDone == 0 && !job.state.isFinished { try await Task.sleep(for: .milliseconds(2)) }
        job.cancel()
        await job.wait()
        #expect(job.state == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("copy.bin.part").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("copy.bin").path))
    }

    /// The client the queue made last, to cut a transfer like a dropped connection.
    final class LastClient: @unchecked Sendable {
        private let lock = NSLock()
        private var c: SFTPClient?
        var client: SFTPClient? { lock.withLock { c } }
        func make() async throws -> SFTPClient {
            let c = try await SFTPClient.connect(ProcessTransport.localServer())
            lock.withLock { self.c = c }
            return c
        }
    }

    @Test func aRetryGoesOnAndSkipsFinishedFiles() async throws {
        // Two small files and one large one (resumable, §6.3 断点续传).
        let src = dir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: src.appendingPathComponent("a.bin"))
        try Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 11) }).write(to: src.appendingPathComponent("b.bin"))
        try Data((0..<(24 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 13) }).write(to: src.appendingPathComponent("big.bin"))
        let remoteDir = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        let last = LastClient()
        let q = TransferQueue { try await last.make() }
        q.windowOverride = 2                                   // slow enough to cut midway

        let first = q.upload(src, toDirectory: remoteDir.path)
        while first.bytesDone < 14 << 20 && !first.state.isFinished { try await Task.sleep(for: .milliseconds(1)) }
        last.client?.close()
        await first.wait()
        guard case .failed = first.state else { Issue.record("expected a failure, got \(first.state)"); return }
        #expect(first.interrupted)

        q.retryInterrupted()
        let again = try #require(q.jobs.first)
        #expect(q.jobs.count == 1 && again !== first && again.isRetry)
        await again.wait()
        #expect(again.state == .done)
        #expect(again.bytesDone == again.totalBytes)
        #expect(again.counter.carriedBytes > 0)               // finished files and the partial
        #expect(try contents(src) == contents(remoteDir.appendingPathComponent("src")))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: remoteDir.appendingPathComponent("src").path)
        #expect(!leftovers.contains { $0.hasSuffix(".carterm-part") })
    }

    @Test func jobsRunInOrderAndFailuresAreReported() async throws {
        let q = queue()
        let bad = q.download(dir.appendingPathComponent("missing").path, toDirectory: dir)
        let f = dir.appendingPathComponent("ok.txt")
        try Data("x".utf8).write(to: f)
        let good = q.download(f.path, toDirectory: dir, as: "ok2.txt")
        await good.wait()
        guard case .failed = bad.state else { Issue.record("expected failure, got \(bad.state)"); return }
        #expect(good.state == .done)
        q.clearFinished()
        #expect(q.jobs.isEmpty)
    }

    @Test func uniqueNames() throws {
        try Data().write(to: dir.appendingPathComponent("a.txt"))
        try Data().write(to: dir.appendingPathComponent("a 2.txt"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("d"), withIntermediateDirectories: true)
        #expect(uniqueLocalName("a.txt", in: dir) == "a 3.txt")
        #expect(uniqueLocalName("d", in: dir) == "d 2")
        #expect(uniqueLocalName("new", in: dir) == "new")
    }
}
