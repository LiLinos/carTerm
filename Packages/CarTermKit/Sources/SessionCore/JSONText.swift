import Foundation

/// A JSON value. An object keeps the order of its keys; comparing ignores it.
public indirect enum JSON: Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object(Object)

    public struct Object: Equatable, Sendable {
        public private(set) var keys: [String] = []
        private var values: [String: JSON] = [:]

        public init() {}
        public init(_ pairs: [(String, JSON?)]) { for (k, v) in pairs { self[k] = v } }

        public subscript(key: String) -> JSON? {
            get { values[key] }
            set {
                if newValue == nil { keys.removeAll { $0 == key } } else if values[key] == nil { keys.append(key) }
                values[key] = newValue
            }
        }

        public var isEmpty: Bool { keys.isEmpty }
        public static func == (a: Object, b: Object) -> Bool { a.values == b.values }
    }

    /// What `v` encodes to, its keys in alphabetical order.
    public init(encoding v: some Encodable) throws {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        self = try JSONText(String(decoding: e.encode(v), as: UTF8.self)).value
    }

    public func decode<T: Decodable>(_ t: T.Type) throws -> T {
        try JSONDecoder().decode(t, from: Data(flat.utf8))
    }

    // MARK: Writing

    /// On one line.
    public var flat: String {
        switch self {
        case .null: "null"
        case .bool(let b): b ? "true" : "false"
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .string(let s): Self.quoted(s)
        case .array(let a): "[" + a.map(\.flat).joined(separator: ", ") + "]"
        case .object(let o): o.isEmpty ? "{}" : "{ " + o.keys.map { Self.quoted($0) + ": " + o[$0]!.flat }.joined(separator: ", ") + " }"
        }
    }

    /// As a person would lay it out: the file and what stands right in it one member a line,
    /// smaller things on one line while they fit. `indent`: of the line it starts on.
    func text(indent: Int = 0, depth: Int = 0) -> String {
        let pad = String(repeating: " ", count: indent + 2), end = "\n" + String(repeating: " ", count: indent)
        switch self {
        case .object(let o) where !o.isEmpty:
            if depth > 1, indent + flat.count <= 110 { return flat }
            return "{\n" + o.keys.map { pad + Self.quoted($0) + ": " + o[$0]!.text(indent: indent + 2, depth: depth + 1) }.joined(separator: ",\n") + end + "}"
        case .array(let a) where !a.isEmpty:
            let nested = a.contains { if case .object = $0 { true } else { false } }
            if !nested, indent + flat.count <= 110 { return flat }
            return "[\n" + a.map { pad + $0.text(indent: indent + 2, depth: depth + 2) }.joined(separator: ",\n") + end + "]"
        default: return flat
        }
    }

    static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case _ where u.value < 0x20 || u.value == 0x7F: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}

/// A JSON file that a person edits too: comments and a comma after the last member are fine,
/// and a change touches only the members that changed, so the rest keeps its comments, order
/// and layout.
public struct JSONText: Sendable {
    public struct Problem: Error, Equatable, Sendable {
        public var line: Int
        public var message: String
    }

    struct Node: Sendable {
        var value: JSON
        var range: Range<Int>
        var members: [Member] = []
    }

    struct Member: Sendable {
        var key: String
        var keyRange: Range<Int>
        var node: Node
        /// Where its comma is.
        var comma: Int?
    }

    public private(set) var text: String
    private(set) var root: Node

    public var value: JSON { root.value }

    public init(_ text: String) throws(Problem) {
        self.text = text
        var p = Parser(bytes: Array(text.utf8))
        root = try p.document()
    }

    /// A new file.
    public init(new o: JSON.Object) {
        text = JSON.object(o).text() + "\n"
        root = (try? JSONText(text))?.root ?? Node(value: .object(o), range: 0..<0)
    }

