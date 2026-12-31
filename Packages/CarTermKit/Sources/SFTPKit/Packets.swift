import Foundation

public enum SFTPPacketType {
    public static let initRequest: UInt8 = 1
    public static let version: UInt8 = 2
    public static let open: UInt8 = 3
    public static let close: UInt8 = 4
    public static let read: UInt8 = 5
    public static let write: UInt8 = 6
    public static let lstat: UInt8 = 7
    public static let fstat: UInt8 = 8
    public static let setstat: UInt8 = 9
    public static let fsetstat: UInt8 = 10
    public static let opendir: UInt8 = 11
    public static let readdir: UInt8 = 12
    public static let remove: UInt8 = 13
    public static let mkdir: UInt8 = 14
    public static let rmdir: UInt8 = 15
    public static let realpath: UInt8 = 16
    public static let stat: UInt8 = 17
    public static let rename: UInt8 = 18
    public static let readlink: UInt8 = 19
    public static let symlink: UInt8 = 20
    public static let status: UInt8 = 101
    public static let handle: UInt8 = 102
    public static let data: UInt8 = 103
    public static let name: UInt8 = 104
    public static let attrs: UInt8 = 105
    public static let extended: UInt8 = 200
    public static let extendedReply: UInt8 = 201
}

public struct SFTPOpenFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let read = SFTPOpenFlags(rawValue: 0x01)
    public static let write = SFTPOpenFlags(rawValue: 0x02)
    public static let append = SFTPOpenFlags(rawValue: 0x04)
    public static let create = SFTPOpenFlags(rawValue: 0x08)
    public static let truncate = SFTPOpenFlags(rawValue: 0x10)
    public static let exclusive = SFTPOpenFlags(rawValue: 0x20)
}

public struct SFTPAttributes: Sendable, Equatable {
    public enum Flag {
        public static let size: UInt32 = 0x01
        public static let uidgid: UInt32 = 0x02
        public static let permissions: UInt32 = 0x04
        public static let acmodtime: UInt32 = 0x08
        public static let extended: UInt32 = 0x8000_0000
    }

    public var size: UInt64?
    public var uid: UInt32?
    public var gid: UInt32?
    public var permissions: UInt32?
    public var atime: UInt32?
    public var mtime: UInt32?
    public var extended: [(String, Data)] = []
    /// Hidden on a system where a name does not say so: our own server's word on Windows (§23.13).
    public var isMarkedHidden: Bool { extended.contains { $0.0 == "hidden@carterm" } }

    public init(size: UInt64? = nil, uid: UInt32? = nil, gid: UInt32? = nil,
                permissions: UInt32? = nil, atime: UInt32? = nil, mtime: UInt32? = nil) {
        self.size = size; self.uid = uid; self.gid = gid
        self.permissions = permissions; self.atime = atime; self.mtime = mtime
    }

    public var isDirectory: Bool { (permissions ?? 0) & 0o170000 == 0o040000 }
    public var isSymlink: Bool { (permissions ?? 0) & 0o170000 == 0o120000 }

    public static func == (a: Self, b: Self) -> Bool {
        a.size == b.size && a.uid == b.uid && a.gid == b.gid && a.permissions == b.permissions
            && a.atime == b.atime && a.mtime == b.mtime
            && a.extended.map(\.0) == b.extended.map(\.0) && a.extended.map(\.1) == b.extended.map(\.1)
    }
}

public struct SFTPEntry: Sendable {
    public var filename: String
    public var longname: String
    public var attributes: SFTPAttributes

    public init(filename: String, longname: String, attributes: SFTPAttributes) {
        self.filename = filename; self.longname = longname; self.attributes = attributes
    }
}

public enum SFTPStatusCode: UInt32, Sendable {
    case ok = 0, eof, noSuchFile, permissionDenied, failure, badMessage, noConnection, connectionLost, opUnsupported
}

public enum SFTPError: Error, Sendable, CustomStringConvertible {
    case status(code: UInt32, message: String)
    case unexpectedPacket(type: UInt8)
    case connectionLost(String)
    case protocolError(String)
    case localIO(String)

    public var description: String {
        switch self {
        case let .status(code, message):
            let name = SFTPStatusCode(rawValue: code).map { "\($0)" } ?? "code \(code)"
            return "SFTP status \(name): \(message)"
        case let .unexpectedPacket(t): return "unexpected packet type \(t)"
        case let .connectionLost(why): return "connection lost: \(why)"
        case let .protocolError(why): return "protocol error: \(why)"
        case let .localIO(why): return "local file error: \(why)"
        }
    }

    public var isEOF: Bool {
        if case let .status(code, _) = self { return code == SFTPStatusCode.eof.rawValue }
        return false
    }
}

/// OpenSSH `limits@openssh.com` reply.
public struct SFTPLimits: Sendable {
    public var maxPacketLength: UInt64
    public var maxReadLength: UInt64
    public var maxWriteLength: UInt64
    public var maxOpenHandles: UInt64
}
