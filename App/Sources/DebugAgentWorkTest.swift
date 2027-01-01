#if DEBUG
import AppKit
import Quartz
import SessionCore
import SSHControl

/// `-selfTest agentWork -selfTestAgentSSHFile <config with agents-server and agents-red> -selfTestAgentDir <dir>
/// -selfTestProductionHost agents-red -selfTestAgentApproval deny` (technical-design.md §14.9): the
/// programs' own ssh over carTerm's connection, the line about a machine, jobs that outlive the
/// connection, pictures shown. `-selfTestKeeper YES -selfTestMCPClient <script> -selfTestPhase leave`,
/// then `back`: a program in a tab waits for a job while carTerm quits and comes back.
/// `-selfTestPhase host -selfTestHost <alias> -selfTestJob <name>`: one job of 20 s on a real server,
/// its connection killed on the way; leaves the job's folder there and nothing else.
extension DebugDesignTests {
    static func agentWork(_ c: MainWindowController) async {
        let w = place(c, NSSize(width: 1100, height: 640)), center = c.centerForTests
        guard let dir = UserDefaults.standard.string(forKey: "selfTestAgentDir") else { log("needs -selfTestAgentDir"); return }
        if let phase = UserDefaults.standard.string(forKey: "selfTestPhase"), phase != "host" { await agentWorkAcrossARestart(c, center, dir, phase); return }
        AgentPreview.staysBackForTests = true
        var prefs = AppContext.shared.settings.preferences
        prefs.agentEnabled = true
        AppContext.shared.updatePreferences(prefs)
        await AgentService.shared.readyForTests()
        guard let a = Program("claude-code"), let b = Program("claude-code") else { log("no agent socket of this app"); return }
        defer { a.end(); b.end(); unlink(AgentWire.sshConfigPath) }
        if UserDefaults.standard.string(forKey: "selfTestPhase") == "host" { await agentWorkOnAServer(center, a, b); return }
        let host: JSONValue = "agents-server", t = AppContext.shared.target(for: "agents-server")!
        func flat(_ s: String) -> String { s.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: NSHomeDirectory(), with: "~") }
        func run(_ cmd: String, by p: Program? = nil, _ more: [String: JSONValue] = [:]) async -> String {
            flat(await (p ?? a).call("run_command", ["host": host, "command": .string(cmd)].merging(more) { $1 }))
        }
        func here(_ cmd: String) async -> String {
            let r = await TimedProcess.run("/bin/sh", ["-c", cmd], timeout: 20)
            return flat(r.stdout + r.stderr) + (r.status == 0 ? "" : " [exit \(r.status)]")
        }
        center.openTab(t)
        await pause(2)

        // 3. The machine, once for each program.
        log("3 first: \(await run("echo one"))")
        log("3 second: \(await run("echo two"))")
        log("3 another program: \((await run("echo three", by: b)).contains("Your first command on agents-server"))")

        // 2. A directory that is not there.
        log("2 missing directory: \(await run("touch \(dir)/never; touch \(dir)/never2", ["cwd": .string(dir + "/gone")])) → made \(await here("ls \(dir) | grep -c never"))")

        // 1. The programs' own ssh.
        let conf = AgentWire.sshConfigPath
        log("1 list_hosts: \(flat(await a.call("list_hosts", [:])))")
        log("1 file: \(await here("stat -f %Sp \(conf)")) \(await here("sed -n '/^Host/,$p' \(conf)"))")
        let port = "echo $SSH_CONNECTION"
        let mine = (await run(port)).components(separatedBy: "⏎")[2]
        log("1 the same connection: \(await here("ssh -F \(conf) agents-server '\(port)'") == mine); red has its own: \(await here("ssh -F \(conf) agents-red '\(port)'") != mine)")
        let began = Date()
        log("1 copies: \(await here("cd \(dir) && echo sent > up.txt && scp -q -F \(conf) up.txt agents-server:\(dir)/scp.txt && rsync -e 'ssh -F \(conf)' agents-server:\(dir)/scp.txt back.txt && cat back.txt")) in \(String(format: "%.2f", Date().timeIntervalSince(began))) s")

        // 4. A job: the connection goes under it, and it is waited for over the next one.
        let work = "for i in 1 2 3 4 5 6 7 8 9; do echo step $i; sleep 1; done; echo x >> \(dir)/count"
        async let one = a.call("run_command", ["host": host, "command": .string(work), "job": "train-1", "timeout_seconds": 600])
        await pause(2.5)
        log("4 the strip: \(center.statusForTests.backgroundTextForTests)")
        await AppContext.shared.registry.connection(for: t).closeMaster()
        let finished = await one
        log("4 after a drop: \(flat(finished)); ran \(await here("wc -l < \(dir)/count")) time")
        log("4 again: \(flat(await b.call("run_command", ["host": host, "command": .string(work), "job": "train-1"])).prefix(170))")
        log("4 another command: \(flat(await a.call("run_command", ["host": host, "command": "echo other", "job": "train-1"])))")
        log("4 a bad name: \(flat(await a.call("run_command", ["host": host, "command": "echo other", "job": "a/b"])))")