    /// Changes the members in which `new` differs from `old`. What the text has beside them
    /// (settings this version does not know, a default written out) stays.
    public mutating func change(from old: JSON.Object, to new: JSON.Object) {
        let bytes = Array(text.utf8)
        var edits: [(range: Range<Int>, text: String)] = []
        Self.collect(root, old, new, depth: 0, bytes, &edits)
        guard !edits.isEmpty else { return }
        var out: [UInt8] = [], at = 0
        for e in edits.enumerated().sorted(by: { ($0.element.range.lowerBound, $0.offset) < ($1.element.range.lowerBound, $1.offset) }).map(\.element) {
            out += bytes[at..<max(at, e.range.lowerBound)]
            out += Array(e.text.utf8)
            at = max(at, e.range.upperBound)
        }
        out += bytes[at...]
        text = String(decoding: out, as: UTF8.self)
        if let r = (try? JSONText(text))?.root { root = r }
    }

    private static func collect(_ node: Node, _ old: JSON.Object, _ new: JSON.Object, depth: Int, _ b: [UInt8],
                                _ edits: inout [(range: Range<Int>, text: String)]) {
        func isBlank(_ i: Int) -> Bool { b[i] == 0x20 || b[i] == 0x09 }
        /// The start of the line when only blanks stand before `i` on it.
        func lineStart(_ i: Int) -> Int? {
            var s = i
            while s > 0, isBlank(s - 1) { s -= 1 }
            return s == 0 || b[s - 1] == 0x0A ? s : nil
        }
        /// Past the blanks and a comment that end the line, to its line feed (not past it);
        /// nil when something else follows.
        func lineEnd(_ i: Int) -> Int? {
            var e = i
            while e < b.count, isBlank(e) || b[e] == 0x0D { e += 1 }
            if e + 1 < b.count, b[e] == 0x2F, b[e + 1] == 0x2F { while e < b.count, b[e] != 0x0A { e += 1 } }
            return e == b.count || b[e] == 0x0A ? e : nil
        }

        var removed: [Int] = [], added: [String] = []
        var seen: Set<String> = []
        for k in old.keys + new.keys where seen.insert(k).inserted && old[k] != new[k] {
            switch (node.members.lastIndex { $0.key == k }, new[k]) {
            case (let i?, let v?):
                let m = node.members[i]
                if case .object = m.node.value, case .object(let n) = v, case .object(let o)? = old[k] {
                    collect(m.node, o, n, depth: depth + 1, b, &edits)
                } else {
                    edits.append((m.node.range, v.text(indent: indent(of: m, in: node, b), depth: depth + 1)))
                }
            case (let i?, nil): removed.append(i)
            case (nil, _?): added.append(k)
            case (nil, nil): break
            }
        }
        // A renamed host: its name changes, in its place.
        while let i = removed.first, let k = added.first, case .object(let o)? = old[node.members[i].key], case .object(let n)? = new[k] {
            edits.append((node.members[i].keyRange, JSON.quoted(k)))
            collect(node.members[i].node, o, n, depth: depth + 1, b, &edits)
            removed.removeFirst(); added.removeFirst()
        }
        guard !removed.isEmpty || !added.isEmpty else { return }
        let gone = Set(removed), close = node.range.upperBound - 1
        for i in removed {
            let m = node.members[i], after = m.comma.map { $0 + 1 } ?? m.node.range.upperBound
            if let start = lineStart(m.keyRange.lowerBound), let end = lineEnd(after) {
                edits.append((start..<min(end + 1, close), ""))       // its line, with the comment at its end
            } else {
                var end = after
                while end < close, isBlank(end) { end += 1 }
                edits.append((m.keyRange.lowerBound..<end, ""))
            }
        }
        let pad = node.members.first.map { indent(of: $0, in: node, b) } ?? closingIndent(node, b) + 2
        let lines = added.map { JSON.quoted($0) + ": " + new[$0]!.text(indent: pad, depth: depth + 1) }
        let blanks = String(repeating: " ", count: pad)
        if let i = node.members.indices.last(where: { !gone.contains($0) }) {
            let last = node.members[i], end = last.node.range.upperBound
            if lines.isEmpty {
                // Nothing follows any more: nor may a comma, unless the file ends its lists so.
                if let c = last.comma, i < node.members.count - 1, node.members[node.members.count - 1].comma == nil { edits.append((c..<c + 1, "")) }
            } else if lineStart(last.keyRange.lowerBound) == nil {
                // Several on one line: on that line.
                edits.append((end..<end, ", " + lines.joined(separator: ", ")))
            } else {
                if last.comma == nil { edits.append((end..<end, ",")) }
                let after = last.comma.map { $0 + 1 } ?? end, at = lineEnd(after) ?? after
                edits.append((at..<at, "\n" + lines.map { blanks + $0 }.joined(separator: ",\n")))
            }
        } else if !lines.isEmpty {
            let block = lines.map { blanks + $0 }.joined(separator: ",\n") + "\n"
            if let s = lineStart(close) { edits.append((s..<s, block)) }
            else { edits.append((close..<close, "\n" + block + String(repeating: " ", count: max(0, pad - 2)))) }
        }
    }

