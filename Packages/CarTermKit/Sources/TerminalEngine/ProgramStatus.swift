import Darwin
import Foundation

/// What a program says about itself with the Program Status Protocol, OSC 7501 revision 0.4
/// (technical-design.md §5.9; https://www.superlogical.com/rex/docs/build/program-status).
/// The embedded libghostty neither answers the query nor hands reports on, so carTerm reads
/// them from the output.
public struct ProgramReport: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case idle, working, done, blocked, error }
    public enum Kind: String, Codable, Sendable { case permission, question, auth }

    /// nil: `clear`.
    public var state: State?
    /// "" is the program as a whole; `build/test` is a task beneath `build`.
    public var id = ""
    /// Why it is blocked.
    public var kind: Kind?
    /// 0–100, working or blocked.
    public var progress: Int?
    public var app: String?
    public var title: String?
    public var message: String?

    public init(state: State?, id: String = "", kind: Kind? = nil, progress: Int? = nil, app: String? = nil, title: String? = nil, message: String? = nil) {
        self.state = state; self.id = id; self.kind = kind; self.progress = progress
        self.app = app; self.title = title; self.message = message
    }

    /// The pairs after `7501;`. nil: not a report to act on (the protocol discards it whole).
    init?(body: ArraySlice<UInt8>) {
        var pairs: [String: String] = [:]
        for pair in body.split(separator: 0x3A) {                                   // :
            guard let eq = pair.firstIndex(of: 0x3D) else { continue }              // =
            let key = String(decoding: pair[..<eq], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let value = String(decoding: pair[(eq + 1)...], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard key.utf8.count <= 16 else { return nil }
            guard !key.isEmpty, key.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }),
                  value.utf8.allSatisfy({ Self.isNameByte($0) || [0x2C, 0x2F, 0x3D].contains($0) }) else { continue }
            pairs[key] = value
        }
        switch pairs["state"] {
        case "clear"?: state = nil
        case let s?:
            guard let known = State(rawValue: s) else { return nil }
            state = known
        case nil: return nil
        }
        if let v = pairs["id"] {
            let parts = v.split(separator: "/", omittingEmptySubsequences: false)
            guard v.utf8.count <= 128, parts.count <= 8, parts.allSatisfy({ Self.isName($0) }) else { return nil }
            id = v
        }
        if state == .blocked { kind = pairs["kind"].flatMap(Kind.init) }
        if state == .blocked || state == .working, let v = pairs["progress"], v.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
           let n = Int(v), n <= 100 { progress = n }
        if let v = pairs["app"], Self.isName(v[...]) { app = v }
        do {
            title = try Self.text(pairs["title"], limit: 256)
            message = try Self.text(pairs["msg"], limit: 2732)
        } catch { return nil }
    }

    private static func isNameByte(_ b: UInt8) -> Bool {
        (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) || [0x5F, 0x2E, 0x2B, 0x2D].contains(b)
    }
    private static func isName(_ s: Substring) -> Bool { (1...32).contains(s.utf8.count) && s.utf8.allSatisfy(isNameByte) }

    private struct Refused: Error {}

    /// Base64 of one line of UTF-8. Untrusted: a control character refuses the report, and
    /// invisible formatting (direction overrides) is dropped, as this is shown outside the
    /// terminal.
    private static func text(_ encoded: String?, limit: Int) throws -> String? {
        guard let encoded, !encoded.isEmpty else { return nil }
        let bare = encoded.prefix { $0 != "=" }
        guard encoded.utf8.count <= limit, let d = Data(base64Encoded: bare + String(repeating: "=", count: (4 - bare.count % 4) % 4)),
              let s = String(data: d, encoding: .utf8),
              !s.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { throw Refused() }
        let shown = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespaces)
        return shown.isEmpty ? nil : shown
    }
}

/// Finds OSC 7501 in a terminal's output, wherever the reads cut it. The output itself is
/// left as it is. Reader thread.
struct ProgramStatusScanner {
    enum Found: Equatable {
        /// `OSC 7501 ; ? ST`: does the terminal know the protocol?
        case query
        case report(ProgramReport)
        /// `ESC c` clears the terminal, records included.
        case reset
    }

    static let answer = Data("\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{1B}\\".utf8)
    private static let prefix = Array("\u{1B}]7501;".utf8)
    private static let limit = 4096

    /// A sequence so far: some of the prefix, or all of it and the body. Empty: none.
    private var held: [UInt8] = []
    /// ESC came in the body: the end, if `\` follows.
    private var ending = false

    mutating func scan(_ bytes: UnsafeRawBufferPointer) -> [Found] {
        var found: [Found] = []
        guard let base = bytes.baseAddress else { return found }
        var i = 0
        while i < bytes.count {
            if held.isEmpty {
                guard let p = memchr(base + i, 0x1B, bytes.count - i) else { return found }
                i = UnsafeRawPointer(p) - base + 1
                held.append(0x1B)
                continue
            }
            let b = bytes[i]
            if held.count < Self.prefix.count {
                if b == Self.prefix[held.count] { held.append(b); i += 1; continue }
                if held.count == 1, b == 0x63 { found.append(.reset) }
                held.removeAll(keepingCapacity: true)                    // b may be an ESC: looked at again
                continue
            }
            if ending {
                ending = false
                if b == 0x5C { finish(&found); i += 1 } else { held.removeAll(keepingCapacity: true); held.append(0x1B) }
                continue
            }
            i += 1
            switch b {
            case 0x07: finish(&found)
            case 0x1B: ending = true
            case 0x18, 0x1A: held.removeAll(keepingCapacity: true)
            default:
                held.append(b)
                if held.count > Self.limit { held.removeAll(keepingCapacity: false) }
            }
        }
        return found
    }

    private mutating func finish(_ found: inout [Found]) {
        let body = held[Self.prefix.count...]
        if body.elementsEqual([0x3F]) { found.append(.query) } else if let r = ProgramReport(body: body) { found.append(.report(r)) }
        held.removeAll(keepingCapacity: true)
    }
}

/// The records of one terminal, one for each id, and which of them to show.
public struct ProgramStatusBoard: Sendable {
    static let limit = 256
    private var records: [String: (report: ProgramReport, order: Int)] = [:]
    private var order = 0

    public init() {}

    public mutating func apply(_ r: ProgramReport) {
        guard r.state != nil else {
            records = r.id.isEmpty ? [:] : records.filter { $0.key != r.id && !$0.key.hasPrefix(r.id + "/") }
            return
        }
        order += 1
        records[r.id] = (r, order)
        if records.count > Self.limit, let oldest = records.min(by: { $0.value.order < $1.value.order }) { records[oldest.key] = nil }
    }

    /// The program is gone (it exited, or the shell is back): what it left finished stays.
    public mutating func programEnded() { records = records.filter { $0.value.report.state == .done || $0.value.report.state == .error } }
    /// The user looked: what was finished is no longer news.
    public mutating func seen() { records = records.filter { $0.value.report.state != .done && $0.value.report.state != .error } }

    /// All records, the oldest first.
    public var all: [ProgramReport] { records.values.sorted { $0.order < $1.order }.map(\.report) }

    /// The most urgent record, the latest of equals.
    public var top: ProgramReport? {
        records.values.max { ($0.report.urgency, $0.order) < ($1.report.urgency, $1.order) }?.report
    }
}

extension ProgramReport {
    /// Waiting for the user first; a finished task is no news while the rest still works.
    public var urgency: Int {
        switch state {
        case .blocked?: 4
        case .error?: 3
        case .working?: 2
        case .done?: 1
        case .idle?, nil: 0
        }
    }
}
