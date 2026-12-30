import Foundation
import Testing
@testable import WebRemote

/// What tmux keeps of a pane (technical-design.md §21.13), asked of a real one of its own socket.
@Suite struct TmuxRowsTests {
    static let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first { FileManager.default.isExecutableFile(atPath: $0) }

    @Test(.enabled(if: tmux != nil)) func rowsOfARealPane() throws {
        let socket = "carterm-test", folder = FileManager.default.temporaryDirectory.appendingPathComponent("ct-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        @discardableResult func run(_ exe: String, _ args: [String]) throws -> (status: Int32, out: String) {
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "TERM": "xterm-256color", "LANG": "en_US.UTF-8", "TMUX_TMPDIR": folder.path]
            p.standardOutput = o
            p.standardError = FileHandle.nullDevice
            try p.run()
            let d = o.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: d, as: UTF8.self))
        }
        func tm(_ args: String...) throws -> String { try run(Self.tmux!, ["-L", socket, "-f", "/dev/null"] + args).out }
        defer { _ = try? tm("kill-server") }
        _ = try tm("set", "-g", "history-limit", "2000", ";", "new", "-d", "-s", "a", "-x", "40", "-y", "11", "/bin/sh")
        let pane = try tm("display-message", "-p", "-t", "a", "#{pane_id}").trimmingCharacters(in: .newlines)
        func ask(seen: Int? = nil, have: Int? = nil) throws -> (status: Int32, rows: TmuxRows?) {
            let r = try run("/bin/dash", ["-c", "tmux() { '\(Self.tmux!)' -L \(socket) \"$@\"; }\n" + PastPlace(seen: seen, have: have).put(in: TmuxRows.script) + "rows '\(pane)'"])
            return (r.status, TmuxRows(r.out))
        }
        func had() throws -> Int { Int(try tm("display-message", "-p", "-t", "a", "#{history_size}").trimmingCharacters(in: .newlines)) ?? -1 }
        func wait(_ most: Int = 100, _ until: () throws -> Bool) throws { for _ in 0..<most where try !until() { usleep(50_000) } }
        #expect(try ask().rows == .init("tmux \(pane) 0 1 1 1\n"))

        _ = try tm("send-keys", "-t", "a", "clear; i=0; while [ $i -lt 1500 ]; do i=$((i+1)); echo \"line $i 中\"; done; printf '\\033[31mred%050d\\033[0m\\n' 7", "Enter")
        try wait { try had() >= 1492 && tm("capture-pane", "-p", "-t", "a").contains("0007") }
        let h = try had(), last = try #require(try ask().rows)
        #expect(last.to == h && !last.end && last.fresh && last.under == 1)
        let lines = last.text.components(separatedBy: "\n")
        #expect(lines.count >= 999 && lines.allSatisfy { !$0.contains("_") })
        let newest = Int(lines.last { $0.hasPrefix("line ") }!.split(separator: " ")[1])!
        #expect(try #require(try ask(seen: h).rows) == .init("tmux \(pane) \(h) 1 0 0\n"))

        // Before those, with the oldest of them once more.
        let older = try #require(try ask(seen: h, have: 1000).rows), all = older.text.components(separatedBy: "\n")
        #expect(older.end && !older.fresh && all.last == lines.first)
        #expect(all.contains("line 1 中"))

        // What has come since, after the one that was the last.
        _ = try tm("send-keys", "-t", "a", "echo new-one; echo new-two; seq 1 20", "Enter")
        try wait { try had() >= h + 20 }
        let more = try #require(try ask(seen: h).rows)
        #expect(!more.fresh && more.to > h && more.text.components(separatedBy: "\n").first == lines.last && more.text.contains("new-one\nnew-two\n1\n2"))
        #expect(newest > 1400)

        // A program with a screen of its own, and a second pane: nothing.
        _ = try tm("send-keys", "-t", "a", "printf '\\033[?1049h'", "Enter")
        try wait { try ask().status == TmuxRows.noneStatus }
        #expect(try ask().status == TmuxRows.noneStatus)
        _ = try tm("send-keys", "-t", "a", "printf '\\033[?1049l'", "Enter")
        try wait { try ask().status == 0 }
        _ = try tm("split-window", "-d", "-t", "a", "/bin/sh")
        #expect(try ask().status == TmuxRows.noneStatus)
        _ = try tm("resize-pane", "-Z", "-t", "a")
        #expect(try ask().status == 0)
    }
}
