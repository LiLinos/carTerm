import Foundation
import Security

/// The passwords of connections, in the login keychain (technical-design.md §5.4), put there
/// and read by macOS's own `security`. An item is open without asking only to the program
/// that made it, and to the keychain a self-signed app is another program after every update
/// [measured 2026-12-27]: made by carTerm itself they would ask for the login password each
/// time. The other side of it: any program of this user can ask `security` as well.
public struct PasswordStore: Sendable {
    public static let service = "carTerm SSH"
    /// nil: the user's default keychain. A file of its own: tests.
    public let keychain: String?

    public init(keychain: String? = nil) { self.keychain = keychain }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case unfit
        case refused(String)

        public var description: String {
            switch self {
            case .unfit: L("密码不能为空、不能有换行，最长 1000 个字节。")
            case .refused(let why): L("没能存进钥匙串：\(why)")
            }
        }
    }

    /// The connections that have one. Reads no password.
    public func names() -> Set<String> {
        guard keychain == nil else { return Self.accounts(inDump: security(["dump-keychain"] + place).output) }
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service,
                                      kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let items = found as? [[String: Any]] else { return [] }
        return Set(items.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    public func password(for name: String) -> String? {
        let r = security(["find-generic-password", "-a", name, "-s", Self.service, "-g"] + place)
        return r.status == 0 ? Self.password(in: r.errors) : nil
    }

    public func save(_ password: String, for name: String) throws(Problem) {
        guard !password.isEmpty, password.utf8.count <= 1000, !password.contains(where: \.isNewline),
              !name.isEmpty, !name.contains(where: { $0 == "\"" || $0 == "\\" || $0.isNewline }) else { throw .unfit }
        let hex = password.utf8.map { String(format: "%02x", $0) }.joined()
        // On its stdin: every program can read another's arguments.
        let line = "add-generic-password -U -a \"\(name)\" -s \"\(Self.service)\" -l \"carTerm: \(name)\" -D \"SSH password\" -X \(hex)"
            + place.map { " \"\($0)\"" }.joined() + "\n"
        let r = security(["-i"], input: line)
        guard r.status == 0 else { throw .refused(r.errors.split(whereSeparator: \.isNewline).first.map(String.init) ?? "\(r.status)") }
    }

    public func remove(_ name: String) {
        _ = security(["delete-generic-password", "-a", name, "-s", Self.service] + place)
    }

    public func rename(_ old: String, to new: String) throws(Problem) {
        guard old != new, let p = password(for: old) else { return }
        try save(p, for: new)
        remove(old)
    }

    // MARK: What `security` prints

    /// `password: "abc"`; `password: 0x616263  "abc"` where not all of it is plain text.
    static func password(in text: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("password: ") })?.dropFirst(10) else { return nil }
        if line.hasPrefix("0x") {
            let hex = Array(line.dropFirst(2).prefix(while: \.isHexDigit))
            let bytes = stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) }
            return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
        }
        guard line.count > 2, line.hasPrefix("\""), line.hasSuffix("\"") else { return nil }
        return String(line.dropFirst().dropLast())
    }

    /// The accounts of this service's items; `dump-keychain` lists an item's fields by name.
    static func accounts(inDump text: String) -> Set<String> {
        var out: Set<String> = [], account: String?
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("keychain: ") { account = nil }
            if line.hasPrefix("\"acct\"") { account = value(line) }
            if line.hasPrefix("\"svce\""), value(line) == service, let account { out.insert(account) }
        }
        return out
    }

    private static func value(_ line: String) -> String? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        return password(in: "password: " + line[line.index(after: eq)...])
    }

    // MARK: Running it

    private var place: [String] { keychain.map { [$0] } ?? [] }

    private func security(_ arguments: [String], input: String? = nil) -> (status: Int32, output: String, errors: String) {
        // Given a file that is not there, `security` takes the user's own keychain instead and
        // says nothing [measured 2026-12-27: a test wrote into it].
        if let keychain, !FileManager.default.fileExists(atPath: keychain) { return (-1, "", "no keychain at \(keychain)") }
        let p = Process(), out = Pipe(), err = Pipe(), stdin = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = arguments
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input == nil ? FileHandle.nullDevice : stdin
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        // What it says of one item is far less than a pipe holds.
        let output = out.fileHandleForReading.readDataToEndOfFile(), errors = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: errors, as: UTF8.self))
    }
}
