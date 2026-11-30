import Foundation
import SSHControl

/// What carTerm shows of a git repository (technical-design.md §19): parsed from git's own
/// output, no git library.
public enum Git {
    /// How a path differs from HEAD, as the file tree marks it (§19.3a). Ordered by how much it
    /// matters: a folder shows the gravest state among what it holds.
    public enum Mark: Int, Comparable, Sendable {
        case renamed = 1, untracked, added, modified, deleted, conflicted

        public static func < (a: Mark, b: Mark) -> Bool { a.rawValue < b.rawValue }

        /// The letter beside a file's name.
        public var letter: String {
            switch self {
            case .renamed: "R"
            case .untracked: "U"
            case .added: "A"
            case .modified: "M"
            case .deleted: "D"
            case .conflicted: "!"
            }
        }
    }

    public struct Change: Equatable, Sendable {
        /// Relative to the repository's root.
        public var path: String
        /// For a rename: where it was.
        public var from: String?
        /// Its state in the index against HEAD; nil: nothing staged.
        public var staged: Mark?
        /// Its state in the work tree against the index; nil: nothing unstaged.
        public var unstaged: Mark?

        public var mark: Mark { max(staged ?? .renamed, unstaged ?? .renamed) }
        public var isUntrackedDirectory: Bool { unstaged == .untracked && path.hasSuffix("/") }
    }

    public struct Status: Equatable, Sendable {
        /// The branch's name; nil when HEAD is detached.
        public var branch: String?
        /// HEAD's commit (full hash); nil in a repository without commits.
        public var head: String?
        public var upstream: String?
        public var ahead = 0
        public var behind = 0
        public var changes: [Change] = []

        public init() {}

        /// `git status --porcelain=v2 --branch -z`.
        public init(porcelain data: Data) {
            // NUL ends every record; a rename's record is followed by one more field, the old path.
            let fields = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
            var i = 0
            while i < fields.count {
                let f = fields[i]
                i += 1
                if f.hasPrefix("# ") {
                    let parts = f.dropFirst(2).split(separator: " ", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    switch parts[0] {
                    case "branch.oid": head = parts[1] == "(initial)" ? nil : parts[1]
                    case "branch.head": branch = parts[1] == "(detached)" ? nil : parts[1]
                    case "branch.upstream": upstream = parts[1]
                    case "branch.ab":
                        for p in parts[1].split(separator: " ") {
                            if p.hasPrefix("+") { ahead = Int(p.dropFirst()) ?? 0 }
                            if p.hasPrefix("-") { behind = Int(p.dropFirst()) ?? 0 }
                        }
                    default: break
                    }
                } else if f.hasPrefix("1 ") {
                    // 1 XY sub mH mI mW hH hI path
                    let p = f.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                    guard p.count == 9 else { continue }
                    changes.append(Change(path: String(p[8]), from: nil, staged: Self.mark(p[1].first), unstaged: Self.mark(p[1].last)))
                } else if f.hasPrefix("2 ") {
                    // 2 XY sub mH mI mW hH hI Xscore path, then the original path as its own field
                    let p = f.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                    guard p.count == 10 else { continue }
                    let from = i < fields.count ? fields[i] : nil
                    i += 1
                    let x = p[1].first, y = p[1].last
                    changes.append(Change(path: String(p[9]), from: from, staged: x == "." ? nil : (x == "R" || x == "C" ? .renamed : Self.mark(x)),
                                          unstaged: Self.mark(y)))
                } else if f.hasPrefix("u ") {
                    // u XY sub m1 m2 m3 mW h1 h2 h3 path
                    let p = f.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                    guard p.count == 11 else { continue }
                    changes.append(Change(path: String(p[10]), from: nil, staged: nil, unstaged: .conflicted))
                } else if f.hasPrefix("? ") {
                    changes.append(Change(path: String(f.dropFirst(2)), from: nil, staged: nil, unstaged: .untracked))
                }
            }
        }

        private static func mark(_ c: Character?) -> Mark? {
            switch c {
            case "M", "T": .modified
            case "A": .added
            case "D": .deleted
            case "R", "C": .renamed
            case "U": .conflicted
            default: nil
            }
        }

        /// The mark of every changed path and of every folder above one, by path relative to
        /// the root (folders without a trailing slash). What lies inside an untracked folder is
        /// found with `mark(for:)`.
        public func marks() -> (files: [String: Mark], folders: [String: Mark], untrackedFolders: [String]) {
            var files: [String: Mark] = [:], folders: [String: Mark] = [:], untracked: [String] = []
            for c in changes {
                var path = c.path
                if c.isUntrackedDirectory {
                    path.removeLast()
                    untracked.append(path + "/")
                    folders[path] = max(folders[path] ?? .renamed, .untracked)
                } else {
                    files[path] = c.mark
                }
                var dir = (path as NSString).deletingLastPathComponent
                while !dir.isEmpty {
                    folders[dir] = max(folders[dir] ?? .renamed, c.mark)
                    dir = (dir as NSString).deletingLastPathComponent
                }
            }
            return (files, folders, untracked)
        }
    }

