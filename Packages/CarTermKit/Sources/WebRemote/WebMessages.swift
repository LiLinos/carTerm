import Foundation
import SessionCore

/// What a phone asks for (technical-design.md §21.6), but for what the service answers itself.
/// Whatever does not fit is dropped.
public enum WebRequest: Equatable, Sendable {
    /// Look at a tab, with so many lines of history; `beside` those it looks at already, or in
    /// their place. `grid`: what the device has room for, for tabs that go by it (§22.5).
    /// `marks`: it shows the times and the numbers of the lines as well (§22.10).
    case open(stream: UInt8, tab: UUID, lines: Int, beside: Bool = false, grid: Grid? = nil, marks: Bool = false)
    /// It has room for another number of cells now.
    case size(stream: UInt8, grid: Grid)
    /// nil: at none of them any more.
    case close(stream: UInt8? = nil)
    /// Typed in the tab being looked at (§21.9); `enter`: and Return after it. `n` is answered.
    case text(stream: UInt8, n: Int, text: String, enter: Bool)
    case key(stream: UInt8, name: String)
    /// The wheel over a cell, by so many lines, up when positive; a click on one.
    case wheel(stream: UInt8, lines: Int, column: Int, row: Int)
    case click(stream: UInt8, column: Int, row: Int)
    /// A new tab, on this Mac or on a host, or where another tab is; without a grid in a window
    /// of the Mac. `git`: for one command about a repository, and gone with it (§22.12).
    case new(host: String?, grid: Grid? = nil, like: UUID? = nil, git: WebGitAsked? = nil)
    case rename(tab: UUID, name: String)
    case shut(tab: UUID)
    case reconnect(tab: UUID)
    /// Leave the tmux session it shows; that goes on (§21.11).
    case detach(tab: UUID)
    /// A tab that another service of the network keeps is to be this Mac's (§23.14 换手): by
    /// the id of that service, and what the page knows of the tab. `n` is answered.
    case take(n: Int, tab: UUID, from: String, its: Taken, grid: Grid? = nil)
    /// What was said in the tab's Claude Code (§21.13): the latest, or what comes before or after a
    /// place. `n` is answered.
    /// seen, have: of the rows that tmux keeps, how many there were, and how many are here (§21.13).
    case past(n: Int, tab: UUID, PastPlace)
    /// Files (§22.11). A folder: of a host, nil: this Mac; or, with `tab` and no `was`, where that
    /// tab is now. With `was` the answer only says so. `tag`: of what the page has.
    case folder(n: Int, tab: UUID?, was: String?, host: String?, path: String?, tag: String?)
    /// A file, or what a tapped place in a terminal means; a part of a large one, a page of a PDF.
    case file(n: Int, WebFileAsked)
    case save(n: Int, host: String?, path: String, text: String, tag: String, crlf: Bool, over: Bool)
    /// Written and not saved; nil: not any more.
    case draft(host: String?, path: String, text: String?, tag: String)
    /// A repository of a host, nil: this Mac (§22.12). `tag`: of what the page has.
    case git(n: Int, host: String?, WebGitAsked, tag: String?)
    /// Which ports programs listen on there; and to see what one of them shows, seen from there
    /// at `to` (§22.12). To close it again is for the service.
    case ports(n: Int, host: String?, tag: String?)
    case port(n: Int, host: String?, to: String, path: String)
    /// What is set on the page (§23.12); `n` is answered. A machine as it is kept, "" for a new
    /// one; what was changed of it, by the names of hosts.json, `was` its name until now.
    case machine(n: Int, name: String)
    case keep(n: Int, name: String, was: String?, set: JSON.Object)
    case drop(n: Int, name: String)
    case settings(n: Int)
    case set(n: Int, what: String, value: String)

    public struct Grid: Equatable, Sendable {
        public var columns, rows: Int
        public init?(_ columns: Int?, _ rows: Int?) {
            guard let c = columns, let r = rows, 20...500 ~= c, 5...300 ~= r else { return nil }
            (self.columns, self.rows) = (c, r)
        }
    }

