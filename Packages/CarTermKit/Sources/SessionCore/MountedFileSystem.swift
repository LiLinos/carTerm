import Foundation
import SFTPKit
import SSHControl

/// Bind mounts of a container: container path ↔ path on this Mac (technical-design.md §5.11 B).
public struct MountMap: Sendable, Equatable {
    public struct Mount: Sendable, Equatable {
        public var container: String
        public var host: String
        public var writable: Bool
    }

    /// Longest container path first, so nested mounts win.
    public let mounts: [Mount]

    public init(_ mounts: [Mount]) {
        self.mounts = mounts.sorted { $0.container.count > $1.container.count }
    }

    /// Bind mounts from `docker inspect -f '{{json .Mounts}}'` whose source exists here.
    public static func parse(inspectJSON json: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> MountMap {
        guard let data = json.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return MountMap([]) }
        let mounts = items.compactMap { m -> Mount? in
            guard m["Type"] as? String == "bind", let src = m["Source"] as? String, let dst = m["Destination"] as? String,
                  src.hasPrefix("/"), dst.hasPrefix("/"), dst != "/", exists(src) else { return nil }
            return Mount(container: trimSlash(dst), host: trimSlash(src), writable: m["RW"] as? Bool ?? false)
        }
        return MountMap(mounts)
    }

    static func trimSlash(_ p: String) -> String {
        var s = p
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// The Mac path for a container path inside a mount. Paths with `.` or `..` components
    /// are left to the container, which resolves them its own way.
    public func host(for path: String) -> (path: String, mount: Mount)? {
        let p = Self.trimSlash(path)
        guard p.hasPrefix("/"), !p.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        for m in mounts where p == m.container || p.hasPrefix(m.container + "/") {
            return (m.host + p.dropFirst(m.container.count), m)
        }
        return nil
    }

    /// The container path for a resolved Mac path inside `mount`.
    func container(forHost resolved: String, in m: Mount, hostRoot: String) -> String? {
        guard resolved == hostRoot || resolved.hasPrefix(hostRoot + "/") else { return nil }
        return m.container + resolved.dropFirst(hostRoot.count)
    }
}

/// The bridge's backend with bind mounts read and written on this Mac directly; everything
/// else, and anything that would leave the mount once links are resolved, goes to the
/// container (§5.11 B → C).
public struct MountedFileSystem: SFTPBridgeFileSystem {
    public let container: ContainerFileSystem
    public let map: MountMap

    public init(container: ContainerFileSystem, map: MountMap) {
        self.container = container
        self.map = map
    }

    /// Reads the container's bind mounts (empty if docker cannot say).
    public static func mounts(of c: ContainerRef) async -> MountMap {
        let inv = Invocation(Docker.path ?? "/usr/local/bin/docker",
                             (c.context.map { ["--context", $0] } ?? []) + ["container", "inspect", "-f", "{{json .Mounts}}", c.name])
        let r = await TimedProcess.run(inv.executable, inv.arguments, timeout: 5)
        return r.status == 0 ? MountMap.parse(inspectJSON: r.stdout) : MountMap([])
    }

    // MARK: Deciding where an operation runs

