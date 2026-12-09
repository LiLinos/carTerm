import Foundation
import Testing
@testable import SessionCore

/// Files through the terminal without anything installed (technical-design.md §6.6).
@Suite struct TerminalTransferTests {
    func run(_ path: String, _ args: [String], input: Data) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let i = Pipe(), o = Pipe()
        p.standardInput = i
        p.standardOutput = o
        try p.run()
        i.fileHandleForWriting.write(input)
        try i.fileHandleForWriting.close()
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return d
    }

    @Test func cksumIsPosixs() throws {
        for n in [0, 1, 255, 256, 70_000] {
            let d = Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
            var s = TerminalTransfer.Cksum()
            s.update(d.prefix(n / 2))
            s.update(d.dropFirst(n / 2))
            let theirs = String(decoding: try run("/usr/bin/cksum", [], input: d), as: UTF8.self)
                .split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ")
            #expect(s.value == theirs, "\(n)")
        }
    }

    @Test func base64AndHexDecodeInPieces() {
        let d = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 * 7) })
        for extra in [0, 1, 2] {
            let src = d.prefix(997 + extra)
            let text = Data(src.base64EncodedString(options: .lineLength76Characters).replacingOccurrences(of: "\n", with: "\r\n").utf8)
            var dec = TerminalTransfer.Base64Decoder()
            var out: [UInt8] = []
            var i = 0
            while i < text.count {
                let end = min(text.count, i + 37)
                out += dec.feed(text[i..<end])
                i = end
            }
            #expect(Data(out) == src)
        }
        var hex = TerminalTransfer.HexDecoder()
        #expect(hex.feed(Data(" 48 65 6c\n 6c".utf8)) + hex.feed(Data("6f 0a\r\n".utf8)) == Array("Hello\n".utf8))
    }

    @Test func markersAreFoundAcrossChunks() {
        var m = TerminalTransfer.Markers(nonce: "abc")
        let stream = Array("echo\r\n\u{1B}]5379;carterm;abc;start;b64;5;1 5\u{07}QUJD\r\n\u{1B}]5379;carterm;zzz;end\u{07}\u{1B}[1m\u{1B}]5379;carterm;abc;end\u{07}$ ".utf8)
        var pieces: [TerminalTransfer.Markers.Piece] = []
        for cut in stride(from: 0, to: stream.count, by: 5) {
            stream[cut..<min(stream.count, cut + 5)].withUnsafeBytes { pieces += m.scan($0) }
        }
        var text = Data()
        var marks: [String] = []
        for p in pieces {
            switch p {
            case .text(let d): text += d
            case .marker(let s): marks.append(s); text += Data("|".utf8)
            }
        }
        #expect(marks == ["start;b64;5;1 5", "end"])
        // A marker with another nonce is just text.
        #expect(String(decoding: text, as: UTF8.self) == "echo\r\n|QUJD\r\n\u{1B}]5379;carterm;zzz;end\u{07}\u{1B}[1m|$ ")
    }

    @Test func aMissingRzOrSzIsRecognised() {
        func find(_ s: String) -> Zmodem.Direction? {
            Array(s.utf8).withUnsafeBytes { TerminalTransfer.missingCommand(in: $0) }
        }
        #expect(find("$ rz\r\nbash: rz: command not found\r\n$ ") == .upload)
        #expect(find("zsh: command not found: sz\r\n") == .download)
        #expect(find("sh: 1: rz: not found\r\n") == .upload)
        #expect(find("-sh: sz: not found\r\n") == .download)
        #expect(find("fish: Unknown command: rz\r\nrz\r\n^^\r\n") == .upload)
        #expect(find("fish: Unknown command: \u{1B}[31msz\u{1B}[0m\r\n") == .download)
        #expect(find("rz: Command not found.\r\n") == .upload)
        // Not the shell's complaint about rz or sz.
        #expect(find("bash: rzx: command not found\r\n") == nil)
        #expect(find("error: rz.conf not found\r\n") == nil)
        #expect(find("no rz here, nothing not found") == nil)
        #expect(find("plain output") == nil)
    }

    @Test func onlyModeSwitchesSurviveTheHiddenEcho() {
        let echo = Data("\u{1B}[?2004l\r\r\n\u{1B}[1m/bin/sh -c\u{1B}[0m\u{1B}[?1l\u{1B}>x".utf8)
        #expect(TerminalTransfer.modes(in: echo) == Data("\u{1B}[?2004l\u{1B}[?1l\u{1B}>".utf8))
    }

    @Test func blocksCarryTheirLineCount() {
        let b = String(decoding: TerminalTransfer.block(Data("ABC".utf8), octal: true), as: UTF8.self)
        #expect(b == "#1\n#\\101\\102\\103\n")
        let d = Data(repeating: 0xFF, count: 200)
        let lines = String(decoding: TerminalTransfer.block(d, octal: false), as: UTF8.self).split(separator: "\n")
        #expect(lines.first == "#\(lines.count - 1)")
        #expect(lines.dropFirst().allSatisfy { $0.hasPrefix("#") && $0.count <= 77 })
    }

    @Test func theScriptsParseInPosixShells() throws {
        for lines in [TerminalTransfer.downloadScript, TerminalTransfer.uploadScript] {
            #expect(lines.allSatisfy { $0.utf8.count < 900 && !$0.contains("\n") }, "under a canonical terminal's line limit")
            let typed = String(decoding: TerminalTransfer.typed(lines: lines.count, ["a b", "n"]), as: UTF8.self)
            #expect(typed.utf8.count < 200 && !typed.contains("!"), "short; no history expansion for csh")
            let script = lines.joined(separator: "\n")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-n", "-c", script]
            let e = Pipe()
            p.standardError = e
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0, "\(String(decoding: e.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))")
        }
    }
}

