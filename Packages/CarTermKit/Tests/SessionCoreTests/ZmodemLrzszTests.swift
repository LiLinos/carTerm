import Foundation
import Testing
@testable import SessionCore

/// Our ZMODEM against lrzsz's rz and sz (technical-design.md §6.6), over pipes into a
/// throwaway container that has them: `CARTERM_LRZSZ=<container>` (e.g. debian:stable-slim
/// with `apt-get install lrzsz`). Skipped otherwise.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CARTERM_LRZSZ"] != nil))
struct ZmodemLrzszTests {
    let container = ProcessInfo.processInfo.environment["CARTERM_LRZSZ"] ?? ""

    final class Run: @unchecked Sendable {
        let process = Process()
        let input = Pipe(), output = Pipe()
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var notes: [TransferNote] = []
        var session: TerminalTransferSession?
        var after = Data()
    }

    func docker(_ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["docker"] + args
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return d
    }

    func start(_ command: String, _ make: (Run) -> TerminalTransferSession) throws -> Run {
        let r = Run()
        r.process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        r.process.arguments = ["docker", "exec", "-i", container, "sh", "-c", command]
        r.process.standardInput = r.input
        r.process.standardOutput = r.output
        r.process.standardError = FileHandle.nullDevice
        r.session = make(r)
        try r.process.run()
        let t = Thread { [r] in
            let fh = r.output.fileHandleForReading
            while true {
                let d = fh.availableData
                if d.isEmpty { break }
                let out = d.withUnsafeBytes { r.session!.received($0) }
                if out.ended { r.lock.withLock { r.after += out.show } }
            }
        }
        t.start()
        let ticks = Thread { [r] in
            while r.process.isRunning || r.lock.withLock({ !r.notes.contains { if case .finished = $0 { true } else { false } } }) {
                Thread.sleep(forTimeInterval: 0.5)
                _ = r.session?.tick()
            }
        }
        ticks.start()
        return r
    }

    func files(_ sizes: [Int]) throws -> [URL] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try sizes.enumerated().map { i, n in
            let u = dir.appendingPathComponent("up \(i).bin")
            var g = SystemRandomNumberGenerator()
            try Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }).write(to: u)
            return u
        }
    }

    @Test func rzReceivesWhatWeSend() throws {
        _ = try docker(["exec", container, "sh", "-c", "rm -rf /tmp/zr && mkdir -p /tmp/zr"])
        let sent = try files([0, 1, 1024, 70_000, 1_500_000])
        let r = try start("cd /tmp/zr && exec rz") { r in
            ZmodemUpload(send: { [r] d in r.input.fileHandleForWriting.write(d) }, note: { [r] n in
                r.lock.withLock { r.notes.append(n) }
                if n == .chooseFiles { (r.session as? ZmodemUpload)?.begin(sent) }
                if case .finished = n { r.done.signal() }
            })
        }
        #expect(r.done.wait(timeout: .now() + 60) == .success)
        r.process.waitUntilExit()
        #expect(r.lock.withLock { r.notes.last } == .finished(error: nil))
        #expect(r.process.terminationStatus == 0)
        for f in sent {
            let got = try docker(["exec", container, "cat", "/tmp/zr/" + f.lastPathComponent])
            #expect(got == (try Data(contentsOf: f)), "\(f.lastPathComponent)")
        }
        // A second time: rz keeps the files it has.
        let again = try start("cd /tmp/zr && exec rz") { r in
            ZmodemUpload(send: { [r] d in r.input.fileHandleForWriting.write(d) }, note: { [r] n in
                r.lock.withLock { r.notes.append(n) }
                if n == .chooseFiles { (r.session as? ZmodemUpload)?.begin([sent[2]]) }
                if case .finished = n { r.done.signal() }
            })
        }
        #expect(again.done.wait(timeout: .now() + 30) == .success)
        #expect(again.lock.withLock { again.notes.contains(.skipped) })
    }

    @Test func szWithoutItsFilesEndsAtOnce() throws {
        let into = FileManager.default.temporaryDirectory.appendingPathComponent("zd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        let began = Date()
        let r = try start("cd /tmp && exec sz no-such-file other-missing") { r in
            ZmodemDownload(send: { [r] d in r.input.fileHandleForWriting.write(d) }, place: { into.appendingPathComponent($0) }, note: { [r] n in
                r.lock.withLock { r.notes.append(n) }
                if case .finished = n { r.done.signal() }
            })
        }
        #expect(r.done.wait(timeout: .now() + 40) == .success)
        #expect(Date().timeIntervalSince(began) < 10, "\(r.lock.withLock { r.notes })")
        r.process.waitUntilExit()
    }

    /// On a terminal sz quits without a word after its ZRQINIT when it can open nothing; the
    /// shell's prompt follows.
    @Test func aSzThatQuitHandsTheTerminalBack() throws {
        let r = Run()
        r.session = ZmodemDownload(send: { _ in Issue.record("answered") }, place: { _ in nil }, note: { [r] n in r.lock.withLock { r.notes.append(n) } })
        let sz = Array("rz\r**\u{18}B00000000000000\r".utf8) + [0x8A, 0x11] + Array("sz: cannot open nofile\n$ ".utf8)
        let out = sz.withUnsafeBytes { r.session!.received($0) }
        #expect(!out.ended)
        // Not answered: the shell would have taken the ZRINIT as a command line.
        let end = r.session!.tick()
        #expect(end.ended)
        #expect(String(decoding: end.show, as: UTF8.self) == "\rsz: cannot open nofile\r\n$ ")
    }

    @Test func szSendsUsFiles() throws {
        _ = try docker(["exec", container, "sh", "-c",
                        "rm -rf /tmp/zs && mkdir -p /tmp/zs && cd /tmp/zs && head -c 0 /dev/urandom > empty && head -c 3000000 /dev/urandom > 'big one.bin' && printf 'hi\\n' > small.txt"])
        let into = FileManager.default.temporaryDirectory.appendingPathComponent("zd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        let r = try start("cd /tmp/zs && exec sz empty 'big one.bin' small.txt") { r in
            ZmodemDownload(send: { [r] d in r.input.fileHandleForWriting.write(d) }, place: { into.appendingPathComponent($0) }, note: { [r] n in
                r.lock.withLock { r.notes.append(n) }
                if case .finished = n { r.done.signal() }
            })
        }
        // The takeover starts at sz's first header.
        #expect(r.done.wait(timeout: .now() + 60) == .success)
        r.process.waitUntilExit()
        #expect(r.lock.withLock { r.notes.last } == .finished(error: nil))
        #expect(r.process.terminationStatus == 0)
        for name in ["empty", "big one.bin", "small.txt"] {
            let theirs = try docker(["exec", container, "cat", "/tmp/zs/" + name])
            #expect((try? Data(contentsOf: into.appendingPathComponent(name))) == theirs, "\(name)")
        }
    }
}
