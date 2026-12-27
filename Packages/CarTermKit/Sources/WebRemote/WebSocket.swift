import CryptoKit
import Foundation

/// RFC 6455, the server's side, without extensions.
enum WebSocket {
    enum Failure: Error { case malformed, tooLarge }
    enum Message: Equatable { case text(String), binary(Data), ping(Data), pong(Data), close }

    /// `Sec-WebSocket-Accept` for the browser's key. The protocol asks for SHA-1; nothing is
    /// protected by it.
    static func accept(_ key: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    }

    static func frame(_ opcode: UInt8, _ payload: Data) -> Data {
        var d = Data(capacity: payload.count + 10)
        d.append(0x80 | opcode)
        switch payload.count {
        case ..<126: d.append(UInt8(payload.count))
        case ..<65536: d.append(126); for s in [8, 0] { d.append(UInt8(truncatingIfNeeded: payload.count >> s)) }
        default: d.append(127); for s in stride(from: 56, through: 0, by: -8) { d.append(UInt8(truncatingIfNeeded: payload.count >> s)) }
        }
        d.append(payload)
        return d
    }
    static func text(_ d: Data) -> Data { frame(1, d) }
    static func binary(_ d: Data) -> Data { frame(2, d) }

    struct Parser {
        /// A phone sends short messages, and now and then a long text to paste.
        static let limit = 1 << 20
        private var buffer = Data()
        private var parts: (opcode: UInt8, data: Data)?

        mutating func append(_ d: Data) { buffer.append(d) }

        mutating func next() throws -> Message? {
            while true {
                let b = buffer
                func at(_ i: Int) -> UInt8 { b[b.startIndex + i] }
                guard b.count >= 2 else { return nil }
                let final = at(0) & 0x80 != 0, opcode = at(0) & 0x0F
                // No extension was agreed on, and a browser masks what it sends.
                guard at(0) & 0x70 == 0, at(1) & 0x80 != 0 else { throw Failure.malformed }
                var length = Int(at(1) & 0x7F), i = 2
                guard opcode < 8 || final && length <= 125 else { throw Failure.malformed }
                if length == 126 {
                    guard b.count >= 4 else { return nil }
                    length = Int(at(2)) << 8 | Int(at(3)); i = 4
                } else if length == 127 {
                    guard b.count >= 10 else { return nil }
                    guard (2..<6).allSatisfy({ at($0) == 0 }) else { throw Failure.tooLarge }
                    length = (6..<10).reduce(0) { $0 << 8 | Int(at($1)) }; i = 10
                }
                guard length <= Self.limit else { throw Failure.tooLarge }
                guard b.count >= i + 4 + length else { return nil }
                let mask = (0..<4).map { at(i + $0) }
                var payload = Data(b[(b.startIndex + i + 4)..<(b.startIndex + i + 4 + length)])
                for k in 0..<payload.count { payload[k] ^= mask[k & 3] }
                buffer = Data(b[(b.startIndex + i + 4 + length)...])
                switch opcode {
                case 0:
                    guard let p = parts else { throw Failure.malformed }
                    guard p.data.count + payload.count <= Self.limit else { throw Failure.tooLarge }
                    parts = (p.opcode, p.data + payload)
                    if !final { continue }
                    defer { parts = nil }
                    return try message(p.opcode, p.data + payload)
                case 1, 2:
                    guard parts == nil else { throw Failure.malformed }
                    if final { return try message(opcode, payload) }
                    parts = (opcode, payload)
                case 8, 9, 10:
                    return opcode == 8 ? .close : opcode == 9 ? .ping(payload) : .pong(payload)
                default: throw Failure.malformed
                }
            }
        }

        private func message(_ opcode: UInt8, _ d: Data) throws -> Message {
            guard opcode == 1 else { return .binary(d) }
            guard let s = String(data: d, encoding: .utf8) else { throw Failure.malformed }
            return .text(s)
        }
    }
}
