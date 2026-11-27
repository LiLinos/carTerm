import Foundation
import SFTPKit

/// Byte/file counters written from transfer tasks and read by the UI timer.
public final class TransferCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _bytes: UInt64 = 0
    private var _carried: UInt64 = 0
    private var _files = 0

    public init() {}
    public func add(bytes: UInt64) { lock.withLock { _bytes += bytes } }
    /// Bytes already there: a resumed partial file, or a file a retry skips (§6.3). They
    /// count as done but not towards the speed.
    public func carry(bytes: UInt64) { lock.withLock { _bytes += bytes; _carried += bytes } }
    public func fileDone() { lock.withLock { _files += 1 } }
    public var bytes: UInt64 { lock.withLock { _bytes } }
    public var carriedBytes: UInt64 { lock.withLock { _carried } }
    public var files: Int { lock.withLock { _files } }
}

/// One user action: a file or a directory tree, up or down.
@MainActor
public final class TransferJob: Identifiable {
    public enum Direction: Sendable { case upload, download }
    public enum State: Equatable, Sendable {
        case queued, planning, running, done
        case failed(String)
        case cancelled
        public var isFinished: Bool {
            switch self { case .done, .failed, .cancelled: true; default: false }
        }
    }

    public let id = UUID()
    public let direction: Direction
    /// Remote path (download) or local URL path (upload).
    public let source: String
    /// Local directory (download) or remote directory (upload).
    public let destination: String
    /// For downloads: the name to create in `destination` (defaults to the remote name).
    let localName: String?
    public internal(set) var state: State = .queued { didSet { if state.isFinished { finish() } } }
    public internal(set) var totalBytes: UInt64 = 0
    public internal(set) var totalFiles = 0
    public internal(set) var skipped: [String] = []
    public internal(set) var startedAt: Date?
    public internal(set) var finishedAt: Date?
    /// Final local URL of a finished download's top item.
    public internal(set) var resultURL: URL?
    /// Failed because the connection went away: retried when the host is back (§6.3).
    public internal(set) var interrupted = false
    /// A retry: files already complete at the destination are skipped.
    public internal(set) var isRetry = false
    public let counter = TransferCounter()
    var task: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(direction: Direction, source: String, destination: String, localName: String? = nil) {
        self.direction = direction
        self.source = source
        self.destination = destination
        self.localName = localName
    }

    public var title: String {
        direction == .download ? RemotePath.name(source) : (source as NSString).lastPathComponent
    }

    public var bytesDone: UInt64 { counter.bytes }
    public var filesDone: Int { counter.files }

    public var fractionDone: Double {
        totalBytes > 0 ? min(1, Double(bytesDone) / Double(totalBytes)) : (state == .done ? 1 : 0)
    }

    /// Average speed since start, bytes/s (bytes taken over from earlier attempts excluded).
    public var bytesPerSecond: Double {
        guard let s = startedAt else { return 0 }
        let t = (finishedAt ?? Date()).timeIntervalSince(s)
        return t > 0.05 ? Double(bytesDone - counter.carriedBytes) / t : 0
    }

    public func cancel() {
        if state == .queued { state = .cancelled }
        task?.cancel()
    }

