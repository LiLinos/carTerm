import Foundation

/// What a program on a server showed before this terminal (technical-design.md §23.7). In the
/// output of ssh, `carterm-service shell` puts a mark first: the terminal is a new one, the one
/// it was asked for is gone, or how many bytes follow with all that it showed, packed. A machine
/// without ssh puts others in between: what is in front there now (§23.13). Reader thread.
struct ServerPast {
    enum Piece: Equatable {
        /// For the terminal, as it came.
        case output(Range<Int>)
        case new, missing
        case past(Data)
        /// As `DirectoryProbe.parse` reads it.
        case front(String)
    }

    static let mark = Data("\u{1B}]6973;carterm-".utf8)
    /// More is not a picture.
    private static let most = 64 << 20
    /// Folders have long names.
    private static let longest = 8192

    /// The beginning of a mark at the end of a chunk; and a picture, until all of it is there.
    private var cut = Data()
    private var picture: (data: Data, left: Int)?

    /// The chunk in pieces, in order. `held` from the chunk before belongs in front of it.
    mutating func take(_ bytes: UnsafeRawBufferPointer) -> (chunk: Data?, pieces: [Piece]) {
        if picture == nil, cut.isEmpty, !Self.mayHold(bytes) { return (nil, [.output(0..<bytes.count)]) }
        let all = cut + Data(bytes)
        cut = Data()
        var pieces: [Piece] = [], at = 0
        while at < all.count {
            if var p = picture {
                let n = min(p.left, all.count - at)
                p.data.append(all[at..<(at + n)])
                p.left -= n
                at += n
                picture = p.left > 0 ? p : nil
                if p.left == 0 { pieces.append(.past(p.data)) }
                continue
            }
            guard let start = all.range(of: Self.mark, in: at..<all.count) else {
                // Perhaps its beginning: the rest comes with the next chunk.
                let from = max(at, all.count - Self.mark.count + 1)
                let begin = (from..<all.count).first { all[$0] == 0x1B && Self.mark.starts(with: all[$0...]) } ?? all.count
                if begin > at { pieces.append(.output(at..<begin)) }
                cut = Data(all[begin...])
                break
            }
            if start.lowerBound > at { pieces.append(.output(at..<start.lowerBound)) }
            guard let end = all[start.upperBound...].firstIndex(of: 0x07) else {
                if all.count - start.lowerBound < Self.longest { cut = Data(all[start.lowerBound...]) } else { pieces.append(.output(start.lowerBound..<all.count)) }
                break
            }
            at = end + 1
            let said = String(decoding: all[start.upperBound..<end], as: UTF8.self).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            switch (said[0], said.count > 1 ? said[1] : "") {
            case ("again", "new"): pieces.append(.new)
            case ("again", "none"): pieces.append(.missing)
            case ("again", let n): if let n = Int(n), (1...Self.most).contains(n) { picture = (Data(capacity: n), n) }
            case ("front", let f): pieces.append(.front(String(f)))
            // For somebody else (`TerminalMark`).
            default: pieces.append(.output(start.lowerBound..<at))
            }
        }
        return (all, pieces)
    }

    private static func mayHold(_ b: UnsafeRawBufferPointer) -> Bool {
        guard let base = b.baseAddress else { return false }
        if mark.withUnsafeBytes({ memmem(base, b.count, $0.baseAddress!, $0.count) }) != nil { return true }
        return b.suffix(mark.count - 1).contains(0x1B)
    }

    /// The picture that was packed.
    static func unpacked(_ d: Data) -> Data? { try? (d as NSData).decompressed(using: .zlib) as Data }
}
