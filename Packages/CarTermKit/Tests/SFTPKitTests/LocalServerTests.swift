import Foundation
import Testing
@testable import SFTPKit

/// Integration tests against the system's /usr/libexec/sftp-server (§3.2).
@Suite(.serialized) struct LocalServerTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("s2sftp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func connect() async throws -> SFTPClient {
        try await SFTPClient.connect(ProcessTransport.localServer())
    }

    func randomFile(_ name: String, size: Int) throws -> URL {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in 0..<size { bytes[i] = UInt8(truncatingIfNeeded: i &* 2654435761 >> 13) }
        let url = dir.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    @Test func handshakeAndRealpath() async throws {
        let c = try await connect()
        defer { c.close() }
        #expect(c.serverVersion == 3)
        #expect(c.extensions["posix-rename@openssh.com"] != nil)
        let p = try await c.realpath(dir.path)
        #expect(p.hasSuffix(dir.lastPathComponent))
        #expect(try await c.limits() != nil)
    }

    @Test func directoryOperations() async throws {
        let c = try await connect()
        defer { c.close() }
        let sub = dir.appendingPathComponent("中文 目录 %").path
        try await c.mkdir(sub)
        #expect(try await c.stat(sub).isDirectory)
        let names = try await c.list(dir.path).map(\.filename)
        #expect(names.contains("中文 目录 %"))
        try await c.rename(sub, sub + "2")
        try await c.rmdir(sub + "2")
        await #expect(throws: SFTPError.self) { try await c.stat(sub) }
    }

    @Test func missingFileIsNoSuchFile() async throws {
        let c = try await connect()
        defer { c.close() }
        do {
            _ = try await c.stat(dir.appendingPathComponent("nope").path)
            Issue.record("expected failure")
        } catch let SFTPError.status(code, _) {
            #expect(code == SFTPStatusCode.noSuchFile.rawValue)
        }
    }

    @Test(arguments: [(32 * 1024, 16), (7_000, 3), (261_120, 64)])
    func uploadDownloadRoundTrip(chunk: Int, window: Int) async throws {
        let c = try await connect()
        defer { c.close() }
        let src = try randomFile("src-\(chunk).bin", size: 5_000_003)
        let remote = dir.appendingPathComponent("remote-\(chunk).bin").path
        let back = dir.appendingPathComponent("back-\(chunk).bin")
        let opts = TransferOptions(chunk: chunk, window: window)

        let up = try await c.upload(src, to: remote, options: opts)
        #expect(up.bytes == 5_000_003)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".remote-\(chunk).bin.carterm-part").path))
        let down = try await c.download(remote, to: back, options: opts)
        #expect(down.bytes == 5_000_003)
        #expect(try Data(contentsOf: src) == Data(contentsOf: back))
        let srcM = try FileManager.default.attributesOfItem(atPath: src.path)[.modificationDate] as! Date
        let backM = try FileManager.default.attributesOfItem(atPath: back.path)[.modificationDate] as! Date
        #expect(Int(srcM.timeIntervalSince1970) == Int(backM.timeIntervalSince1970))
    }

    @Test func uploadReplacesExistingTarget() async throws {
        let c = try await connect()
        defer { c.close() }
        let remote = dir.appendingPathComponent("target.txt").path
        try Data("old contents that are longer".utf8).write(to: URL(fileURLWithPath: remote))
        let src = dir.appendingPathComponent("new.txt")
        try Data("new".utf8).write(to: src)
        _ = try await c.upload(src, to: remote)
        #expect(try String(contentsOfFile: remote, encoding: .utf8) == "new")
    }

    @Test func emptyFileRoundTrip() async throws {
        let c = try await connect()
        defer { c.close() }
        let src = try randomFile("empty.bin", size: 0)
        let remote = dir.appendingPathComponent("empty-remote.bin").path
        _ = try await c.upload(src, to: remote)
        let back = dir.appendingPathComponent("empty-back.bin")
        let r = try await c.download(remote, to: back)
        #expect(r.bytes == 0)
        #expect(try Data(contentsOf: back).isEmpty)
    }

    @Test func eofFailsPendingRequests() async throws {
        let c = try await connect()
        c.close()
        await #expect(throws: SFTPError.self) { try await c.realpath(".") }
    }
}

