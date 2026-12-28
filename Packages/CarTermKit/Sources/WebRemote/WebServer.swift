import CryptoKit
import Foundation
import Network
import os

private let webLog = Logger(subsystem: "dev.carterm.CarTerm", category: "Web")

public struct WebFile: Sendable {
    public var data: Data
    public var type: String
    let tag: String
    public init(data: Data, type: String) {
        self.data = data
        self.type = type
        tag = "\"" + SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined() + "\""
    }
}

/// The page and its connections (technical-design.md §21): listens on this Mac only.
public final class WebServer: @unchecked Sendable {
    /// A phone that is connected.
    public final class Peer: @unchecked Sendable {
        public let device: WebDevice
        fileprivate let connection: Connection
        fileprivate init(device: WebDevice, connection: Connection) { self.device = device; self.connection = connection }
        public func send(_ r: WebReply) { connection.send(WebSocket.text(r.json)) }
        /// From a `WebStream`.
        public func send(_ f: WebFrame) { connection.send(f) }
        public func close() { connection.close() }
        public var queue: DispatchQueue { connection.queue }
    }
    public enum Event: Sendable {
        case connected(Peer)
        case request(Peer, WebRequest)
        case disconnected(Peer)
        case paired(WebDevice)
    }

    public let devices: WebDevices
    private let files: @Sendable (String) -> WebFile?
    private let pictures: @Sendable (String) -> WebFile?
    private let language: @Sendable () -> String
    /// In the order things happen, on the server's queue.
    private let event: @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "dev.carterm.web")
    private var listener: NWListener?
    fileprivate var connections: [ObjectIdentifier: Connection] = [:]
    /// Host names the page is served under, besides this Mac's own address.
    private var names: Set<String> = []
    private var port: UInt16 = 0

    /// A phone that says nothing for so long is gone.
    static let silence = 20.0
    private static let most = 64
    static let picturePath = "/api/picture/"

    public init(devices: WebDevices, language: @escaping @Sendable () -> String, files: @escaping @Sendable (String) -> WebFile?,
                pictures: @escaping @Sendable (String) -> WebFile? = { _ in nil }, event: @escaping @Sendable (Event) -> Void) {
        self.devices = devices
        self.language = language
        self.files = files
        self.pictures = pictures
        self.event = event
    }

    /// Listens on 127.0.0.1; 0: any free port. Returns the port.
    public func start(port: UInt16) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        (parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.noDelay = true
        let l = try NWListener(using: parameters)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        let started: UInt16 = try await withCheckedThrowingContinuation { done in
            nonisolated(unsafe) var told = false
            l.stateUpdateHandler = { s in
                guard !told else { return }
                switch s {
                case .ready: told = true; done.resume(returning: l.port?.rawValue ?? 0)
                // Another program has the port.
                case .failed(let e), .waiting(let e): told = true; l.cancel(); done.resume(throwing: e)
                case .cancelled: told = true; done.resume(throwing: CancellationError())
                default: break
                }
            }
            l.start(queue: queue)
        }
        queue.sync { listener = l; self.port = started }
        return started
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            for c in connections.values { c.close() }
        }
    }

    public func serve(under names: Set<String>) { queue.async { self.names = Set(names.map { $0.lowercased() }) } }

    /// Its connections end at once.
    public func remove(device: UUID) {
        devices.remove(device)
        queue.async { for c in self.connections.values where c.peer?.device.id == device { c.close() } }
    }

    private func accept(_ c: NWConnection) {
        guard connections.count < Self.most else { c.cancel(); return }
        let k = Connection(c, server: self, queue: queue)
        connections[ObjectIdentifier(k)] = k
        k.start()
    }
    fileprivate func ended(_ c: Connection) {
        guard connections.removeValue(forKey: ObjectIdentifier(c)) != nil, let p = c.peer else { return }
        devices.seen(p.device.id)
        event(.disconnected(p))
    }

    // MARK: Requests

    /// Whether this Mac's page was asked for, under one of its names: another site's name that
    /// points here gets nothing (DNS rebinding). And how the browser got here.
    private func origin(_ r: HTTPRequest) -> (host: String, isLocal: Bool)? {
        guard let host = r.headers["host"]?.lowercased() else { return nil }
        if ["127.0.0.1:\(port)", "localhost:\(port)"].contains(host) { return (host, true) }
        return names.contains(host) ? (host, false) : nil
    }

    fileprivate func respond(to r: HTTPRequest, _ c: Connection) -> HTTPResponse? {
        guard let from = origin(r) else { return HTTPResponse(status: 403) }
        /// What changes or tells something is only for the page itself.
        let own = r.headers["origin"]?.lowercased() == (from.isLocal ? "http://" : "https://") + from.host
        switch (r.method, r.path) {
        case ("GET", "/ws"):
            guard own, let d = devices.device(with: r.cookie("carterm")) else { return HTTPResponse(status: own ? 401 : 403) }
            guard r.headers["upgrade"]?.lowercased() == "websocket", r.headers["sec-websocket-version"] == "13",
                  let key = r.headers["sec-websocket-key"], Data(base64Encoded: key)?.count == 16 else { return HTTPResponse(status: 400) }
            let packer = Packer.agrees(to: r.headers["sec-websocket-extensions"]) ? Packer() : nil
            c.upgrade(with: HTTPResponse(status: 101, headers: [("Upgrade", "websocket"), ("Connection", "Upgrade"), ("Sec-WebSocket-Accept", WebSocket.accept(key))]
                + (packer == nil ? [] : [("Sec-WebSocket-Extensions", Packer.answer)])), device: d, packer: packer)
            devices.seen(d.id)
            webLog.info("\(d.name, privacy: .public) connected, \(packer == nil ? "not compressed" : "compressed", privacy: .public)")
            event(.connected(c.peer!))
            return nil
        case ("GET", "/api/session"):
            return .json(200, ["paired": devices.device(with: r.cookie("carterm")) != nil, "lang": language()])
        case ("POST", "/api/pair"):
            guard own, let o = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any], let code = o["code"] as? String else { return HTTPResponse(status: 403) }
            switch devices.pair(code, name: o["name"] as? String ?? "") {
            case .failure(let why): return .json(403, ["error": why.rawValue])
            case .success(let (secret, d)):
                webLog.notice("paired \(d.name, privacy: .public)")
                event(.paired(d))
                // Longer than browsers keep any cookie; each visit renews nothing, 400 days is their limit.
                let cookie = "carterm=\(secret); Path=/; Max-Age=34560000; HttpOnly; SameSite=Strict" + (from.isLocal ? "" : "; Secure")
                return .json(200, ["paired": true], [("Set-Cookie", cookie)])
            }
        case ("GET", let path) where path.hasPrefix(Self.picturePath):
            // What a terminal shows: for paired devices only. The name tells the content.
            guard devices.device(with: r.cookie("carterm")) != nil else { return HTTPResponse(status: 401) }
            guard let f = pictures(String(path.dropFirst(Self.picturePath.count))) else { return HTTPResponse(status: 404, headers: [("Cache-Control", "no-store")]) }
            return HTTPResponse(status: 200, headers: [("Content-Type", f.type), ("Cache-Control", "private, max-age=86400, immutable")], body: f.data)
        case ("GET", let path), ("HEAD", let path):
            guard let f = files(path) else { return HTTPResponse(status: 404) }
            // The page asks each time whether it is still the one; fonts stay.
            let headers = [("Content-Type", f.type), ("ETag", f.tag), ("Cache-Control", f.type.hasPrefix("font/") ? "public, max-age=604800" : "no-cache")]
            if r.headers["if-none-match"] == f.tag { return HTTPResponse(status: 304, headers: headers) }
            return HTTPResponse(status: 200, headers: headers, body: f.data)
        default: return HTTPResponse(status: 405)
        }
    }
    fileprivate func asked(_ p: Peer, _ r: WebRequest) { event(.request(p, r)) }
}