    /// A cell of the terminal, and the text around it.
    public struct Place: Codable, Equatable, Sendable {
        public var rows: [String]
        /// The tapped one of `rows`; its row on the screen; the cell; the terminal's width.
        public var index, row, column, columns: Int
        /// Where the program's own link leads.
        public var link: String?
        public init(rows: [String], index: Int, row: Int, column: Int, columns: Int, link: String? = nil) {
            self.rows = rows; self.index = index; self.row = row; self.column = column; self.columns = columns; self.link = link
        }
        var isSound: Bool {
            rows.indices.contains(index) && rows.count <= 40 && rows.allSatisfy { $0.utf16.count <= 4000 } && 0..<4000 ~= column && 1...4000 ~= columns
                && (link?.utf16.count ?? 0) <= 8000
        }
    }

    public static let lines = 0...50_000

    /// What may be typed: the text, its lines ending as Unix has them, without the control
    /// characters that would do something in a terminal.
    static func typable(_ s: String) -> String {
        String(String.UnicodeScalarView(s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars
            .filter { $0 == "\n" || $0 == "\t" || !($0.value < 0x20 || 0x7F..<0xA0 ~= $0.value) }))
    }

    private static func isPath(_ s: String?) -> Bool { s.map { !$0.isEmpty && $0.utf8.count <= 4096 && !$0.contains("\0") } ?? true }

