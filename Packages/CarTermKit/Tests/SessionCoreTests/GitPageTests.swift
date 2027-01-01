import Foundation
import JavaScriptCore
import Testing
@testable import SessionCore

/// Git on a device's page (technical-design.md §22.12): the script against a real git, in the
/// shells that servers have, and what the page makes of its answers against `Git`.
@Suite struct GitPageTests {
    typealias Repo = GitTests.Repo

    static let shells = ["/bin/sh", "/bin/dash", "/bin/zsh"]

    private func run(_ r: Repo, _ what: String, in folder: String? = nil, shell: String = "/bin/sh", _ more: String...) throws -> (status: Int32, out: String) { try run(r, what, in: folder, shell: shell, all: more) }
    private func run(_ r: Repo, _ what: String, in folder: String? = nil, shell: String, all more: [String]) throws -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = GitPage.arguments(what, in: folder ?? r.root.path, more)
        p.environment = ["HOME": r.home.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin", "GIT_AUTHOR_NAME": "demo", "GIT_AUTHOR_EMAIL": "demo@example.com", "GIT_COMMITTER_NAME": "demo", "GIT_COMMITTER_EMAIL": "demo@example.com"]
        let out = Pipe()
        (p.standardOutput, p.standardError, p.standardInput) = (out, FileHandle.nullDevice, FileHandle.nullDevice)
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    /// The page's own reading of it.
    private func page() throws -> JSContext {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../App/Resources/web/commits.js")
        let c = try #require(JSContext())
        c.evaluateScript(try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "export function", with: "function"))
        #expect(c.exception == nil)
        return c
    }
    private func said(_ c: JSContext, _ f: String, _ text: String) throws -> String {
        c.setObject(text, forKeyedSubscript: "text" as NSString)
        let s = c.evaluateScript(f)?.toString()
        #expect(c.exception == nil, "\(String(describing: c.exception))")
        return try #require(s)
    }

    /// Branches, a merge, a tag, and every kind of change.
    private func some() throws -> Repo {
        let r = try Repo()
        try r.write("a b.txt", "1"); try r.write("old.txt", "one\ntwo\nthree\n"); try r.write("中文.txt", "1"); try r.commit("root", date: 1_800_000_000)
        try r.git("checkout", "-q", "-b", "topic"); try r.write("t", "1"); try r.commit("on topic, \"quoted\"", date: 1_800_000_100)
        try r.git("checkout", "-q", "main"); try r.write("m", "1"); try r.commit("on main", date: 1_800_000_200)
        try r.git("merge", "-q", "--no-ff", "-m", "merge topic\n\nWith a body,\nof two lines.", "topic", date: 1_800_000_300); try r.git("tag", "v1")
        try r.git("checkout", "-q", "-b", "later", "topic"); try r.write("l", "1"); try r.commit("later on", date: 1_800_000_400); try r.git("checkout", "-q", "main")
        try r.write("a b.txt", "2"); try r.write("new/x", "1"); try r.write("staged", "1"); try r.git("add", "staged"); try r.git("mv", "old.txt", "moved.txt")
        try FileManager.default.removeItem(at: r.root.appendingPathComponent("中文.txt"))
        return r
    }

