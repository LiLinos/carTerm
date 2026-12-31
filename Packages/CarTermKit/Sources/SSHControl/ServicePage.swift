import Foundation

/// A machine without ssh, by the address of the page that carTerm's service there gives out
/// (technical-design.md §23.13). The program that this carTerm brings along speaks with it:
/// `carterm-service at <address> …` (`at.rs`).
public struct ServicePage: Hashable, Sendable {
    /// `https://desk-pc.tail1234.ts.net`: nothing behind it.
    public let address: String

    /// That program; nil: built without it. Set once, when the app starts.
    nonisolated(unsafe) public static var program: String?

    /// As it is typed or pasted: `https://` may be missing, and a path or digits may follow.
    public init?(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: t.contains("://") ? t : "https://" + t), let scheme = c.scheme?.lowercased(),
              let host = c.host?.lowercased(), !host.isEmpty, c.user == nil,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-[]:".contains($0)) }),
              // Without TLS only this Mac's own, a forwarded one perhaps.
              scheme == "https" || scheme == "http" && c.port != nil && ["127.0.0.1", "localhost", "[::1]"].contains(host) else { return nil }
        address = "\(scheme)://\(host)" + (c.port.map { scheme == "https" && $0 == 443 ? "" : ":\($0)" } ?? "")
    }

    /// `desk-pc.tail1234.ts.net`, as lists show it.
    public var short: String { address.replacingOccurrences(of: "https://", with: "") }
    /// `desk-pc`.
    public var name: String { String(short.replacingOccurrences(of: "http://", with: "").prefix { $0 != "." && $0 != ":" }) }

    /// What this Mac's program is to do about that machine.
    public func at(_ words: [String]) -> Invocation { Invocation(Self.program ?? "/usr/bin/false", ["at", address] + words) }

    /// How it ends when this Mac is not paired there; 255, as with ssh: no connection.
    public static let unpairedStatus: Int32 = 254
}

/// A program that goes on until its input ends, and says one thing a line. Not kept, it ends.
@MainActor
public final class StandingProgram {
    /// Each line; nil: it has ended, with what it complained of.
    public var heard: (_ line: String?, _ complaint: String) -> Void = { _, _ in }
    private let process = Process(), input = Pipe()

    public init(_ i: Invocation) {
        let out = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: i.executable)
        process.arguments = i.arguments
        (process.standardInput, process.standardOutput, process.standardError) = (input, out, errors)
        // It may be gone when it is asked something.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let tell: @Sendable (String?, String) -> Void = { [weak self] line, complaint in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(line, complaint) } }
        }
        do { try process.run() } catch { tell(nil, "\(error)"); return }
        Thread.detachNewThread {
            var rest = Data()
            while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                rest += d
                while let end = rest.firstIndex(of: 10) {
                    tell(String(decoding: rest[..<end], as: UTF8.self), "")
                    rest = Data(rest[(end + 1)...])
                }
            }
            tell(nil, String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// A line on its input.
    public func ask() { try? input.fileHandleForWriting.write(contentsOf: Data([10])) }
    public func end() { try? input.fileHandleForWriting.close() }
    /// … and waits for that, a second at most.
    public func over() async {
        end()
        for _ in 0..<100 where process.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