    private static func indent(of m: Member, in node: Node, _ b: [UInt8]) -> Int {
        var s = m.keyRange.lowerBound, n = 0
        while s > 0, b[s - 1] == 0x20 || b[s - 1] == 0x09 { s -= 1; n += 1 }
        return s == 0 || b[s - 1] == 0x0A ? n : closingIndent(node, b) + 2
    }

    private static func closingIndent(_ node: Node, _ b: [UInt8]) -> Int {
        var s = node.range.upperBound - 1, n = 0
        while s > 0, b[s - 1] == 0x20 || b[s - 1] == 0x09 { s -= 1; n += 1 }
        return s > 0 && b[s - 1] == 0x0A ? n : 0
    }

    // MARK: Reading

    private struct Parser {
        let bytes: [UInt8]
        var i = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        func problem(_ message: String, at p: Int? = nil) -> Problem {
            let end = min(p ?? i, bytes.count)
            let line = bytes[..<end].reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
            // What stands in the way may be git's: say that instead.
            var s = min(i, bytes.count)
            while s > 0, bytes[s - 1] != 0x0A { s -= 1 }
            if ["<<<<<<<", "=======", ">>>>>>>"].contains(String(decoding: bytes[s..<min(s + 7, bytes.count)], as: UTF8.self)) {
                return Problem(line: bytes[..<s].reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }, message: L("还有没解决的 git 冲突"))
            }
            return Problem(line: line, message: message)
        }

        var next: UInt8? { i < bytes.count ? bytes[i] : nil }

        mutating func blanks() throws(Problem) {
            while let c = next {
                if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D { i += 1; continue }
                guard c == 0x2F, i + 1 < bytes.count else { return }
                if bytes[i + 1] == 0x2F {
                    while let c = next, c != 0x0A { i += 1; _ = c }
                } else if bytes[i + 1] == 0x2A {
                    let start = i
                    i += 2
                    while !(next == 0x2A && i + 1 < bytes.count && bytes[i + 1] == 0x2F) {
                        guard next != nil else { throw problem(L("这里的注释没有结束"), at: start) }
                        i += 1
                    }
                    i += 2
                } else { return }
            }
        }

