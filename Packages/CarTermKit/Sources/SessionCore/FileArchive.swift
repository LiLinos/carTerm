import Foundation

/// Compress, extract and disk usage for the files panel (technical-design.md §6.4). The
/// scripts are POSIX sh, run as `sh -c SCRIPT sh ARGS…` on the side the files are on; paths
/// only ever travel as arguments.
public enum FileArchive {
    public enum Format: String, CaseIterable, Sendable {
        case zip, tarGz, tarXz, tarBz2, tar

        /// Extensions, longest first within a format.
        var extensions: [String] {
            switch self {
            case .zip: ["zip"]
            case .tarGz: ["tar.gz", "tgz"]
            case .tarXz: ["tar.xz", "txz"]
            case .tarBz2: ["tar.bz2", "tbz2"]
            case .tar: ["tar"]
            }
        }
    }

    /// The archive format of a file name, by extension (case ignored).
    public static func format(of name: String) -> Format? {
        let n = name.lowercased()
        var best: (Format, Int)?
        for f in Format.allCases {
            for e in f.extensions where n.hasSuffix("." + e) && n.count > e.count + 1 {
                if best == nil || e.count > best!.1 { best = (f, e.count) }
            }
        }
        return best?.0
    }

    /// The name without its archive extension ("src.tar.gz" → "src"), for the folder it is
    /// extracted into.
    public static func baseName(of name: String) -> String? {
        guard let f = format(of: name) else { return nil }
        let n = name.lowercased()
        guard let e = f.extensions.first(where: { n.hasSuffix("." + $0) }) else { return nil }
        return String(name.dropLast(e.count + 1))
    }

    /// Args: directory, archive name, then the names (relative to the directory) to pack: `-a` would
    /// be an option, `@a` an archive for the tars of macOS and Windows. The one of Windows makes
    /// zips, Git for Windows has nothing for them. Exit 3: the archive exists; 4: unknown format;
    /// 127: zip missing. It prints no message of its own for these: `failureMessage` says them in
    /// the app's language (§9.8).
    public static let compressScript = """
        dir=$1; out=$2; shift 2
        cd -- "$dir" || exit 1
        if [ -e "$out" ] || [ -L "$out" ]; then exit 3; fi
        for a in "$@"; do case $a in [-@]*) a=./$a ;; esac; set -- "$@" "$a"; shift; done
        case $out in
          *.zip|*.ZIP)
            if [ -x "$SYSTEMROOT/System32/tar.exe" ]; then "$SYSTEMROOT/System32/tar.exe" --format zip --options zip:hdrcharset=UTF-8 -cf "$out" "$@"
            elif command -v zip >/dev/null 2>&1; then zip -qr "$out" "$@"
            else exit 127; fi ;;
          *.tar.gz|*.tgz|*.TAR.GZ|*.TGZ) tar -czf "$out" -- "$@" ;;
          *.tar.xz|*.txz|*.TAR.XZ|*.TXZ) tar -cJf "$out" -- "$@" ;;
          *.tar.bz2|*.tbz2|*.TAR.BZ2|*.TBZ2) tar -cjf "$out" -- "$@" ;;
          *.tar|*.TAR) tar -cf "$out" -- "$@" ;;
          *) exit 4 ;;
        esac
        """

    /// Args: archive path, destination folder (must not exist; created here). To GNU tar `C:/a.tar`
    /// is a file on the host C. Exit 127: unzip missing (the folder is removed again).
    public static let extractScript = """
        arc=$1; dest=$2
        mkdir -- "$dest" || exit 1
        case $arc in
          *.zip|*.ZIP)
            if [ -x "$SYSTEMROOT/System32/tar.exe" ]; then "$SYSTEMROOT/System32/tar.exe" -xf "$arc" -C "$dest"
            elif command -v unzip >/dev/null 2>&1; then unzip -q "$arc" -d "$dest"
            else rmdir -- "$dest"; exit 127; fi ;;
          [A-Za-z]:*) tar --force-local -xf "$arc" -C "$dest" ;;
          *) tar -xf "$arc" -C "$dest" ;;
        esac
        """

    /// What a failed compress / extract run means: the scripts' own exit codes, else the
    /// tool's error output.
    public static func failureMessage(status: Int32, stderr: String, archive: String, extracting: Bool) -> String {
        switch status {
        case 3 where !extracting: return L("“\(archive)”已存在")
        case 4 where !extracting: return L("不支持的压缩格式：\(archive)")
        case 127: return extracting ? L("没有 unzip 命令") : L("没有 zip 命令（可改用 .tar.gz）")
        default: return stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Args: paths. Prints `KiB<TAB>path` per path.
    public static let diskUsageScript = #"du -sk -- "$@""#

    /// Bytes per path from `du -sk` output.
    public static func parseDiskUsage(_ out: String) -> [String: UInt64] {
        var r: [String: UInt64] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = UInt64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            r[FileSearch.path(parts[1])] = kb * 1024
        }
        return r
    }

    /// A display form of the command, for the status line's background commands.
    public static func describe(_ verb: String, _ items: [String]) -> String {
        verb + " " + items.map { ($0 as NSString).lastPathComponent }.joined(separator: " ")
    }
}