    /// The marks of one repository, looked up by path relative to its root.
    public struct Marks: Sendable {
        private let files: [String: Mark]
        private let folders: [String: Mark]
        private let untrackedFolders: [String]

        public init(_ status: Status) {
            (files, folders, untrackedFolders) = status.marks()
        }

        public var isEmpty: Bool { files.isEmpty && folders.isEmpty }

        /// `folder`: the path is a directory. Nil: nothing to show for it.
        public func mark(for path: String, folder: Bool) -> Mark? {
            if let m = folder ? folders[path] : files[path] { return m }
            return untrackedFolders.contains { path.hasPrefix($0) } ? .untracked : nil
        }
    }

    public struct Commit: Equatable, Sendable {
        public var hash: String
        public var parents: [String]
        /// Branch and tag names on it, as `git log %D` gives them (`HEAD -> main`, `tag: v1`).
        public var refs: [String]
        public var author: String
        public var date: Date
        public var subject: String

        public var short: String { String(hash.prefix(7)) }

        /// `%H%x00%P%x00%D%x00%an%x00%at%x00%s%x1e` records.
        public static let format = "%H%x00%P%x00%D%x00%an%x00%at%x00%s%x1e"

        public static func parse(log data: Data) -> [Commit] {
            data.split(separator: 0x1e, omittingEmptySubsequences: true).compactMap { record in
                var bytes = record
                while let first = bytes.first, first == 0x0a || first == 0x0d { bytes = bytes.dropFirst() }
                let f = bytes.split(separator: 0, maxSplits: 5, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
                guard f.count == 6, f[0].count >= 7 else { return nil }
                return Commit(hash: f[0], parents: f[1].split(separator: " ").map(String.init),
                              refs: f[2].isEmpty ? [] : f[2].components(separatedBy: ", "),
                              author: f[3], date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0), subject: f[5])
            }
        }
    }

    /// What a commit's popover shows beyond the list (§19.3 详情).
    public struct Details: Equatable, Sendable {
        public var author: String
        public var email: String
        public var date: Date
        /// The whole message: subject, a blank line, the body.
        public var message: String
        /// What it changed against its (first) parent.
        public var files: [Change]

