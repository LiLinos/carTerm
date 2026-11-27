import Testing
@testable import SessionCore

/// ⌘-click on terminal text (technical-design.md §13 ⌘ 点击路径).
@Suite struct TerminalLinkTests {
    /// The link under the first cell of `needle` in `row`.
    func link(_ row: String, at needle: String, offset: Int = 0) -> TerminalLink? {
        let prefix = row.range(of: needle).map { String(row[..<$0.lowerBound]) } ?? ""
        let cells = prefix.reduce(0) { $0 + TerminalLink.cellWidth($1) }
        return TerminalLink.at(column: cells + offset, in: row)
    }

    func path(_ p: String, _ line: Int? = nil, _ column: Int? = nil) -> TerminalLink {
        .path(candidates: [p], line: line, column: column)
    }

    @Test func compilerAndGrepOutput() {
        #expect(link("src/main.c:42:5: error: expected ';'", at: "main") == path("src/main.c", 42, 5))
        #expect(link("  --> src/lib.rs:10:3", at: "lib.rs") == path("src/lib.rs", 10, 3))
        #expect(link("./cmd/app/main.go:12: undefined: x", at: "cmd", offset: 2) == path("./cmd/app/main.go", 12))
        #expect(link("README.md:7:## Install", at: "README") == path("README.md", 7))
        #expect(link("src/app.ts(10,5): error TS2304", at: "app") == path("src/app.ts", 10, 5))
        #expect(link(#"  File "/srv/app/train.py", line 88, in <module>"#, at: "train") == path("/srv/app/train.py", 88))
    }

    @Test func plainPathsAndListings() {
        #expect(link("drwxr-xr-x  5 me staff  160 Nov 27 10:02 docs", at: "docs") == path("docs"))
        #expect(link("see ~/notes/todo.txt.", at: "notes") == path("~/notes/todo.txt"))
        #expect(link("modified:   App/Sources/MainMenu.swift", at: "Sources") == path("App/Sources/MainMenu.swift"))
        #expect(link("--- a/docs/x.md", at: "docs") == .path(candidates: ["a/docs/x.md", "docs/x.md"], line: nil, column: nil))
        #expect(link("cp=/etc/ssh/sshd_config", at: "/etc") == path("/etc/ssh/sshd_config"))
    }

    @Test func notLinks() {
        #expect(link("took 12:30 total", at: "12") == nil)
        #expect(link("ls --color=auto", at: "--color") == nil)
        #expect(link("a    b", at: "    ", offset: 1) == nil)        // a blank
        #expect(link("short", at: "", offset: 40) == nil)            // past the end
        #expect(link("ok ... done", at: "...") == nil)
    }

    @Test func resolvingOnTheHost() {
        #expect(TerminalLink.resolve("src/../lib/./a.c", base: "/srv/app", home: "/home/me") == "/srv/app/lib/a.c")
        #expect(TerminalLink.resolve("~/notes", base: nil, home: "/home/me") == "/home/me/notes")
        #expect(TerminalLink.resolve("~", base: nil, home: "/root") == "/root")
        #expect(TerminalLink.resolve("/etc//hosts", base: nil, home: nil) == "/etc/hosts")
        #expect(TerminalLink.resolve("../../..", base: "/a", home: nil) == "/")
        #expect(TerminalLink.resolve("x", base: nil, home: "/h") == nil)
        #expect(TerminalLink.resolve("~/x", base: "/srv", home: nil) == nil)
    }

    @Test func urlsAndWideCharacters() {
        #expect(link("docs: https://example.com/a?b=1&c=(2)). more", at: "example") == .url("https://example.com/a?b=1&c=(2"))
        // Wide characters take two cells: the path after them is still found.
        #expect(link("错误：src/中文.c:3:1 不对", at: "src") == path("src/中文.c", 3, 1))
        #expect(link("错误：src/中文.c:3:1 不对", at: "文.c") == path("src/中文.c", 3, 1))
        #expect(TerminalLink.parse("file:///tmp/x%20y.txt") == path("/tmp/x y.txt"))
        #expect(TerminalLink.parse("/var/log/syslog") == path("/var/log/syslog"))
    }
}
