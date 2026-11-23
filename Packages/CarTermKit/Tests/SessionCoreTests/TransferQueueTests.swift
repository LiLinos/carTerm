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