    @Test(arguments: shells) func aLookAtARepository(_ shell: String) throws {
        let r = try some(), js = try page()
        defer { r.remove() }
        // From a folder in it; the root is told.
        let (status, out) = try run(r, "look", in: r.root.path + "/new", shell: shell, "", "60", "")
        #expect(status == 0)
        let f = out.components(separatedBy: "\0\u{1d}\0")
        #expect(f.count == 2)
        let top = f[0].components(separatedBy: "\0")
        #expect(top[0].hasSuffix("/repo with space") && top[1].hasSuffix(" 60   " + top[0]))
        // The page has it all as carTerm would.
        let text = top.dropFirst(2).joined(separator: "\0") + "\0", s = Git.Status(porcelain: Data(text.utf8))
        #expect(s.changes.count == 5)
        let letter: (Git.Mark?) -> String = { $0.map { $0 == .untracked ? "?" : $0.letter } ?? "-" }
        #expect(try said(js, "const s = status(text); [s.branch, s.head, s.ahead, ...s.changes.map(c => [c.staged ?? '-', c.unstaged ?? '-', c.path, c.from ?? ''].join(' '))].join('|')", text)
            == ([s.branch!, s.head!, "0"] + s.changes.map { "\(letter($0.staged)) \(letter($0.unstaged)) \($0.path) \($0.from ?? "")" }).joined(separator: "|"))
        let list = Git.Commit.parse(log: Data(f[1].utf8))
        #expect(list.count == 5 && list[0].subject == "later on")
        #expect(try said(js, "commits(text).map(c => [c.hash, c.parents, c.refs, c.author, c.at, c.subject].join()).join('|')", f[1])
            == list.map { [$0.hash, $0.parents.joined(separator: ","), $0.refs.joined(separator: ","), $0.author, String(Int($0.date.timeIntervalSince1970)), $0.subject].joined(separator: ",") }.joined(separator: "|"))
        // Nothing has happened: no history again. A commit, a branch, or more of it asked for: there is.
        #expect(try run(r, "look", shell: shell, top[1], "60", "").out.contains("\0\u{1d}\0") == false)
        #expect(try run(r, "look", shell: shell, top[1], "160", "").out.contains("\0\u{1d}\0"))
        try r.git("branch", "other")
        #expect(try run(r, "look", shell: shell, top[1], "60", "").out.contains("\0\u{1d}\0"))
        #expect(try run(r, "look", shell: shell, "", "2", "").out.components(separatedBy: "\u{1e}").count == 4)
    }

    @Test(arguments: shells) func whatIsNoRepository(_ shell: String) throws {
        let r = try Repo()
        defer { r.remove() }
        #expect(try run(r, "look", in: r.home.path, shell: shell, "", "60", "").status == 3)
        #expect(try run(r, "look", in: "/nonexistent/x", shell: shell, "", "60", "").status == 3)
        // One without a commit has no history.
        try r.write("a", "1")
        let new = try run(r, "look", shell: shell, "", "60", "")
        #expect(new.status == 0 && new.out.contains("(initial)") && new.out.hasSuffix("? a\0\u{1d}\0"))
    }

    @Test(arguments: shells) func aCommitAndTheBranches(_ shell: String) throws {
        let r = try some(), js = try page()
        defer { r.remove() }
        let merge = String(decoding: try r.git("rev-parse", "main"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let c = try run(r, "commit", shell: shell, merge), d = try #require(Git.Details(show: Data(c.out.utf8)))
        #expect(c.status == 0 && d.files.map(\.path) == ["t"])
        #expect(try said(js, "const d = details(text); [d.author, d.email, d.at, d.subject, d.body, ...d.files.map(f => f.mark + f.path)].join('|')", c.out) == "demo|demo@example.com|1800000300|merge topic|With a body,\nof two lines.|At")
        #expect(try run(r, "commit", shell: shell, "--output=/tmp/x").status == 2)
        try r.git("update-ref", "refs/remotes/origin/main", "main"); try r.git("update-ref", "refs/remotes/origin/far/off", "main")
        let b = try run(r, "branches", shell: shell).out, own = Git.Branches(refs: Data(b.utf8))
        #expect(try said(js, "const b = branches(text); [b.current, b.local, b.remote].join('|')", b) == [own.current!, own.local.joined(separator: ","), own.remote.joined(separator: ",")].joined(separator: "|"))
        #expect(own.remote == ["origin/far/off"])
    }

    @Test(arguments: shells) func whatChangesIt(_ shell: String) throws {
        let r = try some()
        defer { r.remove() }
        func does(_ what: String, _ more: [String], _ status: Int32 = 0) throws -> String {
            let p = try run(r, what, shell: shell, all: more)
            #expect(p.status == status || status < 0 && p.status != 0, "\(what): \(p.out)")
            return p.out
        }
        // Names are names, whatever is in them.
        try r.write("*", "1"); try r.write("-f", "1")
        _ = try does("stage", ["*", "-f"])
        #expect(try r.status().filter { $0.hasPrefix("A-") } == ["A- *", "A- -f", "A- staged"])
        _ = try does("unstage", ["*"]); _ = try does("unstage", ["old.txt", "moved.txt"])
        #expect(try r.status().contains("-D old.txt") && r.status().contains("-U *"))
        _ = try does("unstage", []); _ = try does("discard", ["a b.txt", "old.txt"]); _ = try does("clean", ["*", "new/"])
        #expect(try r.status() == ["-U -f", "-U moved.txt", "-U staged", "-D 中文.txt"])
        // Without a name nothing is thrown away.
        for w in ["clean", "discard", "save", "create"] { _ = try does(w, [], 2); _ = try does(w, [""], 2) }
        #expect(try r.status().count == 4)
        _ = try does("stage", []); _ = try does("save", ["说明 with \"quotes\" and $(nothing)"])
        #expect(try r.status().isEmpty && String(decoding: r.git("log", "-1", "--format=%s"), as: UTF8.self) == "说明 with \"quotes\" and $(nothing)\n")
        // What git says when it will not.
        #expect(try does("save", ["Empty"], -1).contains("nothing to commit"))
        _ = try does("create", ["new/one"]); _ = try does("checkout", ["main"]); #expect(try does("create", ["main"], -1).contains("main"))
        _ = try does("checkout", ["-f"], 2); _ = try does("rm", ["x"], 2)
        #expect(try does("checkout", ["nowhere"], -1).contains("nowhere"))
    }

    @Test func whatRunsInATabOfItsOwn() throws {
        let r = try some()
        defer { r.remove() }
        #expect(try run(r, "diff", "press Return", "", "a b.txt").out.contains("+2"))
        // It waits when the command took no full second by the clock: one that began just before a
        // new second does not, so it is tried again.
        #expect(try (0..<3).contains { _ in try run(r, "diff", "press Return", "staged", "staged").out.hasSuffix("press Return\u{1b}[0m") })
        #expect(try run(r, "diff", "", "new", "new/x").out.contains("+++ b/new/x"))
        #expect(try run(r, "show", "", "HEAD").out.contains("With a body"))
        let pull = try run(r, "pull", "done", "failed", "--ff-only").out
        #expect(pull.hasPrefix("\u{1b}[2m$ git pull --ff-only\u{1b}[0m\n") && pull.contains("failed (1)"))
        // For any login shell.
        #expect(GitPage.command("diff", in: "/srv/it's", ["", "a\\b"]).hasSuffix(#" 'diff' '/srv/it'\''s' '' 'a'\\'b'"#))
    }

    /// The page draws the same lines as carTerm.
    @Test func theLinesOfTheHistory() throws {
        let js = try page()
        func c(_ h: String, _ p: String..., refs: [String] = []) -> Git.Commit { .init(hash: h, parents: p, refs: refs, author: "", date: .now, subject: "") }
        let all: [[Git.Commit]] = [
            [c("d", "c"), c("c", "b", "x"), c("x", "a"), c("b", "a"), c("a")],
            [c("z", "y"), c("h", "g", refs: ["HEAD -> main"]), c("y", "g"), c("g", "f", "q", "r"), c("r", "f"), c("q", "f"), c("f")],
            [c("n", "m", "h"), c("m", "l"), c("h", "k", refs: ["HEAD"]), c("l", "k"), c("k", "gone")],
            (0..<14).map { c("t\($0)", "u\($0)", "t\($0 + 1)") } + [c("t14")] + (0..<14).map { c("u\($0)", "base") } + [c("base")],
        ]
        for list in all {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: list.map { ["hash": $0.hash, "parents": $0.parents, "refs": $0.refs] as [String: Any] }), as: UTF8.self)
            let line: (Int?) -> String = { $0.map(String.init) ?? "." }
            let own = Git.layout(list).map { r in "\(r.lane) \(r.colour) \(r.hidden) \(r.crossed.map(String.init).joined(separator: ",")) " + r.segments.map { line($0.from) + line($0.to) + "c\($0.colour)" }.joined(separator: " ") }.joined(separator: "|")
            #expect(try said(js, "layout(JSON.parse(text)).map(r => [r.lane, r.colour, r.hidden, crossed(r).join(), r.lines.map(l => (l.from ?? '.') + '' + (l.to ?? '.') + 'c' + l.colour).join(' ')].join(' ')).join('|')", json) == own)
        }
    }
}
