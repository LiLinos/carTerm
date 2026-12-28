import Foundation

/// What a phone asks for (technical-design.md §21.6). Whatever does not fit is dropped.
public enum WebRequest: Equatable, Sendable {
    /// Look at a tab, with so many lines of history; `beside` those it looks at already, or in
    /// their place. `grid`: what the device has room for, for tabs that go by it (§22.5).
    case open(stream: UInt8, tab: UUID, lines: Int, beside: Bool = false, grid: Grid? = nil)
    /// It has room for another number of cells now.
    case size(stream: UInt8, grid: Grid)
    /// nil: at none of them any more.
    case close(stream: UInt8? = nil)
    /// So many bytes of the stream are on its screen.
    case confirmed(stream: UInt8, bytes: Int)
    case ping(Int)
    /// Typed in the tab being looked at (§21.9); `enter`: and Return after it. `n` is answered.
    case text(stream: UInt8, n: Int, text: String, enter: Bool)
    case key(stream: UInt8, name: String)
    /// The wheel over a cell, by so many lines, up when positive; a click on one.
    case wheel(stream: UInt8, lines: Int, column: Int, row: Int)
    case click(stream: UInt8, column: Int, row: Int)
    /// A new tab, on this Mac or on a host, or where another tab is; without a grid in a window
    /// of the Mac.
    case new(host: String?, grid: Grid? = nil, like: UUID? = nil)
    case rename(tab: UUID, name: String)
    case shut(tab: UUID)
    case reconnect(tab: UUID)
    /// Leave the tmux session it shows; that goes on (§21.11).
    case detach(tab: UUID)
    /// The picture whose path was tapped (§21.10). `n` is answered.
    case picture(n: Int, tab: UUID, at: Place)
    /// What was said in the tab's Claude Code (§21.13): the latest, or what comes before or after a
    /// place. `n` is answered.
    case past(n: Int, tab: UUID, before: Int?, after: Int?)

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

    private struct Raw: Decodable {
        var t: String
        var stream: UInt8?, tab: String?, lines: Int?, bytes: Int?, n: Int?
        var beside: Bool?, before: Int?, after: Int?
        var cols: Int?, rows: Int?, col: Int?, row: Int?
        var text: String?, enter: Bool?, key: String?, host: String?, like: String?, name: String?, at: Place?
    }

    init?(_ text: String) {
        guard let r = try? JSONDecoder().decode(Raw.self, from: Data(text.utf8)) else { return nil }
        let id = r.tab.flatMap(UUID.init(uuidString:))
        switch r.t {
        case "open":
            guard let s = r.stream, let id else { return nil }
            self = .open(stream: s, tab: id, lines: min(max(r.lines ?? 2000, Self.lines.lowerBound), Self.lines.upperBound), beside: r.beside ?? false, grid: .init(r.cols, r.rows))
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
        case "ack":
            guard let s = r.stream, let b = r.bytes, b >= 0 else { return nil }
            self = .confirmed(stream: s, bytes: b)
        case "ping": self = .ping(r.n ?? 0)
        case "text":
            guard let s = r.stream, let n = r.n, let t = r.text.map(Self.typable), !t.isEmpty else { return nil }
            self = .text(stream: s, n: n, text: t, enter: r.enter ?? false)
        case "key":
            guard let s = r.stream, let k = r.key else { return nil }
            self = .key(stream: s, name: k)
        case "new":
            let like = r.like.flatMap(UUID.init(uuidString:))
            guard r.like == nil || like != nil else { return nil }
            self = .new(host: r.host, grid: .init(r.cols, r.rows), like: like)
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
        case "picture":
            guard let id, let n = r.n, let at = r.at, at.isSound else { return nil }
            self = .picture(n: n, tab: id, at: at)
        case "past":
            guard let id, let n = r.n else { return nil }
            self = .past(n: n, tab: id, before: r.before, after: r.after)
        default: return nil
        }
    }
}