    /// What a page knows of a tab that changes hands, as the service that keeps it told it.
    public struct Taken: Decodable, Equatable, Sendable {
        public var title: String?
        /// Its machine, by the name that the other service has for it.
        public var host: String?
        public var hangs: String?
        public var times: Int?
        public var named: Bool?
        public init(title: String? = nil, host: String? = nil, hangs: String? = nil, times: Int? = nil, named: Bool? = nil) { (self.title, self.host, self.hangs, self.times, self.named) = (title, host, hangs, times, named) }
    }
    /// Rows of a file, or the id of a service.
    private enum From: Decodable {
        case number(Int), name(String)
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let n = try? c.decode(Int.self) { self = .number(n) } else { self = .name(try c.decode(String.self)) }
        }
        var number: Int? { if case .number(let n) = self { n } else { nil } }
        var name: String? { if case .name(let s) = self { s } else { nil } }
    }

    private struct Raw: Decodable {
        var t: String
        var stream: UInt8?, tab: String?, lines: Int?, n: Int?
        var beside: Bool?, marks: Bool?, before: Int?, after: Int?, seen: Int?, have: Int?, not: [String]?
        var cols: Int?, rows: Int?, col: Int?, row: Int?
        var text: String?, enter: Bool?, key: String?, host: String?, like: String?, name: String?, at: Place?
        var path: String?, tag: String?, was: String?, from: From?, until: Int?, line: Int?, page: Int?, crlf: Bool?, over: Bool?, its: Taken?
        var set: JSONValue?, what: String?, value: String?
        var `do`: String?, args: [String]?, title: String?, git: WebGitAsked?, to: String?
    }

    public init?(_ text: String) {
        guard let r = try? JSONDecoder().decode(Raw.self, from: Data(text.utf8)) else { return nil }
        let id = r.tab.flatMap(UUID.init(uuidString:))
        switch r.t {
        case "open":
            guard let s = r.stream, let id else { return nil }
            self = .open(stream: s, tab: id, lines: min(max(r.lines ?? 2000, Self.lines.lowerBound), Self.lines.upperBound), beside: r.beside ?? false, grid: .init(r.cols, r.rows), marks: r.marks ?? false)
        case "size":
            guard let s = r.stream, let g = Grid(r.cols, r.rows) else { return nil }
            self = .size(stream: s, grid: g)
        case "wheel":
            guard let s = r.stream, let n = r.lines, n != 0, let c = r.col, let y = r.row else { return nil }
            self = .wheel(stream: s, lines: min(max(n, -200), 200), column: c, row: y)
        case "click":
            guard let s = r.stream, let c = r.col, let y = r.row else { return nil }
            self = .click(stream: s, column: c, row: y)
        case "close": self = .close(stream: r.stream)
        case "text":
            guard let s = r.stream, let n = r.n, let t = r.text.map(Self.typable), !t.isEmpty else { return nil }
            self = .text(stream: s, n: n, text: t, enter: r.enter ?? false)
        case "key":
            guard let s = r.stream, let k = r.key else { return nil }
            self = .key(stream: s, name: k)
        case "new":
            let like = r.like.flatMap(UUID.init(uuidString:))
            guard r.like == nil || like != nil else { return nil }
            guard r.git?.shows ?? true else { return nil }
            self = .new(host: r.host, grid: .init(r.cols, r.rows), like: like, git: r.git)
        case "rename":
            guard let id else { return nil }
            self = .rename(tab: id, name: r.name ?? "")
        case "shut":
            guard let id else { return nil }
            self = .shut(tab: id)
        case "reconnect":
            guard let id else { return nil }
            self = .reconnect(tab: id)
        case "detach":
            guard let id else { return nil }
            self = .detach(tab: id)
        case "take":
            guard let id, let n = r.n, let from = r.from?.name, from.count <= 64 else { return nil }
            self = .take(n: n, tab: id, from: from, its: r.its ?? .init(), grid: .init(r.cols, r.rows))
        case "past":
            guard let id, let n = r.n else { return nil }
            self = .past(n: n, tab: id, .init(before: r.before, after: r.after, seen: r.seen, have: r.have, not: r.not ?? []))
        case "folder":
            guard let n = r.n, Self.isPath(r.path) else { return nil }
            self = .folder(n: n, tab: id, was: r.was, host: r.host, path: r.path, tag: r.tag)
        case "file":
            guard let n = r.n, Self.isPath(r.path), r.path != nil || id != nil && r.at?.isSound == true else { return nil }
            self = .file(n: n, .init(host: r.host, path: r.path, tab: id, at: r.at, tag: r.tag, from: r.from?.number, until: r.until, line: r.line, page: r.page))
        case "save":
            guard let n = r.n, let p = r.path, Self.isPath(p), let t = r.text, let tag = r.tag else { return nil }
            self = .save(n: n, host: r.host, path: p, text: t, tag: tag, crlf: r.crlf ?? false, over: r.over ?? false)
        case "draft":
            guard let p = r.path, Self.isPath(p), (r.text?.utf8.count ?? 0) <= 2 * WebFiles.editable else { return nil }
            self = .draft(host: r.host, path: p, text: r.text, tag: r.tag ?? "")
        case "git":
            let a = WebGitAsked(path: r.path ?? "", do: r.do ?? "", args: r.args ?? [])
            guard let n = r.n, a.changes != nil else { return nil }
            self = .git(n: n, host: r.host, a, tag: r.tag)
        case "ports":
            guard let n = r.n else { return nil }
            self = .ports(n: n, host: r.host, tag: r.tag)
        case "port":
            guard let n = r.n, let to = r.to, r.do == "open" else { return nil }
            self = .port(n: n, host: r.host, to: to, path: r.path ?? "/")
        case "machine", "keep", "drop", "settings", "set":
            guard let n = r.n else { return nil }
            let name = r.name ?? ""
            switch r.t {
            case "machine": self = .machine(n: n, name: name)
            case "keep":
                guard let v = r.set, case .object(let o)? = try? JSON(encoding: v) else { return nil }
                self = .keep(n: n, name: name, was: r.was, set: o)
            case "drop": self = .drop(n: n, name: name)
            case "settings": self = .settings(n: n)
            default: self = .set(n: n, what: r.what ?? "", value: r.value ?? "")
            }
        default: return nil
        }
    }
}

public struct WebFileAsked: Equatable, Sendable {
    public var host: String?, path: String?
    public var tab: UUID?, at: WebRequest.Place?
    public var tag: String?, from: Int?, until: Int?, line: Int?, page: Int?
}

/// What a page asks about a repository, or wants a tab for (`GitPage`).
public struct WebGitAsked: Codable, Equatable, Sendable {
    public var path: String, `do`: String, args: [String]
    /// Of the tab.
    public var title: String?
    public init(path: String, do what: String, args: [String], title: String? = nil) { self.path = path; self.do = what; self.args = args; self.title = title }
    private var isSound: Bool { path.hasPrefix("/") && args.count <= 5000 && !([path] + args).contains { $0.contains("\0") } }
    /// Whether it changes something; nil: it is nothing that is answered.
    public var changes: Bool? { !isSound ? nil : GitPage.looks.contains(self.do) ? false : GitPage.changes.contains(self.do) ? true : nil }
    public var shows: Bool { isSound && GitPage.shows.contains(self.do) }
}

