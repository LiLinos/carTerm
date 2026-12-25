import Foundation

/// How the files panel colours an entry (technical-design.md §6 文件树着色). Follows GNU
/// dircolors' defaults so the tree matches `ls --color` in the terminal; the colours come
/// from the theme's ANSI palette.
public enum FileKind: Equatable, Sendable {
    case directory, symlink, brokenSymlink, executable, archive, image, video, audio, plain

    /// ANSI palette index (bright variants, as `ls` uses bold), nil = normal text.
    public var ansiIndex: Int? {
        switch self {
        case .directory: 12          // blue
        case .symlink: 14            // cyan
        case .brokenSymlink: 9       // red
        case .executable: 10         // green
        case .archive: 9             // red
        case .image, .video: 13      // magenta
        case .audio: 6               // cyan (dircolors: 00;36)
        case .plain: nil
        }
    }

    static let archives: Set<String> = [
        "tar", "tgz", "gz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst", "lz", "lz4", "lzma", "tlz",
        "zip", "7z", "rar", "jar", "war", "ear", "deb", "rpm", "apk", "dmg", "iso", "cpio", "z", "Z",
    ]
    static let images: Set<String> = [
        "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "svg", "ico", "heic", "heif", "avif", "psd", "xcf",
    ]
    static let videos: Set<String> = ["mp4", "m4v", "mkv", "mov", "avi", "webm", "flv", "wmv", "mpg", "mpeg", "ts"]
    static let audios: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "ogg", "oga", "opus", "wma", "aiff"]

    /// What there is to look at rather than to read, and Quick Look shows (§14.9): pictures,
    /// PDF, recordings, Office documents.
    public static func isForLooking(_ name: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "svg", "ico", "heic", "heif", "avif", "psd", "pdf",
         "mp4", "m4v", "mov", "mp3", "m4a", "aac", "flac", "wav", "aiff", "doc", "docx", "xls", "xlsx", "ppt", "pptx"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    /// `permissions` is the full st_mode (or nil when the server did not say).
    public static func classify(name: String, isDirectory: Bool, isSymlink: Bool, linkResolved: Bool,
                                permissions: UInt32?) -> FileKind {
        if isSymlink { return linkResolved ? .symlink : .brokenSymlink }
        if isDirectory { return .directory }
        let ext = (name as NSString).pathExtension
        let lower = ext.lowercased()
        if archives.contains(lower) || archives.contains(ext) { return .archive }
        if images.contains(lower) { return .image }
        if videos.contains(lower) { return .video }
        if audios.contains(lower) { return .audio }
        if let p = permissions, p & 0o111 != 0 { return .executable }
        return .plain
    }

    /// Dot files are shown dimmed (they are only listed when hidden files are shown).
    public static func isHidden(_ name: String) -> Bool { name.hasPrefix(".") && name != "." && name != ".." }
}
