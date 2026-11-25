import Foundation
import Testing
@testable import SFTPKit

/// A backend on this Mac's file system for testing the bridge with the real client:
/// metadata through FileManager, bytes through cat / sh processes like a container's.
struct LocalBridgeFS: SFTPBridgeFileSystem {
    let root: String
    var fm: FileManager { .default }

    func err(_ e: any Error, _ p: String) -> SFTPError {
        let ns = e as NSError
        let code: SFTPStatusCode = [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(ns.code) ? .noSuchFile : .failure
        return .status(code: code.rawValue, message: "\(p): \(ns.localizedDescription)")
    }

    func realpath(_ path: String) async throws -> String {
        path == "." ? root : (path as NSString).resolvingSymlinksInPath
    }

    func attributes(_ path: String, followLinks: Bool) async throws -> SFTPAttributes {
        var st = Darwin.stat()
        let rc: Int32 = followLinks ? stat(path, &st) : lstat(path, &st)
        guard rc == 0 else {
            throw SFTPError.status(code: SFTPStatusCode.noSuchFile.rawValue, message: "\(path): No such file")
        }
        return SFTPAttributes(size: UInt64(st.st_size), uid: st.st_uid, gid: st.st_gid, permissions: UInt32(st.st_mode),
                              atime: UInt32(st.st_atimespec.tv_sec), mtime: UInt32(st.st_mtimespec.tv_sec))
    }

    func list(_ dir: String) async throws -> [SFTPEntry] {
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: dir) } catch { throw err(error, dir) }
        var out: [SFTPEntry] = []
        for n in names { out.append(SFTPEntry(filename: n, longname: n, attributes: try await attributes(dir + "/" + n, followLinks: false))) }
        return out
    }

    func mkdir(_ path: String, permissions: UInt32) async throws {
        do { try fm.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: permissions]) } catch { throw err(error, path) }
    }
    func rmdir(_ path: String) async throws { guard Darwin.rmdir(path) == 0 else { throw SFTPError.failure("rmdir \(path)") } }
    func remove(_ path: String) async throws { guard unlink(path) == 0 else { throw SFTPError.status(code: 2, message: "No such file") } }
    func rename(_ from: String, to: String, replacing: Bool) async throws {
        if !replacing, fm.fileExists(atPath: to) { throw SFTPError.failure("\(to): File exists") }
        guard Darwin.rename(from, to) == 0 else { throw SFTPError.failure("rename") }
    }
    func symlink(target: String, link: String) async throws { try fm.createSymbolicLink(atPath: link, withDestinationPath: target) }
    func setAttributes(_ path: String, _ a: SFTPAttributes) async throws {
        if let p = a.permissions { chmod(path, mode_t(p & 0o7777)) }
        if let m = a.mtime { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(m))], ofItemAtPath: path) }
    }
    func readStream(_ path: String, from offset: UInt64) throws -> any SFTPByteSource {
        try ProcessByteSource(executable: "/usr/bin/tail", arguments: ["-c", "+\(offset + 1)", path])
    }
    func writeStream(_ path: String, flags: SFTPOpenFlags, permissions: UInt32?) async throws -> any SFTPByteSink {
        let s = try ProcessByteSink(executable: "/bin/sh", arguments: ["-c", "exec 3>\"$1\" || exit 1; printf R; exec cat >&3", "sh", path])
        try await s.waitReady()
        return s
    }
}

