import Foundation
import Testing
@testable import SessionCore

@Suite struct RsyncTests {
    @Test func commandLines() {
        #expect(Rsync.arguments(.upload, local: "/Users/me/a dir", remote: "/srv/x/a dir", isDirectory: true, rsh: "/t/rsh")
            == ["-rlpt", "--partial-dir=.carterm-partial", "--timeout=60", "--progress", "-e", "/t/rsh",
                "/Users/me/a dir/", "carterm:/srv/x/a dir/"])
        let file = Rsync.arguments(.download, local: "/Users/me/Downloads/f 2.txt", remote: "/srv/f.txt", isDirectory: false, rsh: "/t/rsh")
        #expect(file.first == "-Lpt")
        #expect(file.suffix(2) == ["carterm:/srv/f.txt", "/Users/me/Downloads/f 2.txt"])
    }

    /// The wrapper drops rsync's host and hands every other word, quoted, to "ssh" — here
    /// `sh -c`, so the words run as a command and come back one per line.
    @Test func theRemoteShellKeepsWordsWhole() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rsh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("rsh")
        try Rsync.shellScript(ssh: ["/bin/sh", "-c"]).write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o700)
        let words = ["printf", "%s\\n", "a b", "it's", "$HOME", "*", "中文 名"]
        let p = Process()
        p.executableURL = script
        p.arguments = ["carterm"] + words
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        #expect(lines == ["a b", "it's", "$HOME", "*", "中文 名"])
    }

    @Test func progressFromOpenrsyncAndGNURsync() {
        var p = Rsync.ProgressParser()
        // openrsync (macOS): \r progress updates, plain numbers.
        let open = "./\nbig file.bin\n     1048576  34%    1.00MB/s   00:00:02\r     3000000 100%  219.76MB/s   00:00:00 (xfer#1, to-check=1/4)\na dir/\n"
        #expect(p.feed(Data(open.utf8)) == [.item("./"), .item("big file.bin"), .bytes(1_048_576), .bytes(3_000_000), .item("a dir/")])
        // GNU rsync 3.x: thousands separators, to-chk; a line split across two reads.
        var g = Rsync.ProgressParser()
        #expect(g.feed(Data("data.tar\n  1,234,5".utf8)) == [.item("data.tar")])
        #expect(g.feed(Data("67  12%  1.18MB/s    0:00:08\r 10,000,000 100%  9.54MB/s    0:00:01 (xfr#1, to-chk=0/1)\n".utf8))
            == [.bytes(1_234_567), .bytes(10_000_000)])
        // A file whose name looks a little like a number line is still a name.
        var n = Rsync.ProgressParser()
        #expect(n.feed(Data("12 apples.txt\n".utf8)) == [.item("12 apples.txt")])
    }

    @Test func whatAnExitMeans() {
        #expect(Rsync.outcome(status: 0, stderr: "", cancelled: false, sawData: true) == .done)
        #expect(Rsync.outcome(status: 20, stderr: "", cancelled: true, sawData: true) == .cancelled)
        #expect(Rsync.outcome(status: 127, stderr: "sh: rsync: command not found", cancelled: false, sawData: false)
            == .unusable("sh: rsync: command not found"))
        #expect(Rsync.outcome(status: 12, stderr: "protocol version mismatch", cancelled: false, sawData: false)
            == .unusable("protocol version mismatch"))
        #expect(Rsync.outcome(status: 12, stderr: "connection unexpectedly closed", cancelled: false, sawData: true)
            == .interrupted("connection unexpectedly closed"))
        #expect(Rsync.outcome(status: 255, stderr: "", cancelled: false, sawData: true) == .interrupted("rsync exit 255"))
        #expect(Rsync.outcome(status: 23, stderr: "a\nb\nc\nrsync: open \"/srv/x\": Permission denied", cancelled: false, sawData: true)
            == .failed("b\nc\nrsync: open \"/srv/x\": Permission denied"))
    }
}