/// Replacing a file the directory does not let us replace (technical-design.md §14.5a).
@Suite struct WriteInPlaceTests {
    @Test func aWritableFileInAReadOnlyDirectoryIsWrittenInPlace() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ctwip-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("conf.txt")
        try "old\n".write(to: file, atomically: true, encoding: .utf8)
        // A hard link: replacing by rename would leave it pointing at the old content.
        let link = dir.appendingPathComponent("link.txt")
        try FileManager.default.linkItem(at: file, to: link)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
        let c = try await SFTPClient.connect(ProcessTransport.localServer())
        defer { c.close() }
        // No temp file can be made next to it: the file itself is written.
        try await c.writeFileAtomically(file.path, data: Data("new content\n".utf8))
        #expect(try String(contentsOf: file, encoding: .utf8) == "new content\n")
        #expect(try String(contentsOf: link, encoding: .utf8) == "new content\n")
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(after[.systemFileNumber] as? Int == before && (after[.posixPermissions] as? Int) == 0o640)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["conf.txt", "link.txt"])
        // A new file in that directory still fails, as it must.
        await #expect(throws: (any Error).self) { try await c.writeFileAtomically(dir.appendingPathComponent("new.txt").path, data: Data("x".utf8)) }
    }
}

/// The file there is never gone before the new one is in its place (technical-design.md §14.5b).
@Suite struct ReplaceTests {
    func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ctrep-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes of one file at once shared a temp file: the loser of the rename removed the file.
    @Test func manyWritesAtOnceLeaveOneOfThem() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("f.txt")
        try "old".write(to: file, atomically: true, encoding: .utf8)
        let c = try await SFTPClient.connect(ProcessTransport.localServer())
        defer { c.close() }
        let texts = (1...20).map { String(repeating: "\($0) ", count: 5000) }
        try await withThrowingTaskGroup(of: Void.self) { g in
            for t in texts { g.addTask { try await c.writeFileAtomically(file.path, data: Data(t.utf8)) } }
            try await g.waitForAll()
        }
        #expect(texts.contains(try String(contentsOf: file, encoding: .utf8)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["f.txt"])
    }

    /// A server that cannot rename over a file.
    @Test func withoutPosixRename() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("f.txt"), up = dir.appendingPathComponent("up.txt")
        try "old".write(to: file, atomically: true, encoding: .utf8)
        try "uploaded".write(to: up, atomically: true, encoding: .utf8)
        let c = try await SFTPClient.connect(ProcessTransport.localServer(denied: ["posix-rename"]))
        defer { c.close() }
        await #expect(throws: SFTPError.self) { try await c.posixRename(up.path, file.path) }
        try await c.writeFileAtomically(file.path, data: Data("new".utf8))
        #expect(try String(contentsOf: file, encoding: .utf8) == "new")
        _ = try await c.upload(up, to: file.path)
        #expect(try String(contentsOf: file, encoding: .utf8) == "uploaded")
        try await c.writeFileAtomically(dir.appendingPathComponent("made.txt").path, data: Data("made".utf8))
        // The new one is not there to take its place: the old one is back.
        await #expect(throws: (any Error).self) { try await c.moveOver(dir.path + "/nothing", file.path) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "uploaded")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["f.txt", "made.txt", "up.txt"])
        // A folder is not a file to replace.
        await #expect(throws: (any Error).self) { try await c.moveOver(file.path, dir.path) }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aVeryLongNameStillGetsATempFile() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(String(repeating: "名", count: 80))        // 240 bytes
        let c = try await SFTPClient.connect(ProcessTransport.localServer())
        defer { c.close() }
        try await c.writeFileAtomically(file.path, data: Data("x".utf8))
        #expect(try String(contentsOf: file, encoding: .utf8) == "x")
    }
}
