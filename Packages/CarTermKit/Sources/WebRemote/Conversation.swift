import Foundation

/// What was said in a session of Claude Code (technical-design.md §21.13). Its full-screen display
/// leaves no history in any terminal, but it keeps the conversation in a file, a line of JSON for
/// each event, that only grows. The format is not documented: what is not understood is left out.
public struct Conversation: Equatable, Sendable {
    public let id: String
    public let file: URL
    public init(id: String, file: URL) { self.id = id; self.file = file }

    public struct Item: Codable, Equatable, Sendable {
        /// you, claude; tool: one was used; note: what a command answered; cut: here the
        /// conversation was compacted.
        public var k: String
        public var s: String
        /// The tool's.
        public var name: String?
        public init(_ k: String, _ s: String, name: String? = nil) { self.k = k; self.s = s; self.name = name }
    }

    /// The part of the file from one line's beginning to another's; `from` 0: nothing before it.
    public struct Piece: Equatable, Sendable {
        public var from: Int, to: Int
        public var items: [Item]
    }

    /// The session that a process runs, if it is Claude Code. `config`: where that keeps its files.
    public static func of(_ pid: Int32, config: URL) -> Conversation? {
        struct Session: Decodable { var sessionId: String }
        guard let d = try? Data(contentsOf: config.appendingPathComponent("sessions/\(pid).json")),
              let id = (try? JSONDecoder().decode(Session.self, from: d))?.sessionId, UUID(uuidString: id) != nil else { return nil }
        let projects = config.appendingPathComponent("projects")
        // A session may have moved to another folder: the file it writes to now.
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [])
            .map { projects.appendingPathComponent($0 + "/" + id + ".jsonl") }
            .compactMap { f in (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { (f, $0) } }
        return files.max { $0.1 < $1.1 }.map { Conversation(id: id, file: $0.0) }
    }

    /// The end of it, or what comes before a place, as much as makes a few screens; or all there is
    /// after a place. Where that is too much, or the place is not in the file: the end again.
    public func read(before: Int? = nil, after: Int? = nil) -> Piece? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        guard let size = (try? h.seekToEnd()).map(Int.init) else { return nil }
        if let after, 0...size ~= after, size - after <= Self.most { return Self.read(h, after, size, all: true) }
        return Self.read(h, 0, min(max(before ?? size, 0), size), all: false)
    }

    /// Enough for one answer: characters, items; and how much of the file is looked at for it.
    static let characters = 30_000, count = 150, most = 64 << 20

    /// Backwards, line by line.
    private static func read(_ h: FileHandle, _ least: Int, _ end: Int, all: Bool) -> Piece? {
        var told = Told(), position = end, from = end, to: Int?, block = 1 << 20
        /// The beginning of a line whose end was read before.
        var rest = Data()
        // Not one whole line: nothing yet.
        func piece() -> Piece { Piece(from: to == nil ? least : from, to: to ?? least, items: told.items.reversed()) }
        while position > least {
            let n = min(block, position - least)
            position -= n
            var d = Data(count: n + rest.count)
            let got = d.withUnsafeMutableBytes { b in
                rest.withUnsafeBytes { UnsafeMutableRawBufferPointer(rebasing: b[n...]).copyMemory(from: $0) }
                return pread(h.fileDescriptor, b.baseAddress, n, off_t(position))
            }
            guard got == n else { return nil }
            rest = d
            var enough = false
            let left = rest.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Int in
                var e = b.count
                if to == nil {
                    // The last line may still be being written.
                    while e > 0, b[e - 1] != 10 { e -= 1 }
                    guard e > 0 else { return b.count }
                    to = position + e
                    from = position + e
                }
                while e > 0, !enough {
                    var s = e - 1
                    while s > 0, b[s - 1] != 10 { s -= 1 }
                    if s == 0, position > least { break }
                    let line = autoreleasepool { Line(UnsafeRawBufferPointer(rebasing: b[s..<(e - 1)])) }
                    e = s
                    from = position + s
                    told.add(line)
                    enough = !all && (told.weight >= characters || told.items.count >= count || end - from >= most)
                }
                return e
            }
            if enough { return piece() }
            block = left == rest.count ? block * 2 : 1 << 20
            rest = Data(rest.prefix(left))
        }
        return piece()
    }
}

/// What lines say, the last one first.
struct Told {
    var items: [Conversation.Item] = [], weight = 0
    /// By what each question follows, the number of items from it on.
    private var asked: [String: Int] = [:]

    mutating func add(_ line: Line) {
        if let p = line.follows {
            // Asked again after going back: the first try, and what came of it, is gone.
            if let n = asked[p] { items.removeSubrange(n...); return }
            items += line.items.reversed()
            asked[p] = items.count
        } else { items += line.items.reversed() }
        weight += line.items.reduce(0) { $0 + $1.s.utf16.count + 40 }
    }
}

/// One line of the file.
struct Line {
    var items: [Conversation.Item] = []
    /// A question: what it follows.
    var follows: String?