/// What one of the page's scripts said.
public struct WebSaid: Encodable, Equatable, Sendable {
    /// `git` or `ports`.
    public var t = "git", n: Int
    public var status: Int?, out: String?
    public var tag: String?, same: Bool?, why: String?
    public init(_ n: Int, status: Int? = nil, out: String? = nil, same: Bool? = nil, why: String? = nil) {
        self.n = n; self.status = status; self.out = out; self.same = same; self.why = why
        if let status, let out { var h = Hasher(); h.combine(status); h.combine(out); tag = String(UInt(bitPattern: h.finalize()), radix: 16) }
    }
}

/// A tab in the phone's list.
public struct WebTab: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// Where it is: the host, or this Mac; and the program, if known.
    public var place: String
    /// By its name in the list; nil: on the machine that says it.
    public var host: String?
    /// The host's sign (§13 主机记号): circle, square, diamond, triangle; nil on this Mac.
    public var shape: String?
    public var color: String?
    /// That by day, if it is another.
    public var light: String?
    /// blocked, error, done, working, attention; nil: nothing to say.
    public var state: String?
    /// The state in the Mac's words, and what the program says itself.
    public var words: String?
    public var detail: String?
    /// 0–100; -1: under way.
    public var progress: Int?
    /// Not connected: in the Mac's words.
    public var broken: String?
    /// Its session has ended: it can be connected again.
    public var over: Bool?
    public var readOnly: Bool?
    /// Closing it would end a program.
    public var busy: Bool?
    /// It asks for a password: what is typed is not shown.
    public var secret: Bool?
    /// It shows a tmux session, which can be left. Of a server's tab it is known once a device
    /// has looked at it.
    public var tmux: Bool?
    /// A full-screen program that sets its screen by rows and columns: not to be folded (§21.4).
    public var whole: Bool?
    /// Opened on a device, and as large as the device has room for (§22.5).
    public var loose: Bool?
    /// For one command, and gone with it (§22.12): no place where the user works.
    public var once: Bool?
    /// The host, if a password was asked for at its login: with a key it need not be (§23.12).
    public var key: String?
    /// Where its program hangs when this Mac is gone, and how often the tab has gone from one
    /// service to another (§23.14 换手): another service can take it over where that is said.
    public var hangs: String?
    public var times: Int?

    public init(id: UUID, title: String, place: String) { self.id = id.uuidString; self.title = title; self.place = place }
}

/// What a machine is known by at a glance.
public struct WebMark: Codable, Equatable, Sendable {
    public var shape, color: String
    /// That by day, if it is another.
    public var light: String?
    public init(shape: String, color: String, light: String? = nil) { self.shape = shape; self.color = color; self.light = light }
}

/// A host in the phone's list: a tap opens a tab there.
public struct WebHost: Codable, Equatable, Sendable {
    public var name: String
    /// user@address
    public var detail: String
    public var shape: String
    public var color: String
    public var light: String?
    public var readOnly: Bool?
    /// The services of the network, by their ids (§23.14): the one that keeps its tabs (nil:
    /// whichever opens one), and the one that runs on it.
    public var keeper: String?
    public var serviceId: String?
    /// It is in this Mac's own list, and can be deleted from it (§23.15).
    public var own: Bool?
    public init(name: String, detail: String, mark: WebMark, readOnly: Bool?, keeper: String? = nil, serviceId: String? = nil, own: Bool? = nil) {
        self.name = name; self.detail = detail; (shape, color, light) = (mark.shape, mark.color, mark.light); self.readOnly = readOnly
        (self.keeper, self.serviceId, self.own) = (keeper, serviceId, own)
    }
}

