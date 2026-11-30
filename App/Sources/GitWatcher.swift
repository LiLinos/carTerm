import AppKit
import SessionCore
import SSHControl

/// What the files panel knows of the repository its directory is in (technical-design.md §19):
/// runs git where the files are, and only when something says the repository changed.
@MainActor
final class GitWatcher {
    struct Repo: Equatable {
        /// As git names them (symbolic links resolved).
        let root: String
        let gitDir: String
        /// The panel's directory when it was found, and that directory relative to the root
        /// ("" or "a/b/"): paths in the panel are mapped through these.
        let dir: String
        let prefix: String
    }

    enum State: Equatable {
        /// Nothing asked yet, or no directory.
        case idle
        case notARepository
        case noGit
        case ready
        /// A command ran into its time limit: no more refreshing on its own.
        case slow
    }

    static let timeout = 5
    /// Commits read at first, and with each "earlier commits".
    static let page = 60
    static let nextPage = 100

    private(set) var state = State.idle
    private(set) var repo: Repo?
    private(set) var status: Git.Status?
    private(set) var marks: Git.Marks?
    private(set) var commits: [Git.Commit] = []
    private(set) var rows: [Git.Row] = []
    /// More history may follow what is loaded.
    private(set) var hasMore = false
    /// The history is wanted (the Git view shows).
    var wantsHistory = false { didSet { if wantsHistory && !oldValue { Task { await refresh(history: true) } } } }
    /// The status is wanted even without the Git view (the tree's marks, a preference).
    var wantsMarks = true
    var includeRemotes = UserDefaults.standard.bool(forKey: "gitShowRemotes") {
        didSet {
            guard includeRemotes != oldValue else { return }
            UserDefaults.standard.set(includeRemotes, forKey: "gitShowRemotes")
            Task { await refresh(history: true) }
        }
    }
    var onChange: (() -> Void)?

    private var backend: FileBackend?
    private var dir: String?
    /// Bumped whenever the directory or host changes: answers for an older one are dropped.
    private var generation = 0
    private var indexStamp: String?
    private var historyStamp: String?
    private var busy = false
    /// Hosts found to have no git, until the app quits.
    private var withoutGit = Set<String>()
    /// git commands run, for the self-test's account of the overhead.
    private(set) var commandsRun = 0

    private var active: Bool { wantsMarks || wantsHistory }

    // MARK: Following the panel

    /// The panel shows `dir` on `backend` (nil: nothing).
    func follow(_ backend: FileBackend?, dir: String?) {
        guard backend !== self.backend || dir != self.dir else { return }
        self.backend = backend
        self.dir = dir
        generation += 1
        // Inside the repository already known, by the panel's own paths: only the prefix moves.
        if let r = repo, let dir, backend != nil, dir == r.dir || dir.hasPrefix(r.dir == "/" ? "/" : r.dir + "/"), state == .ready || state == .slow {
            let below = dir == r.dir ? "" : String(dir.dropFirst(r.dir == "/" ? 1 : r.dir.count + 1)) + "/"
            // A folder with a repository of its own inside this one is asked about afresh.
            repo = Repo(root: r.root, gitDir: r.gitDir, dir: dir, prefix: r.prefix + below)
            if active { Task { await locate() } }
            onChange?()
            return
        }
        clear(.idle)
        if active { Task { await locate() } }
    }

    private func clear(_ s: State) {
        state = s
        repo = nil
        status = nil
        marks = nil
        commits = []
        rows = []
        hasMore = false
        indexStamp = nil
        historyStamp = nil
        onChange?()
    }

