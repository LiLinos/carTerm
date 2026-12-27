import Foundation
import Testing
@testable import TerminalEngine

/// What a phone gets of the pictures in a terminal (technical-design.md §21.10).
struct TerminalPicturesTests {
    private func store() -> TerminalPictures { let s = TerminalPictures(room: 1000); s.isOn = true; return s }

    /// The beginning of one is all that is looked at.
    private func png(_ width: Int, _ height: Int, _ rest: Int = 200) -> Data {
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]) + Data("IHDR".utf8)
        for n in [width, height] { d += withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
        return d + Data((0..<rest).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    }
    /// As Claude Code sends one.
    private func sent(_ d: Data, id: Int, chunk: Int = 100, keys: String = "U=1,q=2,f=100,c=44,r=7,p=1") -> String {
        let t = d.base64EncodedString()
        let parts = stride(from: 0, to: t.count, by: chunk).map { t.dropFirst($0).prefix(chunk) }
        return parts.enumerated().map { i, p in
            let more = i + 1 < parts.count ? 1 : 0
            return i == 0 ? "\u{1B}_Ga=T,\(keys),i=\(id),m=\(more);\(p)\u{1B}\\" : "\u{1B}_Gm=\(more),q=2;\(p)\u{1B}\\"
        }.joined()
    }
    private func run(_ f: inout PictureFilter, _ s: String, pieces n: Int = .max) -> String {
        let all = Data(s.utf8)
        var out = Data(), i = 0
        while i < all.count {
            let p = all[i..<min(all.count, i + min(n, all.count))]
            out += p.withUnsafeBytes { f.take($0) } ?? Data(p)
            i += p.count
        }
        return String(decoding: out, as: UTF8.self)
    }

    @Test func isReplacedByANote() {
        let s = store(), d = png(704, 227), name = TerminalPictures(room: 0).add(d)
        let text = "before\u{1B}[1mbold\u{1B}[0m" + sent(d, id: 8_685_563) + "\u{1B}[38;2;132;135;251m\u{10EEEE}\u{305}\u{305}\u{1B}]0;title\u{7}after \u{1B}Pq\u{1B}\\ 中文"
        let want = text.replacing(sent(d, id: 8_685_563), with: "\u{1B}]7599;8685563;\(name);44;7;704;227\u{1B}\\")
        // However the output is cut.
        for n in [.max, 1, 2, 3, 7, 64, 101] {
            var f = PictureFilter(store: s)
            #expect(run(&f, text, pieces: n) == want, "\(n)")
            #expect(String(decoding: f.allNotes, as: UTF8.self) == "\u{1B}]7599;8685563;\(name);44;7;704;227\u{1B}\\")
        }
        #expect(s.data(name) == d)
    }

    @Test func outputWithoutPicturesIsLeftAlone() {
        var f = PictureFilter(store: store())
        #expect(Data("\u{1B}[2J\u{1B}]7;file:///tmp\u{7}text".utf8).withUnsafeBytes { f.take($0) } == nil)
        #expect(f.allNotes.isEmpty)
    }

    @Test func sentFirstAndPlacedLater() {
        let s = store()
        var f = PictureFilter(store: s)
        let d = png(10, 20)
        #expect(run(&f, sent(d, id: 5, keys: "f=100").replacing("a=T", with: "a=t")) == "")
        #expect(f.allNotes.isEmpty)
        #expect(run(&f, "\u{1B}_Ga=p,U=1,q=2,i=5,c=3,r=2\u{1B}\\") == "\u{1B}]7599;5;\(s.add(d));3;2;10;20\u{1B}\\")
        // Another size of it, then gone.
        #expect(run(&f, "\u{1B}_Ga=p,U=1,q=2,i=5,c=6,r=4\u{1B}\\").contains(";6;4;10;20"))
        #expect(run(&f, "\u{1B}_Ga=d,d=I,i=5,q=2\u{1B}\\x") == "x")
        #expect(f.allNotes.isEmpty)
        #expect(run(&f, "\u{1B}_Ga=p,U=1,i=5,c=3,r=2\u{1B}\\") == "")
    }

    @Test func whatThePhoneCannotShowIsLeftOut() {
        var f = PictureFilter(store: store())
        let d = png(10, 20)
        #expect(run(&f, "a\u{1B}_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\u{1B}\\b") == "ab")
        #expect(run(&f, sent(d, id: 1, keys: "q=2,f=100,c=4,r=2")) == "")                      // at the cursor
        #expect(run(&f, "\u{1B}_Ga=T,U=1,f=32,s=1,v=1,i=2,c=1,r=1;AAAAAA==\u{1B}\\") == "")     // no PNG
        #expect(run(&f, "\u{1B}_Ga=T,U=1,f=100,t=f,i=3,c=1,r=1;L2V0Yy9wYXNzd2Q=\u{1B}\\") == "") // a file's name
        #expect(run(&f, "\u{1B}_Ga=T,U=1,f=100,i=4,c=1,r=1;bm90IGEgcGljdHVyZQ==\u{1B}\\") == "")
        #expect(f.allNotes.isEmpty)
        // Never ended by its own end.
        #expect(run(&f, "\u{1B}_Ga=T,U=1,f=100,i=4;AAAA\u{1B}[1mbold") == "\u{1B}[1mbold")
    }

    @Test func keepsWhatWasUsedLast() {
        let s = store(), a = s.add(png(1, 1, 400)), b = s.add(png(2, 2, 400))
        #expect(s.add(png(1, 1, 400)) == a)
        let c = s.add(png(3, 3, 400))
        #expect(s.data(a) != nil && s.data(b) == nil && s.data(c) != nil)
        s.isOn = false
        #expect(s.data(a) == nil && s.data(s.add(png(1, 1))) == nil)
    }
}
