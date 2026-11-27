import Foundation

/// Matching for the command palette (technical-design.md §13 命令面板): what the user typed
/// against an item's title, as text, as a subsequence, or by pinyin (full or initials) for
/// Chinese titles.
public struct PaletteKey: Sendable {
    public let text: String
    /// Pinyin syllables of the title (Chinese characters spelled out, other words kept).
    public let syllables: [String]
    public let pinyin: String
    public let initials: String

    public init(_ title: String) {
        text = title.lowercased()
        guard title.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else {
            syllables = []; pinyin = ""; initials = ""; return
        }
        let m = NSMutableString(string: title)
        CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
        syllables = (m as String).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        pinyin = syllables.joined()
        initials = String(syllables.compactMap(\.first))
    }
}

public enum PaletteMatcher {
    /// Higher is better; nil: no match. Spaces in the query are ignored.
    public static func score(_ query: String, _ key: PaletteKey) -> Int? {
        let q = query.lowercased().filter { !$0.isWhitespace }
        guard !q.isEmpty else { return 0 }
        let text = key.text.filter { !$0.isWhitespace }
        if let r = text.range(of: q) {
            let at = text.distance(from: text.startIndex, to: r.lowerBound)
            return 1000 - min(at, 50) * 4 - min(text.count - q.count, 50) + (at == 0 ? 50 : 0)
        }
        if !key.initials.isEmpty, key.initials.hasPrefix(q) { return 800 - min(key.initials.count - q.count, 50) }
        if !key.pinyin.isEmpty, let r = key.pinyin.range(of: q) {
            let at = key.pinyin.distance(from: key.pinyin.startIndex, to: r.lowerBound)
            return 700 - min(at, 50) * 2
        }
        if !key.initials.isEmpty, key.initials.contains(q) { return 650 }
        if let s = subsequence(q, key.text) { return 300 + s }
        if !key.syllables.isEmpty, syllableInitials(q, key.syllables) { return 250 }
        return nil
    }

    /// Every query character in order; bonuses for runs and word starts, a cost for gaps.
    static func subsequence(_ q: String, _ text: String) -> Int? {
        let t = Array(text), qs = Array(q)
        var i = 0, score = 0, last = -2
        for c in qs {
            while i < t.count, t[i] != c { i += 1 }
            guard i < t.count else { return nil }
            if i == last + 1 { score += 10 }
            if i == 0 || " /›-_.:（(".contains(t[i - 1]) { score += 8 }  // l10n: ignore (word breaks)
            score -= min(i - last - 1, 10)
            last = i
            i += 1
        }
        return max(score, 0)
    }

    /// Mixed pinyin: each query part starts a syllable, in order (`xjbiao` → xin jian biao…).
    static func syllableInitials(_ q: String, _ syllables: [String]) -> Bool {
        var rest = Substring(q), k = 0
        while !rest.isEmpty {
            guard k < syllables.count else { return false }
            let s = syllables[k]
            if rest.hasPrefix(s) { rest = rest.dropFirst(s.count) }
            else if rest.first == s.first { rest = rest.dropFirst() }
            k += 1
        }
        return true
    }
}
