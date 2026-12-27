import Foundation

/// What a phone asks for (technical-design.md §21.6). Whatever does not fit is dropped.
public enum WebRequest: Equatable, Sendable {
    /// Look at a tab. `fit`: with the phone's own grid; `lines` of history.
    case open(stream: UInt8, tab: UUID, fit: Bool, columns: Int, rows: Int, lines: Int)
    case close
    /// So many bytes of the stream are on its screen.
    case confirmed(stream: UInt8, bytes: Int)
    case ping(Int)
    /// Typed in the tab being looked at (§21.9); `enter`: and Return after it. `n` is answered.
    case text(stream: UInt8, n: Int, text: String, enter: Bool)
    case key(stream: UInt8, name: String)
    /// Up when positive.
    case wheel(stream: UInt8, lines: Int)
    /// A new tab, on this Mac or on a host.
    case new(host: String?)
    case rename(tab: UUID, name: String)
    case shut(tab: UUID)
    case reconnect(tab: UUID)

    public static let columns = 20...400, rows = 5...200, lines = 0...50_000, wheel = -200...200

    /// What may be typed: the text, its lines ending as Unix has them, without the control
    /// characters that would do something in a terminal.
    static func typable(_ s: String) -> String {
        String(String.UnicodeScalarView(s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars
            .filter { $0 == "\n" || $0 == "\t" || !($0.value < 0x20 || 0x7F..<0xA0 ~= $0.value) }))
    }

    private struct Raw: Decodable {
        var t: String
        var stream: UInt8?, tab: String?, fit: Bool?, cols: Int?, rows: Int?, lines: Int?, bytes: Int?, n: Int?
        var text: String?, enter: Bool?, key: String?, host: String?, name: String?
    }

    init?(_ text: String) {
        guard let r = try? JSONDecoder().decode(Raw.self, from: Data(text.utf8)) else { return nil }
        let id = r.tab.flatMap(UUID.init(uuidString:))
        func clamp(_ v: Int, _ to: ClosedRange<Int>) -> Int { min(max(v, to.lowerBound), to.upperBound) }
        switch r.t {
        case "open":
            guard let s = r.stream, let id, let c = r.cols, let n = r.rows else { return nil }
            self = .open(stream: s, tab: id, fit: r.fit ?? false, columns: clamp(c, Self.columns), rows: clamp(n, Self.rows), lines: clamp(r.lines ?? 2000, Self.lines))
        case "close": self = .close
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
        case "wheel":
            guard let s = r.stream, let l = r.lines, l != 0 else { return nil }
            self = .wheel(stream: s, lines: clamp(l, Self.wheel))
        case "new": self = .new(host: r.host)
        case "rename":
            guard let id else { return nil }
            self = .rename(tab: id, name: r.name ?? "")
        case "shut":
            guard let id else { return nil }
            self = .shut(tab: id)
        case "reconnect":
            guard let id else { return nil }
            self = .reconnect(tab: id)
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
    /// `fit`: in the phone's own grid; `fixed`: this tab cannot be. `colors`: this host's own.
    case screen(stream: UInt8, columns: Int, rows: Int, fit: Bool, fixed: Bool, more: Bool, colors: WebColors.Terminal?)
    case gone(stream: UInt8)
    case pong(Int)
    /// Whether a text has gone into the terminal.
    case typed(Int, Bool)
    /// Look at this tab: it was asked for, or has taken the other's place.
    case opened(UUID)

    private struct Tabs: Encodable { var t = "tabs", mac: String, tabs: [WebTab], hosts: [WebHost], colors: WebColors }
    private struct Screen: Encodable { var t = "screen", stream: UInt8, cols: Int, rows: Int, fit: Bool, fixed: Bool, more: Bool, colors: WebColors.Terminal? }
    private struct Gone: Encodable { var t = "gone", stream: UInt8 }
    private struct Pong: Encodable { var t = "pong", n: Int }
    private struct Typed: Encodable { var t = "typed", n: Int, ok: Bool }
    private struct Opened: Encodable { var t = "opened", tab: String }

    public var json: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let d: Data?
        switch self {
        case .tabs(let mac, let tabs, let hosts, let colors): d = try? e.encode(Tabs(mac: mac, tabs: tabs, hosts: hosts, colors: colors))
        case .screen(let s, let c, let r, let fit, let fixed, let more, let colors):
            d = try? e.encode(Screen(stream: s, cols: c, rows: r, fit: fit, fixed: fixed, more: more, colors: colors))
        case .gone(let s): d = try? e.encode(Gone(stream: s))
        case .pong(let n): d = try? e.encode(Pong(n: n))
        case .typed(let n, let ok): d = try? e.encode(Typed(n: n, ok: ok))
        case .opened(let id): d = try? e.encode(Opened(tab: id.uuidString))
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
