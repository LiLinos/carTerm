import Foundation

/// A phone or tablet that may look (technical-design.md §21.5).
public struct WebDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// As it calls itself: iPhone, iPad.
    public var name: String
    /// SHA-256 of its secret, which only the device has.
    var hash: Data
    public var paired: Date
    public var seen: Date
}

/// Where the page can be reached (technical-design.md §21.5).
public enum WebAddress: Equatable, Sendable {
    /// Where the apps and Homebrew put the `tailscale` command.
    public static let places = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]

    case off, looking
    case ready(URL)
    /// Tailscale is not installed; not connected; HTTPS is off for the tailnet; `serve` has to
    /// be allowed once on that page; its ports are taken.
    case missing, notConnected, noCertificates, toAllow(URL), taken
    /// In Tailscale's words, if it had any.
    case failed(String)

    init(_ state: String?, url: String?, why: String?) {
        self = switch state {
        case "off": .off
        case "ready": url.flatMap(URL.init).map { .ready($0) } ?? .looking
        case "missing": .missing
        case "notconnected": .notConnected
        case "nocertificates": .noCertificates
        case "toallow": url.flatMap(URL.init).map { .toAllow($0) } ?? .looking
        case "taken": .taken
        case "failed": .failed(why ?? "")
        default: .looking
        }
    }
    /// Something has to be done before devices get there.
    public var isTrouble: Bool { switch self { case .off, .looking, .ready: false; default: true } }
}

/// carTerm behind its page (technical-design.md §23.8): the service has the devices'
/// connections, passes on what they ask, and sends them what they are told as fast as each
/// keeps up. Messages: `Service/src/web.rs`.
public final class WebRelay: @unchecked Sendable {
    /// How the page is to be served.
    public struct Settings: Encodable, Equatable, Sendable {
        private var t = "web"
        /// The folder of its files.
        public var page: String
        public var lang: String
        public var devices: [WebDevice]
        /// The command; nil: there is none.
        public var tailscale: String?
        /// Plugged in, the Mac does not go to sleep by itself.
        public var awake: Bool
        /// The page is on another machine, and devices come here from it (§23.11).
        public var hub: URL?
        public init(page: String, lang: String, devices: [WebDevice], tailscale: String?, awake: Bool, hub: URL? = nil) {
            self.page = page; self.lang = lang; self.devices = devices; self.tailscale = tailscale; self.awake = awake; self.hub = hub
        }
        public var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    }

    /// A page on a device, from when it connects until it has been away for a while.
    public final class Peer: Sendable {
        public let id: UInt32
        public let device: UUID
        private let relay: WebRelay
        init(_ id: UInt32, _ device: UUID, _ relay: WebRelay) { self.id = id; self.device = device; self.relay = relay }
        /// The list of tabs says how things stand: one that still waits is replaced.
        public func send(_ r: WebReply) {
            var latest = false
            if case .tabs = r { latest = true }
            relay.say(kind: 0, peer: id, flag: latest, [r.json])
        }
        /// A tab on its way to it, in place of what `number` showed so far. `picture` is asked to
        /// take one, and to answer with `ready` or `failed`; on the thread of `WebRelay.received`.
        public func stream(_ number: UInt8, picture: @escaping @Sendable (_ id: UInt32, _ generation: UInt32, _ brief: Bool) -> Void) -> WebStream {
            relay.begin(number, self, picture)
        }
        /// It wants to see what a program shows (§22.12): the service answers that. `reach`: how
        /// ssh is told to lead to it, if it is on another machine.
        public func open(_ n: Int, host: String?, to: String, path: String, reach: [String]) {
            relay.say(Word(t: "door", peer: id, n: UInt32(clamping: n), host: host, to: to, path: path, reach: reach))
        }
    }

    public enum Event: Sendable {
        /// The port on this Mac; or why there is no page.
        case ready(UInt16), broken(String)
        case address(WebAddress)
        /// The list as it is to be kept.
        case devices([WebDevice])
        /// The digits were used, or guessed at too often.
        case used
        /// Also when it is back; `isHere`: false: it may come back.
        case peer(Peer, isHere: Bool)
        case request(Peer, WebRequest)
        case gone(Peer)
    }

    let send: @Sendable (_ isBytes: Bool, Data) -> Void
    private let picture: @Sendable (String) -> (type: String, data: Data)?
    /// In the order things happen, on the thread of `received`.
    private let event: @Sendable (Event) -> Void
    private let lock = NSLock()
    private var peers: [UInt32: Peer] = [:]
    private var streams: [UInt32: @Sendable (UInt32, UInt32, Bool) -> Void] = [:]
    private var numbers: UInt32 = 0

    /// `picture`: one that a terminal shows, by its name (§21.10).
    public init(send: @escaping @Sendable (_ isBytes: Bool, Data) -> Void, picture: @escaping @Sendable (String) -> (type: String, data: Data)?, event: @escaping @Sendable (Event) -> Void) {
        self.send = send
        self.picture = picture
        self.event = event
    }

    // MARK: To the service

