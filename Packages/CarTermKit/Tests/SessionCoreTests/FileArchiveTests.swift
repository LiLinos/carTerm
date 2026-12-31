import Foundation
import Testing
@testable import SessionCore

@Suite(.serialized) struct FileArchiveTests {
    @Test func formatsAndBaseNames() {
        #expect(FileArchive.format(of: "a.tar.gz") == .tarGz)
        #expect(FileArchive.format(of: "A.TGZ") == .tarGz)
        #expect(FileArchive.format(of: "x.zip") == .zip)
        #expect(FileArchive.format(of: "x.tar") == .tar)
        #expect(FileArchive.format(of: "x.gz") == nil)
        #expect(FileArchive.format(of: ".zip") == nil)
        #expect(FileArchive.baseName(of: "src v2.tar.gz") == "src v2")
        #expect(FileArchive.baseName(of: "Photos.ZIP") == "Photos")
        #expect(FileArchive.baseName(of: "notes.txt") == nil)
    }

    @Test func parsesDiskUsage() {
        #expect(FileArchive.parseDiskUsage("3\tC:/Users/me/a b\n") == ["/C:/Users/me/a b": 3072])
        let r = FileArchive.parseDiskUsage("12\t/srv/a b\n4\t/srv/c\nbad line\n")
        #expect(r == ["/srv/a b": 12 * 1024, "/srv/c": 4096])
    }

    func sh(_ script: String, _ args: [String]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh"] + args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    /// Round trips with this Mac's tar, zip and unzip, through names with spaces and quotes.
    @Test(arguments: ["pack.tar.gz", "pack.zip", "pack.tar", "pack.tar.bz2"])
    func compressThenExtract(name: String) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("carterm-archive-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: root) }
        try fm.createDirectory(atPath: root + "/it's dir/sub", withIntermediateDirectories: true)
        try Data("one".utf8).write(to: URL(fileURLWithPath: root + "/it's dir/sub/a b.txt"))
        try Data("two".utf8).write(to: URL(fileURLWithPath: root + "/top.txt"))
        try fm.createDirectory(atPath: root + "/@types", withIntermediateDirectories: true)
        for f in ["/@types/a.d.ts", "/-dash"] { try Data("odd".utf8).write(to: URL(fileURLWithPath: root + f)) }
        let (c, ce) = try sh(FileArchive.compressScript, [root, name, "it's dir", "top.txt", "@types", "-dash"])
        #expect(c == 0, "\(ce)")
        let (again, _) = try sh(FileArchive.compressScript, [root, name, "top.txt"])
        #expect(again == 3)                                   // never overwritten
        #expect(FileArchive.failureMessage(status: again, stderr: "", archive: name, extracting: false) == "“\(name)”已存在")
        let (odd, _) = try sh(FileArchive.compressScript, [root, "pack.rar", "top.txt"])
        #expect(odd == 4)
        let dest = root + "/" + (FileArchive.baseName(of: name) ?? "x")
        let (x, xe) = try sh(FileArchive.extractScript, [root + "/" + name, dest])
        #expect(x == 0, "\(xe)")
        #expect((try? String(contentsOfFile: dest + "/it's dir/sub/a b.txt", encoding: .utf8)) == "one")
        #expect((try? String(contentsOfFile: dest + "/top.txt", encoding: .utf8)) == "two")
        #expect(["/@types/a.d.ts", "/-dash"].allSatisfy { (try? String(contentsOfFile: dest + $0, encoding: .utf8)) == "odd" })
        let (exists, _) = try sh(FileArchive.extractScript, [root + "/" + name, dest])
        #expect(exists != 0)                                  // the folder must be new
    }

    @Test func diskUsageScriptRuns() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("carterm-du-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: root) }
        try fm.createDirectory(atPath: root + "/d", withIntermediateDirectories: true)
        try Data(repeating: 1, count: 300_000).write(to: URL(fileURLWithPath: root + "/d/f"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", FileArchive.diskUsageScript, "sh", root + "/d"]
        let out = Pipe()
        p.standardOutput = out
        try p.run(); p.waitUntilExit()
        let r = FileArchive.parseDiskUsage(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        #expect((r[root + "/d"] ?? 0) >= 300_000)
    }
}
