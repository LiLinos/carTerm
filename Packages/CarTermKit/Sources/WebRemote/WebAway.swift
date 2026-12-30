import Foundation

/// What the service goes by while carTerm is closed and the page goes on (technical-design.md
/// §23.8): `Kit` in `Service/src/away.rs`.
public struct WebAway: Encodable, Equatable, Sendable {
    /// How a terminal's program is started. `sample` in any of it stands for the tab's id.
    public struct Launch: Encodable, Equatable, Sendable {
        public var argv: [String]
        /// Besides what all of them have.
        public var env: [String: String]
        public var cwd: String
        /// Where ssh's wrapper writes how it ended.
        public var status: String?
        public init(argv: [String], env: [String: String], cwd: String, status: String?) { self.argv = argv; self.env = env; self.cwd = cwd; self.status = status }
    }
    /// How the terminal looks, for programs that ask.
    public struct Look: Encodable, Equatable, Sendable {
        public var foreground, background: [Int]
        public var dark: Bool
        public var name: String
        public init(foreground: [Int], background: [Int], dark: Bool, name: String) { self.foreground = foreground; self.background = background; self.dark = dark; self.name = name }
    }
    public struct Tab: Encodable, Equatable, Sendable {
        public var id: UUID
        public var web: WebTab
        /// nil: this Mac.
        public var host: String?
        /// Its title is not the program's.
        public var named: Bool
        /// Its host's own.
        public var colors: WebColors.Terminal?
        public var status: String?
        /// How large the device wants it, columns and rows; only of those that go by one.
        public var grid: [Int]?
        /// Its terminal on a server that is a Mac, once it is known (§7.7).
        public var tty: String?
        public init(id: UUID, web: WebTab, host: String?, named: Bool, colors: WebColors.Terminal?, status: String?, grid: [Int]?, tty: String? = nil) {
            self.id = id; self.web = web; self.host = host; self.named = named; self.colors = colors; self.status = status; self.grid = grid; self.tty = tty
        }
    }
    public struct Host: Encodable, Equatable, Sendable {
        public var name: String
        public var web: WebHost
        public var colors: WebColors.Terminal?
        public var look: Look?
        /// Runs `command` there over the connection it has. A server knows itself how it gets there.
        public var reach: [String]
        /// Its files, over the same. For a server: what to run instead, where a login gets none.
        public var sftp: [String]
        /// nil: only to be looked at.
        public var launch: Launch?
        public init(web: WebHost, colors: WebColors.Terminal?, look: Look?, reach: [String], sftp: [String], launch: Launch?) {
            name = web.name; self.web = web; self.colors = colors; self.look = look; self.reach = reach; self.sftp = sftp; self.launch = launch
        }
    }

    /// The built-in colouring of plain output (`OutputHighlighter`).
    public struct Rules: Encodable, Equatable, Sendable {
        public var on, full: Bool
        public var pattern: String
        public var groups: [String]
        public var names: String
        public var entries: [String: Int]
        public init(on: Bool, full: Bool, pattern: String, groups: [String], names: String, entries: [String: Int]) {
            self.on = on; self.full = full; self.pattern = pattern; self.groups = groups; self.names = names; self.entries = entries
        }
    }

    public static let sample = "00000000-0000-4000-8000-000000000000", command = "CARTERM-COMMAND"

    public var mac: String
    /// This Mac's sign.
    public var mark: WebMark?
    public var tabs: [Tab]
    public var hosts: [Host]
    /// A login shell of this Mac.
    public var shell: Launch
    /// The environment of all of them.
    public var env: [String: String]
    public var colors: WebColors
    public var look: Look
    /// In the Mac's language: here, ended, lost; blocked, permission, question, auth, error,
    /// done, working.
    public var words: [String: String]
    public var rules: Rules?
    /// On a server: what the page is told of all of its tabs, the server's sign.
    public var server: [String: String]?
    /// On a server: machines that devices reach without it, this Mac (§23.11).
    public var machines: [Machine]?
    /// On a server: tells where a tab on another machine is, run there.
    public var probe: String?
    public struct Machine: Encodable, Equatable, Sendable {
        /// Another name or address of it takes the place of the one before.
        var id, name: String, url: URL, shape, color: String
        public init(id: String, name: String, url: URL, shape: String, color: String) { self.id = id; self.name = name; self.url = url; self.shape = shape; self.color = color }
    }
    public init(mac: String, mark: WebMark? = nil, tabs: [Tab], hosts: [Host], shell: Launch, env: [String: String], colors: WebColors, look: Look, words: [String: String], rules: Rules?) {
        self.mac = mac; self.mark = mark; self.tabs = tabs; self.hosts = hosts; self.shell = shell; self.env = env; self.colors = colors; self.look = look; self.words = words; self.rules = rules
    }
}

extension WebRelay {
    private struct Away: Encodable { var t = "away"; var kit: WebAway? }
    /// What the page goes by when carTerm is closed; nil: it ends with it.
    public func away(_ kit: WebAway?) { if let d = try? JSONEncoder().encode(Away(kit: kit)) { send(false, d) } }
}
