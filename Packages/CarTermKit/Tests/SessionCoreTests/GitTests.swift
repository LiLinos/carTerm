import Foundation
import Testing
@testable import SessionCore

/// The git pane's parsing and lane layout (technical-design.md §19), against what a real git
/// prints for a repository made here with an invented identity.
@Suite struct GitTests {
    /// A scratch repository; nothing of the user's git configuration is read.
    struct Repo {
        let root: URL
        let home: URL

        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-git-\(UUID().uuidString)")
            root = base.appendingPathComponent("repo with space")
            home = base.appendingPathComponent("home")
            for d in [root, home] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            try git("init", "-q", "-b", "main")
        }

        func remove() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        @discardableResult
        func git(_ args: String..., date: Int = 1_800_000_000) throws -> Data { try run(args, date: date) }

        func run(_ args: [String], date: Int = 1_800_000_000) throws -> Data {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-c", "user.name=demo", "-c", "user.email=demo@example.com", "-c", "commit.gpgsign=false", "-C", root.path] + args
            p.environment = ["HOME": home.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin",
                             "GIT_AUTHOR_DATE": "\(date) +0000", "GIT_COMMITTER_DATE": "\(date) +0000"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return data
        }

        /// As carTerm runs git: through a shell, with its safe options.
        func safe(_ args: [String]) throws -> Data {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", Git.command(args, in: root.path, git: "/usr/bin/git")]
            p.environment = ["HOME": home.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return data
        }

        func write(_ path: String, _ text: String) throws {
            let u = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
        }

        func commit(_ message: String, date: Int) throws {
            try git("add", "-A")
            try run(["commit", "-q", "-m", message], date: date)
        }
    }

    @Test func statusOfARealRepository() throws {
        let r = try Repo()
        defer { r.remove() }
        // Before any commit.
        var s = Git.Status(porcelain: try r.safe(Git.statusArguments))
        #expect(s.branch == "main" && s.head == nil && s.changes.isEmpty)

        try r.write("kept.txt", "one\n")
        try r.write("src/app main.py", "print(1)\n")
        try r.write("src/中文.txt", "x\n")
        try r.write("old name.txt", "a rather long content to be recognised as the same file\n")
        try r.write("gone.txt", "bye\n")
        try r.commit("first", date: 1_800_000_000)

        try r.write("src/app main.py", "print(2)\n")                    // modified, not staged
        try r.write("src/中文.txt", "y\n"); try r.git("add", "src/中文.txt")    // modified, staged
        try r.write("new staged.txt", "n\n"); try r.git("add", "new staged.txt")
        try r.write("untracked.txt", "u\n")
        try r.write("fresh dir/inner/deep.txt", "d\n")                  // an untracked folder
        try r.git("mv", "old name.txt", "new name.txt")
        try FileManager.default.removeItem(at: r.root.appendingPathComponent("gone.txt"))

        s = Git.Status(porcelain: try r.safe(Git.statusArguments))
        #expect(s.branch == "main" && s.head?.count == 40 && s.upstream == nil && s.ahead == 0)
        func change(_ path: String) -> Git.Change? { s.changes.first { $0.path == path } }
        #expect(change("src/app main.py") == Git.Change(path: "src/app main.py", from: nil, staged: nil, unstaged: .modified))
        #expect(change("src/中文.txt") == Git.Change(path: "src/中文.txt", from: nil, staged: .modified, unstaged: nil))
        #expect(change("new staged.txt")?.staged == .added)
        #expect(change("untracked.txt")?.unstaged == .untracked)
        #expect(change("fresh dir/")?.isUntrackedDirectory == true)
        #expect(change("new name.txt") == Git.Change(path: "new name.txt", from: "old name.txt", staged: .renamed, unstaged: nil))
        #expect(change("gone.txt")?.unstaged == .deleted)
        #expect(change("kept.txt") == nil)

        // What the file tree shows.
        let m = Git.Marks(s)
        #expect(m.mark(for: "src/app main.py", folder: false) == .modified && m.mark(for: "src/中文.txt", folder: false) == .modified)
        #expect(m.mark(for: "new staged.txt", folder: false) == .added && m.mark(for: "untracked.txt", folder: false) == .untracked)
        #expect(m.mark(for: "new name.txt", folder: false) == .renamed && m.mark(for: "kept.txt", folder: false) == nil)
        #expect(m.mark(for: "src", folder: true) == .modified)                       // the gravest inside
        #expect(m.mark(for: "fresh dir", folder: true) == .untracked)
        #expect(m.mark(for: "fresh dir/inner", folder: true) == .untracked && m.mark(for: "fresh dir/inner/deep.txt", folder: false) == .untracked)
        #expect(m.mark(for: "elsewhere", folder: true) == nil && !m.isEmpty)
        #expect(Git.Mark.conflicted > .modified && Git.Mark.modified > .added && Git.Mark.added > .untracked && Git.Mark.untracked > .renamed)
        #expect([Git.Mark.modified, .added, .untracked, .renamed, .conflicted].map(\.letter) == ["M", "A", "U", "R", "!"])
    }

    @Test func conflictsAndUpstreamAreRead() throws {
        let r = try Repo()
        defer { r.remove() }
        try r.write("a.txt", "base\n"); try r.commit("base", date: 1_800_000_000)
        try r.git("checkout", "-q", "-b", "side")
        try r.write("a.txt", "side\n"); try r.commit("side", date: 1_800_000_100)
        try r.git("checkout", "-q", "main")
        try r.write("a.txt", "main\n"); try r.commit("main", date: 1_800_000_200)
        try r.git("merge", "-q", "side")
        var s = Git.Status(porcelain: try r.safe(Git.statusArguments))
        #expect(s.changes == [Git.Change(path: "a.txt", from: nil, staged: nil, unstaged: .conflicted)])
        #expect(Git.Marks(s).mark(for: "a.txt", folder: false) == .conflicted)
        try r.git("merge", "--abort")
        // An upstream two commits behind, one ahead of us.
        try r.git("update-ref", "refs/remotes/origin/main", "side")
        try r.git("config", "branch.main.remote", "origin")
        try r.git("config", "branch.main.merge", "refs/heads/main")
        try r.git("config", "remote.origin.url", "/nowhere")
        try r.git("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*")
        s = Git.Status(porcelain: try r.safe(Git.statusArguments))
        #expect(s.upstream == "origin/main" && s.ahead == 1 && s.behind == 1)
        // Detached.
        try r.git("checkout", "-q", "--detach")
        s = Git.Status(porcelain: try r.safe(Git.statusArguments))
        #expect(s.branch == nil && s.head?.count == 40)
    }

    @Test func historyOfARealRepositoryIsLaidOut() throws {
        let r = try Repo()
        defer { r.remove() }
        try r.write("a", "1"); try r.commit("root", date: 1_800_000_000)
        try r.git("checkout", "-q", "-b", "feature")
        try r.write("f", "1"); try r.commit("feature work", date: 1_800_000_100)
        try r.git("checkout", "-q", "main")
        try r.write("a", "2"); try r.commit("main work, with a \"quote\" and 中文", date: 1_800_000_200)
        try r.run(["merge", "-q", "--no-ff", "-m", "merge feature", "feature"], date: 1_800_000_300)
        try r.git("tag", "v1")
        let commits = Git.Commit.parse(log: try r.safe(Git.logArguments(count: 50, remotes: false, hasUpstream: false)))
        #expect(commits.map(\.subject) == ["merge feature", "main work, with a \"quote\" and 中文", "feature work", "root"])
        #expect(commits[0].parents.count == 2 && commits[3].parents.isEmpty && commits[0].author == "demo")
        #expect(commits[0].refs.contains("HEAD -> main") && commits[0].refs.contains("tag: v1") && commits[2].refs == ["feature"])
        #expect(commits[0].date == Date(timeIntervalSince1970: 1_800_000_300) && commits[0].short.count == 7)
        let rows = Git.layout(commits)
        // The merge and main's commits on lane 0; the feature commit beside them on lane 1.
        #expect(rows.map(\.lane) == [0, 0, 1, 0])
        typealias S = Git.Row.Segment
        #expect(rows[0].segments == [S(from: nil, to: 0, colour: 0), S(from: nil, to: 1, colour: 1)])
        #expect(rows[1].segments == [S(from: 1, to: 1, colour: 1), S(from: 0, to: nil, colour: 0), S(from: nil, to: 0, colour: 0)])
        // The feature commit's parent is the root, which main's line already leads to: the
        // feature line stays on its lane and the two meet at the root.
        #expect(rows[2].segments == [S(from: 0, to: 0, colour: 0), S(from: 1, to: nil, colour: 1), S(from: nil, to: 1, colour: 1)])
        #expect(rows[3].segments == [S(from: 0, to: nil, colour: 0), S(from: 1, to: nil, colour: 1)] && rows.allSatisfy { $0.hidden == 0 })
        #expect(rows.map(\.colour) == [0, 0, 1, 0])
        // What the popover shows of a commit: the whole message and the files against its parent.
        try r.write("a", "3"); try r.write("new file.txt", "n")
        try r.git("mv", "f", "f renamed")
        try r.git("add", "-A")
        try r.run(["commit", "-q", "-m", "A subject\n\nThe body, first line.\nSecond line with 中文."], date: 1_800_000_400)
        let head = String(decoding: try r.git("rev-parse", "HEAD"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let d = try #require(Git.Details(show: try r.safe(Git.Details.arguments(hash: head))))
        #expect(d.author == "demo" && d.email == "demo@example.com" && d.date == Date(timeIntervalSince1970: 1_800_000_400))
        #expect(d.message.hasPrefix("A subject\n\nThe body") && d.body == "The body, first line.\nSecond line with 中文.")
        #expect(d.files.contains(Git.Change(path: "a", from: nil, staged: .modified, unstaged: nil)))
        #expect(d.files.contains(Git.Change(path: "new file.txt", from: nil, staged: .added, unstaged: nil)))
        #expect(d.files.contains(Git.Change(path: "f renamed", from: "f", staged: .renamed, unstaged: nil)))
        // A merge is compared with its first parent: what the branch brought in.
        let merge = try #require(Git.Details(show: try r.safe(Git.Details.arguments(hash: commits[0].hash))))
        #expect(merge.message == "merge feature" && merge.body.isEmpty && merge.files == [Git.Change(path: "f", from: nil, staged: .added, unstaged: nil)])
        #expect(Git.Details(show: Data("not git output".utf8)) == nil)
        try r.git("reset", "-q", "--hard", commits[0].hash)
        // Paging.
        let second = Git.Commit.parse(log: try r.safe(Git.logArguments(count: 2, skip: 2, remotes: false, hasUpstream: false)))
        #expect(second.map(\.subject) == ["feature work", "root"])
        // Where the repository is, as asked from a folder inside it.
        try r.write("deep/er/x", "1")
        let located = String(decoding: try { () -> Data in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", Git.command(Git.locateArguments, in: r.root.appendingPathComponent("deep/er").path, git: "/usr/bin/git")]
            p.environment = ["HOME": r.home.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run(); let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return d
        }(), as: UTF8.self).split(separator: "\n").map(String.init)
        #expect(located.count == 3 && located[0].hasSuffix("/repo with space") && located[1].hasSuffix("/repo with space/.git") && located[2] == "deep/er/")
    }

    func commit(_ hash: String, _ parents: String..., refs: [String] = []) -> Git.Commit {
        Git.Commit(hash: hash + String(repeating: "0", count: 7), parents: parents.map { $0 + String(repeating: "0", count: 7) },
                   refs: refs, author: "", date: Date(timeIntervalSince1970: 0), subject: hash)
    }

    typealias S = Git.Row.Segment

    @Test func aBranchStaysOnItsLaneUntilItsParent() {
        // Two branches off one commit; nothing is checked out here, so lanes start at 0.
        let rows = Git.layout([commit("a", "c"), commit("b", "c"), commit("c", "d"), commit("x"), commit("d")])
        #expect(rows.map(\.lane) == [0, 1, 0, 1, 0])
        // "b" keeps its lane below its dot instead of jumping onto the line of "a"…
        #expect(rows[1].segments == [S(from: 0, to: 0, colour: 1), S(from: nil, to: 1, colour: 2)])
        // …and both lines end in the row of "c".
        #expect(rows[2].segments == [S(from: 0, to: nil, colour: 1), S(from: 1, to: nil, colour: 2), S(from: nil, to: 0, colour: 1)])
        // The lane of "b" is free again for "x", a root of an unrelated history: nothing
        // leaves it and the other line passes beside it.
        #expect(rows[3].segments == [S(from: 0, to: 0, colour: 1)] && rows[3].colour == 3)
        #expect(rows[4].segments == [S(from: 0, to: nil, colour: 1)])
    }

    @Test func theBranchCheckedOutHasTheFirstLane() {
        // A newer commit on another branch comes first in the list; HEAD is the second.
        let rows = Git.layout([commit("f", "b"), commit("m", "b", refs: ["HEAD -> main"]), commit("b", "r"), commit("r")])
        #expect(rows.map(\.lane) == [1, 0, 0, 0])
        #expect(rows.map(\.colour) == [1, 0, 0, 0])
        // The other branch's line comes in from the right at the commit both grew from.
        #expect(rows[2].segments == [S(from: 0, to: nil, colour: 0), S(from: 1, to: nil, colour: 1), S(from: nil, to: 0, colour: 0)])
        // A detached HEAD counts the same.
        #expect(Git.layout([commit("f", "b"), commit("m", "b", refs: ["HEAD", "tag: v1"]), commit("b")]).map(\.lane) == [1, 0, 0])
        // A merge of HEAD's commit into a newer branch goes straight to the first lane.
        let merged = Git.layout([commit("t", "u", "m"), commit("m", "b", refs: ["HEAD -> main"]), commit("u", "b"), commit("b")])
        #expect(merged.map(\.lane) == [1, 0, 1, 0])
        #expect(merged[0].segments == [S(from: nil, to: 1, colour: 1), S(from: nil, to: 0, colour: 0)])
        #expect(merged[3].segments == [S(from: 0, to: nil, colour: 0), S(from: 1, to: nil, colour: 1)])
    }

    @Test func mergesJoinTheNearestLineAndCrossingsAreKnown() {
        // "m" (HEAD) merges "c"; "t" is a branch off "b" between them.
        //   m ─┐      lane 0: m, b      lane 1: t      lane 2: c
        let rows = Git.layout([commit("m", "a", "c", refs: ["HEAD -> main"]), commit("t", "b"), commit("a", "b"), commit("c", "b"), commit("b")])
        #expect(rows.map(\.lane) == [0, 2, 0, 1, 0])
        // The merge opened lane 1 for "c"; "t" came after and sits further right.
        #expect(rows[0].segments == [S(from: nil, to: 0, colour: 0), S(from: nil, to: 1, colour: 1)])
        #expect(rows[0].crossed.isEmpty)
        // All three lines end at "b"; the one from lane 2 passes no straight line there.
        #expect(rows[4].segments == [S(from: 0, to: nil, colour: 0), S(from: 1, to: nil, colour: 1), S(from: 2, to: nil, colour: 2)])
        #expect(rows[4].crossed.isEmpty)
        // A line that reaches the dot across a lane running straight through crosses it.
        let cross = Git.layout([commit("m", "a", refs: ["HEAD -> main"]), commit("p", "z"), commit("q", "a"), commit("a", "z"), commit("z")])
        #expect(cross.map(\.lane) == [0, 1, 2, 0, 0])
        #expect(cross[3].segments.contains(S(from: 1, to: 1, colour: 1)) && cross[3].segments.contains(S(from: 2, to: nil, colour: 2)))
        #expect(cross[3].crossed == [1] && cross[2].crossed.isEmpty)
        // A second parent that a line already leads to: the nearest such line, no new lane.
        let join = Git.layout([commit("x", "p"), commit("y", "p"), commit("m", "a", "p", refs: ["HEAD -> main"]), commit("p", "a"), commit("a")])
        #expect(join[2].segments.contains(S(from: nil, to: 1, colour: 1)) && join.map(\.lane) == [1, 2, 0, 1, 0])
        // A lane that ends in a row is not handed to a parent of the same row.
        let same = Git.layout([commit("k", "m"), commit("m", "a", "s", refs: ["HEAD -> main"]), commit("s", "a"), commit("a")])
        #expect(same[1].segments == [S(from: 1, to: nil, colour: 1), S(from: nil, to: 0, colour: 0), S(from: nil, to: 2, colour: 2)])
    }

    @Test func historyCutOffByThePageStillDraws() {
        // The parent is beyond what was fetched: the line just runs off the bottom.
        let rows = Git.layout([commit("a", "b"), commit("b", "zz")])
        #expect(rows.map(\.lane) == [0, 0] && rows[1].segments.last == S(from: nil, to: 0, colour: 1))
        #expect(Git.layout([]).isEmpty)
        // HEAD's branch runs off the page as well: lane 0 stays its own to the end.
        let head = Git.layout([commit("a", "b", refs: ["HEAD -> main"]), commit("f", "zz"), commit("b", "yy")])
        #expect(head.map(\.lane) == [0, 1, 0])
    }

    @Test func lanesBeyondTheLimitAreFolded() {
        // Five heads of five branches, drawn at most three wide: the rest in the place after.
        let heads = (0..<5).map { commit("h\($0)", "p\($0)") }
        let rows = Git.layout(heads, maxLanes: 3)
        #expect(rows.map(\.lane) == [0, 1, 2, 3, 3])
        #expect(rows.map(\.hidden) == [0, 0, 0, 1, 2])
        // The folded commits' own lines are the grey line; the three drawn ones pass through.
        #expect(rows[4].segments == [S(from: 0, to: 0, colour: 1), S(from: 1, to: 1, colour: 2), S(from: 2, to: 2, colour: 3)])
        // A merge from a drawn lane into a folded one reaches as far as the fold.
        let merge = Git.layout(heads + [commit("p0", "q", "p4")], maxLanes: 3)
        #expect(merge[5].lane == 0 && merge[5].segments.contains(S(from: nil, to: 3, colour: 5)))
    }

    @Test func commandsQuoteWhatTheyAreGiven() {
        let c = Git.command(Git.statusArguments, in: "/srv/it's here")
        #expect(c.hasPrefix("GIT_TERMINAL_PROMPT=0 git '--no-pager' '--no-optional-locks' '-c' 'core.fsmonitor=false'"))
        #expect(c.contains(#"-C '/srv/it'\''s here' 'status'"#))
        #expect(Git.diffCommand(root: "/r", path: "a b.txt", staged: true, untracked: false) == "git -C '/r' diff --cached -- 'a b.txt'")
        #expect(Git.diffCommand(root: "/r", path: "new.txt", staged: false, untracked: true) == "git -C '/r' diff --no-index -- /dev/null 'new.txt'")
        #expect(Git.showCommand(root: "/r", hash: "abc1234") == "git -C '/r' show 'abc1234'")
        #expect(Git.logArguments(count: 200, remotes: true, hasUpstream: true).suffix(4) == ["HEAD", "--branches", "--remotes", "@{upstream}"])
        #expect(Git.watched(gitDir: "/r/.git").index == "/r/.git/index")
    }
}