        // Left to go on, then stopped by the user.
        let marker = "sleep 47.\(getpid())"
        func running() async -> String { await here("pgrep -f '\(marker)' | wc -l | tr -d ' '") }
        log("4 left: \(flat(await a.call("run_command", ["host": host, "command": .string("echo epoch 1/40 loss 0.8123; \(marker); echo never"), "cwd": .string(dir), "job": "fine-tune.qwen3-8b_lora", "timeout_seconds": 1])))")
        let list = NSWindow(contentViewController: BackgroundCommandsPopover())
        list.appearance = w.effectiveAppearance
        list.setFrameOrigin(NSPoint(x: w.frame.minX + 60, y: w.frame.minY + 60))
        list.orderBack(nil)
        await pause(0.4)
        await picture(list, "work-list")
        func views<V: NSView>(_ type: V.Type, in v: NSView?) -> [V] { guard let v else { return [] }; return ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { views(type, in: $0) } }
        func row() -> String { views(NSTableView.self, in: list.contentView).first.map { t in (0..<t.numberOfColumns).map { BackgroundCommandsPopover.textForTests(t.view(atColumn: $0, row: 0, makeIfNecessary: true)) }.joined(separator: " | ") } ?? "?" }
        log("4 list: \(row()); on the server \(await running() != "0")")
        async let waiting = a.call("run_command", ["host": host, "job": "fine-tune.qwen3-8b_lora", "timeout_seconds": 600])
        await pause(1.5)
        log("4 waited for again: \(row()); rows \(BackgroundCommands.shared.entries.filter { $0.text.contains("epoch 1/40") }.count)")
        views(NSButton.self, in: list.contentView).first { $0.toolTip == L("停止这条命令") && !$0.isHidden }?.performClick(nil)
        log("4 the program is told: \(flat(await waiting))")
        await pause(0.3)
        log("4 list: \(row()); on the server \(await running())")
        // Left, then stopped with nobody waiting.
        let idle = await a.call("run_command", ["host": host, "command": .string("\(marker)1"), "job": "idle", "timeout_seconds": 1])
        log("4 alone: \(flat(idle).prefix(60)); \(BackgroundCommands.shared.entries.last?.text ?? "-")")
        await pause(0.4)
        views(NSButton.self, in: list.contentView).first { $0.toolTip == L("停止这条命令") && !$0.isHidden }?.performClick(nil)
        await pause(0.3)
        for _ in 0..<60 where !row().contains(L("已停止 · \("")").prefix(3)) { await pause(0.1) }
        log("4 stopped alone: \(row()); on the server \(await running())")
        list.close()
        log("4 rows left: \(BackgroundCommands.shared.entries.suffix(8).map { String($0.text.prefix(24)) })")
        log("4 red: \(flat(await a.call("run_command", ["host": "agents-red", "command": "echo x", "job": "red-1"])))")

