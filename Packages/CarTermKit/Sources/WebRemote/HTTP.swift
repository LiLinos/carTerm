import Foundation

/// The little of HTTP/1.1 that a page of a few files needs (technical-design.md §21.6).
struct HTTPRequest: Equatable {
    var method: String
    /// Without the query, percent-decoded.
    var path: String
    /// Names in lower case.
    var headers: [String: String]
    var body = Data()

    /// Of `Cookie: a=1; b=2`.
    func cookie(_ name: String) -> String? {
        for pair in (headers["cookie"] ?? "").split(separator: ";") {
            let p = pair.split(separator: "=", maxSplits: 1)
            if p.count == 2, p[0].trimmingCharacters(in: .whitespaces) == name { return String(p[1]) }
        }
        return nil
    }

    var closes: Bool { headers["connection"]?.lowercased().contains("close") == true }
}

struct HTTPParser {
    enum Failure: Error { case malformed, tooLarge }
    static let headLimit = 16 << 10, bodyLimit = 4 << 10
    private(set) var buffer = Data()

    mutating func append(_ d: Data) { buffer.append(d) }

    /// The next whole request; nil: there is more to come.
    mutating func next() throws -> HTTPRequest? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > Self.headLimit { throw Failure.tooLarge }
            return nil
        }
        let head = buffer[buffer.startIndex..<end.lowerBound]
        guard head.count <= Self.headLimit else { throw Failure.tooLarge }
        guard let text = String(data: head, encoding: .utf8) else { throw Failure.malformed }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1", first[1].hasPrefix("/"),
              let path = String(first[1].prefix { $0 != "?" }).removingPercentEncoding else { throw Failure.malformed }
        var headers: [String: String] = [:]
        for l in lines {
            guard let colon = l.firstIndex(of: ":"), colon > l.startIndex, !l.hasPrefix(" "), !l.hasPrefix("\t") else { throw Failure.malformed }
            let name = l[..<colon].lowercased()
            let value = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Two of these would leave open which one counts.
            if headers[name] != nil, ["host", "origin", "content-length", "sec-websocket-key"].contains(name) { throw Failure.malformed }
            headers[name] = headers[name].map { $0 + (name == "cookie" ? "; " : ", ") + value } ?? value
        }
        guard headers["transfer-encoding"] == nil else { throw Failure.malformed }
        var length = 0
        if let l = headers["content-length"] {
            guard !l.isEmpty, l.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let n = Int(l) else { throw Failure.malformed }
            guard n <= Self.bodyLimit else { throw Failure.tooLarge }
            length = n
        }
        guard buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length else { return nil }
        let to = end.upperBound + length
        let r = HTTPRequest(method: String(first[0]), path: path, headers: headers, body: Data(buffer[end.upperBound..<to]))
        buffer = Data(buffer[to...])
        return r
    }

    /// What came after the request that turned this connection into a WebSocket.
    mutating func rest() -> Data { defer { buffer = Data() }; return buffer }
}

struct HTTPResponse {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    private static let reasons = [101: "Switching Protocols", 200: "OK", 304: "Not Modified", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                                  404: "Not Found", 405: "Method Not Allowed", 413: "Content Too Large", 429: "Too Many Requests"]

    /// Nothing but the page's own files, in no other page, and terminal text is never markup.
    static let policy = "default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; img-src 'self'; connect-src 'self'; "
        + "manifest-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

    func data(head: Bool = false) -> Data {
        var s = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Error")\r\n"
        for (k, v) in headers { s += "\(k): \(v)\r\n" }
        if status != 101 {
            s += "Content-Length: \(body.count)\r\nContent-Security-Policy: \(Self.policy)\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n"
            s += "Cross-Origin-Resource-Policy: same-origin\r\n"
        }
        return Data((s + "\r\n").utf8) + (head || status == 304 ? Data() : body)
    }

    static func json(_ status: Int = 200, _ object: [String: Any], _ headers: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "application/json"), ("Cache-Control", "no-store")] + headers,
                     body: (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data())
    }
}