/// One TCP connection; everything on the server's queue, but for `send`.
private final class Connection: @unchecked Sendable {
    let queue: DispatchQueue
    private let c: NWConnection
    private weak var server: WebServer?
    private var http = HTTPParser()
    private var socket = WebSocket.Parser()
    private(set) var peer: WebServer.Peer?
    private var heard = Date()

    init(_ c: NWConnection, server: WebServer, queue: DispatchQueue) { self.c = c; self.server = server; self.queue = queue }

    func start() {
        c.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .failed, .cancelled: self.server?.ended(self)
            default: break
            }
        }
        c.start(queue: queue)
        receive()
        watch()
    }

    private func send(_ d: Data) { c.send(content: d, completion: .contentProcessed { _ in }) }
    func close() { c.cancel() }

    /// Messages come from several threads: they go out in the order they are packed in.
    private let sending = NSLock()
    private var packer: Packer?
    func send(_ f: WebFrame) { sending.withLock { send(WebSocket.data(f, packer)) } }

    func upgrade(with r: HTTPResponse, device: WebDevice, packer: Packer?) {
        self.packer = packer
        socket.unpacks = packer != nil
        peer = WebServer.Peer(device: device, connection: self)
        send(r.data())
        socket.append(http.rest())
    }

    /// A phone that has gone without a word; a half-sent request.
    private func watch() {
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.c.state != .cancelled else { return }
            if Date().timeIntervalSince(self.heard) > (self.peer != nil ? WebServer.silence : self.http.buffer.isEmpty ? 120 : 10) { self.close() } else { self.watch() }
        }
    }

    private func receive() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, isOver, error in
            guard let self else { return }
            if let d, !d.isEmpty {
                self.heard = Date()
                guard self.took(d) else { return }
            }
            if isOver || error != nil { self.close() } else { self.receive() }
        }
    }

    /// false: that was the end of it.
    private func took(_ d: Data) -> Bool {
        do {
            if peer == nil {
                http.append(d)
                while peer == nil, let r = try http.next() {
                    guard let a = server?.respond(to: r, self) else { continue }
                    let last = r.closes || a.status >= 400 && a.status != 404
                    let out = a.data(head: r.method == "HEAD")
                    c.send(content: out, completion: .contentProcessed { [weak self] _ in if last { self?.close() } })
                    if last { return false }
                }
            } else {
                socket.append(d)
            }
            guard let peer else { return true }
            while let m = try socket.next() {
                switch m {
                case .text(let s): if let r = WebRequest(s) { server?.asked(peer, r) }
                case .ping(let p): send(WebFrame(opcode: 10, payload: p))
                case .close: send(WebFrame(opcode: 8, payload: Data())); close(); return false
                case .binary, .pong: break
                }
            }
            return true
        } catch {
            if peer == nil { send(HTTPResponse(status: (error as? HTTPParser.Failure) == .tooLarge ? 413 : 400).data()) }
            close()
            return false
        }
    }
}
