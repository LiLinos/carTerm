import AppKit

/// Paths dropped on a terminal become shell words typed at the prompt, like Terminal.app:
/// quoted when needed, separated by spaces, with a trailing space. No Return.
public enum DroppedPaths {
    /// Carries a path from carTerm's files panel. Remote rows are file promises with no
    /// local file URL, so the path travels in its own type.
    public static let pasteboardType = NSPasteboard.PasteboardType("dev.carterm.path")

    /// Types a terminal accepts in a drop.
    /// Images too (a screenshot's thumbnail, a picture dragged out of a browser carry no
    /// file): a server's terminal uploads them (`TerminalUpload`); others refuse them.
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [pasteboardType, .fileURL, .png, .tiff]

    public static func text(for paths: [String]) -> String {
        let words = paths.filter { !$0.isEmpty }.map(quote)
        return words.isEmpty ? "" : words.joined(separator: " ") + " "
    }

    /// Plain words stay bare; anything else is single-quoted (POSIX, `'` as `'\''`).
    public static func quote(_ s: String) -> String {
        if isOfWindows(s) { return quoteOfWindows(native(s)) }
        let safe = s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-+,:@%=".contains($0)) }
        return safe ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // Of Windows (technical-design.md §23.13).

    /// `/C:/Users/me/a`, as files there are called in carTerm. No other machine has such.
    static func isOfWindows(_ s: String) -> Bool {
        let b = Array(s.utf8.prefix(4))
        return b.count >= 3 && b[0] == 0x2F && (0x41...0x5A).contains(b[1] & 0xDF) && b[2] == 0x3A && (b.count == 3 || b[3] == 0x2F)
    }
    /// As the programs of its machine write it: `C:\Users\me\a`; others stay as they are.
    public static func native(_ s: String) -> String {
        guard isOfWindows(s) else { return s }
        let p = s.dropFirst().replacingOccurrences(of: "/", with: "\\")
        return p.count == 2 ? p + "\\" : p
    }
    /// Double quotes are what all of its shells know; `$` and a backtick only stay as they are in
    /// PowerShell's single ones.
    static func quoteOfWindows(_ s: String, always: Bool = false) -> String {
        if s.contains(where: { "$`".contains($0) }) { return "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        let safe = !always && s.allSatisfy { !$0.isWhitespace && !"&|<>^()[]{};,'%!@#=~+".contains($0) }
        return safe ? s : "\"\(s)\""
    }
    /// `cd` to a folder, for the shell in front.
    public static func cd(_ folder: String) -> String {
        "cd " + (isOfWindows(folder) ? quoteOfWindows(native(folder), always: true) : "'" + folder.replacingOccurrences(of: "'", with: "'\\''") + "'")
    }

    /// Paths on a drag pasteboard, one per item: our path type first, else a file URL.
    static func paths(on pb: NSPasteboard) -> [String] {
        (pb.pasteboardItems ?? []).compactMap { item in
            if let p = item.string(forType: pasteboardType) { return p }
            if let s = item.string(forType: .fileURL), let u = URL(string: s), u.isFileURL { return u.path }
            return nil
        }
    }
}

/// What a server's terminal takes instead of text (technical-design.md §6.4 本机文件、截图进
/// 服务器的终端): local files, or an image as PNG. The app uploads them and types the paths.
public enum TerminalUpload: Equatable, Sendable {
    case files([URL])
    case image(png: Data)

    /// From a drag or the clipboard: Finder files first, then an image. Paths from carTerm's
    /// own files panel are not here: they are on the host already. `pasting`: an image only
    /// when there is no text (text is pasted as text).
    /// Whether a drag carries something to upload, by its types alone: asked on every move
    /// of a drag, where reading (and converting) the image itself would be far too much.
    static func isOffered(on pb: NSPasteboard) -> Bool {
        guard let types = pb.types, !types.contains(DroppedPaths.pasteboardType) else { return false }
        return types.contains(.fileURL) || types.contains(.png) || types.contains(.tiff)
    }

    static func from(_ pb: NSPasteboard, pasting: Bool = false) -> TerminalUpload? {
        if pb.types?.contains(DroppedPaths.pasteboardType) == true { return nil }
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty { return .files(urls) }
        if pasting, pb.string(forType: .string) != nil { return nil }
        if let png = pb.data(forType: .png) { return .image(png: png) }
        if let tiff = pb.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return .image(png: png)
        }
        return nil
    }
}

