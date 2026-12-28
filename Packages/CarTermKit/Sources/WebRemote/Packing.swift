import Foundation
import zlib

/// The WebSocket's own compression (RFC 7692 permessage-deflate; technical-design.md §22.7):
/// browsers undo it before the page sees a message. What a terminal prints repeats itself, so
/// each message is packed with those before it in mind.
final class Packer {
    /// Below this there is nothing to gain.
    static let least = 32
    private let z: UnsafeMutablePointer<z_stream>

    init?() {
        z = .allocate(capacity: 1)
        z.initialize(to: z_stream())
        guard deflateInit2_(z, 6, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            z.deallocate()
            return nil
        }
    }
    deinit { deflateEnd(z); z.deallocate() }

    /// In the order they are sent: the browser unpacks each with those before it.
    func pack(_ d: Data) -> Data {
        var d = d
        return d.withUnsafeMutableBytes { Zlib.run(z, $0, limit: .max) { deflate($0, Z_SYNC_FLUSH) } }?.dropLast(4) ?? Data()
    }

    // MARK: What a browser sends

    /// Whether one of the browser's offers is taken. Its own messages then come packed as well,
    /// each by itself (`answer`): nothing is kept between them.
    static func agrees(to offers: String?) -> Bool {
        (offers ?? "").split(separator: ",").contains { offer in
            let p = offer.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            return p.first == "permessage-deflate" && p.dropFirst().allSatisfy { $0 == "client_no_context_takeover" || $0.hasPrefix("client_max_window_bits") }
        }
    }
    static let answer = "permessage-deflate; client_no_context_takeover"

    /// nil: not packed so, or longer than `limit` once unpacked.
    static func unpack(_ d: Data, limit: Int) -> Data? {
        let z = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        z.initialize(to: z_stream())
        defer { inflateEnd(z); z.deallocate() }
        guard inflateInit2_(z, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        var d = d + Data([0, 0, 0xFF, 0xFF])
        return d.withUnsafeMutableBytes { Zlib.run(z, $0, limit: limit) { inflate($0, Z_SYNC_FLUSH) } }
    }
}

private enum Zlib {
    /// Everything `step` makes of `input`.
    static func run(_ z: UnsafeMutablePointer<z_stream>, _ input: UnsafeMutableRawBufferPointer, limit: Int, _ step: (UnsafeMutablePointer<z_stream>) -> Int32) -> Data? {
        var out = Data(), piece = [UInt8](repeating: 0, count: 16 << 10)
        z.pointee.next_in = input.bindMemory(to: UInt8.self).baseAddress
        z.pointee.avail_in = uInt(input.count)
        while true {
            let (status, n) = piece.withUnsafeMutableBufferPointer { p -> (Int32, Int) in
                z.pointee.next_out = p.baseAddress
                z.pointee.avail_out = uInt(p.count)
                let s = step(z)
                return (s, p.count - Int(z.pointee.avail_out))
            }
            // Z_BUF_ERROR: nothing was left to do, the last piece having been exactly full.
            guard [Z_OK, Z_STREAM_END, Z_BUF_ERROR].contains(status), out.count + n <= limit else { return nil }
            out.append(contentsOf: piece[..<n])
            if n < piece.count || status != Z_OK { return z.pointee.avail_in == 0 ? out : nil }
        }
    }
}