    private static func resolved(_ p: String) -> String? {
        guard let r = Darwin.realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    private static func inside(_ p: String, _ root: String) -> Bool { p == root || p.hasPrefix(root + "/") }

    /// The Mac path for `path` if the operation can safely run here: inside a mount, and,
    /// with links resolved (`follow`: the item itself; otherwise its directory), still inside it.
    func local(_ path: String, follow: Bool, writing: Bool = false) -> String? {
        guard let (hostPath, m) = map.host(for: path), !writing || m.writable,
              let root = Self.resolved(m.host) else { return nil }
        let parent = (hostPath as NSString).deletingLastPathComponent
        var probe = follow ? hostPath : parent
        if follow, Self.resolved(hostPath) == nil {
            // Only a path that does not exist at all (a new file) is checked through its
            // directory; a link whose target is missing here may exist in the container.
            var st = stat()
            guard lstat(hostPath, &st) != 0, errno == ENOENT else { return nil }
            probe = parent
        }
        guard let r = Self.resolved(probe), Self.inside(r, root) else { return nil }
        return hostPath
    }

    private static func fail(_ path: String, _ e: Int32 = errno) -> SFTPError {
        let code: SFTPStatusCode = e == ENOENT || e == ENOTDIR ? .noSuchFile : e == EACCES || e == EPERM ? .permissionDenied : .failure
        return .status(code: code.rawValue, message: "\(path): \(String(cString: strerror(e)))")
    }

    static func attributes(hostPath p: String, follow: Bool, shown: String) throws -> SFTPAttributes {
        var st = stat()
        let rc: Int32 = follow ? stat(p, &st) : lstat(p, &st)
        guard rc == 0 else { throw fail(shown) }
        return SFTPAttributes(size: UInt64(max(0, st.st_size)), uid: st.st_uid, gid: st.st_gid, permissions: UInt32(st.st_mode),
                              atime: UInt32(clamping: st.st_atimespec.tv_sec), mtime: UInt32(clamping: st.st_mtimespec.tv_sec))
    }

    // MARK: SFTPBridgeFileSystem

    public func realpath(_ path: String) async throws -> String {
        if let (hostPath, m) = map.host(for: path), let root = Self.resolved(m.host), let r = Self.resolved(hostPath),
           let back = map.container(forHost: r, in: m, hostRoot: root) {
            return back
        }
        return try await container.realpath(path)
    }

    public func attributes(_ path: String, followLinks: Bool) async throws -> SFTPAttributes {
        guard let p = local(path, follow: followLinks) else { return try await container.attributes(path, followLinks: followLinks) }
        return try Self.attributes(hostPath: p, follow: followLinks, shown: path)
    }

    public func list(_ dir: String) async throws -> [SFTPEntry] {
        guard let p = local(dir, follow: true) else { return try await container.list(dir) }
        return try await Task.detached(priority: .userInitiated) {
            guard let d = opendir(p) else { throw Self.fail(dir) }
            defer { closedir(d) }
            var out: [SFTPEntry] = []
            while let e = readdir(d) {
                let name = withUnsafeBytes(of: e.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                guard name != ".", name != ".." else { continue }
                guard let a = try? Self.attributes(hostPath: p + "/" + name, follow: false, shown: name) else { continue }
                out.append(SFTPEntry(filename: name, longname: name, attributes: a))
            }
            return out
        }.value
    }

    public func mkdir(_ path: String, permissions: UInt32) async throws {
        guard let p = local(path, follow: false, writing: true) else { return try await container.mkdir(path, permissions: permissions) }
        guard Darwin.mkdir(p, mode_t(permissions & 0o7777)) == 0 else { throw Self.fail(path) }
    }

    public func rmdir(_ path: String) async throws {
        guard let p = local(path, follow: false, writing: true) else { return try await container.rmdir(path) }
        guard Darwin.rmdir(p) == 0 else { throw Self.fail(path) }
    }

    public func remove(_ path: String) async throws {
        guard let p = local(path, follow: false, writing: true) else { return try await container.remove(path) }
        guard unlink(p) == 0 else { throw Self.fail(path, errno == EPERM ? EISDIR : errno) }
    }

    public func rename(_ from: String, to: String, replacing: Bool) async throws {
        guard let a = local(from, follow: false, writing: true), let b = local(to, follow: false, writing: true),
              map.host(for: from)?.mount == map.host(for: to)?.mount else {
            return try await container.rename(from, to: to, replacing: replacing)
        }
        var st = stat()
        if lstat(b, &st) == 0 {
            if !replacing { throw SFTPError.status(code: SFTPStatusCode.failure.rawValue, message: "\(to): File exists") }
            if st.st_mode & S_IFMT == S_IFDIR { throw Self.fail(to, EISDIR) }
        }
        guard Darwin.rename(a, b) == 0 else { throw Self.fail(from) }
    }

    public func symlink(target: String, link: String) async throws {
        guard let p = local(link, follow: false, writing: true) else { return try await container.symlink(target: target, link: link) }
        guard Darwin.symlink(target, p) == 0 else { throw Self.fail(link) }
    }

    public func setAttributes(_ path: String, _ a: SFTPAttributes) async throws {
        // Ownership means container users: the container decides.
        guard a.uid == nil, let p = local(path, follow: true, writing: true) else {
            return try await container.setAttributes(path, a)
        }
        if let s = a.size, truncate(p, off_t(s)) != 0 { throw Self.fail(path) }
        if let perm = a.permissions, chmod(p, mode_t(perm & 0o7777)) != 0 { throw Self.fail(path) }
        if let at = a.atime, let mt = a.mtime {
            var t = [timeval(tv_sec: Int(at), tv_usec: 0), timeval(tv_sec: Int(mt), tv_usec: 0)]
            if utimes(p, &t) != 0 { throw Self.fail(path) }
        }
    }

    public func readStream(_ path: String, from offset: UInt64) throws -> any SFTPByteSource {
        guard let p = local(path, follow: true) else { return try container.readStream(path, from: offset) }
        return try LocalFileSource(path: p, offset: offset, shown: path)
    }

    public func writeStream(_ path: String, flags: SFTPOpenFlags, permissions: UInt32?) async throws -> any SFTPByteSink {
        guard let p = local(path, follow: true, writing: true) else {
            return try await container.writeStream(path, flags: flags, permissions: permissions)
        }
        return try LocalFileSink(path: p, flags: flags, permissions: permissions, shown: path)
    }
}

/// A file on this Mac, read in chunks from `offset`.
final class LocalFileSource: SFTPByteSource, @unchecked Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "carterm.bridge.local-source")
    private var closed = false

