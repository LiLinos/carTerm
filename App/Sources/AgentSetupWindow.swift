import AppKit
import SessionCore

/// "接入 agent…" (technical-design.md §14.6): how to add carTerm to Claude Code, Codex,
/// Gemini CLI or any MCP client, and Pi, which reads a page about `carterm` instead (§24.5). It
/// runs the `claude mcp` CLI, after the user confirms the exact command, and writes that page.
@MainActor
final class AgentSetupWindowController: NSWindowController {
    private static var shared: AgentSetupWindowController?

    static func show() {
        if shared == nil { shared = AgentSetupWindowController() }
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
        shared?.refresh()
    }

    private let executable = Bundle.main.executablePath ?? "/Applications/CarTerm.app/Contents/MacOS/CarTerm"
    private var claudePath: String?
    private var status: AgentRegistration.ClaudeStatus?
    private var busy = false

    private let claudeStatus = NSTextField(wrappingLabelWithString: L("正在检查…"))
    private let addButton = NSButton(title: L("添加到 Claude Code"), target: nil, action: nil)
    private let removeButton = NSButton(title: L("移除"), target: nil, action: nil)
    private let skillButton = NSButton(title: L("写入"), target: nil, action: nil)
    private let kinds = NSSegmentedControl()
    private var sections: [NSStackView] = []
    private static let skill = NSHomeDirectory() + "/.pi/agent/skills/carterm/SKILL.md"
    private static let width: CGFloat = 600

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width + 40, height: 600),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = L("接入 agent")
        w.isReleasedWhenClosed = false
        super.init(window: w)
        build()
        w.center()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private var claudeCommand: String {
        AgentRegistration.shellLine("claude", AgentRegistration.claudeAdd(executable: executable))
    }

    // MARK: Layout

    private func build() {
        addButton.target = self; addButton.action = #selector(addClaude)
        removeButton.target = self; removeButton.action = #selector(removeClaude)
        skillButton.target = self; skillButton.action = #selector(writeSkill)
        claudeStatus.textColor = .secondaryLabelColor

        let codex = AgentRegistration.codexSnippet(executable: executable), gemini = AgentRegistration.geminiSnippet(executable: executable)
        let all: [(String, [NSView])] = [
            ("Claude Code", [Self.code(claudeCommand), NSStackView(views: [copyButton(claudeCommand), addButton, removeButton]), claudeStatus]),
            ("Pi", [Self.wrapping(L("把 carterm 命令的用法写成 Pi 的一个 skill：~/.pi/agent/skills/carterm/SKILL.md")),
                    Self.code("carterm skill --install pi"), NSStackView(views: [copyButton("carterm skill --install pi"), skillButton])]),
            ("Codex", [Self.wrapping(L("粘贴到 ~/.codex/config.toml，env_vars 那一行不能省。")), Self.code(codex), copyButton(codex)]),
            (L("Gemini CLI（未实测）"), [Self.wrapping(L("合并到 ~/.gemini/settings.json 的最外层")), Self.code(gemini), copyButton(gemini)]),
            (L("其他"), [Self.wrapping(L("支持 MCP 的都可以：用 stdio 运行，并传入环境变量 \(AgentWire.socketVariable)、\(AgentWire.tabVariable)")),
                        Self.code(AgentRegistration.shellLine(executable, ["--mcp"])), copyButton(AgentRegistration.shellLine(executable, ["--mcp"]))]),
        ]
        for (title, views) in all {
            kinds.segmentCount += 1
            kinds.setLabel(title, forSegment: kinds.segmentCount - 1)
            sections.append(Self.column(views))
        }
        kinds.target = self; kinds.action = #selector(pick)
        kinds.selectedSegment = 0
        let stack = Self.column([Self.wrapping(L("让本机标签页里的 agent 在服务器上执行命令、读写文件。每种添加一次。")), kinds] + sections)
        stack.spacing = 14
        let v = NSView()
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        window?.contentView = v
        pick()
    }

    private static func column(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 8
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    /// One at a time; the window is as high as that needs, its top where it was.
    @objc private func pick() {
        for (i, s) in sections.enumerated() { s.isHidden = i != kinds.selectedSegment }
        fit()
    }
    private func fit() {
        guard let w = window, let v = w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        let top = w.frame.maxY
        w.setContentSize(v.fittingSize)
        w.setFrameOrigin(NSPoint(x: w.frame.minX, y: top - w.frame.height))
    }
    #if DEBUG
    static func pickForTests(_ i: Int) { shared?.kinds.selectedSegment = i; shared?.pick() }
    #endif

    private static func wrapping(_ s: String) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: s)
        f.preferredMaxLayoutWidth = width
        f.textColor = .secondaryLabelColor
        return f
    }

    /// Selectable monospaced text on a light fill, full width.
    private static func code(_ s: String) -> NSView {
        let f = NSTextField(wrappingLabelWithString: s)
        f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        f.isSelectable = true
        f.preferredMaxLayoutWidth = width - 20
        f.translatesAutoresizingMaskIntoConstraints = false
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.cornerRadius = 6
        box.fillColor = .quaternarySystemFill
        box.titlePosition = .noTitle
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(f)
        NSLayoutConstraint.activate([
            f.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), f.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
            f.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), f.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            box.widthAnchor.constraint(equalToConstant: width),
        ])
        return box
    }

    private func copyButton(_ text: String) -> NSButton {
        let b = CopyButton(title: L("拷贝"), target: nil, action: nil)
        b.text = text
        b.target = self
        b.action = #selector(copy(_:))
        return b
    }

    private final class CopyButton: NSButton { var text = "" }

    @objc private func copy(_ sender: NSButton) {
        guard let b = sender as? CopyButton else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(b.text, forType: .string)
        b.title = L("已拷贝")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { b.title = L("拷贝") }
    }

    // MARK: Pi

    private func showSkill() {
        let now = try? String(contentsOfFile: Self.skill, encoding: .utf8)
        Task {
            let r = await TimedProcess.run(KeptPrograms.serviceProgram, ["cli", "skill"], timeout: 5)
            guard r.status == 0 else { return skillButton.isEnabled = false }
            skillButton.title = now == nil ? L("写入") : now == r.stdout ? L("已写入") : L("更新")
            skillButton.isEnabled = now != r.stdout
        }
    }

    @objc private func writeSkill() {
        Task {
            let r = await TimedProcess.run(KeptPrograms.serviceProgram, ["cli", "skill", "--install", "pi"], timeout: 5)
            if r.status != 0, let window { NSAlert(error: CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: r.stderr])).beginSheetModal(for: window, completionHandler: nil) }
            showSkill()
        }
    }

    // MARK: Claude Code status

    func refresh() {
        showSkill()
        guard !busy else { return }
        busy = true
        claudeStatus.stringValue = L("正在检查 Claude Code…")
        updateButtons()
        Task {
            if claudePath == nil { claudePath = await Self.findClaude() }
            if let claude = claudePath {
                let r = await Self.runClaude(claude, AgentRegistration.claudeGet, timeout: 30)
                status = r.timedOut ? .unknown(L("claude mcp get 超时")) : AgentRegistration.parseClaudeGet(status: r.status, output: r.stdout + r.stderr)
            } else {
                status = nil
            }
            busy = false
            showStatus()
        }
    }

    private func showStatus(note: String? = nil) {
        var s: String
        switch (claudePath, status) {
        case (nil, _):
            s = L("没有找到 claude 命令。安装 Claude Code 后，在终端执行上面的命令即可。")
        case (_, .notAdded?):
            s = L("尚未添加。")
        case (_, .added(true, let cmd)?) where cmd == AgentRegistration.expectedCommand(executable: executable):
            s = L("已添加（用户级，所有目录都可用）。")
        case (_, .added(true, let cmd)?):
            s = L("已添加，但指向另一个位置：\(cmd)")
        case (_, .added(false, _)?):
            s = L("只在主目录这一个目录添加过。点“添加到 Claude Code”改为所有目录可用。")
        case (_, .unknown(let msg)?):
            s = L("无法确定是否已添加：\(msg.prefix(300))")
        case (_, nil):
            s = ""
        }
        if let note { s = note + "\n" + s }
        claudeStatus.stringValue = s
        claudeStatus.preferredMaxLayoutWidth = Self.width
        updateButtons()
        fit()
    }

    private var registeredElsewhere: Bool {
        if case .added(true, let cmd)? = status { return cmd != AgentRegistration.expectedCommand(executable: executable) }
        return false
    }

    private var registeredHere: Bool {
        if case .added(true, let cmd)? = status { return cmd == AgentRegistration.expectedCommand(executable: executable) }
        return false
    }

    private func updateButtons() {
        let ready = !busy && claudePath != nil
        addButton.title = registeredElsewhere ? L("更新为当前位置") : registeredHere ? L("已添加") : L("添加到 Claude Code")
        addButton.isEnabled = ready && !registeredHere
        if case .added(true, _)? = status { removeButton.isEnabled = ready } else { removeButton.isEnabled = false }
    }

    // MARK: Actions

    @objc private func addClaude() {
        let steps = (registeredElsewhere ? [AgentRegistration.claudeRemove] : []) + [AgentRegistration.claudeAdd(executable: executable)]
        perform(steps, done: L("已添加。新启动的 claude 即可使用；已在运行的需要重新启动。"))
    }

    @objc private func removeClaude() {
        perform([AgentRegistration.claudeRemove], done: L("已移除。"))
    }

    private func perform(_ steps: [[String]], done: String) {
        guard let claude = claudePath, let window else { return }
        let a = NSAlert()
        a.messageText = L("执行以下命令？")
        a.informativeText = steps.map { AgentRegistration.shellLine("claude", $0) }.joined(separator: "\n")
            + L("\n\n这会修改 Claude Code 的用户配置（~/.claude.json），只涉及名为 carterm 的一项。")
        a.addButton(withTitle: L("执行"))
        a.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        a.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            self.busy = true
            self.claudeStatus.stringValue = L("正在执行…")
            self.updateButtons()
            Task {
                var failure: String?
                for args in steps {
                    let r = await Self.runClaude(claude, args, timeout: 30)
                    appLog.info("agent setup: claude \(args.joined(separator: " "), privacy: .public) -> \(r.status)")
                    if r.status != 0 || r.timedOut {
                        let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                        failure = L("执行失败：\(r.timedOut ? L("超时") : String(msg.prefix(300)))")
                        break
                    }
                }
                self.busy = false
                self.refreshAfter(note: failure ?? done)
            }
        }
    }

    private func refreshAfter(note: String) {
        busy = true
        Task {
            if let claude = claudePath {
                let r = await Self.runClaude(claude, AgentRegistration.claudeGet, timeout: 30)
                status = AgentRegistration.parseClaudeGet(status: r.status, output: r.stdout + r.stderr)
            }
            busy = false
            showStatus(note: note)
        }
    }

    // MARK: Running claude

    /// A GUI app's PATH lacks the user's shell setup; claude (or node, for npm installs)
    /// must still be found.
    private static func environment(for claude: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let dir = (claude as NSString).deletingLastPathComponent
        let extra = [dir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = (extra + (env["PATH"]?.split(separator: ":").map(String.init) ?? []))
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: ":")
        env.removeValue(forKey: AgentWire.socketVariable)
        env.removeValue(forKey: AgentWire.tokenVariable)
        env.removeValue(forKey: AgentWire.tabVariable)
        return env
    }

    private static func runClaude(_ claude: String, _ args: [String], timeout: TimeInterval) async -> TimedProcess.Result {
        await TimedProcess.run(claude, args, timeout: timeout, environment: environment(for: claude),
                               currentDirectory: NSHomeDirectory())
    }

    private static func findClaude() async -> String? {
        let fm = FileManager.default
        if let p = AgentRegistration.claudeCandidates(home: NSHomeDirectory()).first(where: fm.isExecutableFile) { return p }
        // Fall back to the user's interactive login shell, where PATH is usually set up.
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let r = await TimedProcess.run(shell, ["-l", "-i", "-c", "command -v claude"], timeout: 8,
                                       currentDirectory: NSHomeDirectory())
        return r.stdout.split(whereSeparator: \.isNewline).map(String.init).last {
            $0.hasPrefix("/") && fm.isExecutableFile(atPath: $0)
        }
    }
}
