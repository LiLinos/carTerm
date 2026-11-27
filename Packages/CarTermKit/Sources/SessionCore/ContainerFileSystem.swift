import Foundation
import SFTPKit
import SSHControl

/// The SFTP bridge's backend for a container without `sftp-server` (technical-design.md
/// §5.11 C): each operation is one `docker exec` of a POSIX sh script (GNU coreutils or
/// busybox), paths passed as arguments. File bytes stream through `cat`.
public struct ContainerFileSystem: SFTPBridgeFileSystem {
    public let container: ContainerRef
    private let limiter = ConcurrencyLimiter(8)

    public init(container: ContainerRef) { self.container = container }

    // MARK: Scripts

    /// `%f` raw mode (hex), size, uid, gid, atime, mtime[, name].
    static let statFormat = "%f %s %u %g %X %Y"

    static let realpathScript = """
        [ "$1" = . ] && exec pwd -P
        cd -- "$1" 2>/dev/null && exec pwd -P
        r=$(readlink -f -- "$1" 2>/dev/null) && [ -n "$r" ] && exec printf '%s\\n' "$r"
        echo "$1: No such file or directory" >&2; exit 1
        """

    static let listScript = """
        cd -- "$1" || exit 1
        exec find . -mindepth 1 -maxdepth 1 -exec stat -c '\(statFormat) %n' {} +
        """

    static let removeScript = """
        if [ -d "$1" ] && [ ! -L "$1" ]; then echo "$1: Is a directory" >&2; exit 1; fi
        exec rm -- "$1"
        """

    static let renameScript = """
        if [ "$3" = replace ]; then
          if [ -d "$2" ] && [ ! -L "$2" ]; then echo "$2: Is a directory" >&2; exit 1; fi
          exec mv -f -- "$1" "$2"
        fi
        if [ -e "$2" ] || [ -L "$2" ]; then echo "$2: File exists" >&2; exit 1; fi
        exec mv -- "$1" "$2"
        """

    /// $1 path, $2 octal mode or "", $3 trunc|append|keep|excl, $4 create (1/0). Prints
    /// one byte once the file is open, then copies stdin into it.
    static let writeScript = """
        p=$1
        existed=0; { [ -e "$p" ] || [ -L "$p" ]; } && existed=1
        if [ $existed = 0 ] && [ "$4" != 1 ]; then echo "$p: No such file or directory" >&2; exit 1; fi
        case $3 in
          excl) [ $existed = 1 ] && { echo "$p: File exists" >&2; exit 1; }; exec 3>"$p" ;;
          append) exec 3>>"$p" ;;
          keep) exec 3<>"$p" ;;
          *) exec 3>"$p" ;;
        esac
        [ $existed = 0 ] && [ -n "$2" ] && chmod "$2" -- "$p"
        printf R
        exec cat >&3
        """

    // MARK: Running

    private func run(_ script: String, _ args: [String], action: String) async throws -> String {
        let inv = Docker.exec(container, script: script, arguments: args)
        await limiter.acquire()
        let r = await TimedProcess.run(inv.executable, inv.arguments, timeout: 30)
        await limiter.release()
        if r.timedOut { throw SFTPError.status(code: SFTPStatusCode.failure.rawValue, message: L("\(action)超时")) }
        guard r.status == 0 else { throw SFTPError.fromCommand(stderr: r.stderr, fallback: L("\(action)失败（\(r.status)）")) }
        return r.stdout
    }

    // MARK: SFTPBridgeFileSystem

    public func realpath(_ path: String) async throws -> String {
        let out = try await run(Self.realpathScript, [path], action: L("解析路径"))
        return out.trimmingCharacters(in: .newlines)
    }

    public func attributes(_ path: String, followLinks: Bool) async throws -> SFTPAttributes {
        let script = "exec stat \(followLinks ? "-L " : "")-c '\(Self.statFormat)' -- \"$1\""
        let out = try await run(script, [path], action: L("读取属性"))
        guard let a = Self.parseStat(out.trimmingCharacters(in: .newlines)).map(\.attributes) else {
            throw SFTPError.status(code: SFTPStatusCode.failure.rawValue, message: L("无法解析 stat 输出"))
        }
        return a
    }

    public func list(_ dir: String) async throws -> [SFTPEntry] {
        let inv = Docker.exec(container, script: Self.listScript, arguments: [dir])
        await limiter.acquire()
        let r = await TimedProcess.run(inv.executable, inv.arguments, timeout: 60)
        await limiter.release()
        let entries = Self.parseList(r.stdout)
        // find reports unreadable entries but still lists the rest.
        if r.status != 0 && entries.isEmpty {
            throw SFTPError.fromCommand(stderr: r.stderr, fallback: L("列目录失败（\(r.status)）"))
        }
        return entries
    }

