import Testing
@testable import SessionCore

/// The command palette's matching (technical-design.md §13 命令面板).
@Suite struct PaletteMatchTests {
    func score(_ q: String, _ title: String) -> Int? { PaletteMatcher.score(q, PaletteKey(title)) }

    @Test func textAndSubsequence() {
        #expect(score("文件面板", "显示/隐藏文件面板") != nil)
        #expect(score("new tab", "New Tab")! > score("new tab", "New Local Tab") ?? 0)
        #expect(score("nas", "debian_NAS") != nil)
        #expect(score("ntab", "New Tab") != nil)                 // subsequence
        #expect(score("xyz", "New Tab") == nil)
        #expect(score("", "anything") == 0)
        // At the start beats in the middle.
        #expect(score("split", "Split Right")! > score("split", "Equalize Splits")!)
    }

    @Test func pinyin() {
        #expect(score("xjbq", "新建标签页") != nil)               // initials
        #expect(score("xinjian", "新建标签页") != nil)            // full pinyin
        #expect(score("biaoqian", "关闭标签页") != nil)
        #expect(score("xjbiao", "新建标签页") != nil)             // mixed
        #expect(score("wjmb", "显示/隐藏文件面板") != nil)
        #expect(score("xjbq", "新建本地终端") == nil)
        // Typing the characters themselves ranks above pinyin.
        #expect(score("新建", "新建标签页")! > score("xj", "新建标签页")!)
    }
}
