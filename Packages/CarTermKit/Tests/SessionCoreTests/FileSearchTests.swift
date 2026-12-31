import Foundation
import Testing
@testable import SessionCore

@Suite struct FileSearchTests {
    @Test func patterns() {
        #expect(FileSearch.pattern("readme") == "*readme*")
        #expect(FileSearch.pattern(" *.md ") == "*.md")
        #expect(FileSearch.pattern("a?c") == "a?c")
    }

    @Test func copyNames() {
        #expect(FileSearch.copyName("a.txt", isDirectory: false, taken: []) == "a 副本.txt")
        #expect(FileSearch.copyName("a.txt", isDirectory: false, taken: ["a 副本.txt"]) == "a 副本 2.txt")
        #expect(FileSearch.copyName("src", isDirectory: true, taken: ["src 副本"]) == "src 副本 2")
        #expect(FileSearch.copyName("v1.2", isDirectory: true, taken: []) == "v1.2 副本")
        #expect(FileSearch.copyName(".bashrc", isDirectory: false, taken: []) == ".bashrc 副本")
    }

    func run(_ script: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh"] + args
        let out = Pipe()
        p.standardOutput = out
        try p.run(); p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @Test func searchesWithThisMacsFind() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("carterm-find-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: root) }
        for d in ["/a/b", "/.hidden", "/it's"] { try fm.createDirectory(atPath: root + d, withIntermediateDirectories: true) }
        for f in ["/a/b/Notes.MD", "/a/readme.md", "/.hidden/x.md", "/it's/y z.md", "/a/other.txt"] { fm.createFile(atPath: root + f, contents: Data()) }
        #expect(FileSearch.parse("C:/Users/me/a b\n/srv/c/d\nno path\n").paths == ["/C:/Users/me/a b", "/srv/c/d"])
        let shown = FileSearch.parse(try run(FileSearch.script, [root, FileSearch.pattern("*.md"), "0"])).paths
        #expect(Set(shown.map { String($0.dropFirst(root.count)) }) == ["/a/b/Notes.MD", "/a/readme.md", "/it's/y z.md"])
        let all = FileSearch.parse(try run(FileSearch.script, [root, FileSearch.pattern("md"), "1"])).paths
        // Hidden included: the four names containing "md", the hidden one among them.
        #expect(Set(all.map { String($0.dropFirst(root.count)) }) == ["/a/b/Notes.MD", "/a/readme.md", "/it's/y z.md", "/.hidden/x.md"])
    }

    @Test func copiesPairs() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("carterm-cp-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: root) }
        try fm.createDirectory(atPath: root + "/d/sub", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/d/sub/f", contents: Data("x".utf8))
        fm.createFile(atPath: root + "/g h", contents: Data("y".utf8))
        _ = try run(FileSearch.copyScript, [root + "/d", root + "/d 副本", root + "/g h", root + "/g h 副本"])
        #expect((try? String(contentsOfFile: root + "/d 副本/sub/f", encoding: .utf8)) == "x")
        #expect((try? String(contentsOfFile: root + "/g h 副本", encoding: .utf8)) == "y")
    }
}