    public func mkdir(_ path: String, permissions: UInt32) async throws {
        _ = try await run("exec mkdir -m \"$2\" -- \"$1\"", [path, String(permissions & 0o7777, radix: 8)], action: L("新建目录"))
    }

    public func rmdir(_ path: String) async throws {
        _ = try await run("exec rmdir -- \"$1\"", [path], action: L("删除目录"))
    }

    public func remove(_ path: String) async throws {
        _ = try await run(Self.removeScript, [path], action: L("删除"))
    }

    public func rename(_ from: String, to: String, replacing: Bool) async throws {
        _ = try await run(Self.renameScript, [from, to, replacing ? "replace" : "keep"], action: L("重命名"))
    }

    public func symlink(target: String, link: String) async throws {
        _ = try await run("exec ln -s -- \"$1\" \"$2\"", [target, link], action: L("创建链接"))
    }

    public func setAttributes(_ path: String, _ a: SFTPAttributes) async throws {
        let (script, args) = Self.setstatScript(a)
        guard !script.isEmpty else { return }
        _ = try await run(script, [path] + args, action: L("修改属性"))
    }

    public func readStream(_ path: String, from offset: UInt64) throws -> any SFTPByteSource {
        let script = offset == 0 ? "exec cat -- \"$1\"" : "exec tail -c \"+$2\" -- \"$1\""
        let inv = Docker.exec(container, script: script, arguments: offset == 0 ? [path] : [path, String(offset + 1)])
        return try ProcessByteSource(executable: inv.executable, arguments: inv.arguments)
    }

    public func writeStream(_ path: String, flags: SFTPOpenFlags, permissions: UInt32?) async throws -> any SFTPByteSink {
        let inv = Docker.exec(container, script: Self.writeScript, arguments: Self.writeArguments(path, flags, permissions))
        let sink = try ProcessByteSink(executable: inv.executable, arguments: inv.arguments)
        do { try await sink.waitReady() } catch { sink.cancel(); throw error }
        return sink
    }

    // MARK: Pure helpers (tested)

    static func writeArguments(_ path: String, _ flags: SFTPOpenFlags, _ permissions: UInt32?) -> [String] {
        let mode = flags.contains(.exclusive) ? "excl"
            : flags.contains(.append) ? "append"
            : flags.contains(.truncate) ? "trunc" : "keep"
        return [path, permissions.map { String($0 & 0o7777, radix: 8) } ?? "", mode, flags.contains(.create) ? "1" : "0"]
    }

    /// Commands for the attributes present; the path is $1, values follow.
    static func setstatScript(_ a: SFTPAttributes) -> (String, [String]) {
        var lines: [String] = [], args: [String] = []
        func arg(_ v: String) -> String { args.append(v); return "\"$\(args.count + 1)\"" }
        if let s = a.size { lines.append("truncate -s \(arg(String(s))) -- \"$1\"") }
        if let u = a.uid, let g = a.gid { lines.append("chown \(arg("\(u):\(g)")) -- \"$1\"") }
        if let p = a.permissions { lines.append("chmod \(arg(String(p & 0o7777, radix: 8))) -- \"$1\"") }
        if let at = a.atime, let mt = a.mtime {
            lines.append("touch -c -m -d \(arg("@\(mt)")) -- \"$1\"")
            lines.append("touch -c -a -d \(arg("@\(at)")) -- \"$1\"")
        }
        return (lines.isEmpty ? "" : "set -e\n" + lines.joined(separator: "\n"), args)
    }

    /// One `stat -c '%f %s %u %g %X %Y[ %n]'` line.
    static func parseStat(_ line: String) -> (attributes: SFTPAttributes, name: String?)? {
        let f = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: false)
        guard f.count >= 6, let mode = UInt32(f[0], radix: 16), let size = UInt64(f[1]),
              let uid = UInt32(f[2]), let gid = UInt32(f[3]), let at = Double(f[4]), let mt = Double(f[5]) else { return nil }
        let a = SFTPAttributes(size: size, uid: uid, gid: gid, permissions: mode,
                               atime: UInt32(clamping: Int64(at)), mtime: UInt32(clamping: Int64(mt)))
        return (a, f.count > 6 ? String(f[6]) : nil)
    }

    /// `listScript` output: names come as `./name`. Lines that do not parse (names with
    /// newlines) are skipped.
    static func parseList(_ out: String) -> [SFTPEntry] {
        out.split(separator: "\n").compactMap { line in
            guard let (a, n) = parseStat(String(line)), var name = n else { return nil }
            if name.hasPrefix("./") { name.removeFirst(2) }
            guard !name.isEmpty, !name.contains("/") else { return nil }
            return SFTPEntry(filename: name, longname: name, attributes: a)
        }
    }
}

/// At most `n` operations at once (one `docker exec` each).
actor ConcurrencyLimiter {
    private var free: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ n: Int) { free = n }

    func acquire() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { free += 1 } else { waiters.removeFirst().resume() }
    }
}
