import Foundation

/// What a phone asks for (technical-design.md §21.6). Whatever does not fit is dropped.
public enum WebRequest: Equatable, Sendable {
    /// Look at a tab. `fit`: with the phone's own grid; `lines` of history.
    case open(stream: UInt8, tab: UUID, fit: Bool, columns: Int, rows: Int, lines: Int)
    case close
    /// So many bytes of the stream are on its screen.
    case confirmed(stream: UInt8, bytes: Int)
    case ping(Int)

    public static let columns = 20...400, rows = 5...200, lines = 0...50_000

    private struct Raw: Decodable {
        var t: String
        var stream: UInt8?, tab: String?, fit: Bool?, cols: Int?, rows: Int?, lines: Int?, bytes: Int?, n: Int?
    }

    init?(_ text: String) {
        guard let r = try? JSONDecoder().decode(Raw.self, from: Data(text.utf8)) else { return nil }
        switch r.t {
        case "open":
            guard let s = r.stream, let id = r.tab.flatMap(UUID.init(uuidString:)), let c = r.cols, let n = r.rows else { return nil }
            func clamp(_ v: Int, _ to: ClosedRange<Int>) -> Int { min(max(v, to.lowerBound), to.upperBound) }
            self = .open(stream: s, tab: id, fit: r.fit ?? false, columns: clamp(c, Self.columns), rows: clamp(n, Self.rows), lines: clamp(r.lines ?? 2000, Self.lines))
        case "close": self = .close
        case "ack":
            guard let s = r.stream, let b = r.bytes, b >= 0 else { return nil }
            self = .confirmed(stream: s, bytes: b)
        case "ping": self = .ping(r.n ?? 0)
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
    public var readOnly: Bool?

    public init(id: UUID, title: String, place: String) { self.id = id.uuidString; self.title = title; self.place = place }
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
    case tabs(mac: String, tabs: [WebTab], colors: WebColors)
    /// `fit`: in the phone's own grid; `fixed`: this tab cannot be. `colors`: this host's own.
    case screen(stream: UInt8, columns: Int, rows: Int, fit: Bool, fixed: Bool, more: Bool, colors: WebColors.Terminal?)
    case gone(stream: UInt8)
    case pong(Int)

    private struct Tabs: Encodable { var t = "tabs", mac: String, tabs: [WebTab], colors: WebColors }
    private struct Screen: Encodable { var t = "screen", stream: UInt8, cols: Int, rows: Int, fit: Bool, fixed: Bool, more: Bool, colors: WebColors.Terminal? }
    private struct Gone: Encodable { var t = "gone", stream: UInt8 }
    private struct Pong: Encodable { var t = "pong", n: Int }

    public var json: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let d: Data?
        switch self {
        case .tabs(let mac, let tabs, let colors): d = try? e.encode(Tabs(mac: mac, tabs: tabs, colors: colors))
        case .screen(let s, let c, let r, let fit, let fixed, let more, let colors):
            d = try? e.encode(Screen(stream: s, cols: c, rows: r, fit: fit, fixed: fixed, more: more, colors: colors))
        case .gone(let s): d = try? e.encode(Gone(stream: s))
        case .pong(let n): d = try? e.encode(Pong(n: n))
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