    /// Finds the repository of the panel's directory, then reads what is wanted.
    private func locate() async {
        guard let backend, let dir else { return }
        let gen = generation
        guard !withoutGit.contains(backend.hostLabel) else { clear(.noGit); return }
        guard let r = await run(Git.locateArguments, in: dir) else { return }
        guard gen == generation else { return }
        if r.status == Git.notFound { withoutGit.insert(backend.hostLabel); clear(.noGit); return }
        let lines = String(decoding: r.out, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard r.status == 0, lines.count >= 2, lines[0].hasPrefix("/") else { clear(.notARepository); return }
        let found = Repo(root: lines[0], gitDir: lines[1], dir: dir, prefix: lines.count > 2 ? lines[2] : "")
        let same = found.root == repo?.root && found.gitDir == repo?.gitDir
        repo = found
        if same, state == .ready || state == .slow { onChange?(); return }
        state = .ready
        status = nil
        marks = nil
        commits = []
        rows = []
        indexStamp = nil
        historyStamp = nil
        await refresh(history: wantsHistory)
    }

    // MARK: Refreshing

    /// The panel's regular check (every 2 s while it shows): a look at four files in the git
    /// directory, and git itself only when one of them changed.
    func tick() async {
        guard active, state == .ready, let repo, let backend, !busy else { return }
        let gen = generation
        let watched = Git.watched(gitDir: repo.gitDir)
        func stamp(_ paths: [String]) async -> String {
            var s = ""
            for p in paths {
                let a = try? await backend.lstat(p)
                s += "\(a?.mtime ?? 0):\(a?.size ?? 0);"
            }
            return s
        }
        let index = await stamp([watched.index])
        let history = await stamp(watched.history)
        guard gen == generation else { return }
        // The first look after the repository was read only notes what the files are.
        let first = indexStamp == nil && status != nil
        let indexChanged = index != indexStamp, historyChanged = history != historyStamp
        indexStamp = index
        historyStamp = history
        if !first, indexChanged || historyChanged { await refresh(history: wantsHistory && historyChanged) }
    }

    /// The panel saw a folder change, an editor saved, the app came forward, or the refresh
    /// button: the work tree may differ without the git directory showing it.
    func workTreeMayHaveChanged() {
        guard active, state == .ready else { return }
        Task { await refresh(history: false) }
    }

    /// The refresh button: everything again, also for a repository given up on as slow.
    func reload() {
        guard active, dir != nil else { return }
        if state == .slow { state = .ready }
        if repo == nil { Task { await locate() } } else { Task { await refresh(history: wantsHistory) } }
    }

    private func refresh(history: Bool) async {
        guard state == .ready, let repo, !busy else { return }
        busy = true
        defer { busy = false }
        let gen = generation
        guard let s = await run(Git.statusArguments, in: repo.root), gen == generation else { return }
        if s.status == Git.timedOut { state = .slow; onChange?(); return }
        guard s.status == 0 else { return }
        let new = Git.Status(porcelain: s.out)
        let headMoved = new.head != status?.head || new.branch != status?.branch
        status = new
        marks = Git.Marks(new)
        if wantsHistory, history || headMoved || commits.isEmpty {
            await loadHistory(count: max(Self.page, commits.count), gen: gen)
        }
        guard gen == generation else { return }
        onChange?()
    }

    private func loadHistory(count: Int, gen: Int) async {
        guard let repo, let status, status.head != nil else { commits = []; rows = []; hasMore = false; return }
        let args = Git.logArguments(count: count + 1, remotes: includeRemotes, hasUpstream: status.upstream != nil)
        guard let l = await run(args, in: repo.root), gen == generation else { return }
        if l.status == Git.timedOut { state = .slow; return }
        guard l.status == 0 else { return }
        var list = Git.Commit.parse(log: l.out)
        hasMore = list.count > count
        if hasMore { list.removeLast() }
        commits = list
        rows = Git.layout(list)
    }

    /// The next page of history.
    func loadMore() {
        guard hasMore, state == .ready, !busy else { return }
        Task {
            busy = true
            defer { busy = false }
            await loadHistory(count: commits.count + Self.nextPage, gen: generation)
            onChange?()
        }
    }

    /// What a commit's popover shows: its whole message and the files it changed.
    func details(of hash: String) async -> Git.Details? {
        guard let repo else { return nil }
        if let r = await run(Git.Details.arguments(hash: hash), in: repo.root), r.status == 0, let d = Git.Details(show: r.out) { return d }
        // A git that does not know --diff-merges (before 2.31): without it.
        guard let r = await run(Git.Details.arguments(hash: hash, diffMerges: false), in: repo.root), r.status == 0 else { return nil }
        return Git.Details(show: r.out)
    }

    // MARK: Paths

    /// The mark of a row of the panel (an absolute path under the panel's directory).
    func mark(forPanelPath path: String, isDirectory: Bool) -> Git.Mark? {
        guard let repo, let marks, let rel = relative(path, repo) else { return nil }
        return marks.mark(for: rel, folder: isDirectory)
    }

    private func relative(_ path: String, _ repo: Repo) -> String? {
        let base = repo.dir == "/" ? "/" : repo.dir + "/"
        guard path.hasPrefix(base) else { return nil }
        return repo.prefix + String(path.dropFirst(base.count))
    }

    // MARK: Running git

    /// This Mac's git, found once through the login shell (it may be Homebrew's); nil: none.
    /// `/usr/bin/git` without the developer tools is a stub that asks to install them.
    private static var localGit: String??

    private static func resolveLocalGit() async -> String? {
        if let known = localGit { return known }
        #if DEBUG
        if let g = UserDefaults.standard.string(forKey: "selfTestGit") { localGit = .some(g); return g }
        #endif
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let r = await TimedProcess.run(shell, ["-l", "-c", "command -v git"], timeout: 8)
        var path = r.status == 0 ? r.stdout.split(separator: "\n").last.map(String.init) : nil
        if path == nil || path?.hasPrefix("/") == false { path = FileManager.default.isExecutableFile(atPath: "/usr/bin/git") ? "/usr/bin/git" : nil }
        if path == "/usr/bin/git" {
            let tools = await TimedProcess.run("/usr/bin/xcode-select", ["-p"], timeout: 5)
            if tools.status != 0 { path = nil }
        }
        localGit = .some(path)
        return path
    }

    private func run(_ args: [String], in dir: String) async -> (status: Int32, out: Data)? {
        guard let backend else { return nil }
        var git = "git"
        if backend.isLocal {
            guard let local = await Self.resolveLocalGit() else { return (Git.notFound, Data()) }
            git = local
        }
        commandsRun += 1
        let r = await backend.runScript(Git.watchdog, arguments: [String(Self.timeout)] + Git.arguments(args, in: dir, git: git))
        return (r.status, Data(r.stdout.utf8))
    }
}
