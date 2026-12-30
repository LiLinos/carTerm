import Darwin
import Foundation
import SSHControl

/// A program that can go on without carTerm, as its tab knows it (technical-design.md §20.2).
public struct SavedProgram: Codable, Equatable, Sendable {
    /// The tab's id: what the keeper holds the terminal by, and what the program's own
    /// environment says (§14.2, §7.1).
    public var id: UUID
    /// The terminal's title now.
    public var title: String?
    /// The title of an editor tab, which does not change.
    public var fixedTitle: String?
    /// Opened for viewing only.
    public var readOnly: Bool?
    /// For one command about a repository, and gone with it (§22.12).
    public var once: Bool?
    /// What the terminal runs; nil: a login shell.
    public var command: String?
    /// Where ssh's wrapper writes how it ended.
    public var exitStatusFile: String?
    /// The timestamp column; only when handing over.
    public var times: LineStamps.Saved?

    public init(id: UUID, title: String? = nil, fixedTitle: String? = nil, readOnly: Bool? = nil, once: Bool? = nil, command: String? = nil,
                exitStatusFile: String? = nil, times: LineStamps.Saved? = nil) {
        self.id = id; self.title = title; self.fixedTitle = fixedTitle; self.readOnly = readOnly; self.once = once
        self.command = command; self.exitStatusFile = exitStatusFile; self.times = times
    }
}

/// What a run of carTerm leaves for the next one: `state.json` in its folder. The next one
/// may be a newer version: whatever is added here has to be optional.
public struct RunState: Codable, Equatable, Sendable {
    /// Where programs in local tabs reach carTerm (§14.2): it is in their environment.
    public struct Agent: Codable, Equatable, Sendable {
        public var socket: String
        public var token: String
        public init(socket: String, token: String) { self.socket = socket; self.token = token }
    }
    /// The address a host's connection took (§5.12): its master's socket is named by it.
    public struct Route: Codable, Equatable, Sendable {
        public var host: String
        public var address: String?
        public var hostKeyAlias: String?
        public var connectTimeout: Int?
        public init(host: String, _ r: HostRoute) {
            self.host = host; address = r.address?.description; hostKeyAlias = r.hostKeyAlias; connectTimeout = r.connectTimeout
        }
        public var route: HostRoute { HostRoute(address: address.flatMap(HostAddress.init), hostKeyAlias: hostKeyAlias, connectTimeout: connectTimeout) }
    }
    /// A tab opened on another device (§22.5), and its size there.
    public struct DeviceTab: Codable, Equatable, Sendable {
        public var tab: SavedTab
        public var columns, rows: Int
        public init(tab: SavedTab, columns: Int, rows: Int) { self.tab = tab; self.columns = columns; self.rows = rows }
    }
    /// A server's file open in a Mac app, uploaded when saved (§6.4).
    public struct Edit: Codable, Equatable, Sendable {
        public var host: String
        public var remote: String
        public var local: String
        public var remoteTime: UInt32?
        public var remoteSize: UInt64?
        public var localTime: Date
        public var localSize: Int
        public init(host: String, remote: String, local: String, remoteTime: UInt32?, remoteSize: UInt64?, localTime: Date, localSize: Int) {
            self.host = host; self.remote = remote; self.local = local; self.remoteTime = remoteTime
            self.remoteSize = remoteSize; self.localTime = localTime; self.localSize = localSize
        }
    }

    public var workspace: SavedWorkspace
    public var quickTerminal: SavedProgram?
    public var deviceTabs: [DeviceTab]?
    public var agents: [Agent]?
    public var routes: [Route]?
    /// Host name to the forwardings that were running (§5.7).
    public var forwards: [String: [PortForward]]?
    /// Containers this run started (§5.11).
    public var containers: [String]?
    public var edits: [Edit]?
    /// Runs in a row that took this over and did not last (§20.5).
    public var attempts: Int?

    public init(workspace: SavedWorkspace = SavedWorkspace(windows: [])) { self.workspace = workspace }

    public var programs: [SavedProgram] {
        workspace.windows.flatMap { w in w.tabs.compactMap(\.program) + [w.dock].compactMap { $0 } }
            + [quickTerminal].compactMap { $0 } + (deviceTabs ?? []).compactMap(\.tab.program)
    }

    /// Tabs whose programs a server keeps (§23.7), and which: those are not over when their ssh is.
    public var onServers: [(id: UUID, host: String)] {
        (workspace.windows.flatMap(\.tabs) + (deviceTabs ?? []).map(\.tab)).compactMap { t in
            t.onServer.flatMap { id in (t.keeper ?? t.host).map { (id, $0) } }
        }
    }