/// A tab in the phone's list.
public struct WebTab: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// Where it is: the host, or this Mac; and the program, if known.
    public var place: String
    /// The host's sign (§13 主机记号): circle, square, diamond, triangle; nil on this Mac.
    public var shape: String?
    public var color: String?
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

    public init(id: UUID, title: String, place: String) { self.id = id.uuidString; self.title = title; self.place = place }
}

/// A host in the phone's list: a tap opens a tab there.
public struct WebHost: Codable, Equatable, Sendable {
    public var name: String
    /// user@address
    public var detail: String
    public var shape: String
    public var color: String
    public var readOnly: Bool?
    public init(name: String, detail: String, shape: String, color: String, readOnly: Bool?) {
        self.name = name; self.detail = detail; self.shape = shape; self.color = color; self.readOnly = readOnly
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
    public init(terminal: Terminal, ui: [String: String], dark: Bool) { self.terminal = terminal; self.ui = ui; self.dark = dark }
}

public enum WebReply: Sendable {
    case tabs(mac: String, tabs: [WebTab], hosts: [WebHost], colors: WebColors)
    /// `more`: there is earlier history. `colors`: this host's own.
    case screen(stream: UInt8, columns: Int, rows: Int, more: Bool, colors: WebColors.Terminal?)
    case gone(stream: UInt8)
    case pong(Int)
    /// Whether a text has gone into the terminal.
    case typed(Int, Bool)
    /// Look at this tab: it was asked for, or has taken the other's place.
    case opened(UUID)
    /// The picture asked for, by name; nil: it is not there, or no picture.
    case picture(Int, String?)
    /// The session's name and the part asked for; nil: no Claude Code there.
    case past(Int, String?, Conversation.Piece?)

    private struct Tabs: Encodable { var t = "tabs", mac: String, tabs: [WebTab], hosts: [WebHost], colors: WebColors }
    private struct Screen: Encodable { var t = "screen", stream: UInt8, cols: Int, rows: Int, more: Bool, colors: WebColors.Terminal? }
    private struct Gone: Encodable { var t = "gone", stream: UInt8 }
    private struct Pong: Encodable { var t = "pong", n: Int }
    private struct Typed: Encodable { var t = "typed", n: Int, ok: Bool }
    private struct Opened: Encodable { var t = "opened", tab: String }
    private struct Picture: Encodable { var t = "picture", n: Int, name: String? }
    private struct Past: Encodable { var t = "past", n: Int, id: String?, from: Int?, to: Int?, items: [Conversation.Item]? }

    public var json: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let d: Data?
        switch self {
        case .tabs(let mac, let tabs, let hosts, let colors): d = try? e.encode(Tabs(mac: mac, tabs: tabs, hosts: hosts, colors: colors))
        case .screen(let s, let c, let r, let more, let colors):
            d = try? e.encode(Screen(stream: s, cols: c, rows: r, more: more, colors: colors))
        case .gone(let s): d = try? e.encode(Gone(stream: s))
        case .pong(let n): d = try? e.encode(Pong(n: n))
        case .typed(let n, let ok): d = try? e.encode(Typed(n: n, ok: ok))
        case .opened(let id): d = try? e.encode(Opened(tab: id.uuidString))
        case .picture(let n, let name): d = try? e.encode(Picture(n: n, name: name))
        case .past(let n, let id, let p): d = try? e.encode(Past(n: n, id: p == nil ? nil : id, from: p?.from, to: p?.to, items: p?.items))
        }
        return d ?? Data("{}".utf8)
    }
}

/// The binary messages: kind, stream, bytes.
enum WebBytes {
    static func output(_ stream: UInt8, _ d: Data) -> Data { Data([0, stream]) + d }
    /// Pictures are mostly repetition: compressed when it pays.
    static func picture(_ stream: UInt8, _ d: Data) -> Data {
        if d.count > 1024, let z = try? (d as NSData).compressed(using: .zlib), z.count < d.count { return Data([2, stream]) + (z as Data) }
        return Data([1, stream]) + d
    }
}
