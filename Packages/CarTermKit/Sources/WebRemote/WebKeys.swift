import CryptoKit
import Foundation

/// A server that devices reach without this Mac (technical-design.md §23.7).
public struct WebMachine: Encodable, Equatable, Sendable {
    public var name: String
    public var url: String
    public var shape: String
    public var color: String
    /// What lets this device in.
    public var key: String
}

/// This Mac towards servers that answer devices themselves: every device has another key for
/// every server, and a server knows only what the keys hash to.
public struct WebKeys: Sendable {
    private let secret: SymmetricKey
    /// What servers know this Mac by.
    public let mac: String

    public init(_ secret: Data) {
        self.secret = SymmetricKey(data: secret)
        mac = Self.hex(HMAC<SHA256>.authenticationCode(for: Data("mac".utf8), using: self.secret).prefix(8))
    }
    public static func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    private static func hex(_ b: some Sequence<UInt8>) -> String { b.map { String(format: "%02x", $0) }.joined() }
    func key(_ server: String, _ device: UUID) -> String {
        Self.hex(HMAC<SHA256>.authenticationCode(for: Data("\(server)\n\(device.uuidString)".utf8), using: secret))
    }

    public func machine(_ h: WebHost, _ url: URL, for device: UUID) -> WebMachine {
        .init(name: h.name, url: url.absoluteString, shape: h.shape, color: h.color, key: key(h.name, device))
    }
    /// The same for all of them, for while carTerm is closed.
    public func machine(_ h: WebHost, _ url: URL, for devices: [WebDevice]) -> WebAway.Machine {
        .init(name: h.name, url: url.absoluteString, shape: h.shape, color: h.color, keys: Dictionary(uniqueKeysWithValues: devices.map { ($0.id.uuidString, key(h.name, $0.id)) }))
    }

    /// What a server goes by: `carterm-service page on` reads it.
    public func told(_ h: WebHost, lang: String, devices: [WebDevice], kit: WebAway) -> Data {
        struct Told: Encodable { var mac: String, lang: String, devices: [WebDevice], kit: WebAway }
        var kit = kit
        kit.mac = h.name
        kit.words["here"] = h.name
        (kit.tabs, kit.hosts, kit.env, kit.machines) = ([], [], [:], nil)
        // The server's own shell: it knows that itself.
        kit.shell = .init(argv: [], env: [:], cwd: "/", status: nil)
        kit.server = ["shape": h.shape, "color": h.color]
        let its = devices.map { d in
            var d = d
            d.hash = Data(SHA256.hash(data: Data(key(h.name, d.id).utf8)))
            return d
        }
        return (try? JSONEncoder().encode(Told(mac: mac, lang: lang, devices: its, kit: kit))) ?? Data()
    }
}

/// How devices get to a server, as its `page on` says.
public struct WebWay: Equatable, Sendable {
    public var address: WebAddress
    /// It starts by itself with the computer.
    public var atBoot: Bool

    public init?(_ said: Data) {
        struct Said: Decodable { var state: String, url: String?, why: String?, boot: Bool? }
        guard let s = try? JSONDecoder().decode(Said.self, from: said) else { return nil }
        address = WebAddress(s.state, url: s.url, why: s.why)
        atBoot = s.boot ?? false
    }
    /// Only administrators may let `tailscale` serve there, until that is said once.
    public var wantsOperator: Bool { if case .failed(let why) = address { why.contains("operator") } else { false } }
}