        mutating func document() throws(Problem) -> Node {
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 }
            try blanks()
            guard next == 0x7B else { throw problem(next == nil ? L("文件是空的") : L("应以 { 开头")) }
            let n = try value(depth: 0)
            try blanks()
            guard next == nil else { throw problem(L("最后的 } 后面还有内容")) }
            return n
        }

        mutating func value(depth: Int) throws(Problem) -> Node {
            guard depth < 64 else { throw problem(L("嵌套太深")) }
            let start = i
            switch next {
            case 0x7B:
                i += 1
                var members: [Member] = [], o = JSON.Object()
                while true {
                    try blanks()
                    if next == 0x7D { i += 1; break }
                    guard next == 0x22 else { throw problem(next == nil ? L("少了一个 }") : L("这里应是带双引号的名字")) }
                    let k = i, key = try string()
                    let keyRange = k..<i
                    try blanks()
                    guard next == 0x3A else { throw problem(L("“\(key)”后面少了冒号"), at: keyRange.upperBound) }
                    i += 1
                    try blanks()
                    let v = try value(depth: depth + 1)
                    let end = i
                    var m = Member(key: key, keyRange: keyRange, node: v)
                    try blanks()
                    if next == 0x2C { m.comma = i; i += 1 }
                    else if next != 0x7D { throw problem(next == nil ? L("少了一个 }") : L("“\(key)”这一项后面少了逗号"), at: next == nil ? nil : end) }
                    members.append(m)
                    o[key] = v.value
                }
                return Node(value: .object(o), range: start..<i, members: members)
            case 0x5B:
                i += 1
                var a: [JSON] = []
                while true {
                    try blanks()
                    if next == 0x5D { i += 1; break }
                    guard next != nil else { throw problem(L("少了一个 ]")) }
                    a.append(try value(depth: depth + 1).value)
                    let end = i
                    try blanks()
                    if next == 0x2C { i += 1 } else if next != 0x5D { throw problem(next == nil ? L("少了一个 ]") : L("列表里少了逗号"), at: next == nil ? nil : end) }
                }
                return Node(value: .array(a), range: start..<i)
            case 0x22:
                let s = try string()
                return Node(value: .string(s), range: start..<i)
            default:
                while let c = next, c == 0x2B || c == 0x2D || c == 0x2E || (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) { i += 1 }
                let word = String(decoding: bytes[start..<i], as: UTF8.self)
                switch word {
                case "null": return Node(value: .null, range: start..<i)
                case "true": return Node(value: .bool(true), range: start..<i)
                case "false": return Node(value: .bool(false), range: start..<i)
                default:
                    guard let c = word.utf8.first, c == 0x2D || (0x30...0x39).contains(c), let n = Double(word), n.isFinite else {
                        throw problem(word.isEmpty ? L("这里少了一个值") : L("“\(word)”要加双引号"), at: start)
                    }
                    return Node(value: .number(n), range: start..<i)
                }
            }
        }

        mutating func string() throws(Problem) -> String {
            let start = i
            i += 1
            var out: [UInt8] = []
            while let c = next, c != 0x22 {
                guard c != 0x0A else { break }
                i += 1
                guard c == 0x5C else { out.append(c); continue }
                guard let e = next else { break }
                i += 1
                switch e {
                case 0x6E: out.append(0x0A)
                case 0x74: out.append(0x09)
                case 0x72: out.append(0x0D)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x22, 0x5C, 0x2F: out.append(e)
                case 0x75:
                    guard var u = hex() else { throw problem(L("\\u 后面应是四位十六进制数"), at: i) }
                    if (0xD800..<0xDC00).contains(u), next == 0x5C, i + 1 < bytes.count, bytes[i + 1] == 0x75 {
                        i += 2
                        guard let low = hex(), (0xDC00..<0xE000).contains(low) else { throw problem(L("\\u 后面应是四位十六进制数"), at: i) }
                        u = 0x10000 + (u - 0xD800) << 10 + (low - 0xDC00)
                    }
                    out += Array(String(Character(Unicode.Scalar(u) ?? "\u{FFFD}")).utf8)
                default: throw problem(L("双引号里的 \\ 要写成 \\\\"), at: i - 1)
                }
            }
            guard next == 0x22 else { throw problem(L("这一行的双引号没有成对"), at: start) }
            i += 1
            return String(decoding: out, as: UTF8.self)
        }

        private mutating func hex() -> UInt32? {
            guard i + 4 <= bytes.count, let v = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else { return nil }
            i += 4
            return v
        }
    }
}
