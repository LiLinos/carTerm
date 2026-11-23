import Foundation

/// SFTP v3 (draft-ietf-secsh-filexfer-02) wire encoding: big-endian integers,
/// `string` = uint32 length + bytes.
public struct WireWriter {
    public private(set) var data = Data()

    public init(capacity: Int = 64) { data.reserveCapacity(capacity) }

    public mutating func u8(_ v: UInt8) { data.append(v) }

    public mutating func u32(_ v: UInt32) {
        withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) }
    }

    public mutating func u64(_ v: UInt64) {
        withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) }
    }

    public mutating func string(_ s: String) { bytes(Data(s.utf8)) }

    public mutating func bytes(_ d: Data) {
        u32(UInt32(d.count))
        data.append(d)
    }

    public mutating func attrs(_ a: SFTPAttributes) {
        var flags: UInt32 = 0
        if a.size != nil { flags |= SFTPAttributes.Flag.size }
        if a.uid != nil && a.gid != nil { flags |= SFTPAttributes.Flag.uidgid }
        if a.permissions != nil { flags |= SFTPAttributes.Flag.permissions }
        if a.atime != nil && a.mtime != nil { flags |= SFTPAttributes.Flag.acmodtime }
        if !a.extended.isEmpty { flags |= SFTPAttributes.Flag.extended }
        u32(flags)
        if let s = a.size { u64(s) }
        if let u = a.uid, let g = a.gid { u32(u); u32(g) }
        if let p = a.permissions { u32(p) }
        if let at = a.atime, let mt = a.mtime { u32(at); u32(mt) }
        if !a.extended.isEmpty {
            u32(UInt32(a.extended.count))
            for (k, v) in a.extended { string(k); bytes(v) }
        }
    }
}

public enum WireError: Error, Equatable {
    case truncated
    case badString
    case packetTooLarge(UInt32)
}

public struct WireReader {
    private let data: Data
    public private(set) var offset: Int

    public init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public var remaining: Int { data.endIndex - offset }
    public var isAtEnd: Bool { offset >= data.endIndex }

    public mutating func u8() throws -> UInt8 {
        guard remaining >= 1 else { throw WireError.truncated }
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw WireError.truncated }
        var v: UInt32 = 0
        for i in 0..<4 { v = v << 8 | UInt32(data[offset + i]) }
        offset += 4
        return v
    }

    public mutating func u64() throws -> UInt64 {
        guard remaining >= 8 else { throw WireError.truncated }
        var v: UInt64 = 0
        for i in 0..<8 { v = v << 8 | UInt64(data[offset + i]) }
        offset += 8
        return v
    }

    public mutating func bytes() throws -> Data {
        let n = Int(try u32())
        guard remaining >= n else { throw WireError.truncated }
        defer { offset += n }
        return data.subdata(in: offset..<offset + n)
    }

    /// SFTP v3 does not specify an encoding; OpenSSH passes bytes through. Paths on
    /// Linux are almost always UTF-8. Invalid sequences are replaced (lossy) — M2 should
    /// keep raw path bytes alongside the display string.
    public mutating func string() throws -> String {
        let d = try bytes()
        return String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)
    }

    public mutating func attrs() throws -> SFTPAttributes {
        let flags = try u32()
        var a = SFTPAttributes()
        if flags & SFTPAttributes.Flag.size != 0 { a.size = try u64() }
        if flags & SFTPAttributes.Flag.uidgid != 0 { a.uid = try u32(); a.gid = try u32() }
        if flags & SFTPAttributes.Flag.permissions != 0 { a.permissions = try u32() }
        if flags & SFTPAttributes.Flag.acmodtime != 0 { a.atime = try u32(); a.mtime = try u32() }
        if flags & SFTPAttributes.Flag.extended != 0 {
            let n = try u32()
            for _ in 0..<n { a.extended.append((try string(), try bytes())) }
        }
        return a
    }
}

/// Incremental framer: feed arbitrary byte chunks, get complete packets out.
/// A packet is `uint32 length | byte type | payload` (length covers type + payload).
public struct PacketFramer {
    public static let maxPacket: UInt32 = 1 << 20 // generous; OpenSSH caps at 256 KiB
    private var buffer = Data()

    public init() {}

    public mutating func feed(_ chunk: Data) throws -> [(type: UInt8, payload: Data)] {
        buffer.append(chunk)
        var out: [(UInt8, Data)] = []
        var start = buffer.startIndex
        while buffer.endIndex - start >= 5 {
            var len: UInt32 = 0
            for i in 0..<4 { len = len << 8 | UInt32(buffer[start + i]) }
            guard len >= 1 else { throw WireError.truncated }
            guard len <= Self.maxPacket else { throw WireError.packetTooLarge(len) }
            let total = 4 + Int(len)
            guard buffer.endIndex - start >= total else { break }
            let type = buffer[start + 4]
            out.append((type, buffer.subdata(in: start + 5..<start + total)))
            start += total
        }
        if start != buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<start) }
        return out
    }
}
