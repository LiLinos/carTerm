import Foundation

/// What was said in a session of Claude Code or Pi (technical-design.md §21.13). Their full-screen
/// display leaves no history in any terminal, but they keep the conversation in a file, a line of
/// JSON for each event, that only grows. What is not understood is left out: Claude Code's format
/// is not documented.
public struct Conversation: Equatable, Sendable {
    public let id: String
    public let file: URL
    /// Of Pi, and where that runs.
    public let pi: String?
    /// It may be another one: the page looks whether this is what the screen shows.
    public let maybe: Bool
    public init(id: String, file: URL, pi: String? = nil, maybe: Bool = false) { self.id = id; self.file = file; self.pi = pi; self.maybe = maybe }

    public struct Item: Codable, Equatable, Sendable {
        /// you; claude: the answer, whoever gave it; tool: one was used; note: what a command
        /// answered; cut: here the conversation was compacted.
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

    /// The session of a Pi that runs in a folder since a time. It says nowhere which one that is,
    /// but the files of a folder are together, and it has written to its own since it began. Before
    /// that it may have taken up the last one; and there may be several at work in the folder.
    /// `not`: what the page has found to be another's.
    public static func ofPi(config: URL, place: String, since: Date, not: [String] = []) -> Conversation? {
        let name = String(place.hasPrefix("/") ? place.dropFirst() : place[...]).map { "/\\:".contains($0) ? "-" : $0 }
        let folder = config.appendingPathComponent("sessions/--\(String(name))--")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { n -> (at: Date, file: URL, id: String)? in
            let f = folder.appendingPathComponent(n), id = n.dropLast(6).split(separator: "_", maxSplits: 1).dropFirst().first.map { pi + $0 }
            guard n.hasSuffix(".jsonl"), let id, isSession(id), let at = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
            return (at, f, id)
        }.sorted { $0.at > $1.at }
        let own = files.prefix { $0.at >= since }.count
        return files.prefix(max(own, 1)).first { !not.contains($0.id) }.map { Conversation(id: $0.id, file: $0.file, pi: place, maybe: own != 1) }
    }
    static let pi = "pi:"
    /// Pi's can be given a name.
    static func isSession(_ id: String) -> Bool {
        guard id.hasPrefix(pi) else { return UUID(uuidString: id) != nil }
        let n = id.utf8.dropFirst(pi.utf8.count)
        return 1...128 ~= n.count && n.allSatisfy { 48...57 ~= $0 || 65...90 ~= $0 || 97...122 ~= $0 || $0 == 45 || $0 == 95 || $0 == 46 }
    }

    /// The end of it, or what comes before a place, as much as makes a few screens; or all there is
    /// after a place. Where that is too much, or the place is not in the file: the end again.
    public func read(before: Int? = nil, after: Int? = nil) -> Piece? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        guard let size = (try? h.seekToEnd()).map(Int.init) else { return nil }
        if let after, 0...size ~= after, size - after <= Self.most {
            if after == size { return Piece(from: after, to: after, items: []) }
            // Pi may have gone back to before that place: then what the page has is no longer all of it.
            guard let p = Self.read(h, pi == nil ? after : 0, size, after: after, pi) else { return nil }
            if p.from == after { return p }
        }
        return Self.read(h, 0, min(max(before ?? size, 0), size), after: nil, pi)
    }

    /// Enough for one answer: characters, items; and how much of the file is looked at for it.
    static let characters = 30_000, count = 150, most = 64 << 20

    /// Backwards, line by line: until there is enough, or all after a place.
    private static func read(_ h: FileHandle, _ least: Int, _ end: Int, after: Int?, _ pi: String?) -> Piece? {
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
            var over = false
            let left = rest.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Int in
                var e = b.count
                if to == nil {
                    // The last line may still be being written.
                    while e > 0, b[e - 1] != 10 { e -= 1 }
                    guard e > 0 else { return b.count }
                    to = position + e
                    from = position + e
                }
                while e > 0 {
                    var s = e - 1
                    while s > 0, b[s - 1] != 10 { s -= 1 }
                    if s == 0, position > least { break }
                    let line = autoreleasepool { Line(UnsafeRawBufferPointer(rebasing: b[s..<(e - 1)]), pi) }
                    let enough = after.map { from <= $0 } ?? (told.weight >= characters || told.items.count >= count || end - from >= most)
                    // Not in the middle of what Pi has left: whoever goes on from here could not tell.
                    over = enough && told.goesOn(line)
                    if over { break }
                    e = s
                    from = position + s
                    told.add(line)
                }
                return e
            }
            if over { return piece() }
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
    /// Pi goes back within its file, and on from there: the line that the last one goes on from.
    private var next: String?

    func goesOn(_ line: Line) -> Bool { next == nil || line.at == nil || line.at?.id == next }

