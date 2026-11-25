import Foundation
import Testing
import SFTPKit
@testable import SessionCore

@Suite struct ContainerFileSystemTests {
    typealias FS = ContainerFileSystem

    /// Runs a container script with this Mac's /bin/sh (they are plain POSIX sh).
    func sh(_ script: String, _ args: [String], stdin: String? = nil) throws -> (Int32, String, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh"] + args
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = inp
        try p.run()
        if let stdin { inp.fileHandleForWriting.write(Data(stdin.utf8)) }
        try inp.fileHandleForWriting.close()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func tempDir() throws -> String {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("cfs-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    @Test func scriptsAreValidShell() throws {
        for s in [FS.realpathScript, FS.listScript, FS.removeScript, FS.renameScript, FS.writeScript, FS.setstatScript(
            SFTPAttributes(size: 1, uid: 1, gid: 2, permissions: 0o644, atime: 1, mtime: 2)).0] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-n", "-c", s]
            try p.run(); p.waitUntilExit()
            #expect(p.terminationStatus == 0, "\(s)")
        }
    }

    @Test func parsesStatLines() throws {
        let (a, n) = try #require(FS.parseStat("41ed 4096 0 0 1764000000 1764000100 ./my dir"))
        #expect(a.isDirectory && a.size == 4096 && a.mtime == 1764000100 && a.permissions == 0o40755)
        #expect(n == "./my dir")
        #expect(FS.parseStat("garbage") == nil)
        let l = FS.parseList("81a4 5 1000 1000 1 2 ./a.txt\nA1ff 7 0 0 1 2 ./ln\n\nbad line\n")
        #expect(l.map(\.filename) == ["a.txt", "ln"])
        #expect(l[1].attributes.isSymlink)
    }

    @Test func writeArgumentsFollowFlags() {
        #expect(FS.writeArguments("/p", [.write, .create, .truncate], 0o100644) == ["/p", "644", "trunc", "1"])
        #expect(FS.writeArguments("/p", [.write, .append], nil) == ["/p", "", "append", "0"])
        #expect(FS.writeArguments("/p", [.write, .create, .exclusive], 0o600) == ["/p", "600", "excl", "1"])
        #expect(FS.writeArguments("/p", [.write], nil) == ["/p", "", "keep", "0"])
    }

    @Test func setstatPassesValuesAsArguments() {
        let (s, args) = FS.setstatScript(SFTPAttributes(permissions: 0o100755, atime: 10, mtime: 20))
        #expect(args == ["755", "@20", "@10"])
        #expect(s.contains("chmod \"$2\" -- \"$1\""))
        #expect(FS.setstatScript(SFTPAttributes()).0.isEmpty)
    }

    @Test func writeScriptBehaviour() throws {
        let d = try tempDir()
        let f = d + "/f.txt"
        var r = try sh(FS.writeScript, FS.writeArguments(f, [.write, .create, .truncate], 0o600), stdin: "abc")
        #expect(r.0 == 0 && r.1 == "R")
        #expect(try String(contentsOfFile: f, encoding: .utf8) == "abc")
        let perms = try FileManager.default.attributesOfItem(atPath: f)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        r = try sh(FS.writeScript, FS.writeArguments(f, [.write, .append], nil), stdin: "de")
        #expect(try String(contentsOfFile: f, encoding: .utf8) == "abcde")
        r = try sh(FS.writeScript, FS.writeArguments(f, [.write], nil), stdin: "X")
        #expect(try String(contentsOfFile: f, encoding: .utf8) == "Xbcde")
        r = try sh(FS.writeScript, FS.writeArguments(f, [.write, .create, .exclusive], nil), stdin: "")
        #expect(r.0 != 0 && r.1.isEmpty && r.2.contains("File exists"))
        r = try sh(FS.writeScript, FS.writeArguments(d + "/missing", [.write], nil), stdin: "")
        #expect(r.0 != 0 && r.2.contains("No such file"))
        r = try sh(FS.writeScript, FS.writeArguments(d + "/no/dir/x", [.write, .create], nil), stdin: "")
        #expect(r.0 != 0 && r.1.isEmpty)
        #expect(SFTPError.fromCommand(stderr: r.2, fallback: "").description.contains("noSuchFile"))
    }

    @Test func renameAndRemoveScripts() throws {
        let d = try tempDir()
        FileManager.default.createFile(atPath: d + "/a", contents: Data("a".utf8))
        FileManager.default.createFile(atPath: d + "/b", contents: Data("b".utf8))
        try FileManager.default.createDirectory(atPath: d + "/dir", withIntermediateDirectories: false)
        var r = try sh(FS.renameScript, [d + "/a", d + "/b", "keep"])
        #expect(r.0 != 0 && r.2.contains("File exists"))
        r = try sh(FS.renameScript, [d + "/a", d + "/dir", "replace"])
        #expect(r.0 != 0 && r.2.contains("Is a directory"))
        r = try sh(FS.renameScript, [d + "/a", d + "/b", "replace"])
        #expect(r.0 == 0)
        #expect(try String(contentsOfFile: d + "/b", encoding: .utf8) == "a")
        r = try sh(FS.removeScript, [d + "/dir"])
        #expect(r.0 != 0 && r.2.contains("Is a directory"))
        r = try sh(FS.removeScript, [d + "/b"])
        #expect(r.0 == 0 && !FileManager.default.fileExists(atPath: d + "/b"))
        r = try sh(FS.realpathScript, [d + "/dir/../dir"])
        #expect(r.0 == 0 && r.1.hasSuffix("/dir\n"))
        r = try sh(FS.realpathScript, ["."])
        #expect(r.0 == 0 && r.1.hasPrefix("/"))
    }
}
