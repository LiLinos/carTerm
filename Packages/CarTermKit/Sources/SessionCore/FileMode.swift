/// Permission bits for the files panel's "权限…" dialog (technical-design.md §6.4).
public enum FileMode {
    /// New mode for an item: its setuid/setgid/sticky bits are kept, rwx bits replaced.
    /// File-type bits are never sent (SETSTAT / chmod take the low 12 bits).
    public static func applying(_ rwx: UInt32, to old: UInt32) -> UInt32 {
        (old & 0o7000) | (rwx & 0o777)
    }

    /// "755" or "0755"; nil if not 3–4 octal digits. Returns the rwx part only.
    public static func parseOctal(_ s: String) -> UInt32? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard (3...4).contains(t.count), t.allSatisfy({ ("0"..."7").contains($0) }),
              let v = UInt32(t, radix: 8) else { return nil }
        return v & 0o777
    }

    public static func octal(_ mode: UInt32) -> String {
        let s = String(mode & 0o777, radix: 8)
        return String(repeating: "0", count: max(0, 3 - s.count)) + s
    }

    /// `rwxr-xr-x`.
    public static func symbolic(_ mode: UInt32) -> String {
        let chars: [Character] = ["r", "w", "x"]
        return String((0..<9).map { i in mode & (0o400 >> UInt32(i)) != 0 ? chars[i % 3] : "-" })
    }
}
