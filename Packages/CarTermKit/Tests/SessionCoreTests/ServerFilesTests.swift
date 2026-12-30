import Foundation
@testable import SessionCore
import Testing

/// Downloading the program for a server (technical-design.md §23.7), against answers made here.
@Suite(.serialized) struct ServerFilesTests {
    /// Answers in turn: a status and a body, or an error.
    final class Page: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var answers: [Result<(Int, Data), URLError>] = []
        nonisolated(unsafe) static var asked: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            Self.asked.append(request.url!.absoluteString)
            switch Self.answers.isEmpty ? .failure(URLError(.notConnectedToInternet)) : Self.answers.removeFirst() {
            case .failure(let e): client?.urlProtocol(self, didFailWithError: e)
            case .success(let (status, body)):
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }
    private let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [Page.self]; return URLSession(configuration: c) }()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ct-files-\(UUID().uuidString)")

    /// A program, packed, and the file as the list has it.
    private func made() throws -> (program: URL, packed: Data, file: ServerFiles.File) {
        let at = FileManager.default.temporaryDirectory.appendingPathComponent("ct-program-\(UUID().uuidString)")
        try Data((0..<9000).map { UInt8($0 % 251) }).write(to: at)
        let p = Process(), out = Pipe()
        (p.executableURL, p.arguments, p.standardOutput) = (URL(fileURLWithPath: "/usr/bin/gzip"), ["-9nc", at.path], out)
        try p.run()
        let packed = out.fileHandleForReading.readDataToEndOfFile()
        let z = at.appendingPathExtension("gz")
        try packed.write(to: z)
        let list = "build b7\nx86_64 one.gz \(packed.count) \(ServerFiles.sum(z)!) \(ServerFiles.sum(at)!)\nfrom https://example.com/v1/\n"
        return (at, packed, try #require(ServerFiles(list)?.files["x86_64"]))
    }

    @Test func readsTheList() throws {
        let l = try #require(ServerFiles("build 172b\nx86_64 a-x.gz 12 aa bb\naarch64 a-a.gz 13 cc dd\nfrom https://example.com/r/download/v1.2.3/\n"))
        #expect(l.build == "172b" && l.files["aarch64"]?.url?.absoluteString == "https://example.com/r/download/v1.2.3/a-a.gz")
        #expect(l.files["x86_64"] == .init(name: "a-x.gz", size: 12, sum: "aa", unpacked: "bb", url: URL(string: "https://example.com/r/download/v1.2.3/a-x.gz")))
        // Built here: nowhere to download from.
        #expect(ServerFiles("build 1\nx86_64 a 1 a b\n")?.files["x86_64"]?.url == nil)
        #expect(ServerFiles("") == nil && ServerFiles("build 1\n") == nil)
    }

    @Test func triesAgainAndKeepsIt() async throws {
        let (_, packed, f) = try made()
        Page.asked = []
        Page.answers = [.failure(URLError(.timedOut)), .success((503, Data())), .success((200, Data("sign in first".utf8))), .success((200, packed))]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: folder.appendingPathComponent("older.gz"))
        let u = try await f.get(into: folder, session: session, wait: [0, 0, 0, 0])
        #expect(try Data(contentsOf: u) == packed && Page.asked == Array(repeating: "https://example.com/v1/one.gz", count: 4))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["one.gz"])
        // Not again; and not a broken one.
        #expect(try await f.get(into: folder, session: session, wait: []) == u && Page.asked.count == 4)
        try Data("x".utf8).write(to: u)
        #expect(f.kept(in: folder) == nil)
    }

    @Test func saysWhyNot() async throws {
        let (_, _, f) = try made()
        func why(_ a: [Result<(Int, Data), URLError>], _ wait: [Double]) async -> ServerFiles.File.Trouble? {
            (Page.answers, Page.asked) = (a, [])
            do { _ = try await f.get(into: folder, session: session, wait: wait); return nil } catch { return error }
        }
        // Not there: no use in asking again.
        #expect(await why([.success((404, Data()))], [0, 0]) == .answer(404) && Page.asked.count == 1)
        #expect(await why([.success((200, Data("a".utf8))), .success((200, Data("b".utf8)))], [0]) == .other)
        guard case .network(let s)? = await why([.failure(URLError(.cannotFindHost)), .failure(URLError(.cannotFindHost))], [0]) else { Issue.record("network"); return }
        #expect(!s.isEmpty && Page.asked.count == 2)
        let t = Task { await why([.failure(URLError(.timedOut))], [30]) }
        try await Task.sleep(for: .milliseconds(200))
        t.cancel()
        #expect(await t.value == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("one.gz").path))
    }

    @Test func takesOneDownloadedByHand() throws {
        let (program, packed, f) = try made()
        #expect(throws: ServerFiles.File.Trouble.other) { try f.take(URL(fileURLWithPath: "/bin/ls"), into: folder) }
        let z = folder.appendingPathExtension("gz")
        try packed.write(to: z)
        #expect(try f.take(z, into: folder) == folder.appendingPathComponent("one.gz") && f.kept(in: folder) != nil)
        // Safari has unpacked it.
        let again = try f.take(program, into: folder), p = Process(), out = Pipe()
        (p.executableURL, p.arguments, p.standardOutput) = (URL(fileURLWithPath: "/usr/bin/gunzip"), ["-c", again.path], out)
        try p.run()
        #expect(try out.fileHandleForReading.readDataToEndOfFile() == Data(contentsOf: program))
    }
}