    mutating func add(_ line: Line) {
        guard goesOn(line) else { return }
        if let at = line.at { next = at.before }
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
    /// Of Pi: which one it is, and which it goes on from.
    var at: (id: String, before: String)?

    /// `pi`: of Pi, and where that runs.
    init(_ d: Data, _ pi: String? = nil) { self = d.withUnsafeBytes { Line($0, pi) } }
    init(_ b: UnsafeRawBufferPointer, _ pi: String?) {
        if let pi { self.init(b, ofPi: pi) } else { self.init(ofClaude: b) }
    }

    /// Pi's own, which it describes in its session-format.md.
    private init(_ b: UnsafeRawBufferPointer, ofPi place: String) {
        guard b.count > 2 else { return }
        // Most of the file are results of tools, often with pictures: not even parsed.
        let head = String(decoding: b.prefix(400), as: UTF8.self), start = "{\"type\":\"message\",\"id\":\""
        if head.hasPrefix(start), head.contains("\"message\":{\"role\":\"toolResult\""), let z = head.range(of: "\",\"parentId\":") {
            let rest = head[z.upperBound...]
            at = (String(head[head.index(head.startIndex, offsetBy: start.count)..<z.lowerBound]), rest.hasPrefix("\"") ? String(rest.dropFirst().prefix { $0 != "\"" }) : "")
            return
        }
        // The first line is about the whole.
        guard let o = (try? JSONSerialization.jsonObject(with: Data(b))) as? [String: Any], o["type"] as? String != "session" else { return }
        at = (o["id"] as? String).map { ($0, o["parentId"] as? String ?? "") }
        let m = o["message"] as? [String: Any] ?? [:]
        switch (o["type"] as? String, m["role"] as? String) {
        case ("message", "user"): if let s = Self.clean(Self.skill(Self.words(m["content"]))) { items = [.init("you", s)] }
        case ("message", "assistant"):
            for c in m["content"] as? [[String: Any]] ?? [] {
                switch c["type"] as? String {
                case "text": if let s = Self.clean(c["text"] as? String) { items.append(.init("claude", s)) }
                case "toolCall": if let n = c["name"] as? String { items.append(Self.tool(n, c["arguments"] as? [String: Any] ?? [:], at: place)) }
                default: break
                }
            }
            if m["stopReason"] as? String == "error", let s = Self.clean(m["errorMessage"] as? String) { items.append(.init("note", s)) }
        case ("message", "bashExecution"):
            if let s = (m["command"] as? String).flatMap({ Self.clean("! " + $0) }) { items.append(.init("you", s)) }
            if let s = (m["output"] as? String).flatMap({ Self.clean(Self.withoutColours($0)) }) { items.append(.init("note", s)) }
        case ("custom_message", _): if o["display"] as? Bool == true, let s = Self.clean(Self.words(o["content"])) { items = [.init("note", s)] }
        case ("compaction", _): items = [.init("cut", "")]
        default: break
        }
    }
    /// A skill is put in whole, before what was said with it.
    private static func skill(_ s: String) -> String {
        let start = "<skill name=\""
        guard s.hasPrefix(start), let end = s.range(of: "\n</skill>") else { return s }
        return "/skill:" + s.dropFirst(start.count).prefix { $0 != "\"" } + " " + s[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private init(ofClaude b: UnsafeRawBufferPointer) {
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

    /// A text, or the texts among its parts.
    private static func words(_ content: Any?) -> String {
        content as? String ?? (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    private static func withoutColours(_ s: String) -> String { s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[@-~]", with: "", options: .regularExpression) }

    private static func said(_ content: Any?) -> Conversation.Item? {
        var s = words(content)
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
                return clean(withoutColours(all)).map { .init("note", $0) }
            }
        }
        for t in ["(?s)<system-reminder>.*?</system-reminder>", "</?pasted_content[^>]*>"] { s = s.replacingOccurrences(of: t, with: "", options: .regularExpression) }
        return clean(s).map { .init($0.hasPrefix("[Request interrupted") ? "note" : "you", $0) }
    }

    /// A tool, and in one line what for.
    private static func tool(_ name: String, _ input: [String: Any], at directory: String?) -> Conversation.Item {
        let keys = ["description", "file_path", "notebook_path", "command", "pattern", "query", "url", "path", "skill", "subject", "title", "name", "prompt", "code"]
        var s = keys.lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty } ?? ""
        if s.isEmpty, let q = input["questions"] as? [[String: Any]] { s = q.compactMap { $0["question"] as? String }.joined(separator: " · ") }
        if let d = directory, s.hasPrefix(d + "/") { s = String(s.dropFirst(d.count + 1)) }
        s = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let of = name.components(separatedBy: "__")
        return .init("tool", String(s.prefix(200)), name: of.count > 2 && of[0] == "mcp" ? of[1] + " · " + of[2...].joined(separator: "__") : name)
    }
}
