import Foundation
import SFTPKit
import SSHControl
import Testing
@testable import SessionCore

@Suite(.serialized) struct IntegrationInstallerTests {
    let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func installer(_ c: SFTPClient, shell: String = "/bin/bash") -> IntegrationInstaller {
        IntegrationInstaller(sftp: c, home: home.path, run: { cmd in
            if cmd == IntegrationInstaller.inspectCommand {
                return SSHRunResult(status: 0, stdout: "SHELL=\(shell)\ntmux 3.3a\nTMUX_RUNNING=1\nLOCALES=C C.utf8 en_AU.utf8 \n")
            }
            return SSHRunResult(status: 0)
        }, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    func read(_ rel: String) -> String? { try? String(contentsOf: home.appendingPathComponent(rel), encoding: .utf8) }

    @Test func installInspectUninstall() async throws {
        try "export A=1\n".write(to: home.appendingPathComponent(".bashrc"), atomically: true, encoding: .utf8)
        try "set -g mouse on\n".write(to: home.appendingPathComponent(".tmux.conf"), atomically: true, encoding: .utf8)
        let c = try await SFTPClient.connect(ProcessTransport.localServer())
        defer { c.close() }
        let inst = installer(c)

        var s = try await inst.inspect()
        #expect(s.shell == .bash && s.tmuxVersion == "tmux 3.3a" && s.tmuxRunning)
        #expect(!s.rcInstalled && !s.tmuxInstalled && !s.upToDate && !s.tmuxHasAppSync)
        #expect(s.locales.contains("en_AU.utf8"))

        let log = try await inst.install(shell: .bash, tmux: .init(), reloadTmux: true)
        #expect(log.contains { $0.hasPrefix("备份 ~/.bashrc") })
        #expect(read(".bashrc")!.hasPrefix("export A=1\n\n# >>> carTerm >>>"))
        #expect(read(".tmux.conf")!.contains("set -g set-titles on"))
        #expect(read(".config/carterm/shell-integration.bash")!.contains("__carterm_osc7"))
        #expect(read(".config/carterm/backup/.bashrc.\(stamp())") == "export A=1\n")

        s = try await inst.inspect()
        #expect(s.rcInstalled && s.tmuxInstalled && s.upToDate)

        // Installing again changes nothing in the rc files.
        let again = try await inst.install(shell: .bash, tmux: .init(), reloadTmux: false)
        #expect(again.contains("~/.bashrc 无需修改") && again.contains("~/.tmux.conf 无需修改"))

        _ = try await inst.uninstall(reloadTmux: false)
        #expect(read(".bashrc") == "export A=1\n")
        #expect(read(".tmux.conf") == "set -g mouse on\n")
        #expect(read(".config/carterm/shell-integration.bash") == nil)
    }

    @Test func createsMissingRcAndUnknownShellIsReported() async throws {
        let c = try await SFTPClient.connect(ProcessTransport.localServer())
        defer { c.close() }
        _ = try await installer(c, shell: "/bin/zsh").install(shell: .zsh, tmux: nil, reloadTmux: false)
        #expect(read(".zshrc")!.contains("shell-integration.zsh"))
        #expect(read(".tmux.conf") == nil)
        let fish = try await installer(c, shell: "/usr/bin/fish").inspect()
        #expect(fish.shell == nil)
    }

    func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date(timeIntervalSince1970: 1_800_000_000))
    }
}
