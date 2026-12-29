import CryptoKit
import Foundation

/// Pictures for the page on a phone (technical-design.md §21.10), by their content: a program
/// that draws one again and again, as Claude Code does when it scrolls, has it here once.
public final class TerminalPictures: @unchecked Sendable {
    public static let shared = TerminalPictures()
    init(room: Int = 32 << 20) { self.room = room }

    private let lock = NSLock()
    private let room: Int
    private var kept: [String: (data: Data, used: Int)] = [:]
    private var bytes = 0, clock = 0
    private var _isOn = false

    /// Whether a phone may ask: otherwise nothing is looked for, and nothing kept.
    public var isOn: Bool {
        get { lock.withLock { _isOn } }
        set { lock.withLock { _isOn = newValue; if !newValue { kept = [:]; bytes = 0 } } }
    }

    public static func name(_ d: Data) -> String { SHA256.hash(data: d).prefix(16).map { String(format: "%02x", $0) }.joined() }

    /// Its name.
    public func add(_ d: Data) -> String {
        let name = Self.name(d)
        lock.withLock {
            guard _isOn else { return }
            clock += 1
            if kept[name] == nil { bytes += d.count }
            kept[name] = (d, clock)
            while bytes > room, kept.count > 1, let old = kept.min(by: { $0.value.used < $1.value.used }) {
                kept[old.key] = nil
                bytes -= old.value.data.count
            }
        }
        return name
    }

    public func data(_ name: String) -> Data? {
        lock.withLock {
            guard let d = kept[name]?.data else { return nil }
            clock += 1
            kept[name] = (d, clock)
            return d
        }
    }
}

/// Takes the pictures out of a terminal's output: those of the kitty graphics protocol that are
/// shown by placeholder characters in the text, sent as PNG in the output itself. The phone gets
/// a note in place of each, `OSC 7599 ; number ; name ; columns ; rows ; width ; height`.
/// Others are left out: the phone could not show them.
struct PictureFilter {
    private let store: TerminalPictures
    init(store: TerminalPictures = .shared) { self.store = store }

    private struct Known { var name: String; var width, height: Int }
    /// By the numbers the program gave them.
    private var known: [UInt32: Known] = [:]
    private var notes: [UInt32: Data] = [:]
    /// Of what is shown now, for a phone that has just come.
    var allNotes: Data { notes.keys.sorted().reduce(into: Data()) { $0 += notes[$1]! } }

    /// ESC, or ESC _, at the end of the last piece: it may be the beginning of one.
    private var tail = Data()
    /// Within a sequence: what there is of it. Too long: thrown away up to its end.
    private var body: Data?
    private var escaped = false, tooLong = false
    private static let longest = 24 << 20

    /// A picture that comes in several sequences; without a number: one that is not for us.
    private var coming: (number: UInt32, keys: [Character: Int], text: Data)?

    /// What the phone gets of the next piece of output; nil: all of it.
    mutating func take(_ piece: UnsafeRawBufferPointer) -> Data? {
        guard piece.count > 0 else { return nil }
        if !tail.isEmpty {
            let all = tail + Data(piece)
            tail = Data()
            return all.withUnsafeBytes { take($0) } ?? all
        }
        var out = Data(), from = 0, i = 0, changed = body != nil
        func escape(_ i: Int) -> Int? {
            guard i < piece.count, let p = memchr(piece.baseAddress! + i, 0x1B, piece.count - i) else { return nil }
            return UnsafeRawPointer(p) - piece.baseAddress!
        }
        while i < piece.count {
            if body != nil {
                if escaped {
                    escaped = false
                    // ESC \ ends it, and so does any other sequence.
                    let ends = piece[i] == 0x5C, b = body!
                    body = nil
                    if ends { i += 1; if !tooLong, let note = finish(b) { out += note } } else { out.append(0x1B) }
                    tooLong = false
                    from = i
                    continue
                }
                let e = escape(i) ?? piece.count
                if body!.count + e - i > Self.longest { tooLong = true; body = Data() }
                if !tooLong { body!.append(contentsOf: piece[i..<e]) }
                escaped = e < piece.count
                i = e + 1
                from = piece.count
                continue
            }
            guard let e = escape(i) else { break }
            if e + 1 == piece.count || e + 2 == piece.count && piece[e + 1] == 0x5F {
                out.append(contentsOf: piece[from..<e])
                tail = Data(piece[e...])
                return out
            }
            if piece[e + 1] == 0x5F, piece[e + 2] == 0x47 {                 // _G
                out.append(contentsOf: piece[from..<e])
                body = Data()
                changed = true
                i = e + 3
                from = piece.count
            } else { i = e + 1 }
        }
        guard changed else { return nil }
        if from < piece.count { out.append(contentsOf: piece[from...]) }
        return out
    }

    private mutating func finish(_ b: Data) -> Data? {
        let semicolon = b.firstIndex(of: 0x3B) ?? b.endIndex
        var keys: [Character: Int] = [:], action: Character = "t", way: Character = "d", what: Character = "a", zipped = false, begins = false
        for part in String(decoding: b[..<semicolon], as: UTF8.self).split(separator: ",") {
            guard let k = part.first, part.dropFirst().first == "=" else { continue }
            let v = part.dropFirst(2)
            switch k {
            case "a": action = v.first ?? "t"; begins = true
            case "t": way = v.first ?? "d"
            case "d": what = v.first ?? "a"
            case "o": zipped = true
            case "f": keys[k] = Int(v); begins = true
            default: keys[k] = Int(v)
            }
        }
        let text = b[min(semicolon + 1, b.endIndex)...], more = keys["m"] == 1
        if !begins, var c = coming {
            coming = nil                    // so that adding to the text does not copy it
            if c.number != 0, c.text.count + text.count <= Self.longest { c.text += text } else { c.number = 0; c.text = Data() }
            if more { coming = c; return nil }
            return shown(c)
        }
        coming = nil
        let number = UInt32(clamping: keys["i"] ?? 0)
        switch action {
        case "t", "T":
            keys["U"] = action == "T" ? keys["U"] : 0
            let c = (number: keys["f"] == 100 && way == "d" && !zipped ? number : 0, keys: keys, text: Data(text))
            if more { coming = c; return nil }
            return shown(c)
        case "p": return place(number, keys)
        case "d":
            // The capital letter: and its data. Others do not touch those shown by placeholders.
            if what == "i" || what == "I" { notes[number] = nil }
            if what == "I" { known[number] = nil }
            return nil
        default: return nil
        }
    }

    private mutating func shown(_ c: (number: UInt32, keys: [Character: Int], text: Data)) -> Data? {
        guard c.number != 0, let d = Data(base64Encoded: c.text, options: .ignoreUnknownCharacters), let size = Self.size(ofPNG: d) else { return nil }
        if known.count > 500 { known = [:]; notes = [:] }
        known[c.number] = Known(name: store.add(d), width: size.width, height: size.height)
        notes[c.number] = nil
        return place(c.number, c.keys)
    }

    private mutating func place(_ number: UInt32, _ keys: [Character: Int]) -> Data? {
        guard keys["U"] == 1, let k = known[number], let c = keys["c"], let r = keys["r"], c > 0, r > 0 else { return nil }
        let note = Data("\u{1B}]7599;\(number);\(k.name);\(c);\(r);\(k.width);\(k.height)\u{1B}\\".utf8)
        notes[number] = note
        return note
    }

    static func size(ofPNG d: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](d.prefix(24))
        guard b.count == 24, b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
        let n = { (i: Int) in Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        return n(16) > 0 && n(20) > 0 ? (n(16), n(20)) : nil
    }
}