/// Through a real terminal: `CARTERM_TTY` is a command that gives a shell on a pty with its
/// input and output on pipes (`/usr/bin/script -q /dev/null /bin/sh`, or `ssh -tt …`).
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CARTERM_TTY"] != nil))
struct TerminalTransferE2ETests {
    let command = (ProcessInfo.processInfo.environment["CARTERM_TTY"] ?? "").split(separator: " ").map(String.init)

    final class Tty: @unchecked Sendable {
        let p = Process()
        let i = Pipe(), o = Pipe()
        let lock = NSLock()
        var session: TerminalTransferSession?
        var shown = Data()
        var notes: [TransferNote] = []
        let done = DispatchSemaphore(value: 0)
        var finished: Bool { lock.withLock { notes.contains { if case .finished = $0 { true } else { false } } } }

        func type(_ d: Data) { i.fileHandleForWriting.write(d) }
        func note(_ n: TransferNote) {
            lock.withLock { notes.append(n) }
            if case .finished = n { done.signal() }
        }
    }

    func open() throws -> Tty {
        let t = Tty()
        t.p.executableURL = URL(fileURLWithPath: command[0])
        t.p.arguments = Array(command.dropFirst())
        t.p.standardInput = t.i
        t.p.standardOutput = t.o
        t.p.standardError = t.o
        try t.p.run()
        Thread { [t] in
            let fh = t.o.fileHandleForReading
            while true {
                let d = fh.availableData
                if d.isEmpty { break }
                let s = t.lock.withLock { t.session }
                if let s {
                    let out = d.withUnsafeBytes { s.received($0) }
                    t.lock.withLock {
                        t.shown += out.show
                        if out.ended { t.session = nil }
                    }
                } else {
                    t.lock.withLock { t.shown += d }
                }
            }
        }.start()
        Thread { [t] in
            while t.p.isRunning {
                Thread.sleep(forTimeInterval: 0.5)
                let s = t.lock.withLock { t.session }
                if let s, s.tick().ended { t.lock.withLock { t.session = nil } }
            }
        }.start()
        Thread.sleep(forTimeInterval: 1.5)
        t.type(Data("cd /tmp\r".utf8))
        Thread.sleep(forTimeInterval: 0.5)
        return t
    }

    func randomFile(_ n: Int) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("tt-\(UUID().uuidString.prefix(8)).bin")
        var g = SystemRandomNumberGenerator()
        try Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }).write(to: u)
        return u
    }

    @Test func upThenDownAgain() throws {
        let t = try open()
        defer { t.type(Data("exit\r".utf8)); t.p.terminate() }
        let src = try randomFile(200_000)
        let up = ShellUpload(file: src, overwrite: false, send: { [t] in t.type($0) }, note: { [t] in t.note($0) })
        t.lock.withLock { t.session = up; t.shown = Data() }
        t.type(up.command)
        #expect(t.done.wait(timeout: .now() + 60) == .success)
        #expect(t.lock.withLock { t.notes.last } == .finished(error: nil), "\(t.lock.withLock { t.notes })")

        // Again without overwriting: the name is taken.
        let again = ShellUpload(file: src, overwrite: false, send: { [t] in t.type($0) }, note: { [t] in t.note($0) })
        t.lock.withLock { t.session = again; t.notes = [] }
        t.type(again.command)
        #expect(t.done.wait(timeout: .now() + 20) == .success)
        #expect(t.lock.withLock { t.notes.contains(.exists) }, "\(t.lock.withLock { t.notes }) \(String(decoding: t.lock.withLock { t.shown }.suffix(600), as: UTF8.self).debugDescription)")

        let into = FileManager.default.temporaryDirectory.appendingPathComponent("tt-in-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        let down = ShellDownload(path: src.lastPathComponent, send: { [t] in t.type($0) },
                                 place: { into.appendingPathComponent($0) }, note: { [t] in t.note($0) })
        t.lock.withLock { t.session = down; t.notes = [] }
        t.type(down.command)
        #expect(t.done.wait(timeout: .now() + 60) == .success)
        #expect(t.lock.withLock { t.notes.last } == .finished(error: nil), "\(t.lock.withLock { t.notes })")
        #expect(try Data(contentsOf: into.appendingPathComponent(src.lastPathComponent)) == (try Data(contentsOf: src)))
        t.type(Data("rm -f \(src.lastPathComponent)\r".utf8))
        Thread.sleep(forTimeInterval: 0.5)
        // Nothing of the scripts or the data showed.
        let shown = String(decoding: t.lock.withLock { t.shown }, as: UTF8.self)
        #expect(!shown.contains("/bin/sh -c") && !shown.contains("5379"), "\(shown.suffix(400))")
    }
}
