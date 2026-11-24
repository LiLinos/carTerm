import CoreText
import Foundation

/// Fonts for the terminal (technical-design.md §4.4).
public enum TerminalFonts {
    /// Registers the fonts shipped in `<bundle>/fonts` for this process only, so ghostty's
    /// font discovery can find JetBrains Mono by name. Nothing is installed system-wide.
    /// Call before the first terminal config is built.
    @discardableResult
    public static func registerBundled(in bundle: Bundle = .main) -> Int {
        let urls = (bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "fonts") ?? [])
        // One file at a time: synchronous, so the fonts exist before the first config.
        // "Already registered" (a second call) counts as usable.
        return urls.reduce(0) { n, url in
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return n + 1 }
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? 0
            return code == CTFontManagerError.alreadyRegistered.rawValue ? n + 1 : n
        }
    }

    /// A Chinese font family offered in settings.
    public struct CJKFamily: Equatable, Sendable {
        public let family: String
        /// Name in the user's language, e.g. 宋体-简.
        public let localizedName: String
        /// Characters covered in U+4E00–9FFF and U+3400–4DBF.
        public let basic: Int
        public let extensionA: Int
        public let serif: Bool
    }

    /// Complete enough to never fall back for common text: nearly all of the basic block
    /// (Songti SC has 20902 of 20992; only post-2005 additions are missing) and of Extension
    /// A. Traditional-only families and bitmap fonts are left out.
    public static func qualifies(family: String, basic: Int, extensionA: Int) -> Bool {
        guard basic >= 20_900, extensionA >= 6_500 else { return false }
        let lower = family.lowercased()
        if lower.contains("bitmap") { return false }
        return ![" tc", " hk", " mo"].contains { lower.hasSuffix($0) }
    }

    /// Installed Chinese families that qualify, serif first. Takes a moment (reads every
    /// font's character set): call off the main thread.
    public static func completeCJKFamilies() -> [CJKFamily] {
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        let descriptors = (CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor]) ?? []
        var seen = Set<String>()
        var out: [CJKFamily] = []
        for d in descriptors {
            guard let langs = CTFontDescriptorCopyAttribute(d, kCTFontLanguagesAttribute) as? [String],
                  langs.contains(where: { $0.hasPrefix("zh") }),
                  let family = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String,
                  seen.insert(family).inserted else { continue }
            let font = CTFontCreateWithFontDescriptor(d, 12, nil)
            let set = CTFontCopyCharacterSet(font)
            func count(_ r: ClosedRange<UInt32>) -> Int {
                r.reduce(0) { $0 + (CFCharacterSetIsLongCharacterMember(set, $1) ? 1 : 0) }
            }
            let basic = count(0x4E00...0x9FFF), extA = count(0x3400...0x4DBF)
            guard qualifies(family: family, basic: basic, extensionA: extA) else { continue }
            let cls = (CTFontGetSymbolicTraits(font).rawValue & CTFontSymbolicTraits.traitClassMask.rawValue) >> 28
            // CTFontStylisticClass: 1–5 are the serif classes.
            let serif = (1...5).contains(cls)
            let local = CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil) as String? ?? family
            out.append(CJKFamily(family: family, localizedName: local, basic: basic, extensionA: extA, serif: serif))
        }
        return out.sorted { a, b in
            if a.family == TerminalConfig.defaultCJKFontFamily { return true }
            if b.family == TerminalConfig.defaultCJKFontFamily { return false }
            if a.serif != b.serif { return a.serif }
            return a.family < b.family
        }
    }
}
