import CryptoKit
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

/// Who may connect: pairing with a code shown on the Mac, and the list of paired devices.
public final class WebDevices: @unchecked Sendable {
    public struct Code: Equatable, Sendable {
        public var digits: String
        public var expires: Date
    }
    public enum Refusal: String, Error {
        /// No code is being shown on the Mac, or it is too old.
        case none
        case wrong
    }
    public static let validFor = 300.0, tries = 5

    private let lock = NSLock()
    private var list: [WebDevice]
    private var code: (Code, left: Int)?
    private let now: @Sendable () -> Date
    /// The list as it is to be kept, after every change; any thread.
    private let save: @Sendable (Data) -> Void

    public init(saved: Data?, now: @escaping @Sendable () -> Date = { Date() }, save: @escaping @Sendable (Data) -> Void) {
        list = saved.flatMap { try? JSONDecoder().decode([WebDevice].self, from: $0) } ?? []
        self.now = now
        self.save = save
    }

    public var all: [WebDevice] { lock.withLock { list } }

    /// A new code; the one before it is void.
    public func showCode() -> Code {
        let c = Code(digits: String(format: "%06d", Int.random(in: 0..<1_000_000)), expires: now().addingTimeInterval(Self.validFor))
        lock.withLock { code = (c, Self.tries) }
        return c
    }
    public func hideCode() { lock.withLock { code = nil } }
    /// nil once it was used, or guessed at too often.
    public var shownCode: Code? { lock.withLock { code.flatMap { $0.0.expires > now() ? $0.0 : nil } } }

    /// The device's secret, for the one time it is said.
    func pair(_ digits: String, name: String) -> Result<(secret: String, device: WebDevice), Refusal> {
        let secret = Self.newSecret(), at = now()
        let result: Result<(secret: String, device: WebDevice), Refusal> = lock.withLock {
            guard let (c, left) = code, c.expires > at else { code = nil; return .failure(.none) }
            guard Self.same(Data(digits.utf8), Data(c.digits.utf8)) else {
                code = left > 1 ? (c, left - 1) : nil
                return .failure(.wrong)
            }
            code = nil
            let shown = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(40).map(Character.init))
            let d = WebDevice(id: UUID(), name: shown.isEmpty ? "?" : shown, hash: Self.hash(secret), paired: at, seen: at)
            list.append(d)
            return .success((secret, d))
        }
        if case .success = result { keep() }
        return result
    }

    func device(with secret: String?) -> WebDevice? {
        guard let secret, !secret.isEmpty else { return nil }
        let h = Self.hash(secret)
        return lock.withLock { list.first { Self.same($0.hash, h) } }
    }

    public func isPaired(_ id: UUID) -> Bool { lock.withLock { list.contains { $0.id == id } } }

    public func seen(_ id: UUID) {
        let at = now()
        lock.withLock { if let i = list.firstIndex(where: { $0.id == id }) { list[i].seen = at } }
        keep()
    }

    public func remove(_ id: UUID) {
        lock.withLock { list.removeAll { $0.id == id } }
        keep()
    }

    private func keep() { if let d = try? JSONEncoder().encode(all) { save(d) } }

    static func newSecret() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
    }
    static func hash(_ secret: String) -> Data { Data(SHA256.hash(data: Data(secret.utf8))) }
    /// Takes as long for any two of the same length.
    static func same(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
