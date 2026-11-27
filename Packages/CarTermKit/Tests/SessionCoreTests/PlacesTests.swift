import Foundation
import SSHControl
import Testing
@testable import SessionCore

/// Bookmarks with names and the recent directories (technical-design.md §6.4 收藏与最近).
@Suite struct PlacesTests {
    @Test func bookmarksMoveFromV1WithoutLosingAnything() throws {
        let d = InMemoryDefaults()
        d.set(try JSONEncoder().encode(["nas": ["/srv", "/data"]]), forKey: "bookmarks.v1")
        let s = SettingsStore(defaults: d)
        #expect(s.bookmarkEntries(for: "nas") == [Bookmark(path: "/srv"), Bookmark(path: "/data")])
        s.addBookmark("/srv/app", name: "  应用  ", for: "nas")
        #expect(s.bookmarkEntries(for: "nas").last == Bookmark(path: "/srv/app", name: "应用"))
        #expect(s.bookmarks(for: "nas") == ["/srv", "/data", "/srv/app"])
        // v1 is left as it was, for an older carTerm.
        #expect(d.data(forKey: "bookmarks.v1") == (try JSONEncoder().encode(["nas": ["/srv", "/data"]])))
    }

    @Test func namesTitlesAndOrder() {
        let s = SettingsStore(defaults: InMemoryDefaults())
        s.addBookmark("/srv/shop", for: "web")
        s.addBookmark("/var/log", name: "日志", for: "web")
        #expect(s.bookmarkEntries(for: "web").map(\.title) == ["shop", "日志"])
        s.addBookmark("/srv/shop", name: "网店", for: "web")      // existing: renamed in place
        #expect(s.bookmarkEntries(for: "web").map(\.title) == ["网店", "日志"])
        s.addBookmark("/srv/shop", name: " ", for: "web")         // blank: back to the folder name
        #expect(s.bookmarkEntries(for: "web").first == Bookmark(path: "/srv/shop"))
        s.setBookmarks(s.bookmarkEntries(for: "web").reversed(), for: "web")
        #expect(s.bookmarks(for: "web") == ["/var/log", "/srv/shop"])
        #expect(!s.toggleBookmark("/var/log", for: "web"))
        #expect(s.toggleBookmark("/opt", for: "web"))
        #expect(s.bookmarks(for: "web") == ["/srv/shop", "/opt"])
        #expect(Bookmark(path: "/").title == "/")
    }

    @Test func recentRanksByVisitsAndRecency() {
        let s = SettingsStore(defaults: InMemoryDefaults())
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86400
        for i in 0..<3 { s.recordVisit(host: "nas", path: "/srv", now: t0 + Double(i)) }   // often, a week ago
        s.recordVisit(host: "web", path: "/app", now: t0 + 7 * day)                     // once, now
        let now = t0 + 7 * day
        // 3 visits a week ago (half-life 3 days): 3 × 2^(-7/3) ≈ 0.6 < 1.
        #expect(s.recentDirectories(now: now).map(\.path) == ["/app", "/srv"])
        // The same three visits yesterday outweigh one today.
        let s2 = SettingsStore(defaults: InMemoryDefaults())
        for i in 0..<3 { s2.recordVisit(host: "nas", path: "/srv", now: t0 + 6 * day + Double(i)) }
        s2.recordVisit(host: "web", path: "/app", now: now)
        #expect(s2.recentDirectories(now: now).map(\.path) == ["/srv", "/app"])
        // A revisit adds to the decayed points.
        let r = s2.recentDirectories(now: now).first!
        #expect(abs(r.score(at: now) - 3 * pow(0.5, 1.0 / 3)) < 0.01)
    }

    @Test func atMostTenAndTheNewOneStays() {
        let s = SettingsStore(defaults: InMemoryDefaults())
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<10 {
            for _ in 0..<5 { s.recordVisit(host: "h", path: "/d\(i)", now: t0) }
        }
        s.recordVisit(host: "h", path: "/new", now: t0 + 1)
        let list = s.recentDirectories(now: t0 + 1)
        #expect(list.count == SettingsStore.recentLimit)
        #expect(list.contains { $0.path == "/new" })
        s.removeRecent(host: "h", path: "/new")
        #expect(!s.recentDirectories().contains { $0.path == "/new" })
        s.clearRecent()
        #expect(s.recentDirectories().isEmpty)
    }

    @Test func renamedAndDeletedConnectionsFollow() {
        let s = SettingsStore(defaults: InMemoryDefaults())
        s.saveHost(SavedHost(name: "old", hostName: "h.example"))
        s.addBookmark("/srv", name: "服务", for: "old")
        s.recordVisit(host: "old", path: "/srv")
        s.recordVisit(host: "other", path: "/x")
        s.saveHost(SavedHost(name: "new", hostName: "h.example"), replacing: "old")
        #expect(s.bookmarkEntries(for: "new") == [Bookmark(path: "/srv", name: "服务")])
        #expect(s.bookmarkEntries(for: "old").isEmpty)
        #expect(Set(s.recentDirectories().map(\.host)) == ["new", "other"])
        s.removeHost(named: "new")
        #expect(s.bookmarkEntries(for: "new").isEmpty)
        #expect(s.recentDirectories().map(\.host) == ["other"])
    }
}