    /// Suspends until the job is done, failed or cancelled.
    public func wait() async {
        if state.isFinished { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func finish() {
        finishedAt = finishedAt ?? Date()
        let w = waiters
        waiters = []
        w.forEach { $0.resume() }
    }
}

/// Runs jobs one at a time; inside a job several files transfer at once on the dedicated
/// transfer channel (§6.3). Files start while the job's outstanding bytes stay within one
/// file's window (so many small files run together, large ones one or two at a time) and at
/// most `maxConcurrentFiles` are in flight. M2: 16 small files at once made 5000 files ~3×
/// faster than 4, and 5–6× faster than `sftp -r`.
@MainActor
public final class TransferQueue {
    /// Posted (object: the queue) whenever jobs or their progress change; throttled to 4/s
    /// while transfers run. Any number of views can observe it.
    public static let didChangeNotification = Notification.Name("CarTermTransferQueueDidChange")

    public private(set) var jobs: [TransferJob] = []
    public var onChange: (() -> Void)?

    private func changed() {
        onChange?()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
    public var maxConcurrentFiles = 16
    /// Overrides the per-file request window (nil = `TransferOptions.recommended`).
    public var windowOverride: Int?

    private let client: () async throws -> SFTPClient
    /// When a job may go through rsync (§6.3 rsync); nil or a nil route: SFTP.
    public var rsyncRoute: (@MainActor () async -> RsyncRoute?)?
    private var running: TransferJob?
    private var timer: Timer?

    public init(client: @escaping () async throws -> SFTPClient) {
        self.client = client
    }

    public var activeJobs: [TransferJob] { jobs.filter { !$0.state.isFinished } }

    @discardableResult
    public func download(_ remote: String, toDirectory dir: URL, as name: String? = nil) -> TransferJob {
        add(TransferJob(direction: .download, source: remote, destination: dir.path, localName: name))
    }

    @discardableResult
    public func upload(_ local: URL, toDirectory remoteDir: String) -> TransferJob {
        add(TransferJob(direction: .upload, source: local.path, destination: remoteDir))
    }

    public func clearFinished() {
        jobs.removeAll { $0.state.isFinished }
        changed()
    }

    public func cancelAll() {
        jobs.forEach { $0.cancel() }
    }

    /// Queues a failed job again in its place; it continues where the last attempt stopped
    /// (§6.3 断点续传). Downloads keep the local name the first attempt used.
    @discardableResult
    public func retry(_ job: TransferJob) -> TransferJob? {
        guard case .failed = job.state, let i = jobs.firstIndex(where: { $0 === job }) else { return nil }
        let name = job.direction == .download ? (job.resultURL?.lastPathComponent ?? job.localName) : nil
        let again = TransferJob(direction: job.direction, source: job.source, destination: job.destination, localName: name)
        again.isRetry = true
        jobs[i] = again
        changed()
        pump()
        return again
    }

    /// Retries every job that failed because the connection went away.
    public func retryInterrupted() {
        for j in jobs where j.interrupted { retry(j) }
    }

    private func add(_ job: TransferJob) -> TransferJob {
        jobs.append(job)
        changed()
        pump()
        return job
    }

    private func pump() {
        guard running == nil, let next = jobs.first(where: { $0.state == .queued }) else {
            if running == nil { stopTimer() }
            return
        }
        running = next
        startTimer()
        next.task = Task { [weak self] in
            await self?.run(next)
            guard let self else { return }
            self.running = nil
            self.changed()
            self.pump()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func run(_ job: TransferJob) async {
        job.startedAt = Date()
        job.state = .planning
        changed()
        do {
            let c = try await client()
            var tuned = TransferOptions.recommended(for: try? await c.limits())
            if let w = windowOverride { tuned.window = w }
            let options = tuned
            var plan: TransferPlan
            switch job.direction {
            case .download:
                plan = try await c.planDownload(job.source, into: URL(fileURLWithPath: job.destination))
                if let name = job.localName, let first = plan.items.first {
                    // Rename the top item (e.g. a Finder promise or a de-duplicated name).
                    let oldRoot = first.localURL.path
                    let newRoot = URL(fileURLWithPath: job.destination).appendingPathComponent(name).path
                    for i in plan.items.indices {
                        let p = plan.items[i].localURL.path
                        plan.items[i].localURL = URL(fileURLWithPath: newRoot + p.dropFirst(oldRoot.count))
                    }
                }
                job.resultURL = plan.items.first?.localURL
            case .upload:
                plan = try SFTPClient.planUpload(URL(fileURLWithPath: job.source), into: job.destination)
            }
            job.totalBytes = plan.totalBytes
            job.totalFiles = plan.fileCount
            job.skipped = plan.skipped
            job.state = .running
            changed()

            if let route = await rsyncRoute?(), let root = plan.items.first {
                let local = job.direction == .upload ? job.source : root.localURL.path
                let remote = job.direction == .upload ? root.remotePath : job.source
                let outcome = try await runRsync(job, route, local: local, remote: remote, isDirectory: root.kind == .directory)
                switch outcome {
                case .done:
                    job.state = .done
                    changed()
                    return
                case .cancelled:
                    throw CancellationError()
                case .interrupted(let why):
                    job.interrupted = true
                    throw SFTPError.connectionLost(why)
                case .failed(let why):
                    throw RsyncError(message: why)
                case .unusable(let why):
                    // Not this server: SFTP from here on (and for its later jobs).
                    SFTPChannel.logger.info("rsync unusable, using SFTP: \(why, privacy: .public)")
                    route.unusable()
                }
            }

            for item in plan.items where item.kind == .directory {
                try Task.checkCancellation()
                switch job.direction {
                case .download:
                    try FileManager.default.createDirectory(at: item.localURL, withIntermediateDirectories: true)
                case .upload:
                    try await c.mkdirIfNeeded(item.remotePath)
                }
            }

            var files = plan.items.filter { $0.kind == .file }
            let counter = job.counter
            if job.isRetry {
                // Files the last attempt finished: same size and modification time.
                var left: [TransferItem] = []
                for item in files {
                    try Task.checkCancellation()
                    if try await alreadyThere(item, job.direction, c) {
                        counter.carry(bytes: item.size)
                        counter.fileDone()
                    } else {
                        left.append(item)
                    }
                }
                files = left
            }
            let direction = job.direction
            let limit = maxConcurrentFiles
            let budget = UInt64(options.bytesInFlight)
            try await withThrowingTaskGroup(of: UInt64.self) { group in
                var next = 0
                var inFlight = 0
                var inFlightBytes: UInt64 = 0
                func cost(_ item: TransferItem) -> UInt64 { max(1, min(item.size, budget)) }
                func fill() {
                    while next < files.count && inFlight < limit {
                        let item = files[next]
                        let c0 = cost(item)
                        guard inFlight == 0 || inFlightBytes + c0 <= budget else { break }
                        next += 1; inFlight += 1; inFlightBytes += c0
                        group.addTask {
                            switch direction {
                            case .download:
                                _ = try await c.download(item.remotePath, to: item.localURL, options: options,
                                                         progress: { counter.add(bytes: $0) }, resumed: { counter.carry(bytes: $0) })
                            case .upload:
                                _ = try await c.upload(item.localURL, to: item.remotePath, options: options,
                                                       progress: { counter.add(bytes: $0) }, resumed: { counter.carry(bytes: $0) })
                            }
                            counter.fileDone()
                            return c0
                        }
                    }
                }
                fill()
                while let done = try await group.next() {
                    inFlight -= 1; inFlightBytes -= done
                    fill()
                }
            }
            job.state = .done
        } catch is CancellationError {
            job.state = .cancelled
        } catch {
            if !Task.isCancelled, case SFTPError.connectionLost = error { job.interrupted = true }
            job.state = Task.isCancelled ? .cancelled : .failed(String(describing: error))
        }
        changed()
    }

    /// One rsync for the whole job (§6.3 rsync). Totals come from the SFTP plan; files rsync
    /// skips as unchanged count as done (carried) at the end.
    private func runRsync(_ job: TransferJob, _ route: RsyncRoute, local: String, remote: String,
                          isDirectory: Bool) async throws -> Rsync.Outcome {
        let fm = FileManager.default
        let script = fm.temporaryDirectory.appendingPathComponent("carterm-rsh-\(UUID().uuidString)")
        try Rsync.shellScript(ssh: route.ssh).write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o700)
        defer { try? fm.removeItem(at: script) }
        let direction: Rsync.Direction = job.direction == .upload ? .upload : .download
        let run = RsyncRun(counter: job.counter)
        let status = try await run.run(route.executable, route.extraArguments
                                       + Rsync.arguments(direction, local: local, remote: remote, isDirectory: isDirectory, rsh: script.path))
        let outcome = Rsync.outcome(status: status, stderr: run.stderrText, cancelled: Task.isCancelled, sawData: run.sawData)
        switch outcome {
        case .done:
            let c = job.counter
            if job.totalBytes > c.bytes { c.carry(bytes: job.totalBytes - c.bytes) }
            while c.files < job.totalFiles { c.fileDone() }
        case .cancelled where direction == .download:
            Self.removePartials(under: local, isDirectory: isDirectory)
        default:
            break
        }
        return outcome
    }

    /// rsync's partial files of a cancelled download (§6.3 rsync).
    static func removePartials(under local: String, isDirectory: Bool) {
        let fm = FileManager.default
        if !isDirectory {
            let dir = (local as NSString).deletingLastPathComponent + "/" + Rsync.partialDir
            try? fm.removeItem(atPath: dir + "/" + (local as NSString).lastPathComponent)
            if (try? fm.contentsOfDirectory(atPath: dir))?.isEmpty == true { try? fm.removeItem(atPath: dir) }
            return
        }
        guard let e = fm.enumerator(atPath: local) else { return }
        var found: [String] = []
        while let rel = e.nextObject() as? String {
            if (rel as NSString).lastPathComponent == Rsync.partialDir { found.append(local + "/" + rel); e.skipDescendants() }
        }
        found.forEach { try? fm.removeItem(atPath: $0) }
    }

    /// A retry's file is already complete at the destination: same size and mtime.
    private func alreadyThere(_ item: TransferItem, _ direction: TransferJob.Direction, _ c: SFTPClient) async throws -> Bool {
        switch direction {
        case .download:
            guard let mtime = item.mtime,
                  let a = try? FileManager.default.attributesOfItem(atPath: item.localURL.path),
                  (a[.size] as? NSNumber)?.uint64Value == item.size,
                  let d = a[.modificationDate] as? Date else { return false }
            return UInt32(d.timeIntervalSince1970) == mtime
        case .upload:
            guard let a = try? FileManager.default.attributesOfItem(atPath: item.localURL.path),
                  let d = a[.modificationDate] as? Date,
                  let r = try? await c.stat(item.remotePath) else { return false }
            return r.size == item.size && r.mtime == UInt32(d.timeIntervalSince1970)
        }
    }
}

/// `name`, `name 2`, `name 3`… — the first that does not exist in `dir` (Finder style).
public func uniqueLocalName(_ name: String, in dir: URL, fileManager: FileManager = .default) -> String {
    let ext = (name as NSString).pathExtension
    let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
    var candidate = name
    var n = 2
    while fileManager.fileExists(atPath: dir.appendingPathComponent(candidate).path) {
        candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
        n += 1
    }
    return candidate
}
