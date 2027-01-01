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
    /// For what changes the repository (§19.8): a commit runs hooks, a checkout may be large.
    static let operationTimeout = 60
    /// Commits read at first, and with each "earlier commits".
    static let page = 60
    static let nextPage = 100
    /// How far the first page is stretched to reach the commit checked out, when other
    /// branches have that many newer commits.
    static let headSearchLimit = 480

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
    private(set) var includeRemotes = showsRemotes
    /// As every window has it, and the settings (§16.1).
    static var showsRemotes: Bool {
        get { UserDefaults.standard.bool(forKey: "gitShowRemotes") }
        set {
            guard newValue != showsRemotes else { return }
            UserDefaults.standard.set(newValue, forKey: "gitShowRemotes")
            NotificationCenter.default.post(name: remotesDidChange, object: nil)
        }
    }
    static let remotesDidChange = Notification.Name("CarTermGitRemotesDidChange")
    func remotesChanged() {
        guard includeRemotes != Self.showsRemotes else { return }
        includeRemotes = Self.showsRemotes
        onChange?()
        Task { await refresh(history: true) }
    }
    var onChange: (() -> Void)?

    private var backend: FileBackend?
    private var dir: String?
    /// Bumped whenever the directory or host changes: answers for an older one are dropped.
    private var generation = 0
    private var indexStamp: String?
    private var historyStamp: String?
    private var busy = false
    /// A refresh was asked for while one ran (true: with the history).
    private var again: Bool?
    /// An operation of the Git view is running: one at a time.
    private(set) var operating = false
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
        guard r.status == 0, lines.count >= 2, case let root = Git.place(lines[0]), root.hasPrefix("/") else { clear(.notARepository); return }
        let found = Repo(root: root, gitDir: Git.place(lines[1]), dir: dir, prefix: lines.count > 2 ? lines[2] : "")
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

    /// Reads the status (and the history, if asked or if HEAD moved). Asked while a reading is
    /// under way, it is done once more after that one: what changed meanwhile is not lost.
    private func refresh(history: Bool) async {
        guard state == .ready, repo != nil else { return }
        if busy { again = (again ?? false) || history; return }
        busy = true
        var history = history
        while true {
            await refreshOnce(history: history)
            guard let more = again, state == .ready else { break }
            again = nil
            history = more
        }
        again = nil
        busy = false
    }

    private func refreshOnce(history: Bool) async {
        guard let repo else { return }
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
        guard let repo, let status, let head = status.head else { commits = []; rows = []; hasMore = false; return }
        var count = count
        while true {
            let args = Git.logArguments(count: count + 1, remotes: includeRemotes, hasUpstream: status.upstream != nil)
            guard let l = await run(args, in: repo.root), gen == generation else { return }
            if l.status == Git.timedOut { state = .slow; return }
            guard l.status == 0 else { return }
            var list = Git.Commit.parse(log: l.out)
            hasMore = list.count > count
            if hasMore { list.removeLast() }
            // On a branch that other branches have long passed, the commit checked out is
            // older than this whole page: read on until it shows (the view opens on it).
            if hasMore, count < Self.headSearchLimit, !list.contains(where: { $0.hash == head }) {
                count = min(count * 2, Self.headSearchLimit)
                continue
            }
            commits = list
            rows = Git.layout(list)
            return
        }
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

    // MARK: Operations (§19.8)

    /// Does `op` and reads the repository again. Nil when it worked, otherwise what git said.
    func perform(_ op: Git.Operation) async -> String? {
        guard let repo, state == .ready, !operating else { return nil }
        operating = true
        defer { operating = false }
        let gen = generation
        let r = await run(op.arguments, in: repo.root, timeout: Self.operationTimeout, options: Git.Operation.options)
        guard gen == generation else { return nil }
        while busy { try? await Task.sleep(for: .milliseconds(30)) }
        // What the operation did to the git directory is read here, not found again by the
        // next check.
        indexStamp = nil
        historyStamp = nil
        await refresh(history: true)
        guard let r, r.status != 0 else { return nil }
        if r.status == Git.timedOut { return L("\(Self.operationTimeout) 秒内没有完成，已停止。") }
        let said = (r.error.isEmpty ? String(decoding: r.out, as: UTF8.self) : r.error).trimmingCharacters(in: .whitespacesAndNewlines)
        return said.isEmpty ? L("git 以 \(r.status) 退出，没有说明原因。") : said
    }

    /// The branches to switch to, read when the menu opens.
    func branches() async -> Git.Branches? {
        guard let repo, let r = await run(Git.Branches.arguments, in: repo.root), r.status == 0 else { return nil }
        return Git.Branches(refs: r.out)
    }

    /// Before a command that a self-test's tab runs: nothing of the author's configuration.
    static var tabEnvironment: String { testEnvironment.isEmpty ? "" : testEnvironment.joined(separator: " ") + " " }

    static var testEnvironment: [String] {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTestGit") != nil { return ["GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1", "LESSHISTFILE=-"] }
        #endif
        return []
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

    private func run(_ args: [String], in dir: String, timeout: Int = GitWatcher.timeout, options: [String] = []) async -> (status: Int32, out: Data, error: String)? {
        guard let backend else { return nil }
        var git = "git"
        if backend.isLocal {
            guard let local = await Self.resolveLocalGit() else { return (Git.notFound, Data(), "") }
            git = local
        }
        commandsRun += 1
        let r = await backend.runScript(Git.watchdog, arguments: [String(timeout)]
            + Git.arguments(args, in: dir, git: git, environment: Self.testEnvironment, options: options))
        return (r.status, Data(r.stdout.utf8), r.stderr)
    }
}