    init(path: String, offset: UInt64, shown: String) throws {
        fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw SFTPError.status(code: errno == ENOENT ? 2 : 4, message: "\(shown): \(String(cString: strerror(errno)))") }
        if offset > 0, lseek(fd, off_t(offset), SEEK_SET) < 0 { Darwin.close(fd); throw SFTPError.status(code: 4, message: "seek") }
    }

    func next() async throws -> Data? {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                guard !self.closed else { cont.resume(returning: nil); return }
                let cap = 256 * 1024
                let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
                defer { buf.deallocate() }
                var n: Int
                repeat { n = Darwin.read(self.fd, buf, cap) } while n < 0 && errno == EINTR
                if n < 0 { cont.resume(throwing: SFTPError.status(code: 4, message: String(cString: strerror(errno)))) }
                else { cont.resume(returning: n == 0 ? nil : Data(bytes: buf, count: n)) }
            }
        }
    }

    func cancel() {
        queue.async { if !self.closed { self.closed = true; Darwin.close(self.fd) } }
    }

    deinit { if !closed { Darwin.close(fd) } }
}

/// A file on this Mac, written in order.
final class LocalFileSink: SFTPByteSink, @unchecked Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "carterm.bridge.local-sink")
    private var closed = false
    private var failure: SFTPError?

    init(path: String, flags: SFTPOpenFlags, permissions: UInt32?, shown: String) throws {
        var o = O_WRONLY
        if flags.contains(.create) { o |= O_CREAT }
        if flags.contains(.truncate) { o |= O_TRUNC }
        if flags.contains(.append) { o |= O_APPEND }
        if flags.contains(.exclusive) { o |= O_EXCL }
        let existed = access(path, F_OK) == 0
        fd = open(path, o, mode_t(permissions ?? 0o644))
        guard fd >= 0 else {
            let e = errno
            let code: SFTPStatusCode = e == ENOENT ? .noSuchFile : e == EACCES ? .permissionDenied : .failure
            throw SFTPError.status(code: code.rawValue, message: "\(shown): \(String(cString: strerror(e)))")
        }
        // Same as the container path: a new file gets exactly the requested mode.
        if !existed, let p = permissions { fchmod(fd, mode_t(p & 0o7777)) }
    }

    func enqueue(_ data: Data, done: @escaping @Sendable ((any Error)?) -> Void) {
        queue.async {
            if let f = self.failure { done(f); return }
            var err: Int32 = 0
            data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(self.fd, raw.baseAddress! + off, raw.count - off)
                    if n < 0 { if errno == EINTR { continue }; err = errno; return }
                    off += n
                }
            }
            if err != 0 { self.failure = SFTPError.status(code: 4, message: String(cString: strerror(err))) }
            done(self.failure)
        }
    }

    func finish() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            queue.async {
                if !self.closed { self.closed = true; Darwin.close(self.fd) }
                if let f = self.failure { c.resume(throwing: f) } else { c.resume() }
            }
        }
    }

    func cancel() {
        queue.async { if !self.closed { self.closed = true; Darwin.close(self.fd) } }
    }

    deinit { if !closed { Darwin.close(fd) } }
}