        // 5. Pictures.
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: png)
        NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: NSRect(x: 0, y: 0, width: 640, height: 400), angle: 60)
        NSGraphicsContext.restoreGraphicsState()
        for n in ["loss curve.png", "attention.png"] { try? png.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + n)) }
        let tabs = center.sessions.count
        log("5 \(flat(await a.call("open_file", ["host": host, "path": .string(dir + "/loss curve.png")])).replacingOccurrences(of: dir, with: "…"))")
        log("5 \(flat(await a.call("open_file", ["host": "local", "path": .string(dir + "/attention.png")])).replacingOccurrences(of: dir, with: "…"))")
        _ = await a.call("open_file", ["host": host, "path": .string(dir + "/loss curve.png")])
        await pause(3)
        if let panel = QLPreviewPanel.shared() {
            log("5 shown \(AgentPreview.shared.namesForTests), at \(panel.currentPreviewItemIndex), has the keyboard \(panel.isKeyWindow), new tabs \(center.sessions.count - tabs)")
            // By the window server: what Quick Look draws comes from another process.
            if let d = UserDefaults.standard.string(forKey: "selfTestControlDir") {
                try? "look window:\(panel.windowNumber)".write(toFile: d + "/tmux-scene", atomically: true, encoding: .utf8)
                for _ in 0..<40 where !FileManager.default.fileExists(atPath: d + "/tmux-ack-look") { await pause(0.1) }
            }
            panel.orderOut(nil)
        }
        log("5 missing: \(flat(await a.call("open_file", ["host": host, "path": .string(dir + "/gone.pdf")])).replacingOccurrences(of: dir, with: "…"))")
        log("5 text: \(flat(await a.call("open_file", ["host": host, "path": .string(dir + "/up.txt")])).replacingOccurrences(of: dir, with: "…")), new tabs \(center.sessions.count - tabs)")

        prefs.agentConfirm = "all"
        AppContext.shared.updatePreferences(prefs)
        log("1 when all need a word: lent \(await here("grep -c 'ControlPath /' \(conf)"))")
        prefs.agentEnabled = false
        AppContext.shared.updatePreferences(prefs)
        log("1 turned off: file there \(FileManager.default.fileExists(atPath: conf))")
        log("done")
    }

    private static func agentWorkOnAServer(_ center: CenterViewController, _ a: Program, _ b: Program) async {
        let d = UserDefaults.standard
        guard let name = d.string(forKey: "selfTestHost"), let job = d.string(forKey: "selfTestJob"),
              let t = AppContext.shared.target(for: name) else { log("needs -selfTestHost and -selfTestJob"); return }
        let host: JSONValue = .string(name)
        func flat(_ s: String) -> String { s.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\n", with: "⏎") }
        center.openTab(t)
        await pause(3)
        let first = flat(await a.call("run_command", ["host": host, "command": "echo $SSH_CONNECTION"]))
        log("first: \(first)")
        let shared = await TimedProcess.run("/usr/bin/ssh", ["-F", AgentWire.sshConfigPath, name, "echo $SSH_CONNECTION"], timeout: 20)
        log("own ssh over the same connection: \(shared.status == 0 && first.contains(flat(shared.stdout)))")

        let ps = "ps -o pid=,ppid=,sid=,tty= -p $$"
        let work = "\(ps); for i in $(seq 1 20); do echo step $i; sleep 1; done; \(ps); echo x >> ${XDG_CACHE_HOME:-$HOME/.cache}/carterm/jobs/\(job)/count"
        let began = Date()
        async let one = a.call("run_command", ["host": host, "command": .string(work), "job": .string(job), "timeout_seconds": 300])
        await pause(6)
        // As a network that goes: the connection's own process is killed, nothing says goodbye.
        let check = await ProcessSSHRunner().run(SSHCommandLine.check(t, controlPath: AppContext.shared.controlPath))
        if let r = (check.stderr + check.stdout).firstMatch(of: /pid=([0-9]+)/), let pid = pid_t(r.1) {
            log("killed the connection \(pid): \(kill(pid, SIGKILL) == 0), after \(Int(Date().timeIntervalSince(began))) s")
        } else { log("no connection found: \(flat(check.stderr))") }
        await pause(1)
        log("the strip: \(center.statusForTests.backgroundTextForTests)")
        log("after the drop: \(flat(await one)); \(Int(Date().timeIntervalSince(began))) s in all")
        log("sent again: \(flat(await b.call("run_command", ["host": host, "command": .string(work), "job": .string(job)])).prefix(260))")
        log("ran: \(flat(await a.call("run_command", ["host": host, "command": .string("cd ${XDG_CACHE_HOME:-$HOME/.cache}/carterm/jobs/\(job) && ls -l && wc -l < count")])))")
        log("done")
    }

    private static func agentWorkAcrossARestart(_ c: MainWindowController, _ center: CenterViewController, _ dir: String, _ phase: String) async {
        func answer() -> String? { try? String(contentsOfFile: dir + "/answer", encoding: .utf8) }
        if phase == "leave" {
            center.openTab(AppContext.shared.target(for: "agents-server")!)
            await pause(2)
            c.newLocalTab(nil)
            await pause(1)
            let env = AgentService.shared.environment(tab: "selftest").map { "\($0.key)='\($0.value)'" }.sorted().joined(separator: " ")
            center.active?.typeInTerminal("\(env) python3 -I \(UserDefaults.standard.string(forKey: "selfTestMCPClient") ?? "") \(Bundle.main.executablePath ?? "") \(dir)")
            await pause(4)
            log("answered before leaving: \(answer() ?? "no"); started \(FileManager.default.fileExists(atPath: dir + "/count"))")
            kill(getpid(), SIGTERM)
            await pause(8)
            log("still here")
        }
        let began = Date()
        while answer() == nil, Date().timeIntervalSince(began) < 40 { await pause(0.3) }
        log("answered after coming back: \(answer() ?? "no")")
        log("in the list: \(BackgroundCommands.shared.entries.map(\.text)); ran \((try? String(contentsOfFile: dir + "/count", encoding: .utf8))?.count ?? 0) time")
        unlink(AgentWire.sshConfigPath)
    }
}
#endif
