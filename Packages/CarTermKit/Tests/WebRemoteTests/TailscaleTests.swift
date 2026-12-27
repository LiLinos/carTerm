import Foundation
import Testing
@testable import WebRemote

@Suite struct TailscaleTests {
    @Test func status() {
        let d = Data(#"{"Version":"1.106.4","BackendState":"Running","Self":{"DNSName":"mac.tail1234.ts.net.","Online":true},"CertDomains":["mac.tail1234.ts.net"]}"#.utf8)
        #expect(Tailscale.status(d) == .init(isConnected: true, name: "mac.tail1234.ts.net", hasCertificates: true))
        #expect(Tailscale.status(Data(#"{"BackendState":"Stopped","Self":{"DNSName":""},"CertDomains":null}"#.utf8)) == .init(isConnected: false, name: nil, hasCertificates: false))
        #expect(Tailscale.status(Data("failed to connect to local Tailscale service".utf8)) == nil)
    }

    @Test func whatIsServedStays() {
        #expect(Tailscale.freePort(Data("{}".utf8)) == 443)
        #expect(Tailscale.freePort(Data(#"{"TCP":{"443":{"HTTPS":true}},"Web":{}}"#.utf8)) == 8443)
        #expect(Tailscale.freePort(Data(#"{"TCP":{"443":{}},"Foreground":{"a1":{"TCP":{"8443":{}}}}}"#.utf8)) == 10443)
        #expect(Tailscale.freePort(Data(#"{"TCP":{"443":{},"8443":{},"10443":{}}}"#.utf8)) == nil)
    }

    @Test func whatServeSays() {
        #expect(Tailscale.outcome("Available within your tailnet:\n\nhttps://mac.tail1234.ts.net/\n|-- proxy http://127.0.0.1:50123\n\nPress Ctrl+C to exit.\n") == .ready)
        #expect(Tailscale.outcome("\nServe is not enabled on your tailnet.\nTo enable, visit:\n\n         https://login.tailscale.com/f/serve?node=abc\n") == .toAllow(URL(string: "https://login.tailscale.com/f/serve?node=abc")!))
        #expect(Tailscale.outcome("error: something else") == nil)
    }

    /// It ends when standard input closes, and says with what `tailscale` ended when that ends first.
    @Test func serveEndsWithUs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-ts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("tailscale").path
        try "#!/bin/sh\necho \"$@\" > \(dir.path)/args; [ \"$3\" = 1 ] && exit 7\necho $$ > \(dir.path)/pid; exec sleep 60\n".write(toFile: cli, atomically: true, encoding: .utf8)
        chmod(cli, 0o755)
        func start(_ port: String) throws -> (Process, Pipe) {
            let p = Process(), input = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", Tailscale.serve, cli, "8443", port]
            p.standardInput = input
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            return (p, input)
        }
        let (failed, input) = try start("1")
        failed.waitUntilExit()
        #expect(failed.terminationStatus == 7)
        _ = input
        let (p, held) = try start("50123")
        var pid: pid_t = 0
        for _ in 0..<400 where pid == 0 { usleep(5000); pid = (try? String(contentsOfFile: dir.path + "/pid", encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0 }
        #expect(pid > 0 && kill(pid, 0) == 0)
        #expect(try String(contentsOfFile: dir.path + "/args", encoding: .utf8) == "serve --https=8443 50123\n")
        try held.fileHandleForWriting.close()
        p.waitUntilExit()
        #expect(kill(pid, 0) != 0)
    }
}
