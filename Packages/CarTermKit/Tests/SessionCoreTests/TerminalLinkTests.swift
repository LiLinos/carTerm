import Foundation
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

    /// The paths tried for a click on `needle` in row `index`, in order.
    func tried(_ rows: [String], _ index: Int, at needle: String, columns: Int = 40, reported: String? = nil) -> [String] {
        let prefix = rows[index].range(of: needle).map { String(rows[index][..<$0.lowerBound]) } ?? ""
        let cells = prefix.reduce(0) { $0 + TerminalLink.cellWidth($1) }
        return TerminalLink.readings(rows: rows, index: index, column: cells, columns: columns, reported: reported).flatMap { l -> [String] in
            if case .path(let c, let line, _) = l { return c.map { p in line.map { "\(p):\($0)" } ?? p } }
            return ["url"]
        }
    }

    @Test func wrappedPaths() {
        // Cut at the right edge (40 columns), as Claude Code wraps: joined first, from either row.
        let cut = ["  /Users/me/proj/app/docs/technical-des", "  ign.md:12 has it"]
        #expect(tried(cut, 0, at: "proj").first == "/Users/me/proj/app/docs/technical-design.md:12")
        #expect(tried(cut, 1, at: "ign").first == "/Users/me/proj/app/docs/technical-design.md:12")
        // An unrelated short row above the cut one is left out.
        #expect(tried(["no/such.txt", "/Users/me/proj/app/docs/technical-design", ".md"], 2, at: "md").first
                == "/Users/me/proj/app/docs/technical-design.md")
        // Over three rows, and in a box.
        let three = ["│ /Users/me/aaaaaaaaaaaaaaaaaaaaaaaaaa │", "│ bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb │", "│ /c.txt                               │"]
        let whole = "/Users/me/" + String(repeating: "a", count: 26) + String(repeating: "b", count: 36) + "/c.txt"
        for (i, n) in ["Users", "bbb", "c.txt"].enumerated() { #expect(tried(three, i, at: n).first == whole) }
        // A listing, one short name a row: the name itself first.
        #expect(tried(["foo", "bar"], 0, at: "foo").first == "foo")
        // Words in the middle of a row are joined with nothing.
        #expect(tried(["see docs/a.md for it", "x"], 0, at: "docs") == ["docs/a.md"])
    }

    @Test func chineseAroundPaths() {
        #expect(tried(["写在docs/x.md里了"], 0, at: "docs") == ["写在docs/x.md里了", "docs/x.md"])
        #expect(tried(["见 src/中文.c:3 处"], 0, at: "src").first == "src/中文.c:3")
        #expect(tried(["plain"], 0, at: "plain", reported: "./my dir/plain") == ["plain", "./my dir/plain"])
        #expect(tried(["go to https://a.com/b"], 0, at: "a.com") == ["url"])
        #expect(tried(["a  b"], 0, at: "  ") == [])
    }

    /// The service on a server reads them itself (§23.7): its tests check what it makes of the same.
    @Test func forTheService() throws {
        struct Case: Codable, Equatable { var rows: [String], index, column, columns: Int, `is`: [String] }
        var cases: [Case] = []
        func add(_ rows: [String], _ index: Int = 0, at needle: String, columns: Int = 40) {
            let row = rows[index], column = TerminalLink.width(of: String(row[..<row.range(of: needle)!.lowerBound]))
            let l = TerminalLink.readings(rows: rows, index: index, column: column, columns: columns).flatMap { l -> [String] in
                guard case .path(let c, let line, _) = l else { return ["url"] }
                return c.map { p in line.map { "\(p) @\($0)" } ?? p }
            }
            cases.append(.init(rows: rows, index: index, column: column, columns: columns, is: l))
        }
        for (row, needle) in [("src/main.c:42:5: error: expected ';'", "main"), ("  --> src/lib.rs:10:3", "lib.rs"), ("./cmd/app/main.go:12: undefined: x", "cmd"), ("README.md:7:## Install", "README"),
                              ("src/app.ts(10,5): error TS2304", "app"), ("src/app.ts(10): x", "app"), ("src/app.ts(x): x", "app"), (#"  File "/srv/app/train.py", line 88, in <module>"#, "train"), ("drwxr-xr-x  5 me staff  160 Nov 27 10:02 docs", "docs"),
                              ("see ~/notes/todo.txt.", "notes"), ("modified:   App/Sources/MainMenu.swift", "Sources"), ("--- a/docs/x.md", "docs"), ("cp=/etc/ssh/sshd_config", "/etc"), ("写在docs/x.md里了", "docs"),
                              ("见 src/中文.c:3 处", "src"), ("错误：src/中文.c:3:1 不对", "文.c"), ("go to https://a.com/b", "a.com"), ("docs: https://example.com/a?b=1&c=(2)). more", "example"), ("took 12:30 total", "12"),
                              ("ls --color=auto", "--color"), ("a  b", "  "), ("ok ... done", "..."), ("~user/x ~/y", "user"), ("me@nas:/srv/app", "srv"), ("a:b:3:4", "a"), ("e\u{301}te\u{301}/x.c:1", "x.c"), ("👍 out/a.png", "out"), ("file:///tmp/x%20y.txt", "tmp")] {
            add([row], at: needle, columns: 80)
        }
        let cut = ["  /Users/me/proj/app/docs/technical-des", "  ign.md:12 has it"]
        add(cut, 0, at: "proj"); add(cut, 1, at: "ign")
        add(["no/such.txt", "/Users/me/proj/app/docs/technical-design", ".md"], 2, at: "md")
        let three = ["│ /Users/me/aaaaaaaaaaaaaaaaaaaaaaaaaa │", "│ bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb │", "│ /c.txt                               │"]
        for (i, n) in ["Users", "bbb", "c.txt"].enumerated() { add(three, i, at: n) }
        add(["foo", "bar"], at: "foo"); add(["see docs/a.md for it", "x"], at: "docs"); add(["/srv/项目/很长的名字/再长一点的名字/文", "件.txt:9"], 1, at: "txt")
        try Shared.check(cases, "links.json")
    }

    @Test func tmuxPaneDirectory() {
        let out = "7\t0\ton\tbottom\t1 0 0 9 9 /other\n"
            + "42\t0\ton\ttop\t0 0 0 49 20 /srv/left\t1 51 0 99 20 /srv/my right\n"
            + "43\t1\ton\tbottom\t0 0 0 49 20 /a\t1 0 0 99 20 /zoomed\n"
        #expect(TmuxClientPanes.directory(in: out, client: 42, row: 1, column: 3) == "/srv/left")
        #expect(TmuxClientPanes.directory(in: out, client: 42, row: 21, column: 60) == "/srv/my right")
        #expect(TmuxClientPanes.directory(in: out, client: 42, row: 0, column: 3) == "/srv/my right")   // the status line
        #expect(TmuxClientPanes.directory(in: out, client: 43, row: 1, column: 3) == "/zoomed")
        #expect(TmuxClientPanes.directory(in: out, client: 1, row: 1, column: 3) == nil)
        #expect(TmuxClientPanes.arguments(client: ["tmux", "-u", "-L", "x", "-f", "/c", "attach", "-t", "-S"]).prefix(4) == ["-u", "-L", "x", "list-clients"])
        #expect(TmuxClientPanes.detach(client: ["tmux", "-S", "/s", "attach"], tty: "/dev/ttys005") == ["-S", "/s", "detach-client", "-t", "/dev/ttys005"])
    }

    @Test func notLinks() {
        #expect(link("took 12:30 total", at: "12") == nil)
        #expect(link("ls --color=auto", at: "--color") == nil)
        #expect(link("a    b", at: "    ", offset: 1) == nil)        // a blank
        #expect(link("short", at: "", offset: 40) == nil)            // past the end
        #expect(link("ok ... done", at: "...") == nil)
    }

    @Test func linksThatProgramsMake() {
        #expect(TerminalLink.reported("mailto:me@example.com") == .url("mailto:me@example.com"))
        #expect(TerminalLink.reported("vscode://file/srv/a.c") == .url("vscode://file/srv/a.c"))
        #expect(TerminalLink.reported("HTTPS://example.com") == .url("HTTPS://example.com"))
        #expect(TerminalLink.reported("file:///tmp/x%20y.txt") == path("/tmp/x y.txt"))
        #expect(TerminalLink.reported("main.c:12:3") == path("main.c", 12, 3))
        #expect(TerminalLink.reported("./src/a.c") == path("./src/a.c"))
    }

    /// The text of a link is an address, and the link leads to another server.
    @Test func linksInDisguise() {
        func shown(_ row: String, at text: String, link: String, columns: Int = 80) -> String? {
            let c = TerminalLink.width(of: String(row[..<row.range(of: text)!.lowerBound]))
            return TerminalLink.disguise(of: link, on: [row], index: 0, column: c, columns: columns)
        }
        #expect(shown("登录 https://github.com/login 完成", at: "github", link: "https://github.com.evil.example/login") == "https://github.com/login")
        #expect(shown("see www.example.com", at: "www", link: "https://evil.example") == "www.example.com")
        // The same server, whatever the page; and text that is no address.
        #expect(shown("see https://github.com/a", at: "github", link: "https://www.GitHub.com/b?utm=1") == nil)
        #expect(shown("PR #12 merged", at: "#12", link: "https://github.com/a/pull/12") == nil)
        #expect(shown("docs/a.md:3", at: "docs", link: "https://example.com") == nil)
        // Cut at the right edge.
        #expect(shown("at https://git", at: "https", link: "https://github.com/a", columns: 14) == nil)
        #expect(shown("at https://git", at: "https", link: "https://github.com/a") == "https://git")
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

/// Examples that the service checks as well; written anew when they were behind.
enum Shared {
    static func check<T: Codable & Equatable>(_ now: T, _ name: String) throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../Service/tests/" + name).standardizedFileURL
        guard (try? JSONDecoder().decode(T.self, from: Data(contentsOf: file))) != now else { return }
        let j = JSONEncoder()
        j.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (j.encode(now) + Data("\n".utf8)).write(to: file)
        Issue.record("Service/tests/\(name) was behind; it is written anew: run Service/build.sh test")
    }
}