    init(_ d: Data) { self = d.withUnsafeBytes { Line($0) } }
    init(_ b: UnsafeRawBufferPointer) {
        func has(_ s: StaticString) -> Bool { memmem(b.baseAddress!, b.count, s.utf8Start, s.utf8CodeUnitCount) != nil }
        // Most of the file are results of tools, often with pictures: not even parsed, but for
        // what was chosen when Claude asked.
        guard b.count > 2, !has("\"type\":\"tool_result\"") || has("\"toolUseResult\":{\"questions\":["),
              has("\"type\":\"assistant\"") || has("\"type\":\"user\"") || has("\"queued_command\"") || has("\"compact_boundary\"") || has("\"local_command\""),
              let o = (try? JSONSerialization.jsonObject(with: Data(b))) as? [String: Any], o["isSidechain"] as? Bool != true else { return }
        let message = o["message"] as? [String: Any]
        switch o["type"] as? String {
        case "assistant":
            for c in message?["content"] as? [[String: Any]] ?? [] {
                switch c["type"] as? String {
                case "text": if let s = Self.clean(c["text"] as? String) { items.append(.init("claude", s)) }
                case "tool_use": if let n = c["name"] as? String { items.append(Self.tool(n, c["input"] as? [String: Any] ?? [:], at: o["cwd"] as? String)) }
                default: break
                }
            }
        case "user":
            if let r = o["toolUseResult"] as? [String: Any], let q = r["questions"] as? [[String: Any]] {
                let a = r["answers"] as? [String: Any] ?? [:]
                items = q.compactMap { ($0["question"] as? String).flatMap { Self.clean(a[$0] as? String) }.map { .init("you", $0) } }
                return
            }
            guard o["isMeta"] as? Bool != true, o["isCompactSummary"] as? Bool != true, Self.byHand(o), let i = Self.said(message?["content"]) else { return }
            items = [i]
            if i.k == "you" { follows = o["parentUuid"] as? String }
        case "attachment":
            // Said while it was at work.
            guard let a = o["attachment"] as? [String: Any], a["type"] as? String == "queued_command", a["commandMode"] as? String == "prompt", Self.byHand(a) else { return }
            if let i = Self.said(a["prompt"]) { items = [i] }
        case "system":
            if o["subtype"] as? String == "compact_boundary" { items = [.init("cut", "")] }
            else if o["subtype"] as? String == "local_command", let i = Self.said(o["content"]) { items = [i] }
        default: break
        }
    }

    /// Not from another agent, or from the program itself.
    private static func byHand(_ o: [String: Any]) -> Bool { ((o["origin"] as? [String: Any])?["kind"] as? String).map { $0 == "human" } ?? true }

    private static func clean(_ s: String?) -> String? {
        guard var s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.utf16.count > 20_000 { s = s.prefix(20_000) + " …" }
        return s
    }

    private static func said(_ content: Any?) -> Conversation.Item? {
        var s = content as? String ?? (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        func inside(_ tag: String) -> String? {
            guard let a = s.range(of: "<\(tag)>"), let z = s.range(of: "</\(tag)>", range: a.upperBound..<s.endIndex) else { return nil }
            return String(s[a.upperBound..<z.lowerBound])
        }
        if s.hasPrefix("<") {
            if s.hasPrefix("<task-notification") { return nil }
            // The first thing in a session that has nothing yet.
            if s.hasPrefix("<command-"), let c = inside("command-name") { return c == "/clear" ? nil : clean(c + " " + (inside("command-args") ?? "")).map { .init("you", $0) } }
            if s.hasPrefix("<bash-input>"), let c = inside("bash-input") { return clean("! " + c).map { .init("you", $0) } }
            for t in ["local-command-stdout", "local-command-stderr", "bash-stdout"] where s.hasPrefix("<\(t)>") {
                let all = [inside(t), t == "bash-stdout" ? inside("bash-stderr") : nil].compactMap(\.self).joined(separator: "\n")
                return clean(all.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[@-~]", with: "", options: .regularExpression)).map { .init("note", $0) }
            }
        }
        for t in ["(?s)<system-reminder>.*?</system-reminder>", "</?pasted_content[^>]*>"] { s = s.replacingOccurrences(of: t, with: "", options: .regularExpression) }
        return clean(s).map { .init($0.hasPrefix("[Request interrupted") ? "note" : "you", $0) }
    }

    /// A tool, and in one line what for.
    private static func tool(_ name: String, _ input: [String: Any], at directory: String?) -> Conversation.Item {
        let keys = ["description", "file_path", "notebook_path", "command", "pattern", "query", "url", "path", "skill", "subject", "title", "name", "prompt"]
        var s = keys.lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty } ?? ""
        if s.isEmpty, let q = input["questions"] as? [[String: Any]] { s = q.compactMap { $0["question"] as? String }.joined(separator: " · ") }
        if let d = directory, s.hasPrefix(d + "/") { s = String(s.dropFirst(d.count + 1)) }
        s = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let of = name.components(separatedBy: "__")
        return .init("tool", String(s.prefix(200)), name: of.count > 2 && of[0] == "mcp" ? of[1] + " · " + of[2...].joined(separator: "__") : name)
    }
}
