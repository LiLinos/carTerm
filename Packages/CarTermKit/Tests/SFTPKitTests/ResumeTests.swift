import Foundation
import Testing
@testable import SFTPKit

/// Interrupted transfers go on where they stopped (technical-design.md §6.3 断点续传), against
/// the system's /usr/libexec/sftp-server. A transfer is cut by closing its client once some
/// bytes went through, which fails it like a dropped connection.
@Suite(.serialized) struct ResumeTests {
    let dir: URL
    let size = 12 << 20

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func connect() async throws -> SFTPClient {
        try await SFTPClient.connect(ProcessTransport.localServer())
    }

    func bytes(_ n: Int, seed: Int) -> Data {
        Data((0..<n).map { UInt8(truncatingIfNeeded: ($0 &+ seed) &* 2654435761 >> 13) })
    }

    /// Progress callback that closes `client` after `at` bytes.
    final class Cutter: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: UInt64 = 0
        let at: UInt64
        let client: SFTPClient
        init(_ client: SFTPClient, at: Int) { self.client = client; self.at = UInt64(at) }
        var progress: TransferProgress {
            { n in
                let cut = self.lock.withLock { () -> Bool in
                    let before = self.seen
                    self.seen += n
                    return before < self.at && self.seen >= self.at
                }
                if cut { self.client.close() }
            }
        }
    }

    final class Sum: @unchecked Sendable {
        private let lock = NSLock()
        private var n: UInt64 = 0
        var value: UInt64 { lock.withLock { n } }
        var add: TransferProgress { { d in self.lock.withLock { self.n += d } } }
    }

    func setMtime(_ url: URL, _ seconds: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path)
    }

    @Test func downloadGoesOnAfterADrop() async throws {
        let src = dir.appendingPathComponent("src.bin"), dst = dir.appendingPathComponent("dst.bin")
        try bytes(size, seed: 1).write(to: src)
        let c1 = try await connect()
        // What ended the first download, for the message if the record is not as expected
        // (on a CI runner it once had done == 0, and nothing said why).
        var ended = "it finished"
        do {
            _ = try await c1.download(src.path, to: dst, options: .init(chunk: 64 << 10, window: 8),
                                      progress: Cutter(c1, at: 5 << 20).progress)
            Issue.record("the download was not cut")
        } catch {
            ended = String(describing: error)
        }
        let part = dst.appendingPathExtension("part")
        let rec = try #require(SFTPClient.readPartial(part), "no record; the first download ended with: \(ended)")
        #expect(rec.size == UInt64(size) && rec.done > 0 && rec.done <= UInt64(size),
                "record \(rec); the first download ended with: \(ended)")

        let c2 = try await connect()
        defer { c2.close() }
        let resumed = Sum()
        let r = try await c2.download(src.path, to: dst, progress: nil, resumed: resumed.add)
        #expect(resumed.value == rec.done)
        #expect(r.bytes == UInt64(size) - rec.done)
        #expect(try Data(contentsOf: dst) == Data(contentsOf: src))
        #expect(!FileManager.default.fileExists(atPath: part.path))
        #expect(getxattr(dst.path, SFTPClient.partialAttribute, nil, 0, 0, 0) < 0)
    }

    @Test func changedRemoteFileStartsOver() async throws {
        let src = dir.appendingPathComponent("src.bin"), dst = dir.appendingPathComponent("dst.bin")
        try bytes(size, seed: 1).write(to: src)
        try setMtime(src, 1_700_000_000)
        let c1 = try await connect()
        _ = try? await c1.download(src.path, to: dst, progress: Cutter(c1, at: 5 << 20).progress)
        #expect(SFTPClient.readPartial(dst.appendingPathExtension("part")) != nil)

        try bytes(size, seed: 2).write(to: src)               // same size, new content and mtime
        try setMtime(src, 1_700_000_100)
        let c2 = try await connect()
        defer { c2.close() }
        let resumed = Sum()
        _ = try await c2.download(src.path, to: dst, progress: nil, resumed: resumed.add)
        #expect(resumed.value == 0)
        #expect(try Data(contentsOf: dst) == Data(contentsOf: src))
    }

    @Test func uploadGoesOnAfterADrop() async throws {
        let src = dir.appendingPathComponent("up.bin")
        try bytes(size, seed: 3).write(to: src)
        try setMtime(src, 1_700_000_200)
        let remoteDir = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        let remote = remoteDir.appendingPathComponent("up.bin").path

        let c1 = try await connect()
        await #expect(throws: (any Error).self) {
            _ = try await c1.upload(src, to: remote, options: .init(chunk: 64 << 10, window: 8),
                                    progress: Cutter(c1, at: 5 << 20).progress)
        }
        let partName = try #require(SFTPClient.partialUploadName("up.bin", size: UInt64(size), mtime: 1_700_000_200))
        let kept = try FileManager.default.contentsOfDirectory(atPath: remoteDir.path)
        #expect(kept == [partName])

        let c2 = try await connect()
        defer { c2.close() }
        let resumed = Sum()
        let r = try await c2.upload(src, to: remote, progress: nil, resumed: resumed.add)
        #expect(resumed.value > 0)
        #expect(r.bytes == UInt64(size) - resumed.value)
        #expect(try Data(contentsOf: URL(fileURLWithPath: remote)) == Data(contentsOf: src))
        #expect(try FileManager.default.contentsOfDirectory(atPath: remoteDir.path) == ["up.bin"])
    }

    @Test func changedLocalFileUploadsAfresh() async throws {
        let src = dir.appendingPathComponent("up.bin")
        try bytes(size, seed: 3).write(to: src)
        try setMtime(src, 1_700_000_200)
        let remoteDir = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        let remote = remoteDir.appendingPathComponent("up.bin").path
        let c1 = try await connect()
        _ = try? await c1.upload(src, to: remote, progress: Cutter(c1, at: 5 << 20).progress)

        try bytes(size, seed: 4).write(to: src)
        try setMtime(src, 1_700_000_300)
        let c2 = try await connect()
        defer { c2.close() }
        let resumed = Sum()
        _ = try await c2.upload(src, to: remote, progress: nil, resumed: resumed.add)
        #expect(resumed.value == 0)
        #expect(try Data(contentsOf: URL(fileURLWithPath: remote)) == Data(contentsOf: src))
        // The old version's partial is gone as well.
        #expect(try FileManager.default.contentsOfDirectory(atPath: remoteDir.path) == ["up.bin"])
    }

    @Test func smallFilesKeepNoPartials() async throws {
        let src = dir.appendingPathComponent("small.bin"), dst = dir.appendingPathComponent("small-copy.bin")
        try bytes(2 << 20, seed: 5).write(to: src)
        let c1 = try await connect()
        _ = try? await c1.download(src.path, to: dst, options: .init(chunk: 32 << 10, window: 4),
                                   progress: Cutter(c1, at: 512 << 10).progress)
        #expect(!FileManager.default.fileExists(atPath: dst.appendingPathExtension("part").path))

        let remoteDir = dir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        let c2 = try await connect()
        _ = try? await c2.upload(src, to: remoteDir.appendingPathComponent("small.bin").path,
                                 options: .init(chunk: 32 << 10, window: 4), progress: Cutter(c2, at: 512 << 10).progress)
        // The client is closed, so its cleanup could not reach the server: what is left is
        // at most the old-style name, which the next large upload of this name removes.
        let left = try FileManager.default.contentsOfDirectory(atPath: remoteDir.path)
        #expect(left.allSatisfy { $0 == ".small.bin.carterm-part" })
    }

    @Test func partialUploadNames() {
        #expect(SFTPClient.partialUploadName("a.tar.gz", size: 123, mtime: 456) == ".a.tar.gz.123-456.carterm-part")
        #expect(SFTPClient.partialUploadName(String(repeating: "x", count: 240), size: 1, mtime: 1) == nil)
        #expect(SFTPClient.isPartialUpload(".a.carterm-part", of: "a"))
        #expect(SFTPClient.isPartialUpload(".a.12-34.carterm-part", of: "a"))
        // Another file's partials are left alone.
        #expect(!SFTPClient.isPartialUpload(".a.b.carterm-part", of: "a"))
        #expect(!SFTPClient.isPartialUpload(".a.b.12-34.carterm-part", of: "a"))
        #expect(!SFTPClient.isPartialUpload(".a.12-x.carterm-part", of: "a"))
        #expect(!SFTPClient.isPartialUpload(".ab.12-34.carterm-part", of: "a"))
    }

    @Test func theContainerBridgeSaysItWritesInOrder() async throws {
        let c = try await SFTPClient.connect(SFTPBridgeTransport(fs: LocalBridgeFS(root: dir.path)))
        defer { c.close() }
        #expect(c.extensions[SFTPClient.sequentialWriteExtension] != nil)
        // A large upload through it still works (from 0, no resume).
        let src = dir.appendingPathComponent("big.bin")
        try bytes(5 << 20, seed: 6).write(to: src)
        let resumed = Sum()
        _ = try await c.upload(src, to: dir.appendingPathComponent("big-copy.bin").path, progress: nil, resumed: resumed.add)
        #expect(resumed.value == 0)
        #expect(try Data(contentsOf: dir.appendingPathComponent("big-copy.bin")) == Data(contentsOf: src))
    }
}
