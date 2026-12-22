import Foundation
import Testing
@testable import SessionCore

/// ZMODEM in the terminal (technical-design.md §6.6).
@Suite struct ZmodemTests {
    @Test func crcsMatchTheStandardCheckValues() {
        let check = Array("123456789".utf8)
        #expect(Zmodem.crc16(check) == 0x31C3)
        #expect(~Zmodem.crc32Update(check) == 0xCBF4_3926)
    }

    @Test func hexHeadersAreLrzszs() {
        // What lrzsz's rz sends first (CANFC32 | CANOVIO | CANFDX).
        let h = Zmodem.hexHeader(Zmodem.Header(Zmodem.rinit, [0, 0, 0, 0x23]))
        #expect(Array(h.prefix(18)) == Array("**\u{18}B0100000023be50".utf8))
        #expect(Array(h.suffix(3)) == [0x0D, 0x8A, 0x11])
        // No XON after ZFIN.
        #expect(Zmodem.hexHeader(Zmodem.Header(Zmodem.fin)).last == 0x8A)
    }

    @Test func noControlCharacterLeavesUnescaped() {
        let all = (0...255).map { UInt8($0) }
        let out = Zmodem.subpacket(all, end: .g, crc32: true, Zmodem.Escaper())
        // ZDLE itself only ever comes with what it escapes.
        for (i, b) in out.enumerated() where b < 0x20 || b == 0x7F {
            #expect(b == Zmodem.dle, "raw \(b) at \(i)")
        }
        let reader = Zmodem.Reader()
        var got: [UInt8] = []
        // A data subpacket is read after a ZDATA header.
        var h = Zmodem.Header(Zmodem.data, position: 0)
        h.crc32 = true
        let wire = Zmodem.binaryHeader(h, Zmodem.Escaper()) + out
        wire.withUnsafeBytes { raw in
            _ = reader.feed(raw) { e in
                if case .data(let d, .g) = e { got = d }
                return true
            }
        }
        #expect(got == all)
    }

    @Test func startsAreFoundAndSzsPrefixHidden() {
        func find(_ s: [UInt8]) -> (Int, Zmodem.Direction)? {
            s.withUnsafeBytes { Zmodem.findStart($0).map { ($0.offset, $0.direction) } }
        }
        let rz = Array("rz waiting to receive.**\u{18}B0100000023be50\r\n".utf8)
        #expect(find(rz)?.0 == 22)
        #expect(find(rz)?.1 == .upload)
        let sz = Array("$ sz a.txt\r\nrz\r**\u{18}B00000000000000\r\n".utf8)
        #expect(find(sz)?.0 == 12)
        #expect(find(sz)?.1 == .download)
        #expect(find(Array("plain \u{18} text, **\u{18}B09 no".utf8)) == nil)
        #expect(find(Array("ls -l\r\n".utf8)) == nil)
    }

    /// lrzsz on a terminal: ZRQINIT, its complaint, then CANs and backspaces, then the prompt.
    @Test func aCancellingSzStillSaysWhy() {
        let d = ZmodemDownload(send: { _ in Issue.record("answered") }, place: { _ in nil }, note: { _ in })
        let sz = Array("rz\r**\u{18}B00000000000000\r".utf8) + [0x8A, 0x11] + Array("sz: cannot open nofile\n".utf8)
            + [UInt8](repeating: 0x18, count: 10) + [UInt8](repeating: 0x08, count: 10) + Array("\r\n$ ".utf8)
        let out = sz.withUnsafeBytes { d.received($0) }
        #expect(!out.ended)
        Thread.sleep(forTimeInterval: 0.5)
        let end = d.tick()
        #expect(end.ended)
        #expect(String(decoding: end.show, as: UTF8.self) == "\r\nsz: cannot open nofile\r\n\r\n$ ", "\(Array(end.show))")
    }

    @Test func whatIsLeftAfterGivingUpIsTheReadableEnd() {
        let garbage = Data([0x01, 0x92, 0x18, 0x41, 0xFF, 0x00, 0x33, 0x0A, 0x05])
        let d = garbage + Data("Can't open any requested files.\nroot@c:/tmp# ".utf8)
        #expect(String(decoding: ZmodemDownload.lastLine(d), as: UTF8.self) == "\r\nCan't open any requested files.\r\nroot@c:/tmp# ")
        #expect(ZmodemDownload.lastLine(garbage).isEmpty)
    }

    @Test func receivedNamesStayInTheFolder() {
        #expect(ZmodemDownload.safeName("../../etc/passwd") == "passwd")
        #expect(ZmodemDownload.safeName("/abs/x.tar.gz") == "x.tar.gz")
        #expect(ZmodemDownload.safeName("..") == "download")
        #expect(ZmodemDownload.safeName("a\u{1}b") == "ab")
    }

    /// Our sender and our receiver, over a wire that may spoil a byte.
    private final class Wire: @unchecked Sendable {
        let q1 = DispatchQueue(label: "to-receiver"), q2 = DispatchQueue(label: "to-sender")
        var spoilAt: [Int] = []
        var sent = 0
        var upload: ZmodemUpload!
        var download: ZmodemDownload!
        let done = DispatchSemaphore(value: 0)
        var notes: [TransferNote] = []
        let lock = NSLock()
        var shownAfter = Data()
    }

