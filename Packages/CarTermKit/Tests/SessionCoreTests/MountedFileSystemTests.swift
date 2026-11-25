import Foundation
import Testing
import SFTPKit
import SSHControl
@testable import SessionCore

@Suite struct MountedFileSystemTests {
    let root: String

    init() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("mount-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: d + "/src", withIntermediateDirectories: true)
        root = (d as NSString).resolvingSymlinksInPath
        FileManager.default.createFile(atPath: root + "/a.txt", contents: Data("hello".utf8))
        try FileManager.default.createSymbolicLink(atPath: root + "/rel", withDestinationPath: "src")
        try FileManager.default.createSymbolicLink(atPath: root + "/abs-out", withDestinationPath: "/etc")
        try FileManager.default.createSymbolicLink(atPath: root + "/abs-missing", withDestinationPath: "/opt/nowhere/python")
    }

    func fs(writable: Bool = true) throws -> MountedFileSystem {
        MountedFileSystem(container: ContainerFileSystem(container: try ContainerRef(name: "c")),
                          map: MountMap([.init(container: "/work", host: root, writable: writable)]))
    }

    @Test func parsesBindMountsOnly() {
        let json = #"[{"Type":"volume","Source":"/var/lib/docker/volumes/v/_data","Destination":"/vscode","RW":true},"# +
            #"{"Type":"bind","Source":"/Users/a/cs336","Destination":"/workspaces/cs336/","RW":true},"# +
            #"{"Type":"bind","Source":"/gone","Destination":"/x","RW":true},"# +
            #"{"Type":"bind","Source":"/Users/a/ro","Destination":"/workspaces/cs336/ro","RW":false}]"#
        let m = MountMap.parse(inspectJSON: json, exists: { $0.hasPrefix("/Users/") })
        #expect(m.mounts.map(\.container) == ["/workspaces/cs336/ro", "/workspaces/cs336"])
        #expect(m.host(for: "/workspaces/cs336/x/y.py")?.path == "/Users/a/cs336/x/y.py")
        #expect(m.host(for: "/workspaces/cs336")?.path == "/Users/a/cs336")
        #expect(m.host(for: "/workspaces/cs336/ro/f")?.mount.writable == false)
        #expect(m.host(for: "/workspaces/cs3366") == nil)
        #expect(m.host(for: "/workspaces/cs336/../etc") == nil)
        #expect(m.host(for: "/etc/hosts") == nil)
        #expect(MountMap.parse(inspectJSON: "nonsense").mounts.isEmpty)
    }

    @Test func linksThatLeaveTheMountGoToTheContainer() throws {
        let f = try fs()
        #expect(f.local("/work/a.txt", follow: true) == root + "/a.txt")
        #expect(f.local("/work/rel", follow: true) == root + "/rel")               // relative, stays inside
        #expect(f.local("/work/abs-out", follow: true) == nil)                     // /etc here ≠ /etc there
        #expect(f.local("/work/abs-out", follow: false) == root + "/abs-out")      // the link itself is here
        #expect(f.local("/work/abs-missing", follow: true) == nil)                 // may exist in the container
        #expect(f.local("/work/new.txt", follow: true, writing: true) == root + "/new.txt")
        #expect(f.local("/work/abs-out/x", follow: true) == nil)
        #expect(try fs(writable: false).local("/work/a.txt", follow: true, writing: true) == nil)
        #expect(f.local("/elsewhere", follow: true) == nil)
    }

    @Test func bridgeOverTheMount() async throws {
        let c = try await SFTPClient.connect(SFTPBridgeTransport(fs: try fs()))
        defer { c.close() }
        #expect(try await c.realpath("/work/rel") == "/work/src")
        #expect(Set(try await c.list("/work").map(\.filename)) == ["a.txt", "rel", "abs-out", "abs-missing", "src"])
        #expect(try await c.readFile("/work/a.txt") == Data("hello".utf8))
        try await c.writeFileAtomically("/work/src/b.txt", data: Data("你好".utf8))
        #expect(try String(contentsOfFile: root + "/src/b.txt", encoding: .utf8) == "你好")
        let big = Data((0..<(2 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let src = URL(fileURLWithPath: root + "/../big-src")
        try big.write(to: src)
        _ = try await c.upload(src, to: "/work/big.bin", options: TransferOptions(chunk: 32 * 1024, window: 32))
        #expect(try Data(contentsOf: URL(fileURLWithPath: root + "/big.bin")) == big)
        try await c.mkdir("/work/d")
        try await c.rename("/work/big.bin", "/work/d/big.bin")
        await #expect(throws: SFTPError.self) { try await c.rename("/work/a.txt", "/work/src/b.txt") }
        try await c.setstat("/work/a.txt", SFTPAttributes(permissions: 0o600))
        #expect((try await c.stat("/work/a.txt").permissions ?? 0) & 0o777 == 0o600)
        do { _ = try await c.stat("/work/missing"); Issue.record("no error") } catch let SFTPError.status(code, _) {
            #expect(code == SFTPStatusCode.noSuchFile.rawValue)
        }
        try await c.remove("/work/d/big.bin")
        try await c.rmdir("/work/d")
        try? FileManager.default.removeItem(at: src)
    }
}
