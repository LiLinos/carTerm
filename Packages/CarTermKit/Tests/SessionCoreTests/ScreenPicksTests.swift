import Testing
@testable import SessionCore

@Suite struct ScreenPicksTests {
    private func texts(_ rows: String..., columns: Int = 200) -> [String] {
        ScreenPicks.find(rows: rows, wraps: rows.map { _ in false }, columns: columns).map(\.text)
    }

    @Test func urls() {
        #expect(texts("[payment] timeout: https://pay.example.com/charge?id=4821&x=1") == ["https://pay.example.com/charge?id=4821&x=1"])
        #expect(texts("see (https://example.com/a), or [docs](https://example.com/b).") == ["https://example.com/a", "https://example.com/b"])
        #expect(texts("https://en.wikipedia.org/wiki/Foo_(bar)") == ["https://en.wikipedia.org/wiki/Foo_(bar)"])
        #expect(texts("打开https://example.com/x，然后重试；或者http://localhost:3000/里的") == ["https://example.com/x", "http://localhost:3000/"])
        #expect(texts("  ➜  Local:   http://localhost:5173/") == ["http://localhost:5173/"])
        #expect(texts("ssh://git@github.com:22/me/x.git") == ["ssh://git@github.com:22/me/x.git"])
        #expect(texts("nothing at https:// here") == [])
    }