    struct Word: Encodable {
        var t: String
        var digits: String?, device: UUID?
        var peer: UInt32?, stream: UInt8?, id: UInt32?, generation: UInt32?
        var n: UInt32?
        var host: String?, to: String?, path: String?, reach: [String]?
    }
    func say(_ w: Word) { if let d = try? JSONEncoder().encode(w) { send(false, d) } }

    /// Kind, peer, stream, id, generation, flag, and the rest.
    fileprivate func say(kind: UInt8, peer: UInt32, stream: UInt8 = 0, id: UInt32 = 0, generation: UInt32 = 0, flag: Bool = false, _ parts: [Data]) {
        var d = Data(capacity: 15 + parts.reduce(0) { $0 + $1.count })
        d.append(kind)
        d.append(Self.four(peer))
        d.append(stream)
        d.append(Self.four(id))
        d.append(Self.four(generation))
        d.append(flag ? 1 : 0)
        parts.forEach { d.append($0) }
        send(true, d)
    }
    fileprivate static func four(_ n: UInt32) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }

    public func set(_ s: Settings) { send(false, s.data) }
    /// The digits that are shown; nil: no longer.
    public func show(_ digits: String?) { say(Word(t: "code", digits: digits)) }
    /// Its connections end at once.
    public func remove(_ device: UUID) { say(Word(t: "remove", device: device)) }

    fileprivate func begin(_ number: UInt8, _ p: Peer, _ picture: @escaping @Sendable (UInt32, UInt32, Bool) -> Void) -> WebStream {
        let id = lock.withLock {
            numbers += 1
            streams[numbers] = picture
            return numbers
        }
        say(Word(t: "begin", peer: p.id, stream: number, id: id))
        return WebStream(number: number, id: id, peer: p.id, relay: self)
    }
    fileprivate func end(_ s: WebStream) {
        guard lock.withLock({ streams.removeValue(forKey: s.id) }) != nil else { return }
        say(Word(t: "end", peer: s.peer, stream: s.number, id: s.id))
    }

    // MARK: From the service

    private struct Heard: Decodable {
        var t: String
        var port: UInt16?, why: String?
        var state: String?, url: String?
        var devices: [WebDevice]?
        var peer: UInt32?, device: UUID?, here: Bool?, text: String?
        var id: UInt32?, generation: UInt32?, brief: Bool?
        var n: UInt32?, name: String?
    }

    /// Each message, one after the other.
    public func received(_ d: Data) {
        guard let h = try? JSONDecoder().decode(Heard.self, from: d) else { return }
        let peer = h.peer.flatMap { n in lock.withLock { peers[n] } }
        switch h.t {
        case "ready": event(.ready(h.port ?? 0))
        case "broken", "failed": event(.broken(h.why ?? ""))
        case "tailscale": event(.address(WebAddress(h.state, url: h.url, why: h.why)))
        case "devices": event(.devices(h.devices ?? []))
        case "used": event(.used)
        case "peer":
            guard let n = h.peer, let device = h.device else { return }
            let p = peer ?? Peer(n, device, self)
            lock.withLock { peers[n] = p }
            event(.peer(p, isHere: h.here ?? true))
        case "gone":
            guard let peer else { return }
            lock.withLock { _ = peers.removeValue(forKey: peer.id) }
            event(.gone(peer))
        case "said": if let peer, let r = h.text.flatMap(WebRequest.init) { event(.request(peer, r)) }
        case "picture": if let id = h.id, let g = h.generation, let take = lock.withLock({ streams[id] }) { take(id, g, h.brief ?? false) }
        case "fetch":
            guard let n = h.n else { return }
            // Read from a file, perhaps.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                guard let p = h.name.flatMap(picture) else { return say(Word(t: "nothing", n: n)) }
                let type = Data(p.type.utf8)
                say(kind: 3, peer: n, [Self.four(UInt32(type.count)), type, p.data])
            }
        default: break
        }
    }
}

/// One tab on its way to one device. Output comes in on the terminal's own thread and never
/// waits for the device.
public final class WebStream: Sendable {
    public let number: UInt8
    /// Of all streams, this one.
    public let id: UInt32
    fileprivate let peer: UInt32
    private let relay: WebRelay
    fileprivate init(number: UInt8, id: UInt32, peer: UInt32, relay: WebRelay) { self.number = number; self.id = id; self.peer = peer; self.relay = relay }

    public func stop() { relay.end(self) }
    public func output(_ d: Data, _ generation: UInt32) { relay.say(kind: 1, peer: peer, stream: number, id: id, generation: generation, [d]) }
    /// `first` goes out right before the picture.
    public func ready(_ generation: UInt32, _ d: Data, brief: Bool, first: Data) {
        relay.say(kind: 2, peer: peer, stream: number, id: id, generation: generation, flag: brief, [WebRelay.four(UInt32(first.count)), first, d])
    }
    private func say(_ t: String, _ generation: UInt32? = nil) { relay.say(.init(t: t, peer: peer, stream: number, id: id, generation: generation)) }
    public func resized() { say("resized") }
    public func mainScreenMissing() { say("missing") }
    public func failed(_ generation: UInt32) { say("failed", generation) }
}
