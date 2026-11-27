import AppKit
import SessionCore

/// "接入 agent…" (technical-design.md §14.6): how to add carTerm to Claude Code, Codex,
/// Gemini CLI or any MCP client. The only thing it runs is the `claude mcp` CLI, and only
/// after the user confirms the exact command.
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
        claudeStatus.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [
            Self.wrapping(L("在 carTerm 本地标签里启动的 agent，可以通过 carTerm 已建立的连接在远程主机上执行命令、读写文件，并在 carTerm 里打开标签页或文件。每种 agent 需要添加一次；carTerm 不会自行修改 agent 的配置。")),
            Self.heading("Claude Code"),
            Self.code(claudeCommand),
            NSStackView(views: [copyButton(claudeCommand), addButton, removeButton]),
            claudeStatus,
            Self.heading("Codex"),
            Self.wrapping(L("加到 ~/.codex/config.toml。Codex 默认不把终端里的环境变量传给 MCP 服务，env_vars 这一行不能省；codex mcp add 设不了这一项，所以需要手动粘贴。")),
            Self.code(AgentRegistration.codexSnippet(executable: executable)),
            copyButton(AgentRegistration.codexSnippet(executable: executable)),
            Self.heading(L("Gemini CLI（未实测）")),
            Self.wrapping(L("合并到 ~/.gemini/settings.json 的最外层对象中。")),
            Self.code(AgentRegistration.geminiSnippet(executable: executable)),
            copyButton(AgentRegistration.geminiSnippet(executable: executable)),
            Self.heading(L("其他支持 MCP 的 agent")),
            Self.wrapping(L("以 stdio 方式运行下面的命令，并把环境变量 \(AgentWire.socketVariable)、\(AgentWire.tokenVariable) 传给它：")),
            Self.code(AgentRegistration.shellLine(executable, ["--mcp"])),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        // Breathing room before each heading.
        for (i, v) in stack.arrangedSubviews.enumerated() where i > 0 && (v as? NSTextField)?.identifier?.rawValue == "heading" {
            stack.setCustomSpacing(18, after: stack.arrangedSubviews[i - 1])
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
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
    }

    private static func heading(_ s: String) -> NSTextField {
        let f = NSTextField(labelWithString: s)
        f.font = .systemFont(ofSize: 13, weight: .semibold)
        f.identifier = NSUserInterfaceItemIdentifier("heading")
        return f
    }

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
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.cornerRadius = 6
        box.fillColor = .quaternarySystemFill
        box.contentViewMargins = NSSize(width: 10, height: 8)
        box.titlePosition = .noTitle
        box.contentView = f
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: width).isActive = true
        return box
    }

    private func copyButton(_ text: String) -> NSButton {
        let b = CopyButton(title: L("复制"), target: nil, action: nil)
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
        b.title = L("已复制")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { b.title = L("复制") }
    }

    // MARK: Claude Code status

    func refresh() {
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
        updateButtons()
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
