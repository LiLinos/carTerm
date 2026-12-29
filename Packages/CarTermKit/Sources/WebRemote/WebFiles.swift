import CryptoKit
import Darwin
import Foundation
import SessionCore
import SFTPKit

/// Files as a device's page sees and changes them (technical-design.md §22.11): on this Mac, or
/// on a host over SFTP. Nothing of them is kept on the device.
public struct WebFiles: Sendable {
    /// What can be changed on a page; how much of a larger file is sent at a time; the longest
    /// line that is set whole; how far a line is looked for; the largest picture.
    public static let editable = 512 << 10, part = 256 << 10, line = 20_000, far = 32 << 20, picture = 40 << 20
    static let most = 5000

    /// nil: this Mac.
    let host: SFTPClient?
    public let home: String
    public init(host: SFTPClient? = nil, home: String) { self.host = host; self.home = home }

    // MARK: A folder

    public struct Item: Codable, Equatable, Sendable {
        /// Name, whether it is a folder, size, when it was changed.
        public var n: String, d: Bool?, s: UInt64?, m: Double?
    }
    public struct Folder: Equatable, Sendable {
        public var path: String, items: [Item]
        /// How many there are, if not all are listed.
        public var all: Int?
    }

    /// Folders first, by name as the Mac sorts them. Links are what they lead to.
    public func folder(_ path: String) async throws -> Folder {
        let path = absolute(path)
        var all: [Item]
        if let host {
            all = try await withThrowingTaskGroup(of: (Int, SFTPAttributes?).self) { g in
                let entries = try await host.entries(path)
                var items = entries.map { Item($0.filename, $0.attributes) }
                let links = entries.indices.filter { entries[$0].attributes.isSymlink }.prefix(200)
                for i in links { g.addTask { (i, try? await host.stat(Self.join(path, entries[i].filename))) } }
                for try await (i, a) in g { if let a { items[i] = Item(items[i].n, a) } }
                return items
            }
        } else {
            all = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.contentsOfDirectory(atPath: path).map { n in
                    let p = Self.join(path, n)
                    return Item(n, (try? Self.look(p)) ?? (try? Self.look(p, follow: false)) ?? SFTPAttributes())
                }
            }.value
        }
        all.sort { ($0.d ?? false) != ($1.d ?? false) ? $0.d == true : $0.n.localizedStandardCompare($1.n) == .orderedAscending }
        return Folder(path: path, items: Array(all.prefix(Self.most)), all: all.count > Self.most ? all.count : nil)
    }

    // MARK: A file

    /// Why a file can only be looked at here: it is too large, no UTF-8, has a line too long, line
    /// ends of several kinds, or may not be written.
    public enum Fixed: String, Codable, Sendable { case big, encoding, long, ends, denied }

    public struct Text: Equatable, Sendable {
        public var text: String
        /// The bytes it is of the file, and the number of its first line, if that is known.
        public var from: Int, to: Int, first: Int?
        public var fixed: Fixed?
        /// Its lines end with `\r\n`; here they end with `\n`.
        public var crlf = false
    }
    public enum Content: Equatable, Sendable {
        case folder, text(Text)
        /// By its first bytes; maybe a picture.
        case binary(Data)
        /// As it was when `tag` was given.
        case same
    }
    public struct File: Equatable, Sendable {
        public var path: String, content: Content, size: Int, modified: Double
        /// Tells whether it is still the same: size, time, and of a whole text what is in it.
        public var tag: String
    }

    /// `from`, `until`: a part of a large file, from there on or up to there; -1: its end.
    /// `line`: the part that has it. `tag`: what the page has already.
    public func file(_ path: String, tag: String? = nil, from: Int? = nil, until: Int? = nil, line: Int? = nil) async throws -> File {
        let path = absolute(path), a = try await stat(path), size = Int(a.size ?? 0)
        var stamp = "\(size).\(a.mtime ?? 0)"
        if host == nil { stamp += ".\(Self.nanoseconds(path))" }
        func file(_ c: Content, _ hash: String = "") -> File {
            File(path: path, content: c, size: size, modified: Double(a.mtime ?? 0), tag: stamp + "-" + hash)
        }
        if a.isDirectory { return file(.folder) }
        if let tag, tag.hasPrefix(stamp + "-") { return file(.same, String(tag.dropFirst(stamp.count + 1))) }
        if size > Self.editable { return file(try await large(path, size, from: from, until: until, line: line)) }
        let d = try await read(path, 0, Self.editable + 1)
        if FileSniff.isBinary(d) { return file(.binary(d.prefix(4096))) }
        let (text, crlf, fixed) = Self.text(d)
        var t = Text(text: text, from: 0, to: d.count, first: 1, fixed: fixed, crlf: crlf)
        if t.fixed == nil, !(await mayWrite(path)) { t.fixed = .denied }
        return file(.text(t), Self.hash(d))
    }

    private func large(_ path: String, _ size: Int, from: Int?, until: Int?, line: Int?) async throws -> Content {
        var at = max(0, from ?? 0), first: Int? = at == 0 ? 1 : nil, d: Data
        if var end = until {
            if end < 0 || end > size { end = size }
            at = max(0, end - Self.part)
            d = try await read(path, at, end - at)
            first = at == 0 ? 1 : nil
            // Only whole lines: what is before the first line end belongs to the part before.
            if at > 0, let n = d.firstIndex(of: 10), n + 1 < d.endIndex { at += n + 1 - d.startIndex; d = d[(n + 1)...] }
        } else {
            d = try await read(path, at, Self.part)
            if at == 0, FileSniff.isBinary(d) { return .binary(d.prefix(4096)) }
            d = Self.whole(d, at + d.count >= size)
            if let line, from == nil {
                var number = 1
                while number + d.count(where: { $0 == 10 }) < line, at + d.count < min(size, Self.far) {
                    let next = Self.whole(try await read(path, at + d.count, Self.part), at + d.count + Self.part >= size)
                    if next.isEmpty { break }
                    number += d.count(where: { $0 == 10 })
                    at += d.count
                    d = next
                }
                first = number
            }
        }
        return .text(Text(text: String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n"), from: at, to: at + d.count, first: first, fixed: .big))
    }

    /// Up to the last line end, or at least to the end of a character.
    private static func whole(_ d: Data, _ isEnd: Bool) -> Data {
        if isEnd { return d }
        if let n = d.lastIndex(of: 10) { return d[...n] }
        var end = d.endIndex
        while end > d.startIndex, end > d.endIndex - 4, d[end - 1] & 0xC0 == 0x80 { end -= 1 }
        return end > d.startIndex && d[end - 1] >= 0xC0 ? d[..<(end - 1)] : d
    }

    static func text(_ d: Data) -> (String, crlf: Bool, Fixed?) {
        guard let s = String(validating: d, as: UTF8.self) else { return (String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n"), false, .encoding) }
        var returns = 0, pairs = 0, ends = 0, length = 0, longest = 0, last: UInt8 = 0
        for b in d {
            if b == 13 { returns += 1 }
            if b == 10 { ends += 1; if last == 13 { pairs += 1 }; longest = max(longest, length); length = 0 } else { length += 1 }
            last = b
        }
        longest = max(longest, length)
        if returns != pairs || pairs > 0 && pairs != ends { return (s, false, .ends) }
        return (pairs > 0 ? s.replacingOccurrences(of: "\r\n", with: "\n") : s, pairs > 0, longest > line ? .long : nil)
    }
    static func hash(_ d: Data) -> String { SHA256.hash(data: d).prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// All of it, for what is no text; nil: too much.
    public func whole(_ f: File) async throws -> Data? { f.size <= Self.picture ? try await read(f.path, 0, f.size) : nil }

    // MARK: Writing it back

    public enum Saved: Equatable, Sendable {
        /// The tag it has now.
        case saved(File)
        /// Changed since, or gone: when that was, if it is there.
        case changed(Double?)
        case fixed(Fixed)
    }

    /// `tag`: of the text that was changed. `over`: whatever is there now. Said twice, it is as if
    /// said once.
    public func save(_ path: String, _ text: String, tag: String, crlf: Bool, over: Bool) async throws -> Saved {
        let name = absolute(path)
        var path = name
        let known = tag.split(separator: "-", omittingEmptySubsequences: false).last.map(String.init) ?? "", d = Data((crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text).utf8)
        guard d.count <= 2 * Self.editable else { return .fixed(.big) }
        let there = try? await stat(path)
        if there != nil {
            path = try await real(path)
            let now = (there?.size ?? 0) <= 2 * Self.editable ? try await read(path, 0, 2 * Self.editable + 1) : Data()
            if now != d {
                if !over, Self.hash(now) != known { return .changed(Double(there?.mtime ?? 0)) }
                try await write(path, d)
            }
        } else {
            guard over else { return .changed(nil) }
            try await write(path, d)
        }
        var f = try await file(path)
        // What it is called here, not what a link leads to.
        f.path = name
        return .saved(f)
    }

    private func write(_ path: String, _ d: Data) async throws {
        if let host { return try await host.writeFileAtomically(path, data: d) }
        try await Task.detached(priority: .userInitiated) { try Self.replace(path, d) }.value
    }

    /// Another file in its place, with all that belongs to the old one; or into the old one, where
    /// that would not be the same to others (§14.5a).
    static func replace(_ path: String, _ d: Data) throws {
        func fail() -> any Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        func fill(_ fd: Int32) throws {
            defer { close(fd) }
            try d.withUnsafeBytes { b in
                var at = 0
                while at < b.count {
                    let n = Darwin.write(fd, b.baseAddress! + at, b.count - at)
                    guard n > 0 else { if errno == EINTR { continue }; throw fail() }
                    at += n
                }
            }
        }
        var old = Darwin.stat()
        guard fstatat(AT_FDCWD, path, &old, 0) == 0 else {
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard fd >= 0 else { throw fail() }
            return try fill(fd)
        }
        func within() throws {
            let fd = open(path, O_WRONLY | O_TRUNC)
            guard fd >= 0 else { throw fail() }
            try fill(fd)
        }
        guard access(path, W_OK) == 0 else { throw fail() }
        let name = (path as NSString).lastPathComponent, new = join((path as NSString).deletingLastPathComponent, ".\(name.prefix(60)).\(String(format: "%08x", UInt32.random(in: .min ... .max))).carterm-tmp")
        let fd = open(new, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard old.st_nlink == 1, fd >= 0 else {
            if fd >= 0 { close(fd); unlink(new) }
            return try within()
        }
        do {
            try fill(fd)
            var made = Darwin.stat()
            guard copyfile(path, new, nil, copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR)) == 0, fstatat(AT_FDCWD, new, &made, 0) == 0,
                  made.st_uid == old.st_uid, made.st_gid == old.st_gid, made.st_mode == old.st_mode else {
                unlink(new)
                return try within()
            }
            // The old one's time came along.
            utimes(new, nil)
            guard rename(new, path) == 0 else { throw fail() }
        } catch {
            unlink(new)
            throw error
        }
    }

    // MARK: Paths and bytes

    public func absolute(_ p: String) -> String {
        let p = p == "~" ? home : p.hasPrefix("~/") ? Self.join(home, String(p.dropFirst(2))) : p.hasPrefix("/") ? p : Self.join(home, p)
        var out: [Substring] = []
        for c in p.split(separator: "/") where c != "." { if c != ".." { out.append(c) } else { _ = out.popLast() } }
        return "/" + out.joined(separator: "/")
    }
    static func join(_ a: String, _ b: String) -> String { RemotePath.join(a, b) }

    public func stat(_ path: String) async throws -> SFTPAttributes {
        if let host { return try await host.stat(path) }
        return try Self.look(path)
    }
    static func look(_ path: String, follow: Bool = true) throws -> SFTPAttributes {
        var s = Darwin.stat()
        guard fstatat(AT_FDCWD, path, &s, follow ? 0 : AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return SFTPAttributes(size: UInt64(s.st_size), uid: s.st_uid, gid: s.st_gid, permissions: UInt32(s.st_mode), atime: 0, mtime: UInt32(truncatingIfNeeded: s.st_mtimespec.tv_sec))
    }
    private static func nanoseconds(_ path: String) -> Int { var s = Darwin.stat(); return fstatat(AT_FDCWD, path, &s, 0) == 0 ? s.st_mtimespec.tv_nsec : 0 }
    private func real(_ path: String) async throws -> String {
        if let host { return try await host.realpath(path) }
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }
    private func mayWrite(_ path: String) async -> Bool {
        guard let host else { return access(path, W_OK) == 0 }
        guard let h = try? await host.open(path, [.write]) else { return false }
        try? await host.closeHandle(h)
        return true
    }
    private func read(_ path: String, _ from: Int, _ count: Int) async throws -> Data {
        if let host { return try await host.readPart(path, from: UInt64(from), count: count) }
        return try await Task.detached(priority: .userInitiated) {
            let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? h.close() }
            try h.seek(toOffset: UInt64(from))
            return try h.read(upToCount: count) ?? Data()
        }.value
    }
}

/// The answers to a page about the files of one place.
public struct WebFileAnswers: Sendable {
    public var files: WebFiles
    /// nil: this Mac.
    public var host: String?
    /// Only to be looked at.
    public var red: Bool
    public var drafts: WebDrafts
    public init(_ files: WebFiles, host: String?, red: Bool, drafts: WebDrafts) { self.files = files; self.host = host; self.red = red; self.drafts = drafts }

    static func why(_ e: any Error) -> String {
        switch e {
        case let e as WebTrouble: return e.why
        case SFTPError.status(let code, let said):
            switch SFTPStatusCode(rawValue: code) {
            case .noSuchFile?: return "missing"
            case .permissionDenied?: return "denied"
            default: return said.isEmpty ? "\(e)" : said
            }
        case SFTPError.connectionLost: return "connect"
        case let e as POSIXError: return [.ENOENT, .ENOTDIR].contains(e.code) ? "missing" : [.EACCES, .EPERM, .EROFS].contains(e.code) ? "denied" : String(cString: strerror(e.code.rawValue))
        case let e as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(e.code): return "missing"
        case let e as CocoaError where e.code == .fileReadNoPermission: return "denied"
        default: return e.localizedDescription
        }
    }

    /// `path`: nil: the user's folder; also if it is not there and `orHome`. `place`: where the tab
    /// is that was asked about.
    public func folder(_ n: Int, _ path: String?, place: String? = nil, orHome: Bool = false, tag: String?) async -> WebFolder {
        var r = WebFolder(n, host: host)
        r.home = files.home; r.place = place; r.red = red ? true : nil
        r.path = files.absolute(path ?? files.home)
        do {
            let f = try await files.folder(r.path), waiting = drafts.all().map(WebFolder.Draft.init)
            r.items = f.items; r.all = f.all
            r.drafts = waiting.isEmpty ? nil : waiting
            let e = JSONEncoder()
            e.outputFormatting = .sortedKeys
            r.tag = (try? e.encode(r.items)).map(WebFiles.hash).map { h in ([h, r.path] + waiting.map { "\($0.host ?? "") \($0.path)" }).joined(separator: " ") }.map { WebFiles.hash(Data($0.utf8)) }
            if let tag, tag == r.tag { (r.items, r.drafts, r.same) = (nil, nil, true) }
        } catch {
            r.why = Self.why(error)
            if orHome, path != nil, r.why == "missing" { return await folder(n, nil, place: place, tag: tag) }
        }
        return r
    }

    /// With the file, if it is no text: its bytes are the caller's to show.
    public func file(_ n: Int, _ a: WebFileAsked, _ path: String, line: Int? = nil) async -> (WebFile, WebFiles.File?) {
        var r = WebFile(n, host: host)
        r.home = files.home; r.line = line
        r.path = files.absolute(path)
        do {
            let f = try await files.file(r.path, tag: a.page == nil ? a.tag : nil, from: a.from, until: a.until, line: line)
            (r.size, r.modified, r.tag) = (f.size, f.modified, f.tag)
            switch f.content {
            case .same: r.same = true
            case .folder: r.kind = "folder"
            case .binary: r.kind = "other"; return (r, f)
            case .text(let t):
                r.kind = "text"
                (r.text, r.from, r.to, r.first, r.crlf) = (t.text, t.from, t.to, t.first, t.crlf ? true : nil)
                r.fixed = red ? "red" : t.fixed?.rawValue
                if r.fixed == nil { r.draft = drafts.of(host, r.path).map(WebFile.Draft.init) }
            }
        } catch { r.why = Self.why(error) }
        return (r, nil)
    }

    public func save(_ n: Int, _ path: String, _ text: String, tag: String, crlf: Bool, over: Bool) async -> WebSaved {
        var r = WebSaved(n)
        guard !red else { r.why = "red"; return r }
        let path = files.absolute(path)
        do {
            switch try await files.save(path, text, tag: tag, crlf: crlf, over: over) {
            case .saved(let f):
                (r.ok, r.tag, r.size, r.modified) = (true, f.tag, f.size, f.modified)
                drafts.drop(host, path)
            case .changed(let at): r.changed = at ?? -1
            case .fixed(let f): r.why = f.rawValue
            }
        } catch { r.why = Self.why(error) }
        return r
    }

    public func draft(_ path: String, _ text: String?, tag: String) {
        guard !red else { return }
        let path = files.absolute(path)
        if let text { drafts.keep(.init(host: host, path: path, text: text, tag: tag)) } else { drafts.drop(host, path) }
    }
}

extension WebFiles.Item {
    init(_ name: String, _ a: SFTPAttributes) { self.init(n: name, d: a.isDirectory ? true : nil, s: a.isDirectory ? nil : a.size, m: a.mtime.map(Double.init)) }
}

/// What was written on a page and not saved yet: here, so that a device that went to sleep, or
/// whose page is gone, goes on with it (technical-design.md §22.11). One file each.
public struct WebDrafts: Sendable {
    public struct Draft: Codable, Equatable, Sendable {
        public var host: String?, path: String, text: String
        /// Of the text it was made from.
        public var tag: String
        public var at: Date
        public init(host: String?, path: String, text: String, tag: String, at: Date = .now) { self.host = host; self.path = path; self.text = text; self.tag = tag; self.at = at }
    }
    let folder: URL
    public init(_ folder: URL) { self.folder = folder }

    private func url(_ host: String?, _ path: String) -> URL { folder.appendingPathComponent(WebFiles.hash(Data(((host ?? "") + "\0" + path).utf8)) + ".json") }

    public func keep(_ d: Draft) {
        let fm = FileManager.default, u = url(d.host, d.path), new = u.appendingPathExtension("new")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let b = try? JSONEncoder().encode(d), fm.createFile(atPath: new.path, contents: b, attributes: [.posixPermissions: 0o600]) else { return }
        rename(new.path, u.path)
    }
    public func drop(_ host: String?, _ path: String) { try? FileManager.default.removeItem(at: url(host, path)) }
    public func of(_ host: String?, _ path: String) -> Draft? { (try? Data(contentsOf: url(host, path))).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) } }

    /// The latest first. Those of a month ago are gone.
    public func all(now: Date = .now) -> [Draft] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { u in
            guard let d = (try? Data(contentsOf: u)).flatMap({ try? JSONDecoder().decode(Draft.self, from: $0) }) else { return nil }
            if now.timeIntervalSince(d.at) > 30 * 86400 { try? FileManager.default.removeItem(at: u); return nil }
            return d
        }.sorted { $0.at > $1.at }
    }
}