    private func roundTrip(sizes: [Int], spoil: [Int] = [], existing: Set<String> = []) throws -> (Wire, [URL], URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zm-\(UUID().uuidString)")
        let into = dir.appendingPathComponent("in")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        var files: [URL] = []
        for (i, n) in sizes.enumerated() {
            let u = dir.appendingPathComponent("f\(i).bin")
            var g = SystemRandomNumberGenerator()
            try Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }).write(to: u)
            files.append(u)
        }
        let chosen = files
        let w = Wire()
        w.spoilAt = spoil
        w.download = ZmodemDownload(send: { [w] d in
            w.q2.async { d.withUnsafeBytes { _ = w.upload.received($0) } }
        }, place: { name in
            existing.contains(name) ? nil : into.appendingPathComponent(name)
        }, note: { [w] n in
            w.lock.withLock { w.notes.append(n) }
        })
        w.upload = ZmodemUpload(send: { [w] d in
            var d = d
            w.lock.withLock {
                for at in w.spoilAt where at >= w.sent && at < w.sent + d.count {
                    d[d.startIndex + at - w.sent] ^= 0x01
                    w.spoilAt.removeAll { $0 == at }
                }
                w.sent += d.count
            }
            let wire = d
            w.q1.async {
                let out = wire.withUnsafeBytes { w.download.received($0) }
                if out.ended {
                    w.lock.withLock { w.shownAfter += out.show }
                }
            }
        }, note: { [w] n in
            if n == .chooseFiles { w.upload.begin(chosen) }
            if case .finished = n { w.done.signal() }
        })
        // sz's opening, as the receiver sees it after the watch.
        w.q1.async { Data("rz\r".utf8 + Zmodem.hexHeader(Zmodem.Header(Zmodem.rqinit))).withUnsafeBytes { _ = w.download.received($0) } }
        // The answer comes with a tick at least 0.3 s later. Ticks keep coming, as in the app:
        // on a busy machine the bytes above may reach the receiver late.
        let ticks = DispatchSource.makeTimerSource(queue: w.q1)
        ticks.schedule(deadline: .now() + 0.1, repeating: 0.1)
        ticks.setEventHandler { [w] in _ = w.download.tick() }
        ticks.resume()
        defer { ticks.cancel() }
        #expect(w.done.wait(timeout: .now() + 20) == .success)
        // Our sender's "OO" came before; what follows is the terminal's.
        w.q1.sync {}
        w.q1.async { Data("$ ".utf8).withUnsafeBytes { let out = w.download.received($0); w.lock.withLock { w.shownAfter += out.show } } }
        w.q1.sync {}
        return (w, files, into)
    }

    @Test func filesGoAcrossIntact() throws {
        let (w, files, into) = try roundTrip(sizes: [0, 1, 1024, 3000, 70_000, 200_001])
        for f in files {
            let got = try Data(contentsOf: into.appendingPathComponent(f.lastPathComponent))
            #expect(got == (try Data(contentsOf: f)), "\(f.lastPathComponent)")
        }
        #expect(w.lock.withLock { w.notes.contains(.finished(error: nil)) })
        #expect(String(decoding: w.shownAfter, as: UTF8.self) == "$ ", "\(Array(w.shownAfter))")
    }

    /// GCD's shared pool can be busy for seconds on a small machine (seen on a CI runner):
    /// a transfer must not wait for it.
    @Test func aBusySharedPoolDoesNotHoldATransferUp() throws {
        let gate = DispatchSemaphore(value: 0)
        let blocks = 200                                   // more than the pool has threads
        for _ in 0..<blocks { DispatchQueue.global().async { gate.wait() } }
        defer { for _ in 0..<blocks { gate.signal() } }
        let (w, files, into) = try roundTrip(sizes: [3000])
        #expect(w.lock.withLock { w.notes.last } == .finished(error: nil), "\(w.lock.withLock { w.notes })")
        #expect(try Data(contentsOf: into.appendingPathComponent("f0.bin")) == (try Data(contentsOf: files[0])))
    }

    @Test func aSpoiledByteIsSentAgain() throws {
        let (w, files, into) = try roundTrip(sizes: [300_000], spoil: [40_000, 41_000, 150_000, 290_000])
        #expect(w.spoilAt.isEmpty)
        #expect(w.lock.withLock { w.notes.last } == .finished(error: nil), "\(w.lock.withLock { w.notes })")
        let got = try Data(contentsOf: into.appendingPathComponent(files[0].lastPathComponent))
        #expect(got == (try Data(contentsOf: files[0])))
    }

    @Test func aFileTheReceiverDeclinesIsSkipped() throws {
        let (w, files, into) = try roundTrip(sizes: [5000, 6000], existing: ["f0.bin"])
        #expect(!FileManager.default.fileExists(atPath: into.appendingPathComponent("f0.bin").path))
        #expect(try Data(contentsOf: into.appendingPathComponent("f1.bin")) == (try Data(contentsOf: files[1])))
        #expect(w.lock.withLock { w.notes.contains(.skipped) })
    }
}
