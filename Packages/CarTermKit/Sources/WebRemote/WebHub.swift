import Foundation

/// The page when another machine has the service (technical-design.md §23.11): that one gives it
/// out and knows the devices.
/// `carterm-service page on` reads it: where this Mac's own page is, once devices can reach it.
public struct WebMachines: Encodable, Sendable {
    public struct Machine: Encodable, Equatable, Sendable {
        /// `id`: another name or address of it takes the place of the one before.
        var id: String, name: String, url: URL, shape: String, color: String
        public init(id: String, name: String, url: URL, shape: String, color: String) { (self.id, self.name, self.url, self.shape, self.color) = (id, name, url, shape, color) }
    }
    var machines: [Machine]
    public init(_ me: Machine?) { machines = me.map { [$0] } ?? [] }
}

/// How devices get to it and which there are, as it says to `page …`.
public struct WebWay: Equatable, Sendable {
    public var address: WebAddress
    /// It starts by itself with the computer; nil: not said this time.
    public var atBoot: Bool?
    /// As this Mac is to know them: by the secret that each has made for it.
    public var devices: [WebDevice]
    /// Those that are connected.
    public var here: Set<UUID>
    /// The digits that are shown can still be used.
    public var isPairing: Bool

    public init?(_ said: Data) {
        struct Said: Decodable { var state: String, url: String?, why: String?, boot: Bool?, devices: [WebDevice]?, here: [UUID]?, code: Bool? }
        guard let s = try? JSONDecoder().decode(Said.self, from: said) else { return nil }
        address = WebAddress(s.state, url: s.url, why: s.why)
        (atBoot, devices, here, isPairing) = (s.boot, s.devices ?? [], Set(s.here ?? []), s.code ?? false)
    }
    /// Only administrators may let `tailscale` serve there, until that is said once.
    public var wantsOperator: Bool { if case .failed(let why) = address { why.contains("operator") } else { false } }
}
