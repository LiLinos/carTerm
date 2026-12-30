import CryptoKit
import Foundation

/// The programs for servers that this carTerm goes with (technical-design.md §23.7). One from
/// GitHub has only this list of them, and downloads what a server needs from its own release;
/// one built here has them beside the list. The list is covered by the app's signature, and a
/// file is good when it is what the list says.
public struct ServerFiles: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        /// As on the release's page, and its size.
        public var name: String, size: Int
        /// SHA-256 of the file, and of the program in it: Safari unpacks what it has downloaded.
        public var sum: String, unpacked: String
        public var url: URL?
    }
    public var build = ""
    /// By the kind of machine, as Rust calls it.
    public var files: [String: File] = [:]

    /// As `Service/build.sh linux` and the app's build phase write it.
    public init?(_ list: String) {
        var from: URL?
        for line in list.split(separator: "\n") {
            let w = line.split(separator: " ").map(String.init)
            switch (w.first, w.count) {
            case ("build", 2): build = w[1]
            case ("from", 2): from = URL(string: w[1])
            case (let kind?, 5): if let n = Int(w[2]) { files[kind] = File(name: w[1], size: n, sum: w[3], unpacked: w[4]) }
            default: break
            }
        }
        guard !build.isEmpty, !files.isEmpty else { return nil }
        for k in files.keys { files[k]!.url = from?.appendingPathComponent(files[k]!.name) }
    }

    public static func sum(_ u: URL) -> String? {
        (try? Data(contentsOf: u, options: .mappedIfSafe)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
}

public extension ServerFiles.File {
    enum Trouble: Error, Equatable {
        case cancelled
        /// In the system's words.
        case network(String)
        /// The page has no such file, or answers otherwise than with it.
        case answer(Int)
        case other
        case disk(String)

        public var text: String {
            switch self {
            case .cancelled: ""
            case .network(let s): L("连不上 GitHub：\(s)")
            case .answer(404): L("GitHub 上没有这个文件。")
            case .answer(let n): L("GitHub 没有给这个文件（\(n)）。")
            case .other: L("文件不对，和这个 carTerm 不是同一版。")
            case .disk(let s): L("存不下来：\(s)")
            }
        }
    }

    /// Downloaded before, and whole.
    func kept(in folder: URL) -> URL? {
        let u = folder.appendingPathComponent(name)
        return ServerFiles.sum(u) == sum ? u : nil
    }

    /// Downloads it into `folder`, where only the newest stays. A connection that breaks off is
    /// taken up where it was; `wait`: seconds before each further try. `said`: bytes
    /// so far; nil: it waits before the next try.
    func get(into folder: URL, session: URLSession = ServerFiles.session, wait: [Double] = [1, 2, 4, 8], said: @escaping @Sendable (Int?) -> Void = { _ in }) async throws(Trouble) -> URL {
        if let u = kept(in: folder) { return u }
        guard let url else { throw .answer(404) }
        var rest: Data?, last = Trouble.other
        for pause in [0] + wait {
            if pause > 0 { said(nil); try? await Task.sleep(for: .seconds(pause)) }
            if Task.isCancelled { throw .cancelled }
            let one = Download()
            let (file, answer, error) = await one.run(session, url, rest: rest, said: said)
            rest = nil
            if let error = error as NSError? {
                if Task.isCancelled || error.code == NSURLErrorCancelled { throw .cancelled }
                rest = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                last = .network(error.localizedDescription)
                continue
            }
            defer { if let file { try? FileManager.default.removeItem(at: file) } }
            guard let file, let answer, [200, 206].contains(answer) else {
                last = .answer(answer ?? 0)
                if let answer, (400..<500).contains(answer), ![408, 416, 429].contains(answer) { throw last }
                continue
            }
            // What some networks answer instead of the file: tried again, from the start.
            guard ServerFiles.sum(file) == sum else { last = .other; continue }
            return try put(file, in: folder)
        }
        throw last
    }

    /// One that the user has downloaded, unpacked or not.
    func take(_ u: URL, into folder: URL) throws(Trouble) -> URL {
        let s = ServerFiles.sum(u)
        if s == sum { return try put(u, in: folder) }
        guard s == unpacked else { throw .other }
        // Packed anew it is another file with the same program: for this time.
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-\(unpacked.prefix(12)).gz"), p = Process()
        FileManager.default.createFile(atPath: to.path, contents: nil)
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-nc", u.path]
        do { p.standardOutput = try FileHandle(forWritingTo: to); try p.run() } catch { throw .disk(error.localizedDescription) }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw .disk("gzip \(p.terminationStatus)") }
        return to
    }

    private func put(_ u: URL, in folder: URL) throws(Trouble) -> URL {
        let fm = FileManager.default, to = folder.appendingPathComponent(name), new = folder.appendingPathComponent(name + ".new")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for old in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) { try? fm.removeItem(at: old) }
            try fm.copyItem(at: u, to: new)
            try fm.moveItem(at: new, to: to)
        } catch { throw .disk(error.localizedDescription) }
        return to
    }
}

public extension ServerFiles {
    /// Nothing is remembered between downloads; silence for 20 seconds is an end.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()
}

/// One try. The async ways of URLSession do not tell how far a download is.
private final class Download: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?, isOver = false

    func run(_ session: URLSession, _ url: URL, rest: Data?, said: @escaping @Sendable (Int?) -> Void) async -> (URL?, Int?, (any Error)?) {
        await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                let end: @Sendable (URL?, URLResponse?, (any Error)?) -> Void = { file, r, e in
                    // The file is gone when this returns.
                    let mine = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-\(UUID().uuidString)")
                    let kept = file.flatMap { (try? FileManager.default.moveItem(at: $0, to: mine)) != nil ? mine : nil }
                    self.lock.withLock { self.isOver = true }
                    done.resume(returning: (kept, (r as? HTTPURLResponse)?.statusCode, e))
                }
                let t = rest.map { session.downloadTask(withResumeData: $0, completionHandler: end) } ?? session.downloadTask(with: url, completionHandler: end)
                lock.withLock { task = t }
                t.resume()
                if Task.isCancelled { t.cancel() }
                Task { [self] in
                    while !lock.withLock({ isOver }) {
                        said(Int(t.countOfBytesReceived))
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                }
            }
        } onCancel: { lock.withLock { task }?.cancel() }
    }
}
