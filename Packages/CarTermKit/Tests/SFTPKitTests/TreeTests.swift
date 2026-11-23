import Foundation
import Testing
@testable import SFTPKit

@Suite struct RemotePathTests {
    @Test func joinParentName() {
        #expect(RemotePath.join("/home/u", "a b") == "/home/u/a b")
        #expect(RemotePath.join("/", "etc") == "/etc")
        #expect(RemotePath.join("/x/", "y") == "/x/y")
        #expect(RemotePath.parent("/home/u/f") == "/home/u")
        #expect(RemotePath.parent("/home") == "/")
        #expect(RemotePath.parent("/home/u/") == "/home")
        #expect(RemotePath.parent("rel") == ".")
        #expect(RemotePath.name("/home/u/中文 目录/") == "中文 目录")
        #expect(RemotePath.name("/") == "/")
    }

    @Test func safeComponents() {
        #expect(RemotePath.isSafeComponent("a.txt"))
        for bad in ["", ".", "..", "a/b", "a\0b"] { #expect(!RemotePath.isSafeComponent(bad)) }
    }

    @Test func permissionString() {
        #expect(SFTPAttributes(permissions: 0o100644).permissionString == "-rw-r--r--")
        #expect(SFTPAttributes(permissions: 0o040755).permissionString == "drwxr-xr-x")
        #expect(SFTPAttributes(permissions: 0o120777).permissionString == "lrwxrwxrwx")
        #expect(SFTPAttributes().permissionString == "")
    }
}

/// Recursive operations against /usr/libexec/sftp-server.
@Suite(.serialized) struct TreeTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func makeTree(_ root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("sub/深 层"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: root.appendingPathComponent("a.txt"))
        try Data(repeating: 7, count: 300_000).write(to: root.appendingPathComponent("sub/b.bin"))
        try Data("c".utf8).write(to: root.appendingPathComponent("sub/深 层/c %.txt"))
        try fm.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        try fm.createSymbolicLink(at: root.appendingPathComponent("alink.txt"), withDestinationURL: root.appendingPathComponent("a.txt"))
    }

    @Test func planUploadSkipsSymlinkedDirsAndOrdersDirsFirst() throws {
        let src = dir.appendingPathComponent("src")
        try makeTree(src)
        let plan = try SFTPClient.planUpload(src, into: "/r")
        let dirs = plan.items.filter { $0.kind == .directory }.map(\.remotePath)
        let files = plan.items.filter { $0.kind == .file }.map(\.remotePath).sorted()
        #expect(dirs.first == "/r/src")
        #expect(Set(dirs) == ["/r/src", "/r/src/sub", "/r/src/sub/深 层", "/r/src/empty"])
        #expect(files == ["/r/src/a.txt", "/r/src/alink.txt", "/r/src/sub/b.bin", "/r/src/sub/深 层/c %.txt"])
        #expect(plan.skipped.count == 1 && plan.skipped[0].hasSuffix("/loop"))
        #expect(plan.totalBytes == 300_002 + 1)
        let lastDir = plan.items.lastIndex { $0.kind == .directory }!
        let firstFile = plan.items.firstIndex { $0.kind == .file }!
        #expect(lastDir < firstFile)
    }

    @Test func planDownloadAndRemoveRecursive() async throws {
        let src = dir.appendingPathComponent("remote")
        try makeTree(src)
        let c = try await SFTPClient.connect(ProcessTransport.localServer())
        defer { c.close() }
        let plan = try await c.planDownload(src.path, into: dir.appendingPathComponent("dl"))
        #expect(plan.fileCount == 4) // a.txt, alink.txt (followed), b.bin, c %.txt
        #expect(plan.skipped.count == 1) // loop → directory symlink
        #expect(plan.items.first?.localURL.path == dir.appendingPathComponent("dl/remote").path)

        try await c.removeRecursive(src.path)
        #expect(!FileManager.default.fileExists(atPath: src.path))
    }
}

@Suite(.serialized) struct FileIOTests {
    @Test func readWriteAtomicKeepsMode() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent(".bashrc").path
        let c = try await SFTPClient.connect(ProcessTransport.localServer())
        defer { c.close() }
        #expect(try await c.readFile(path) == nil)
        try Data("old\n".utf8).write(to: URL(fileURLWithPath: path))
        chmod(path, 0o600)
        let big = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0) })
        try await c.writeFileAtomically(path, data: big)
        #expect(try await c.readFile(path) == big)
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as! NSNumber
        #expect(mode.intValue == 0o600)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("..bashrc.carterm-tmp").path))
        try await c.writeFileAtomically(dir.appendingPathComponent("new.conf").path, data: Data("x".utf8))
        #expect(try String(contentsOfFile: dir.appendingPathComponent("new.conf").path, encoding: .utf8) == "x")
    }
}

@Suite struct MoveRulesTests {
    @Test func canMove() {
        #expect(RemotePath.canMove("/a/b.txt", into: "/c"))
        #expect(RemotePath.canMove("/a/dir", into: "/a/other"))
        #expect(!RemotePath.canMove("/a/dir", into: "/a/dir"))          // itself
        #expect(!RemotePath.canMove("/a/dir", into: "/a/dir/sub"))      // own descendant
        #expect(!RemotePath.canMove("/a/b.txt", into: "/a"))            // already there
        #expect(RemotePath.canMove("/a/dir", into: "/a/dirx"))          // prefix but not descendant
        #expect(!RemotePath.canMove("/a/dir/", into: "/a/dir/x/"))
    }
}
