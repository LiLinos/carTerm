import Foundation
import Testing
@testable import TerminalEngine

@Suite struct ServerPastTests {
    /// Whatever the chunks are, the same comes out.
    @Test func piecesInAnyChunks() throws {
        let past = Data("one\r\ntwo\r\n".utf8), packed = try (past as NSData).compressed(using: .zlib) as Data
        let marks: [(String, ServerPast.Piece?)] = [("again=none", .missing), ("again=new", .new), ("again=\(packed.count)", nil), ("front=/C:/a b=c\tvim\t7\tvim\u{1F}x", .front("/C:/a b=c\tvim\t7\tvim\u{1F}x"))]
        for (word, expected) in marks {
            var all = Data("banner \u{1B}[1mbold\u{1B}[0m\r\n".utf8) + ServerPast.mark + Data("\(word)\u{07}".utf8)
            if expected == nil { all += packed }
            all += Data("$ \u{1B}]0;title\u{07}".utf8)
            for size in [1, 2, 7, 19, 33, all.count] {
                var s = ServerPast(), text = Data(), found: [ServerPast.Piece] = []
                for from in stride(from: 0, to: all.count, by: size) {
                    let chunk = Data(all[from..<min(from + size, all.count)])
                    let (joined, pieces) = chunk.withUnsafeBytes { s.take($0) }
                    for p in pieces {
                        if case .output(let r) = p { text += (joined ?? chunk)[r] } else { found.append(p) }
                    }
                }
                #expect(String(decoding: text, as: UTF8.self) == "banner \u{1B}[1mbold\u{1B}[0m\r\n$ \u{1B}]0;title\u{07}", "\(word) in \(size)")
                #expect(found == [expected ?? .past(packed)], "\(word) in \(size)")
            }
        }
        #expect(ServerPast.unpacked(packed) == past)
    }

    @Test func otherSequencesPassAndNonsenseGoes() {
        var s = ServerPast(), text = Data()
        let all = Data("\u{1B}]6973;carterm-tty=ttys001\u{07}\u{1B}]6973;carterm-again=99999999999999\u{07}x".utf8)
        let (joined, pieces) = all.withUnsafeBytes { s.take($0) }
        for case .output(let r) in pieces { text += (joined ?? all)[r] }
        #expect(String(decoding: text, as: UTF8.self) == "\u{1B}]6973;carterm-tty=ttys001\u{07}x")
    }
}