@Suite(.serialized) struct BridgeTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func connect() async throws -> SFTPClient {
        try await SFTPClient.connect(SFTPBridgeTransport(fs: LocalBridgeFS(root: dir.path)))
    }

    func bytes(_ n: Int, seed: Int = 1) -> Data {
        Data((0..<n).map { UInt8(truncatingIfNeeded: ($0 &+ seed) &* 2654435761 >> 13) })
    }

    @Test func handshakeMetadataAndErrors() async throws {
        let c = try await connect()
        defer { c.close() }
        #expect(c.serverVersion == 3)
        #expect(c.extensions["posix-rename@openssh.com"] != nil)
        #expect(try await c.realpath(".") == dir.path)
        let d = dir.path + "/sub dir"
        try await c.mkdir(d)
        #expect(try await c.stat(d).isDirectory)
        try Data("hi".utf8).write(to: URL(fileURLWithPath: d + "/a.txt"))
        let names = try await c.list(d).map(\.filename).filter { $0 != "." && $0 != ".." }
        #expect(names == ["a.txt"])
        do { _ = try await c.stat(dir.path + "/missing"); Issue.record("no error") } catch let SFTPError.status(code, _) {
            #expect(code == SFTPStatusCode.noSuchFile.rawValue)
        }
        // Plain rename refuses to replace; posix-rename replaces.
        try Data("b".utf8).write(to: URL(fileURLWithPath: d + "/b.txt"))
        await #expect(throws: SFTPError.self) { try await c.rename(d + "/a.txt", d + "/b.txt") }
        try await c.posixRename(d + "/a.txt", d + "/b.txt")
        #expect(try String(contentsOfFile: d + "/b.txt", encoding: .utf8) == "hi")
        try await c.remove(d + "/b.txt")
        try await c.rmdir(d)
        #expect(!FileManager.default.fileExists(atPath: d))
    }

    @Test func largeUploadAndDownloadRoundTrip() async throws {
        let c = try await connect()
        defer { c.close() }
        let data = bytes(3 << 20 + 12345)
        let src = dir.appendingPathComponent("src.bin")
        try data.write(to: src)
        // Many writes / reads in flight: the bridge must put them in order.
        let opts = TransferOptions(chunk: 32 * 1024, window: 32)
        _ = try await c.upload(src, to: dir.path + "/up.bin", options: opts)
        #expect(try Data(contentsOf: dir.appendingPathComponent("up.bin")) == data)
        let back = dir.appendingPathComponent("down.bin")
        _ = try await c.download(dir.path + "/up.bin", to: back, options: opts)
        #expect(try Data(contentsOf: back) == data)
    }

    @Test func smallFilesThroughFileIO() async throws {
        let c = try await connect()
        defer { c.close() }
        let p = dir.path + "/conf.txt"
        try await c.writeFileAtomically(p, data: Data("one\ntwo\n".utf8))
        #expect(try await c.readFile(p) == Data("one\ntwo\n".utf8))
        let empty = dir.path + "/empty"
        try await c.writeFileAtomically(empty, data: Data())
        #expect(try await c.readFile(empty) == Data())
    }

    @Test func readerServesOutOfOrderAndRestarts() async throws {
        let data = bytes(1 << 20, seed: 7)
        let path = dir.appendingPathComponent("r.bin")
        try data.write(to: path)
        let r = StreamReader { off in try LocalBridgeFS(root: "/").readStream(path.path, from: off) }
        #expect(try await r.read(offset: 65536, length: 100) == data.subdata(in: 65536..<65636))
        #expect(try await r.read(offset: 0, length: 10) == data.subdata(in: 0..<10))
        #expect(try await r.read(offset: UInt64(data.count) - 5, length: 100) == data.suffix(5))
        #expect(try await r.read(offset: UInt64(data.count), length: 100) == nil)
        await r.cancel()
    }

    @Test func writerOrdersAndRejectsGaps() async throws {
        let p = dir.appendingPathComponent("w.bin").path
        let sink = try await LocalBridgeFS(root: "/").writeStream(p, flags: [.write, .create, .truncate], permissions: nil)
        let w = OrderedWriter(sink: sink, start: 0)
        try await withThrowingTaskGroup(of: Void.self) { g in
            for (off, s) in [(6, "world"), (0, "hello "), (11, "!")] { g.addTask { try await w.write(offset: UInt64(off), data: Data(s.utf8)) } }
            try await g.waitForAll()
        }
        try await w.finish()
        #expect(try String(contentsOfFile: p, encoding: .utf8) == "hello world!")

        let sink2 = try await LocalBridgeFS(root: "/").writeStream(p, flags: [.write, .create, .truncate], permissions: nil)
        let w2 = OrderedWriter(sink: sink2, start: 0)
        let gap = Task { try await w2.write(offset: 10, data: Data("x".utf8)) }
        try await Task.sleep(for: .milliseconds(50))
        await #expect(throws: SFTPError.self) { try await w2.finish() }
        await #expect(throws: SFTPError.self) { try await gap.value }
    }

    @Test func openErrorsSurfaceAtOpen() async throws {
        let c = try await connect()
        defer { c.close() }
        await #expect(throws: SFTPError.self) { _ = try await c.open(dir.path + "/nope/x", [.write, .create]) }
        await #expect(throws: SFTPError.self) { _ = try await c.open(dir.path + "/missing", [.read]) }
        await #expect(throws: SFTPError.self) { _ = try await c.open(dir.path, [.read]) }
    }
}
