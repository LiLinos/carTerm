import Foundation

/// Text or not, from the first bytes of a file (technical-design.md §6.4): decides whether a
/// double-click opens the editor or the Mac's default app.
public enum FileSniff {
    /// How much of the file to read.
    public static let prefixLength = 8192

    /// NUL bytes, or the header of a common binary format. Text in any 8-bit encoding (UTF-8,
    /// GBK, Latin-1) has no NUL bytes, so it stays text.
    public static func isBinary(_ prefix: Data) -> Bool {
        let head = prefix.prefix(prefixLength)
        if head.contains(0) { return true }
        let b = [UInt8](head.prefix(16))
        func starts(_ magic: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + magic.count && Array(b[offset..<offset + magic.count]) == magic
        }
        let magics: [[UInt8]] = [
            Array("%PDF-".utf8),
            [0x89, 0x50, 0x4E, 0x47],             // PNG
            [0xFF, 0xD8, 0xFF],                   // JPEG
            Array("GIF8".utf8),
            [0x49, 0x49, 0x2A, 0x00], [0x4D, 0x4D, 0x00, 0x2A],   // TIFF
            [0x50, 0x4B, 0x03, 0x04],             // zip (and docx, jar, …)
            [0x1F, 0x8B],                         // gzip
            [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00], // xz
            Array("BZh".utf8),
            [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], // 7z
            [0x7F, 0x45, 0x4C, 0x46],             // ELF
            [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xCA, 0xFE, 0xBA, 0xBE],  // Mach-O, fat / class
            Array("SQLite format 3".utf8),
        ]
        if magics.contains(where: { starts($0) }) { return true }
        // RIFF....WEBP / WAVE / AVI, and ISO media (….ftyp: mp4, mov, heic).
        if starts(Array("RIFF".utf8)) { return true }
        if starts(Array("ftyp".utf8), at: 4) { return true }
        return false
    }
}