    /// The tab that program `id` is in, wherever that is.
    public mutating func changeTab(_ id: UUID, _ f: (inout SavedTab) -> Void) {
        func change(_ groups: inout [SavedGroup]) {
            for g in groups.indices { for t in groups[g].tabs.indices where groups[g].tabs[t].program?.id == id { f(&groups[g].tabs[t]) } }
        }
        for w in workspace.windows.indices {
            change(&workspace.windows[w].groups)
            for o in (workspace.windows[w].others ?? []).indices { change(&workspace.windows[w].others![o].groups) }
        }
        for i in (deviceTabs ?? []).indices where deviceTabs![i].tab.program?.id == id { f(&deviceTabs![i].tab) }
    }

    /// One after the other: several runs may have ended without a word.
    public static func joined(_ all: [RunState]) -> RunState {
        var s = RunState(workspace: SavedWorkspace(windows: all.flatMap(\.workspace.windows)))
        s.quickTerminal = all.lazy.compactMap(\.quickTerminal).first
        s.deviceTabs = all.flatMap { $0.deviceTabs ?? [] }
        s.agents = all.flatMap { $0.agents ?? [] }
        s.routes = all.flatMap { $0.routes ?? [] }
        s.forwards = all.reduce(into: [:]) { r, x in r.merge(x.forwards ?? [:]) { a, b in a + b.filter { !a.contains($0) } } }
        s.containers = all.flatMap { $0.containers ?? [] }
        s.edits = all.flatMap { $0.edits ?? [] }
        s.attempts = all.compactMap(\.attempts).max()
        return s
    }
}

/// The folder of one run of carTerm, `~/.carterm/run-…` (0700; technical-design.md §20.2):
/// `lock`, locked for as long as it runs; `keeper`, the socket of its keeper; `state.json`.
public final class RunFolder {
    public let path: String
    private let lock: Int32
    public var socket: String { path + "/keeper" }
    private var file: URL { URL(fileURLWithPath: path + "/state.json") }

    private init(path: String, lock: Int32) { self.path = path; self.lock = lock }
    deinit { close(lock) }

    /// `~/.carterm`, unless the home folder's path is too long for a socket in it.
    public static func base(home: String, prefix: String) -> String {
        let b = home + "/.carterm"
        return (b + "/" + prefix + "XXXXXX/keeper").utf8.count < 104 ? b : NSTemporaryDirectory() + "carterm"
    }

    /// This run's own.
    public static func make(in base: String, prefix: String) throws -> RunFolder {
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var name = Array((base + "/" + prefix + "XXXXXX").utf8CString)
        guard mkdtemp(&name) != nil else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let path = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        guard let l = locked(path, creating: true) else { throw POSIXError(.EWOULDBLOCK) }
        return RunFolder(path: path, lock: l)
    }

    /// Those of runs that are gone, the latest first. They are ours from here on: another
    /// carTerm that starts now leaves them alone.
    public static func left(in base: String, prefix: String) -> [RunFolder] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: base)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.utf8.count == prefix.utf8.count + 6 }
            .compactMap { n in locked(base + "/" + n, creating: false).map { RunFolder(path: base + "/" + n, lock: $0) } }
            .sorted { $0.date > $1.date }
    }
    /// Those of runs that go on as well.
    public static func count(in base: String, prefix: String) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).filter { $0.hasPrefix(prefix) && $0.utf8.count == prefix.utf8.count + 6 }.count
    }
    private var date: Date { (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date ?? .distantPast }

    /// Not inherited by what carTerm starts, or it would be locked for as long as that runs.
    private static func locked(_ path: String, creating: Bool) -> Int32? {
        let f = open(path + "/lock", O_RDWR | O_CLOEXEC | (creating ? O_CREAT : 0), 0o600)
        guard f >= 0 else { return nil }
        if flock(f, LOCK_EX | LOCK_NB) == 0 { return f }
        close(f)
        return nil
    }

    public var state: RunState? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(RunState.self, from: $0) } }

    /// The token in it is for this user alone.
    public func save(_ s: RunState) throws {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        let d = try e.encode(s)
        guard d != saved else { return }
        let new = path + "/state.new"
        guard FileManager.default.createFile(atPath: new, contents: d, attributes: [.posixPermissions: 0o600]),
              rename(new, file.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        saved = d
    }
    private var saved: Data?

    public func remove() { try? FileManager.default.removeItem(atPath: path) }
}
