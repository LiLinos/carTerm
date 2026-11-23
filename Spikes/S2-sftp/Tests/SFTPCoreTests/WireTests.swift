import Foundation
import Testing
@testable import SFTPCore

@Suite struct WireTests {
    @Test func integersAreBigEndian() throws {
        var w = WireWriter()
        w.u8(0xAB); w.u32(0x0102_0304); w.u64(0x0102_0304_0506_0708)
        #expect(Array(w.data) == [0xAB, 1, 2, 3, 4, 1, 2, 3, 4, 5, 6, 7, 8])
        var r = WireReader(w.data)
        #expect(try r.u8() == 0xAB)
        #expect(try r.u32() == 0x0102_0304)
        #expect(try r.u64() == 0x0102_0304_0506_0708)
        #expect(r.isAtEnd)
    }

    @Test func stringsAreLengthPrefixedUTF8() throws {
        var w = WireWriter()
        w.string("中文 dir")
        #expect(Array(w.data.prefix(4)) == [0, 0, 0, 10])
        var r = WireReader(w.data)
        #expect(try r.string() == "中文 dir")
    }

    @Test func attrsRoundTrip() throws {
        var a = SFTPAttributes(size: 1 << 40, uid: 1000, gid: 1000, permissions: 0o100644, atime: 1, mtime: 2)
        a.extended = [("x@example.com", Data([1, 2, 3]))]
        var w = WireWriter()
        w.attrs(a)
        var r = WireReader(w.data)
        #expect(try r.attrs() == a)
    }

    @Test func emptyAttrsIsJustFlags() throws {
        var w = WireWriter()
        w.attrs(SFTPAttributes())
        #expect(Array(w.data) == [0, 0, 0, 0])
    }

    @Test func truncatedInputThrows() {
        var r = WireReader(Data([0, 0, 0, 9, 65]))
        #expect(throws: WireError.truncated) { try r.string() }
    }

    @Test func framerReassemblesSplitPackets() throws {
        // Two packets: STATUS(id=7) and DATA(id=8, "hi"), fed one byte at a time.
        var stream = Data()
        for (type, body) in [(UInt8(101), Data([0, 0, 0, 7, 0, 0, 0, 0])), (UInt8(103), Data([0, 0, 0, 8, 0, 0, 0, 2, 104, 105]))] {
            var w = WireWriter()
            w.u32(UInt32(body.count + 1)); w.u8(type)
            stream.append(w.data); stream.append(body)
        }
        var framer = PacketFramer()
        var got: [(UInt8, Data)] = []
        for b in stream { got += try framer.feed(Data([b])) }
        #expect(got.count == 2)
        #expect(got[0].0 == 101 && got[1].0 == 103)
        #expect(got[1].1 == Data([0, 0, 0, 8, 0, 0, 0, 2, 104, 105]))
    }

    @Test func framerHandlesManyPacketsInOneChunk() throws {
        var stream = Data()
        for i in 0..<100 {
            var w = WireWriter()
            w.u32(5); w.u8(101); w.u32(UInt32(i))
            stream.append(w.data)
        }
        var framer = PacketFramer()
        let got = try framer.feed(stream)
        #expect(got.count == 100)
    }

    @Test func framerRejectsHugeLength() {
        var framer = PacketFramer()
        #expect(throws: WireError.packetTooLarge(0x7FFF_FFFF)) {
            _ = try framer.feed(Data([0x7F, 0xFF, 0xFF, 0xFF, 1]))
        }
    }

    @Test func sshCommandLineMatchesDesign() {
        let t = ProcessTransport.ssh(host: "debian_NAS", controlPath: "/x/%C")
        #expect(t.process.executableURL?.path == "/usr/bin/ssh")
        #expect(t.process.arguments == [
            "-o", "ControlMaster=no", "-o", "ControlPath=/x/%C",
            "-o", "BatchMode=yes", "-o", "ForwardX11=no", "-o", "ForwardAgent=no",
            "-o", "ClearAllForwardings=yes", "-o", "ProxyCommand=/usr/bin/false",
            "-s", "--", "debian_NAS", "sftp",
        ])
    }
}