/// The Mac's colours, as #rrggbb.
public struct WebColors: Codable, Equatable, Sendable {
    public struct Terminal: Codable, Equatable, Sendable {
        public var background, text, cursor, selection: String
        public var ansi: [String]
        /// Those of the 256 that the theme sets as well, by number.
        public var others: [String: String]
        public init(background: String, text: String, cursor: String, selection: String, ansi: [String], others: [String: String]) {
            self.background = background; self.text = text; self.cursor = cursor; self.selection = selection; self.ansi = ansi; self.others = others
        }
    }
    public var terminal: Terminal
    /// By the names of the page's style sheet.
    public var ui: [String: String]
    public var dark: Bool
    /// Those by day, if it goes with the device.
    public var light: Day?
    public init(terminal: Terminal, ui: [String: String], dark: Bool) { self.terminal = terminal; self.ui = ui; self.dark = dark }

    public final class Day: Codable, Equatable, Sendable {
        public let colors: WebColors
        public init(_ c: WebColors) { colors = c }
        public init(from d: Decoder) throws { colors = try WebColors(from: d) }
        public func encode(to e: Encoder) throws { try colors.encode(to: e) }
        public static func == (a: Day, b: Day) -> Bool { a.colors == b.colors }
    }
}

/// What stands beside the lines of a terminal (technical-design.md §22.10). Rows are counted
/// from the last one, which is 1.
public struct WebMarks: Codable, Equatable, Sendable {
    public struct Command: Codable, Equatable, Sendable {
        /// The same as long as the command is there.
        public var id: Int
        public var back: Int
        /// The line it stands on.
        public var text: String
        public var code: Int?, secs: Double?
        /// Rows of its prompt above it; it is running.
        public var above: Int?, runs: Bool?
        public init(id: Int, back: Int, text: String, code: Int?, secs: Double?, above: Int?, runs: Bool?) {
            self.id = id; self.back = back; self.text = text; self.code = code; self.secs = secs; self.above = above; self.runs = runs
        }
    }
    /// Rows written in the same second: [the first, how many, seconds since 1970].
    public var times: [[Int]]?
    /// The last row with a number, and that.
    public var last: [Int]?
    public var commands: [Command]
    /// The rows of the prompt that waits for a command; nil: there is none.
    public var waiting: Int?
    public init(times: [[Int]]? = nil, last: [Int]? = nil, commands: [Command], waiting: Int?) {
        self.times = times; self.last = last; self.commands = commands; self.waiting = waiting
    }
}

public enum WebReply: Sendable {
    case tabs(mac: String, mark: WebMark, tabs: [WebTab], hosts: [WebHost], colors: WebColors)
    /// `more`: there is earlier history.
    case screen(stream: UInt8, columns: Int, rows: Int, more: Bool, marks: WebMarks? = nil)
    /// Commands typed or ended since, and whether the shell waits for one.
    case commands(stream: UInt8, WebMarks)
    case gone(stream: UInt8)
    /// Whether a text has gone into the terminal.
    case typed(Int, Bool)
    /// Look at this tab: it was asked for, or has taken the place of the one in `stream`.
    case opened(UUID, stream: UInt8? = nil)
    /// The session's name, whether it may be another one, and the part asked for; nil: neither
    /// Claude Code nor Pi there.
    case past(Int, String?, maybe: Bool = false, Conversation.Piece?)
    /// Instead of that, what tmux keeps of the tab's pane.
    case rows(Int, TmuxRows)
    case folder(WebFolder)
    case file(WebFile)
    case saved(WebSaved)
    case said(WebSaid)
    /// To one of those about settings, or a port: `what` was asked.
    case answer(String, Int, [String: JSONValue])

    private struct Tabs: Encodable { var t = "tabs", mac: String, mark: WebMark, tabs: [WebTab], hosts: [WebHost], colors: WebColors }
    private struct Screen: Encodable { var t = "screen", stream: UInt8, cols: Int, rows: Int, more: Bool, marks: WebMarks? }
    private struct Commands: Encodable { var t = "commands", stream: UInt8, commands: [WebMarks.Command], waiting: Int? }
    private struct Gone: Encodable { var t = "gone", stream: UInt8 }
    private struct Typed: Encodable { var t = "typed", n: Int, ok: Bool }
    private struct Opened: Encodable { var t = "opened", tab: String, stream: UInt8? }
    private struct Rows: Encodable { var t = "past", n: Int, rows: TmuxRows }
    private struct Past: Encodable { var t = "past", n: Int, id: String?, maybe: Bool?, from: Int?, to: Int?, items: [Conversation.Item]? }