    @Test func pathsWithSlashes() {
        #expect(texts("src/main.rs:12:5: error") == ["src/main.rs"])
        #expect(ScreenPicks.find(rows: ["src/main.rs:12:5: error"], wraps: [false], columns: 80) ==
                [ScreenPick(kind: .path, text: "src/main.rs", line: 12, column: 5, spans: [.init(row: 0, column: 0, length: 11)])])
        #expect(texts("  modified:   App/Sources/TabBarView.swift") == ["App/Sources/TabBarView.swift"])
        #expect(texts(#"  File "/usr/lib/python3.12/json/decoder.py", line 355, in raw_decode"#) == ["/usr/lib/python3.12/json/decoder.py"])
        #expect(texts("GET /api/products 200 12ms") == ["/api/products"])
        #expect(texts("Your branch is ahead of 'origin/master' by 8 commits.") == ["origin/master"])
        #expect(texts("cd ~/Documents/proj && ls ./build ../x") == ["~/Documents/proj", "./build", "../x"])
        #expect(texts("diff --git a/docs/x.md b/docs/y.md", "+++ b/docs/y.md") == ["docs/x.md", "docs/y.md", "docs/y.md"])
        #expect(texts("scp demo@web-01:/srv/backup/db.dump .") == ["demo@web-01:/srv/backup/db.dump"])
        #expect(texts("release/1.2 docs/") == ["release/1.2", "docs/"])
    }

    @Test func notPaths() {
        #expect(texts("94/94 1/2 12/22/2026 5432/tcp I/O w/o // comment /* x */ </div> - / --") == [])
        #expect(texts("Mozilla/5.0 curl/8.4.0 HTTP/1.1") == [])
        #expect(texts("os.path self.view Math.min 0.30.6 1.5s 3.2k e.g. i.e. v1.2.3") == [])
        #expect(texts("-rf --prefix") == [])
    }

    /// The directory in a prompt is on every other line of the screen.
    @Test func promptsAreLeftAlone() {
        #expect(texts("demo@web-01:/srv/shop$ tail -n 6 logs/app.log") == ["logs/app.log"])
        #expect(texts("root@web-01:/etc/nginx# ") == [])
        #expect(texts("demo@macbook ~/proj/carTerm % ls") == [])
        #expect(texts("/srv/shop$ ls") == [])
        #expect(texts("~/proj/shop ❯ make") == [])
        #expect(texts("demo@macbook ~/proj/carTerm %") == [])
        // …but a percentage after a path is no prompt.
        #expect(texts("logs/app.log 50% done") == ["logs/app.log"])
    }

    @Test func fileNames() {
        #expect(texts("pip install -r requirements.txt fastapi-0.115.0-py3-none-any.whl") == ["requirements.txt", "fastapi-0.115.0-py3-none-any.whl"])
        #expect(texts("Makefile  .gitignore  .zshrc  main.c  app.log.gz, README.") == ["Makefile", ".gitignore", ".zshrc", "main.c", "app.log.gz", "README"])
        #expect(texts("cat 说明.md 说明文字 .map") == ["说明.md"])
    }

    /// Any name at the end of a line of `ls -l`.
    @Test func listings() {
        #expect(texts("drwxr-xr-x  4 demo demo  4096 Dec 20 09:12 app") == ["app"])
        #expect(texts("-rw-r--r--@ 1 demo  staff  50 12 23 00:42 my notes") == ["my notes"])
        #expect(texts("lrwxrwxrwx 1 root root 7 Apr  2  2025 current -> releases/42") == ["current", "releases/42"])
        #expect(texts("-rw-r--r-- 1 demo demo 1822 2026-12-20 09:12:01.000000000 +0800 a b.txt") == ["a b.txt"])
        #expect(texts("total 28") == [])
    }

    /// Chinese text around a path has no spaces; a name may be Chinese itself.
    @Test func amongChinese() {
        #expect(texts("改了App/Sources/X.swift里的两处，见docs/technical-design.md。") == ["App/Sources/X.swift", "docs/technical-design.md"])
        #expect(texts("修改/etc/hosts文件") == ["/etc/hosts"])
        #expect(texts("docs/说明/部署.md") == ["docs/说明/部署.md"])
        #expect(texts("资料/readme.md") == ["资料/readme.md"])
        let p = ScreenPicks.find(rows: ["再执行 ./deploy.sh；回滚"], wraps: [false], columns: 80)
        #expect(p.map(\.spans) == [[.init(row: 0, column: 7, length: 11)]])
    }

    @Test func ids() {
        #expect(texts("cce704e Panels open over a maximised terminal") == ["cce704e"])
        #expect(texts("commit cce704e01b2c3d4e5f60718293a4b5c6d7e8f901") == ["cce704e01b2c3d4e5f60718293a4b5c6d7e8f901"])
        #expect(texts("index 3f2a9c8..1b2c3d4 100644") == ["3f2a9c8", "1b2c3d4"])
        #expect(texts("3f2a9c81d0be   postgres:16.4   Up 9 days") == ["3f2a9c81d0be"])
        #expect(texts("job sha256-4f1c9a7e done, retry-3 of node-07") == ["sha256-4f1c9a7e"])
        #expect(texts("pod shop-api-7d9f8b6c5-x2x4q 845950a0-4480-420b-af02-197e52d5438e") ==
                ["shop-api-7d9f8b6c5-x2x4q", "845950a0-4480-420b-af02-197e52d5438e"])
        #expect(texts("defaced 1234567 0x7fff5fbff8a0 20261222 deadbeef") == [])
    }

    @Test func addresses() {
        #expect(texts("10.0.1.31 - 0.0.0.0:5432->5432/tcp, localhost:8080 192.168.1.0/24.") ==
                ["10.0.1.31", "0.0.0.0:5432", "localhost:8080", "192.168.1.0/24"])
        #expect(texts("999.1.1.1 1.2.3 1.2.3.4.5 v10.0.1.31") == [])
    }

    /// Cut by the terminal: exact, wherever the cut is.
    @Test func wrappedByTheTerminal() {
        let p = ScreenPicks.find(rows: ["see  https://exampl", "e.com/long/path?x=1", "end"], wraps: [true, false, false], columns: 19)
        #expect(p == [ScreenPick(kind: .url, text: "https://example.com/long/path?x=1",
                                 spans: [.init(row: 0, column: 5, length: 14), .init(row: 1, column: 0, length: 19)])])
    }

    /// Cut by the program: only a word longer than its width is.
    @Test func wrappedByTheProgram() {
        let long = "/Users/demo/Documents/proj/shop/node_modules/.pnpm/registry/package/index.js"
        let a = String(long.prefix(56)), b = String(long.dropFirst(56))
        #expect(texts("  " + a, "  " + b + ":12 and more", columns: 60) == [long])
        #expect(ScreenPicks.find(rows: ["  " + a, "  " + b + ":12"], wraps: [false, false], columns: 60).first?.line == 12)
        // Three rows of it.
        #expect(texts("│ " + long.prefix(20) + " │", "│ " + long.dropFirst(20).prefix(20) + " │", "│ " + long.dropFirst(40).prefix(20) + " │",
                      "│ " + long.dropFirst(60) + "     │", columns: 24) == [long])
        // A short one that ends at the edge is whole.
        #expect(texts("  the change is in App/Sources/SessionsPanelView.swift", "  then build it", columns: 56) == ["App/Sources/SessionsPanelView.swift"])
        // tmux in a terminal: cut at the last cell, on in the first.
        #expect(texts("grep: App/Sources/Sessi", "onViewController.swift:9", columns: 23) == ["App/Sources/SessionViewController.swift"])
    }

    @Test func labelsStayApart() {
        #expect(ScreenPicks.labels(3) == ["a", "s", "d"])
        #expect(ScreenPicks.labels(0) == [])
        for n in [26, 27, 40, 51, 52, 200, 676] {
            let l = ScreenPicks.labels(n)
            #expect(l.count == n && Set(l).count == n)
            #expect(!l.contains { a in l.contains { $0 != a && $0.hasPrefix(a) } }, "\(n)")
        }
        // The nearest ones keep one letter.
        #expect(ScreenPicks.labels(27).prefix(25).allSatisfy { $0.count == 1 })
        #expect(ScreenPicks.labels(60).prefix(24).allSatisfy { $0.count == 1 })
    }
}