        public var body: String {
            guard let r = message.range(of: "\n") else { return "" }
            return String(message[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// `diffMerges`: compare a merge with its first parent (git 2.31 and later).
        public static func arguments(hash: String, diffMerges: Bool = true) -> [String] {
            ["show", "--no-color", "--format=%an%x00%ae%x00%at%x00%B%x1e", "--name-status", "-M"]
                + (diffMerges ? ["--diff-merges=first-parent"] : []) + [hash, "--"]
        }

        public init?(show data: Data) {
            guard let end = data.firstIndex(of: 0x1e) else { return nil }
            let head = data[data.startIndex..<end].split(separator: 0, maxSplits: 3, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard head.count == 4 else { return nil }
            author = head[0]
            email = head[1]
            date = Date(timeIntervalSince1970: TimeInterval(head[2]) ?? 0)
            message = head[3].trimmingCharacters(in: .whitespacesAndNewlines)
            // Then `M\tpath` lines; a rename is `R100\told\tnew`.
            files = String(decoding: data[data.index(after: end)...], as: UTF8.self).split(separator: "\n").compactMap { line in
                let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard p.count >= 2, let c = p[0].first else { return nil }
                let mark: Mark? = switch c {
                case "M", "T": .modified
                case "A": .added
                case "D": .deleted
                case "R", "C": .renamed
                case "U": .conflicted
                default: nil
                }
                guard let mark else { return nil }
                return p.count >= 3 ? Change(path: p[2], from: p[1], staged: mark, unstaged: nil) : Change(path: p[1], from: nil, staged: mark, unstaged: nil)
            }
        }
    }

    /// A commit's place in the drawn history (§19.4): its lane, and the lines that cross its row.
    public struct Row: Equatable, Sendable {
        /// A line through the row: from a lane at the row's top to a lane at its bottom. Either
        /// end nil: the line starts or ends at this row's dot.
        public struct Segment: Equatable, Sendable {
            public var from: Int?
            public var to: Int?
            /// The lane whose colour the line has.
            public var colour: Int
        }
        public var lane: Int
        /// The colour of the commit's own line: its dot's, and its branch names'.
        public var colour: Int
        public var segments: [Segment]
        /// Lanes beyond the last one drawn, folded into one grey line (0: none).
        public var hidden: Int

        /// The lanes whose line runs straight through the row and is crossed, at the dot's
        /// level, by a line reaching or leaving the dot sideways.
        public var crossed: [Int] {
            var out = Set<Int>()
            for s in segments {
                guard (s.from == nil) != (s.to == nil), let end = s.from ?? s.to, abs(end - lane) > 1 else { continue }
                for k in (min(end, lane) + 1)..<max(end, lane) where segments.contains(where: { $0.from == k && $0.to == k }) { out.insert(k) }
            }
            return out.sorted()
        }
    }

    /// The most lanes drawn; the rest are one grey line in the place after them.
    public static let maxLanes = 8

    /// Lays the commits (newest first, as `git log --date-order` lists them) out in lanes
    /// (§19.4 排线规则). The branch checked out, HEAD and its first parents, has lane 0 and
    /// colour 0 to itself. A commit continues the leftmost lane that was waiting for it and its
    /// first parent stays on that lane, also when another line already leads to that parent:
    /// the lines meet in the parent's row. Every other parent joins the nearest line leading to
    /// it or gets a lane of its own. Lanes from `maxLanes` on are folded into the place
    /// `maxLanes`.
    public static func layout(_ commits: [Commit], maxLanes: Int = Git.maxLanes) -> [Row] {
        // The branch checked out: from HEAD down its first parents.
        var chain = Set<String>()
        let head = commits.first { $0.refs.contains { $0 == "HEAD" || $0.hasPrefix("HEAD -> ") } }?.hash
        if let head {
            let parent = Dictionary(commits.map { ($0.hash, $0.parents.first) }, uniquingKeysWith: { a, _ in a })
            var next: String? = head
            while let h = next, parent[h] != nil, chain.insert(h).inserted { next = parent[h] ?? nil }
        }
        /// Per lane: the hash it waits for and its colour.
        var lanes: [(hash: String, colour: Int)?] = []
        var nextColour = 1
        var rows: [Row] = []
        func put(_ i: Int, _ hash: String, _ colour: Int) {
            while lanes.count <= i { lanes.append(nil) }
            lanes[i] = (hash: hash, colour: colour)
        }
        for c in commits {
            let before = lanes
            // The lanes waiting for this commit: it sits on the first, the others end here.
            let waiting = lanes.indices.filter { lanes[$0]?.hash == c.hash }
            /// A lane nothing uses: not the one kept for HEAD's branch, and not one that ends in
            /// this row (coming in from above and leaving below would read as one line).
            func free() -> Int {
                var i = chain.isEmpty ? 0 : 1
                while (i < lanes.count && lanes[i] != nil) || waiting.contains(i) { i += 1 }
                return i
            }
            let lane: Int, colour: Int
            if chain.contains(c.hash) {
                lane = 0
                colour = 0
            } else if let first = waiting.first {
                lane = first
                colour = lanes[first]!.colour
            } else {
                lane = free()
                colour = nextColour
                nextColour += 1
            }
            for w in waiting { lanes[w] = nil }
            var segments: [Row.Segment] = []
            // Lines of other branches pass straight through.
            for i in before.indices where before[i] != nil && !waiting.contains(i) {
                segments.append(.init(from: i, to: i, colour: before[i]!.colour))
            }
            // Lines that arrive at this commit from above.
            for w in waiting { segments.append(.init(from: w, to: nil, colour: before[w]!.colour)) }
            // Lines that leave it towards its parents.
            for (n, parent) in c.parents.enumerated() {
                if n == 0 {
                    put(lane, parent, colour)
                    segments.append(.init(from: nil, to: lane, colour: colour))
                } else if let existing = lanes.indices.filter({ lanes[$0]?.hash == parent && $0 != lane }).min(by: { abs($0 - lane) < abs($1 - lane) }) {
                    segments.append(.init(from: nil, to: existing, colour: lanes[existing]!.colour))
                } else if parent == head, lane != 0, lanes.first.map({ $0 == nil }) ?? true {
                    // HEAD's own commit, further down: straight onto its lane.
                    put(0, parent, 0)
                    segments.append(.init(from: nil, to: 0, colour: 0))
                } else if parent != c.parents[0] {
                    let l = free()
                    put(l, parent, nextColour)
                    segments.append(.init(from: nil, to: l, colour: nextColour))
                    nextColour += 1
                }
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }
            // What does not fit is folded into the place after the last lane.
            let width = max(before.count, lanes.count, lane + 1)
            let hidden = max(0, width - maxLanes)
            if hidden > 0 {
                var folded: [Row.Segment] = []
                for s in segments {
                    // A line wholly in the folded part is the grey line.
                    if (s.from ?? lane) >= maxLanes && (s.to ?? lane) >= maxLanes { continue }
                    let f = Row.Segment(from: s.from.map { min($0, maxLanes) }, to: s.to.map { min($0, maxLanes) }, colour: s.colour)
                    if !folded.contains(where: { $0.from == f.from && $0.to == f.to }) { folded.append(f) }
                }
                segments = folded
            }
            rows.append(Row(lane: min(lane, maxLanes), colour: colour, segments: segments, hidden: hidden))
        }
        return rows
    }

    // MARK: Commands

    /// Options for every command carTerm runs on its own (§19.5, §19.6): no pager, no locks
    /// taken, no prompt, and the repository's own fsmonitor program not run.
    public static let safe = ["--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.quotepath=off"]

    /// `git <safe options> -C <dir> <args…>` as one shell command; `git`: the program.
    public static func command(_ args: [String], in dir: String, git: String = "git") -> String {
        (["GIT_TERMINAL_PROMPT=0", git] + safe.map(SSHCommandLine.shellQuote) + ["-C", SSHCommandLine.shellQuote(dir)]
            + args.map(SSHCommandLine.shellQuote)).joined(separator: " ")
    }

    /// The same as an argument list, for `sh -c '"$@"'` (no quoting needed). `environment`:
    /// more `NAME=value` settings; `options`: more of git's own options, before the command.
    public static func arguments(_ args: [String], in dir: String, git: String = "git", environment: [String] = [], options: [String] = []) -> [String] {
        ["env", "GIT_TERMINAL_PROMPT=0"] + environment + [git] + safe + options + ["-C", dir] + args
    }

    // MARK: Operations (§19.8)

    /// What the Git view can do to a repository. Paths are relative to its root.
    public enum Operation: Equatable, Sendable {
        /// Empty: everything.
        case stage([String])
        case unstage([String])
        /// Tracked files back to what the index has.
        case discard([String])
        /// Untracked files and folders deleted.
        case clean([String])
        case commit(String)
        case checkout(String)
        /// A local branch for a remote one ("origin/topic"), following it.
        case track(String)
        case createBranch(String)

        /// File names are taken as they are: no globbing, no pathspec magic.
        public static let options = ["--literal-pathspecs"]

        public var arguments: [String] {
            switch self {
            case .stage(let paths): ["add", "-A", "--"] + (paths.isEmpty ? ["."] : paths)
            case .unstage(let paths): ["reset", "-q"] + (paths.isEmpty ? [] : ["--"] + paths)
            case .discard(let paths): ["checkout", "--"] + paths
            case .clean(let paths): ["clean", "-f", "-d", "-q", "--"] + paths
            case .commit(let message): ["commit", "-q", "-m", message]
            case .checkout(let branch): ["checkout", "-q", branch, "--"]
            case .track(let remote): ["checkout", "-q", "--track", remote]
            case .createBranch(let name): ["checkout", "-q", "-b", name]
            }
        }

        /// The files of the work tree may differ afterwards: the panel lists them again.
        public var changesFiles: Bool {
            switch self {
            case .discard, .clean, .checkout, .track: true
            default: false
            }
        }

        public static func stage(_ change: Change) -> Operation { .stage([change.path]) }
        /// A staged rename is two paths in the index.
        public static func unstage(_ change: Change) -> Operation { .unstage([change.from, change.path].compactMap { $0 }) }
        public static func discard(_ change: Change) -> Operation {
            change.unstaged == .untracked ? .clean([change.path]) : .discard([change.path])
        }
    }

    /// The branches to switch to: the local ones, and the remote ones no local branch stands for.
    public struct Branches: Equatable, Sendable {
        public var current: String?
        public var local: [String] = []
        public var remote: [String] = []

        public static let arguments = ["for-each-ref", "--format=%(HEAD)%00%(refname)", "refs/heads", "refs/remotes"]

        public init(current: String? = nil, local: [String] = [], remote: [String] = []) {
            self.current = current
            self.local = local
            self.remote = remote
        }

        public init(refs data: Data) {
            var remotes: [String] = []
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let f = line.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
                guard f.count == 2 else { continue }
                if f[1].hasPrefix("refs/heads/") {
                    let name = String(f[1].dropFirst(11))
                    local.append(name)
                    if f[0] == "*" { current = name }
                } else if f[1].hasPrefix("refs/remotes/"), !f[1].hasSuffix("/HEAD") {
                    remotes.append(String(f[1].dropFirst(13)))
                }
            }
            // "origin/topic" is left out when "topic" exists here.
            remote = remotes.filter { r in
                guard let slash = r.firstIndex(of: "/") else { return true }
                return !local.contains(String(r[r.index(after: slash)...]))
            }
        }
    }

    /// What goes over the network, and so runs in a terminal tab where git can ask.
    public enum Sync: Sendable {
        case pull, push, fetch
    }

    /// git's arguments as the user would type them. `branch`, `hasUpstream`: of what is checked
    /// out; a first push names where to.
    public static func syncWords(_ sync: Sync, branch: String?, hasUpstream: Bool) -> String {
        switch sync {
        case .pull: "pull"
        case .fetch: "fetch"
        case .push: hasUpstream || branch == nil ? "push" : "push -u origin \(word(branch!))"
        }
    }

    /// A word for a command line that is also shown: quoted only when it has to be.
    static func word(_ s: String) -> String {
        let plain = !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._/-+@".unicodeScalars.contains($0)) }
        return plain && !s.hasPrefix("-") ? s : SSHCommandLine.shellQuote(s)
    }

    public static func syncCommand(_ sync: Sync, root: String, branch: String?, hasUpstream: Bool, git: String = "git") -> String {
        "\(git) -C \(SSHCommandLine.shellQuote(root)) \(syncWords(sync, branch: branch, hasUpstream: hasUpstream))"
    }

    /// `command` for a tab of its own: `shown` (the command as the user would type it) first,
    /// then its output, then whether it worked; Return closes the tab.
    public static func runner(_ command: String, shown: String, done: String, failed: String) -> String {
        let q = SSHCommandLine.shellQuote
        let script = #"printf '\033[2m$ %s\033[0m\n' "# + q(shown) + "; " + command
            + #"; s=$?; if [ "$s" -eq 0 ]; then printf '\n\033[2m%s\033[0m' "# + q(done)
            + #"; else printf '\n\033[31m%s (%s)\033[0m' "# + q(failed) + #" "$s"; fi; read -r _"#
        return "/bin/sh -c " + q(script)
    }

    /// Runs its arguments (after the first, a number of seconds) and ends them if they take
    /// longer: `sh -c WATCHDOG sh 5 git …`. Exit status 143 when it had to.
    public static let watchdog = #"t=$1; shift; "$@" & p=$!; (sleep "$t"; kill "$p" 2>/dev/null) >/dev/null 2>&1 & w=$!; wait "$p"; s=$?; kill "$w" 2>/dev/null; exit "$s""#
    public static let timedOut: Int32 = 143
    public static let notFound: Int32 = 127

    /// Where the repository holding `dir` is: its root, its git directory, and `dir` relative
    /// to the root ("" or "a/b/"), one per line.
    public static let locateArguments = ["rev-parse", "--show-toplevel", "--absolute-git-dir", "--show-prefix"]
    public static let statusArguments = ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=normal"]

    /// The history: HEAD, its upstream and the local branches; `remotes`: the remote ones too.
    public static func logArguments(count: Int, skip: Int = 0, remotes: Bool, hasUpstream: Bool) -> [String] {
        ["log", "--date-order", "-n", String(count), "--skip", String(skip), "--format=" + Commit.format, "HEAD", "--branches"]
            + (remotes ? ["--remotes"] : []) + (hasUpstream ? ["@{upstream}"] : [])
    }

    /// The files in the git directory whose change tells that the repository did (§19.5).
    public static func watched(gitDir: String) -> (index: String, history: [String]) {
        (gitDir + "/index", [gitDir + "/HEAD", gitDir + "/logs/HEAD", gitDir + "/FETCH_HEAD"])
    }

    /// What a terminal tab runs to show a file's changes or a commit: the user's own git, with
    /// their configuration and pager.
    public static func diffCommand(root: String, path: String, staged: Bool, untracked: Bool, git: String = "git") -> String {
        let q = SSHCommandLine.shellQuote
        if untracked { return "\(git) -C \(q(root)) diff --no-index -- /dev/null \(q(path))" }
        return "\(git) -C \(q(root)) diff\(staged ? " --cached" : "") -- \(q(path))"
    }

    public static func showCommand(root: String, hash: String, git: String = "git") -> String {
        "\(git) -C \(SSHCommandLine.shellQuote(root)) show \(SSHCommandLine.shellQuote(hash))"
    }

    /// `command` for a tab of its own: git's pager stays up until q even for a short answer
    /// (less without -F, unless the user set LESS themselves); should it end at once all the
    /// same (another pager, or nothing to show), `hint` is printed and Return closes the tab.
    public static func viewer(_ command: String, hint: String) -> String {
        let script = #"s=$(date +%s); LESS="${LESS-R}" "# + command
            + #"; if [ $(( $(date +%s) - s )) -lt 1 ]; then printf '\n\033[2m%s\033[0m' "# + SSHCommandLine.shellQuote(hint) + "; read -r _; fi"
        return "/bin/sh -c " + SSHCommandLine.shellQuote(script)
    }
}
