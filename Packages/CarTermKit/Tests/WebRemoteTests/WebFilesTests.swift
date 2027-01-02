import Darwin
import Foundation
import Testing
import TestSupport
import SFTPKit
@testable import WebRemote

/// Files on a device's page (technical-design.md §22.11): each on this Mac and through the
/// system's sftp-server.
@Suite struct WebFilesTests {
    let dir: String
    init() throws {
        let d = testFolder.appendingPathComponent("webfiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dir = String(cString: realpath(d.path, nil)!)
    }
    private func both() async throws -> [WebFiles] {
        [WebFiles(home: dir), WebFiles(host: try await SFTPClient.connect(ProcessTransport.localServer()), home: dir)]
    }
    private func put(_ name: String, _ d: Data, mode: Int = 0o644) throws { try d.write(to: URL(fileURLWithPath: dir + "/" + name)); chmod(dir + "/" + name, mode_t(mode)) }
    private func put(_ name: String, _ s: String, mode: Int = 0o644) throws { try put(name, Data(s.utf8), mode: mode) }
    private func now(_ name: String) throws -> String { try String(contentsOfFile: dir + "/" + name, encoding: .utf8) }
    private func text(_ f: WebFiles.File) throws -> WebFiles.Text { guard case .text(let t) = f.content else { throw WebTrouble("no text: \(f.content)") }; return t }

    @Test func foldersComeFirst() async throws {
        try put("b10.txt", "x"); try put("b9.txt", "xy"); try put("说明 文档.md", "")
        for d in ["z", "a"] { mkdir(dir + "/" + d, 0o755) }
        symlink(dir + "/a", dir + "/current"); symlink("/nowhere", dir + "/broken")
        for f in try await both() {
            let l = try await f.folder("~")
            #expect(l.path == dir)
            #expect(l.items.map(\.n) == ["a", "current", "z", "b9.txt", "b10.txt", "broken", "说明 文档.md"])
            #expect(l.items.map { $0.d == true } == [true, true, true, false, false, false, false])
            #expect(l.items[3].s == 2)
            await #expect(throws: (any Error).self) { try await f.folder("~/nothing") }
        }
    }

    @Test func textAsItIs() async throws {
        try put("a.txt", "eins\n二\n"); try put("dos.txt", "a\r\nb\r\n"); try put("mixed.txt", "a\r\nb\n"); try put("mac.txt", "a\rb"); try put("bom.txt", "\u{feff}a\n")
        try put("gbk.txt", Data([0xC4, 0xE3, 0x0A])); try put("long.txt", String(repeating: "x", count: 20_001)); try put("bin", Data([1, 0, 2])); try put("fixed.txt", "a", mode: 0o444); try put("empty", "")
        for f in try await both() {
            let a = try await f.file("~/a.txt"), t = try text(a)
            #expect(t == .init(text: "eins\n二\n", from: 0, to: 9, first: 1))
            #expect(try await f.file("a.txt", tag: a.tag).content == .same)
            #expect(try text(await f.file("dos.txt")) == .init(text: "a\nb\n", from: 0, to: 6, first: 1, crlf: true))
            #expect(try text(await f.file("mixed.txt")).fixed == .ends)
            #expect(try text(await f.file("mac.txt")).fixed == .ends)
            #expect(try text(await f.file("bom.txt")).text.unicodeScalars.first == "\u{feff}")
            #expect(try text(await f.file("gbk.txt")).fixed == .encoding)
            #expect(try text(await f.file("long.txt")).fixed == .long)
            #expect(try text(await f.file("fixed.txt")).fixed == .denied)
            #expect(try text(await f.file("empty")).text == "")
            #expect(try await f.file("bin").content == .binary(Data([1, 0, 2])))
            #expect(try await f.file("~").content == .folder)
        }
    }

    @Test func aLargeFileInParts() async throws {
        let line = { (n: Int) in "\(n) 第几行 " + String(repeating: "x", count: n % 90) + "\n" }
        let all = (1...60_000).map(line).joined(), size = all.utf8.count
        try put("big.log", all)
        for f in try await both() {
            var t = try text(await f.file("big.log")), got = t.text
            #expect(t.first == 1 && t.fixed == .big && t.from == 0)
            while t.to < size { let at = t.to; t = try text(await f.file("big.log", from: at)); #expect(t.from == at); got += t.text }
            #expect(got == all)
            // Its end, and backwards from there.
            t = try text(await f.file("big.log", until: -1))
            #expect(t.to == size && t.first == nil && t.text.hasSuffix(line(60_000)))
            got = t.text
            while t.from > 0 { let at = t.from; t = try text(await f.file("big.log", until: at)); #expect(t.to == at); got = t.text + got }
            #expect(got == all && t.first == 1)
            // The part that has a line.
            t = try text(await f.file("big.log", line: 45_678))
            let first = try #require(t.first), lines = t.text.split(separator: "\n", omittingEmptySubsequences: false)
            #expect(lines[45_678 - first] + "\n" == line(45_678))
        }
        // Without line ends it is cut between characters.
        try put("one", String(repeating: "很", count: 200_000))
        let a = try text(await WebFiles(home: dir).file("one")), b = try text(await WebFiles(home: dir).file("one", until: -1))
        #expect(a.to % 3 == 0 && !a.text.contains("\u{fffd}"))
        #expect(b.to == 600_000)
    }

    @Test func savedInItsPlace() async throws {
        for (i, f) in try await both().enumerated() {
            let n = "s\(i).sh"
            try put(n, "a\r\nb\r\n", mode: 0o750)
            setxattr(dir + "/" + n, "dev.carterm.test", "x", 1, 0, 0)
            symlink(dir + "/" + n, dir + "/link\(i)")
            let a = try await f.file("link\(i)"), t = try text(a)
            guard case .saved(let b) = try await f.save("~/link\(i)", "a\nc\n", tag: a.tag, crlf: t.crlf, over: false) else { Issue.record("not saved"); continue }
            #expect(try now(n) == "a\r\nc\r\n")
            #expect(try FileManager.default.attributesOfItem(atPath: dir + "/" + n)[.posixPermissions] as? Int == 0o750)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: dir + "/link\(i)") == dir + "/" + n)
            if i == 0 { #expect(getxattr(dir + "/" + n, "dev.carterm.test", nil, 0, 0, 0) == 1) }
            #expect(b.tag != a.tag && b.path == dir + "/link\(i)")
            // Said again, as after a lost connection.
            guard case .saved = try await f.save("~/link\(i)", "a\nc\n", tag: a.tag, crlf: true, over: false) else { Issue.record("not the same twice"); continue }
            // Somebody else was there, with a text as long and in the same second.
            try put(n, "x\r\ny\r\n", mode: 0o750)
            guard case .changed(let at?) = try await f.save("~/link\(i)", "mine\n", tag: b.tag, crlf: true, over: false) else { Issue.record("overwritten"); continue }
            #expect(at > 0)
            #expect(try now(n) == "x\r\ny\r\n")
            guard case .saved = try await f.save("~/link\(i)", "mine\n", tag: b.tag, crlf: true, over: true) else { Issue.record("not over it"); continue }
            #expect(try now(n) == "mine\r\n")
            // Gone.
            unlink(dir + "/" + n)
            #expect(try await f.save(n, "mine\n", tag: b.tag, crlf: false, over: false) == .changed(nil))
            guard case .saved = try await f.save(n, "mine\n", tag: b.tag, crlf: false, over: true) else { Issue.record("not made again"); continue }
            #expect(try now(n) == "mine\n")
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir).allSatisfy { !$0.contains("carterm-tmp") })
        }
    }

    @Test func intoTheSameFileWhereItHasOtherNames() throws {
        try put("one", "a"); link(dir + "/one", dir + "/two")
        try WebFiles.replace(dir + "/one", Data("b".utf8))
        #expect(try now("two") == "b")
        // Its folder may not be written.
        mkdir(dir + "/shut", 0o755); try put("shut/f", "a"); chmod(dir + "/shut", 0o555)
        try WebFiles.replace(dir + "/shut/f", Data("b".utf8))
        #expect(try now("shut/f") == "b")
        chmod(dir + "/shut", 0o755)
        try put("no", "a", mode: 0o444)
        #expect(throws: POSIXError.self) { try WebFiles.replace(dir + "/no", Data("b".utf8)) }
        #expect(try now("no") == "a")
    }

    @Test func answers() async throws {
        try put("a.txt", "a\n")
        let drafts = WebDrafts(URL(fileURLWithPath: dir + "/drafts")), here = WebFileAnswers(WebFiles(home: dir), host: nil, red: false, drafts: drafts)
        let l = await here.folder(1, nil, tag: nil)
        #expect(l.items?.map(\.n) == ["a.txt"] && l.drafts == nil && l.why == nil)
        #expect(await here.folder(2, "~", tag: l.tag).same == true)
        let (f, _) = await here.file(3, .init(host: nil, path: "a.txt"), "a.txt")
        #expect(f.text == "a\n" && f.fixed == nil && f.draft == nil)
        here.draft("~/a.txt", "a\nb\n", tag: f.tag!)
        #expect(await here.file(4, .init(host: nil, path: "a.txt"), "a.txt").0.draft?.text == "a\nb\n")
        #expect(await here.folder(5, nil, tag: l.tag).drafts?.map(\.path) == [dir + "/a.txt"])
        #expect(try FileManager.default.attributesOfItem(atPath: dir + "/drafts")[.posixPermissions] as? Int == 0o700)
        // Of another host it is another file.
        var there = here; there.host = "gpu-box"
        #expect(await there.file(6, .init(host: nil, path: "a.txt"), "a.txt").0.draft == nil)
        there.red = true
        #expect(await there.file(7, .init(host: nil, path: "a.txt"), "a.txt").0.fixed == "red")
        #expect(await there.save(8, "a.txt", "x", tag: f.tag!, crlf: false, over: true).why == "red")
        #expect(try now("a.txt") == "a\n")
        #expect(await here.save(9, "a.txt", "a\nb\n", tag: f.tag!, crlf: false, over: false).ok)
        #expect(drafts.all().isEmpty)
        #expect(await here.folder(10, "~/none", tag: nil).why == "missing")
        #expect(await here.file(11, .init(host: nil, path: "none"), "none").0.why == "missing")
        drafts.keep(.init(host: nil, path: "/old", text: "", tag: "", at: Date(timeIntervalSinceNow: -40 * 86400)))
        #expect(drafts.all().isEmpty && drafts.of(nil, "/old") == nil)
    }

    @Test func requests() {
        let tab = UUID()
        #expect(WebRequest(#"{"t":"folder","n":1,"tab":"\#(tab)","was":"/a"}"#) == .folder(n: 1, tab: tab, was: "/a", host: nil, path: nil, tag: nil))
        #expect(WebRequest(#"{"t":"file","n":2}"#) == nil)
        #expect(WebRequest(#"{"t":"file","n":2,"host":"h","path":"/a","from":3}"#) == .file(n: 2, .init(host: "h", path: "/a", from: 3)))
        #expect(WebRequest(#"{"t":"save","n":3,"path":"","text":"","tag":""}"#) == nil)
        #expect(WebRequest(#"{"t":"draft","path":"/a"}"#) == .draft(host: nil, path: "/a", text: nil, tag: ""))
        // A tab changes hands (§23.14): `from` is a service's id there, not rows of a file.
        let take = #"{"t":"take","n":7,"tab":"\#(tab)","from":"22222222-2222-4222-8222-222222222222","its":{"title":"nightly","host":"build-box","hangs":"tmux","times":2,"entry":{"hostName":"10.0.0.7"},"named":false},"cols":80,"rows":24,"light":true,"text":"…"}"#
        #expect(WebRequest(take) == .take(n: 7, tab: tab, from: "22222222-2222-4222-8222-222222222222", its: .init(title: "nightly", host: "build-box", hangs: "tmux", times: 2, named: false), grid: .init(80, 24)))
        let takeNamed = #"{"t":"take","n":8,"tab":"\#(tab)","from":"22222222-2222-4222-8222-222222222222","its":{"title":"custom","host":"build-box","hangs":"tmux","times":3,"named":true}}"#
        #expect(WebRequest(takeNamed) == .take(n: 8, tab: tab, from: "22222222-2222-4222-8222-222222222222", its: .init(title: "custom", host: "build-box", hangs: "tmux", times: 3, named: true), grid: nil))
        #expect(WebRequest(#"{"t":"take","n":7,"tab":"\#(tab)","from":"x"}"#) == .take(n: 7, tab: tab, from: "x", its: .init(), grid: nil))
        #expect(WebRequest(#"{"t":"take","n":7,"tab":"\#(tab)","from":3}"#) == nil)
        #expect(WebRequest(#"{"t":"take","tab":"\#(tab)","from":"x"}"#) == nil)
    }

    @Test func paths() {
        let f = WebFiles(home: "/Users/x")
        #expect(["~", "~/a/../b", "/a/./b/", "c", "/", "/../x"].map(f.absolute) == ["/Users/x", "/Users/x/b", "/a/b", "/Users/x/c", "/", "/x"])
    }
}
