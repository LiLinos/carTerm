import AppKit
import SessionCore
import WebRemote

/// The way from the user's phone to the page on this Mac (technical-design.md §21.5):
/// `tailscale serve` in the foreground, which leaves nothing behind in Tailscale's settings.
@MainActor
final class TailscaleServe {
    enum State: Equatable {
        case off, looking
        case ready(URL)
        /// Not installed; not connected; HTTPS off for the tailnet; `serve` has to be allowed.
        case missing, notConnected, noCertificates, toAllow(URL)
        case failed(String)
    }
    private(set) var state = State.off { didSet { if state != oldValue { onChange?(state) } } }
    var onChange: ((State) -> Void)?

    private var process: Process?
    private var output = ""
    private var port: UInt16 = 0
    private var attempt = 0
    private var lastProblem: State?

    func start(port: UInt16) {
        stop()
        self.port = port
        state = .looking
        attempt += 1
        look(attempt)
    }

    func stop() {
        attempt += 1
        end()
        lastProblem = nil
        state = .off
    }

    /// The command ends with its input (`Tailscale.serve`).
    private func end() {
        process?.terminationHandler = nil
        try? (process?.standardInput as? Pipe)?.fileHandleForWriting.close()
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
    }

    private static var program: String? {
        #if DEBUG
        // A stand-in: tests leave the author's Tailscale alone.
        if let p = UserDefaults.standard.string(forKey: "selfTestTailscale") { return p }
        if UserDefaults.standard.string(forKey: "selfTest") != nil || DemoMode.isOn { return nil }
        #endif
        return Tailscale.places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// The app's own binary is the command as well, when told so.
    private static let environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }

    private func look(_ n: Int) {
        guard let cli = Self.program else { return problem(.missing, n) }
        Task {
            func ask(_ a: [String]) async -> Data { Data(await TimedProcess.run(cli, a, timeout: 10, environment: Self.environment).stdout.utf8) }
            let s = Tailscale.status(await ask(["status", "--json"]))
            guard n == attempt else { return }
            guard let s, s.isConnected, let name = s.name else { return problem(.notConnected, n) }
            guard s.hasCertificates else { return problem(.noCertificates, n) }
            guard let outside = Tailscale.freePort(await ask(["serve", "status", "--json"])) else { return problem(.failed(L("443、8443、10443 都已经被别的服务占用")), n) }
            guard n == attempt else { return }
            serve(cli, URL(string: "https://" + name + (outside == 443 ? "" : ":\(outside)"))!, outside, n)
        }
    }

    private func serve(_ cli: String, _ url: URL, _ outside: Int, _ n: Int) {
        let p = Process(), input = Pipe(), out = Pipe()
        // No program started from a tab may hold it open.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Tailscale.serve, cli, String(outside), String(port)]
        p.environment = Self.environment
        p.standardInput = input
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        output = ""
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.said(String(decoding: d, as: UTF8.self), url, n) } }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(n) } }
        }
        do { try p.run() } catch { return problem(.failed(error.localizedDescription), n) }
        process = p
    }

    private func said(_ s: String, _ url: URL, _ n: Int) {
        guard n == attempt else { return }
        output += s
        switch Tailscale.outcome(output) {
        case .ready?:
            lastProblem = nil
            state = .ready(url)
            appLog.info("web access: served by Tailscale")
        case .toAllow(let page)?: lastProblem = .toAllow(page); state = .toAllow(page)
        case nil: break
        }
    }

    private func ended(_ n: Int) {
        guard n == attempt else { return }
        end()
        if case .toAllow = state { return problem(state, n) }
        let last = output.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init)
        // After it had worked: Tailscale was quit or restarted.
        if case .ready = state { return problem(.notConnected, n) }
        problem(.failed(last ?? L("Tailscale 没有说明原因")), n)
    }

    /// Shown, and tried again: Tailscale may be started after carTerm.
    private func problem(_ s: State, _ n: Int) {
        guard n == attempt else { return }
        if s != lastProblem { appLog.info("web access: \(String(describing: s), privacy: .public)") }
        lastProblem = s
        state = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            MainActor.assumeIsolated { guard let self, n == self.attempt else { return }; self.look(n) }
        }
    }
}
