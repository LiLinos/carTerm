import Testing
@testable import SessionCore

@Suite struct NameFilterTests {
    @Test func emptyMeansNoFilter() {
        #expect(NameFilter("") == nil)
        #expect(NameFilter("   ") == nil)
    }

    @Test func substringIgnoresCase() {
        let f = NameFilter("log")!
        #expect(f.matches("nginx.LOG"))
        #expect(f.matches("Logs"))
        #expect(!f.matches("lgo"))
        #expect(NameFilter("报告")!.matches("周报告.md"))
    }

    @Test func wildcardsMatchWholeName() {
        let f = NameFilter("*.log")!
        #expect(f.matches("app.log"))
        #expect(f.matches("APP.LOG"))
        #expect(!f.matches("app.log.1"))
        let q = NameFilter("v?.txt")!
        #expect(q.matches("v1.txt"))
        #expect(!q.matches("v10.txt"))
        #expect(NameFilter("a[b]*")!.matches("a[b]c"))   // brackets are literal
    }
}
