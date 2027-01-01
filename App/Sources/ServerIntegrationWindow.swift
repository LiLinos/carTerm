import AppKit
import SessionCore
import SFTPKit
import SSHControl

/// 会话 ▸ 服务器集成…: read-only check of the server, then (on the user's click) install,
/// update or remove the shell/tmux integration (technical-design.md §7.3, §8.3, §8.4).
@MainActor
final class ServerIntegrationWindow: NSWindowController {
    private let target: SSHTarget
    private let text = NSTextView()
    private let installButton = NSButton(title: L("安装 / 更新"), target: nil, action: nil)
    private let removeButton = NSButton(title: L("移除集成"), target: nil, action: nil)
    private let tmuxBox = NSButton(checkboxWithTitle: L("同时写入 ~/.tmux.conf（目录跟随在 tmux 里需要）"), target: nil, action: nil)
    private let extKeys = NSButton(checkboxWithTitle: L("包含 extended-keys（Shift+Enter 等组合键）"), target: nil, action: nil)
    private let focusBox = NSButton(checkboxWithTitle: L("包含 focus-events"), target: nil, action: nil)
    private let reloadBox = NSButton(checkboxWithTitle: L("让正在运行的 tmux 立即重新加载配置"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private var inspection: ServerInspection?
    private static var open: [ServerIntegrationWindow] = []

    static func present(for target: SSHTarget, in parent: NSWindow, done: @escaping () -> Void = {}) {
        let wc = ServerIntegrationWindow(target: target)
        open.append(wc)
        parent.beginSheet(wc.window!) { _ in open.removeAll { $0 === wc }; done() }
        wc.check()
    }

    init(target: SSHTarget) {
        self.target = target
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = L("服务器集成")
        super.init(window: w)
        build()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        let title = NSTextField(labelWithString: L("服务器集成：\(target.value)"))
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let intro = NSTextField(wrappingLabelWithString:
            L("文件面板跟随目录，标出每条命令。\n会在 ~/.config/carterm/ 放一个脚本，在 rc 文件和 ~/.tmux.conf 末尾加一段；先备份，随时可以移除。"))
        intro.font = Fonts.uiSmall
        intro.textColor = .secondaryLabelColor
        intro.preferredMaxLayoutWidth = 520

        text.isEditable = false
        text.font = Fonts.mono
        text.textContainerInset = NSSize(width: 6, height: 6)
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        text.autoresizingMask = [.width]
        scroll.heightAnchor.constraint(equalToConstant: 170).isActive = true

        for b in [tmuxBox, extKeys, focusBox, reloadBox] { b.state = .on; b.controlSize = .small; b.font = Fonts.uiSmall }
        tmuxBox.target = self; tmuxBox.action = #selector(tmuxToggled)
        let options = NSStackView(views: [tmuxBox, indent(extKeys), indent(focusBox), indent(reloadBox)])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 4

        installButton.target = self; installButton.action = #selector(install)
        installButton.keyEquivalent = "\r"
        removeButton.target = self; removeButton.action = #selector(remove)
        let close = NSButton(title: L("关闭"), target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\u{1b}"
        spinner.style = .spinning
        spinner.controlSize = .small
        let buttons = NSStackView(views: [spinner, NSView(), removeButton, close, installButton])
        buttons.views[1].setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [title, intro, scroll, options, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 14, right: 18)
        for v in [scroll, buttons] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true }
        window?.contentView = stack
        setBusy(true)
    }

    private func indent(_ v: NSView) -> NSView {
        let s = NSStackView(views: [v])
        s.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        return s
    }

    @objc private func tmuxToggled() {
        for b in [extKeys, focusBox, reloadBox] { b.isEnabled = tmuxBox.state == .on }
    }

    private func setBusy(_ busy: Bool) {
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        installButton.isEnabled = !busy && inspection?.shell != nil
        removeButton.isEnabled = !busy && (inspection.map { $0.rcInstalled || $0.tmuxInstalled } ?? false)
    }

    private func show(_ lines: [String]) { text.string = lines.joined(separator: "\n") }

    /// How it stands there, in a word; nil: it is not connected, or cannot be found out.
    static func state(of t: SSHTarget) async -> String? {
        guard AppContext.shared.registry.connection(for: t).state == .ready, let s = try? await installer(t).inspect() else { return nil }
        return s.shell == nil ? L("暂不支持它的 shell") : s.upToDate ? L("已安装") : s.rcInstalled ? L("可以更新") : L("未安装")
    }

    private func installer() throws -> IntegrationInstaller { try Self.installer(target) }
    private static func installer(_ target: SSHTarget) throws -> IntegrationInstaller {
        let registry = AppContext.shared.registry!
        let service = registry.sftp(for: target)
        let client = try service.browser()
        guard let home = service.home else { throw SFTPError.connectionLost(L("SFTP 未就绪")) }
        let cp = registry.controlPath
        return IntegrationInstaller(sftp: client, home: home) { command in
            await ProcessSSHRunner().run(SSHCommandLine.exec(target, controlPath: cp, command: command))
        }
    }

    private func check() {
        show([L("正在检查服务器…")])
        Task {
            do {
                let s = try await installer().inspect()
                inspection = s
                show(describe(s))
            } catch {
                show([L("检查失败：\(String(describing: error))"), "", L("需要这台机器已连接（SFTP 就绪）。")])
            }
            setBusy(false)
        }
    }

    private func describe(_ s: ServerInspection) -> [String] {
        var l: [String] = []
        l.append(L("登录 shell：\(s.shellPath.isEmpty ? L("未知") : s.shellPath)") + (s.shell == nil ? L("（暂不支持，只支持 bash、zsh）") : ""))
        if s.shell != nil {
            l.append(L("shell 集成：") + (s.upToDate ? L("已安装（v\(ServerIntegration.version)，最新）")
                : s.rcInstalled ? L("已安装（v\(s.scriptVersion.map(String.init) ?? "?")，可更新到 v\(ServerIntegration.version)）") : L("未安装")))
        }
        l.append(L("tmux：") + (s.tmuxVersion ?? L("未安装")) + (s.tmuxRunning ? L("（正在运行）") : ""))
        if s.tmuxVersion != nil {
            l.append(L("tmux 集成：") + (s.tmuxInstalled ? L("已写入 ~/.tmux.conf") : L("未写入")))
            if !s.tmuxHasAppSync {
                l.append(L("  tmux 低于 3.7，Claude Code 的画面可能撕裂"))
            }
        }
        let utf8 = s.locales.filter { $0.lowercased().contains("utf") }
        l.append(L("UTF-8 locale：") + (utf8.isEmpty ? L("无（中文可能显示异常）") : utf8.prefix(6).joined(separator: " ")))
        return l
    }

    @objc private func install() {
        guard let shell = inspection?.shell else { return }
        let tmux: ServerIntegration.TmuxOptions? = tmuxBox.state == .on && inspection?.tmuxVersion != nil
            ? .init(extendedKeys: extKeys.state == .on, focusEvents: focusBox.state == .on) : nil
        let reload = reloadBox.state == .on
        setBusy(true)
        Task {
            do {
                let log = try await installer().install(shell: shell, tmux: tmux, reloadTmux: reload)
                show(log + ["", L("完成。新开的 shell 立即生效；已打开的 shell 执行 source ~/\(shell.rcFile) 或重新连接。")])
                inspection = try? await installer().inspect()
            } catch {
                show([L("安装失败：\(String(describing: error))")])
            }
            setBusy(false)
        }
    }

    @objc private func remove() {
        let reload = reloadBox.state == .on
        setBusy(true)
        Task {
            do {
                let log = try await installer().uninstall(reloadTmux: reload)
                show(log + ["", L("已移除。已打开的 shell 和 tmux 中的设置在重启后消失。")])
                inspection = try? await installer().inspect()
            } catch {
                show([L("移除失败：\(String(describing: error))")])
            }
            setBusy(false)
        }
    }

    @objc private func closeSheet() {
        guard let w = window else { return }
        w.sheetParent?.endSheet(w)
    }
}