    public var json: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let d: Data?
        switch self {
        case .tabs(let mac, let mark, let tabs, let hosts, let colors): d = try? e.encode(Tabs(mac: mac, mark: mark, tabs: tabs, hosts: hosts, colors: colors))
        case .screen(let s, let c, let r, let more, let marks):
            d = try? e.encode(Screen(stream: s, cols: c, rows: r, more: more, marks: marks))
        case .commands(let s, let m): d = try? e.encode(Commands(stream: s, commands: m.commands, waiting: m.waiting))
        case .gone(let s): d = try? e.encode(Gone(stream: s))
        case .typed(let n, let ok): d = try? e.encode(Typed(n: n, ok: ok))
        case .opened(let id, let s): d = try? e.encode(Opened(tab: id.uuidString, stream: s))
        case .rows(let n, let r): d = try? e.encode(Rows(n: n, rows: r))
        case .folder(let f): d = try? e.encode(f)
        case .file(let f): d = try? e.encode(f)
        case .saved(let s): d = try? e.encode(s)
        case .said(let s): d = try? e.encode(s)
        case .answer(let what, let n, let a): d = try? e.encode(a.merging(["t": .string(what), "n": .number(Double(n))]) { _, b in b })
        case .past(let n, let id, let maybe, let p): d = try? e.encode(Past(n: n, id: p == nil ? nil : id, maybe: maybe ? true : nil, from: p?.from, to: p?.to, items: p?.items))
        }
        return d ?? Data("{}".utf8)
    }
}

/// Why something about files could not be done: `connect`: the host is not connected; `missing`;
/// `denied`; `red`: only to be looked at; or in the system's or the host's own words.
public struct WebTrouble: Error, Equatable, Sendable {
    public var why: String
    public init(_ why: String) { self.why = why }
}

public struct WebFolder: Encodable, Equatable, Sendable {
    public var t = "folder", n: Int
    public var host: String?, path = "", home = ""
    /// Where the tab is that was asked about.
    public var place: String?
    public var items: [WebFiles.Item]?, all: Int?
    public var tag: String?, same: Bool?
    /// Only to be looked at.
    public var red: Bool?
    public struct Draft: Encodable, Equatable, Sendable {
        public var host: String?, path: String, at: Double
        public init(_ d: WebDrafts.Draft) { host = d.host; path = d.path; at = d.at.timeIntervalSince1970 }
    }
    /// What was written and not saved yet, anywhere.
    public var drafts: [Draft]?
    public var why: String?
    public init(_ n: Int, host: String?) { self.n = n; self.host = host }
}

public struct WebFile: Encodable, Equatable, Sendable {
    public var t = "file", n: Int
    public var host: String?, path = "", home = ""
    /// text, picture, pdf, folder, other
    public var kind: String?
    public var size: Int?, modified: Double?, tag: String?, same: Bool?
    public var text: String?, from: Int?, to: Int?, first: Int?, crlf: Bool?
    /// Why it cannot be changed here (`WebFiles.Fixed`), or `red`.
    public var fixed: String?
    /// The line that was asked for.
    public var line: Int?
    public struct Draft: Encodable, Equatable, Sendable {
        public var text: String, tag: String, at: Double
        public init(_ d: WebDrafts.Draft) { text = d.text; tag = d.tag; at = d.at.timeIntervalSince1970 }
    }
    public var draft: Draft?
    /// A picture, or a page of a PDF, by its name; that page, and how large each is.
    public var name: String?, page: Int?, pages: [[Int]]?
    public var why: String?
    public init(_ n: Int, host: String?) { self.n = n; self.host = host }
}

public struct WebSaved: Encodable, Equatable, Sendable {
    public var t = "saved", n: Int
    public var ok = false, tag: String?, size: Int?, modified: Double?
    /// Changed since, and when; -1: it is gone.
    public var changed: Double?
    public var why: String?
    public init(_ n: Int) { self.n = n }
}
