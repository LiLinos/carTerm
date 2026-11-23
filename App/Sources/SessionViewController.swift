import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// The content of one tab: a placeholder until connected, then the terminal, plus a
/// reconnect bar after the ssh exits (technical-design.md §3.4 断线).
@MainActor
final class SessionViewController: NSViewController {
    var onTitle: ((String) -> Void)?
    var onSubtitle: ((String) -> Void)?
    var onCloseTab: (() -> Void)?
    var onNewTab: (() -> Void)?
    var onNewWindow: (() -> Void)?
    var onGotoTab: ((TabTarget) -> Void)?
    var onSidebarFocus: (() -> Void)?
    var onTargetChanged: ((SSHTarget?) -> Void)?

    private(set) var target: SSHTarget?
    private var surface: TerminalSurface?
    private var eventsTask: Task<Void, Never>?
    private var connection: HostConnection?
    private var observerID: UUID?
    private var connectionState: ConnectionState = .idle
    private var ended: SessionEnd?
    private var exitStatusFile: String?
    private var countedTab = false
    private var summary: String?

    private let placeholder = PlaceholderView()
    private let bar = ReconnectBar()

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        view = v
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: v.topAnchor),
            placeholder.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        placeholder.onChooseHost = { [weak self] in self?.onSidebarFocus?() }

        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        v.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        bar.onReconnect = { [weak self] in self?.reconnect() }
        bar.onClose = { [weak self] in self?.onCloseTab?() }
    }

    // MARK: Session lifecycle

    func connect(to t: SSHTarget) {
        closeSession()
        target = t
        let registry = AppContext.shared.registry!
        registry.tabOpened(t)
        countedTab = true

        let conn = registry.connection(for: t)
        connection = conn
        observerID = conn.observe { [weak self] s in
            appLog.info("connection \(t.value, privacy: .public): \(String(describing: s), privacy: .public)")
            self?.connectionState = s
            self?.updateSubtitle()
        }
        Task { [weak self] in
            let s = await registry.effectiveConfig(for: t)?.summary
            self?.summary = s
            self?.updateSubtitle()
        }
        onTitle?(t.value)
        onTargetChanged?(t)
        startTerminal()
    }

    private func startTerminal() {
        guard let target, let connection else { return }
        let settings = AppContext.shared.settings.hostSettings(for: target.value)
        let statusFile = Self.newExitStatusPath()
        exitStatusFile = statusFile
        let launch = TerminalLaunch(target: target, controlPath: AppContext.shared.controlPath,
                                    settings: settings, exitStatusFile: statusFile)
        appLog.info("connect \(target.value, privacy: .public): \(launch.command, privacy: .public)")
        guard let s = TerminalEngine.shared.makeSurface(command: launch.command, environment: launch.environment) else {
            showBar(message: "无法创建终端")
            return
        }
        surface = s
        ended = nil
        bar.isHidden = true
        placeholder.isHidden = true

        let tv = s.view
        tv.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tv, positioned: .below, relativeTo: bar)
        NSLayoutConstraint.activate([
            tv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tv.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        s.focus()
        connection.send(.terminalStarted)
        updateSubtitle()

        eventsTask = Task { [weak self] in
            for await event in s.events {
                self?.handle(event)
            }
        }
    }

    func reconnect() {
        guard target != nil else { return }
        tearDownSurface()
        startTerminal()
    }

    func closeSession() {
        tearDownSurface()
        if let id = observerID { connection?.removeObserver(id) }
        observerID = nil
        if countedTab, let target { AppContext.shared.registry.tabClosed(target) }
        countedTab = false
        connection = nil
    }

    private func tearDownSurface() {
        eventsTask?.cancel()
        eventsTask = nil
        if let s = surface {
            s.view.removeFromSuperview()
            s.close()
        }
        surface = nil
        if let f = exitStatusFile { try? FileManager.default.removeItem(atPath: f) }
        exitStatusFile = nil
    }

    /// Types a command into the live terminal and presses Return.
    func typeInTerminal(_ text: String) {
        guard let surface, ended == nil else { NSSound.beep(); return }
        surface.typeText(text, pressReturn: true)
        surface.focus()
    }

    func settingsChanged(alias: String) {
        // Settings apply to the next connection; nothing to do for a live terminal.
        updateSubtitle()
    }

    func windowBecameKey() {
        if let surface, bar.isHidden { surface.focus() }
    }

    // MARK: Terminal events

    private func handle(_ event: TerminalEvent) {
        switch event {
        case .titleChanged(let t):
            onTitle?(t)
        case .pwdChanged:
            break // M3: directory follow
        case .childExited:
            // libghostty's exit code is always 0 on macOS (login(1)); use the wrapper's file.
            let status = exitStatusFile.flatMap(TerminalLaunch.consumeExitStatus(at:))
            let end = SessionEnd(status: status)
            appLog.info("ssh exited \(self.target?.value ?? "-", privacy: .public) status=\(status.map(String.init) ?? "unknown", privacy: .public)")
            ended = end
            connection?.send(.terminalExited(code: status ?? 255))
            switch end {
            case .clean where AppContext.shared.settings.preferences.closeTabOnCleanExit:
                onCloseTab?()
                return
            case .clean: showBar(message: "会话已结束")
            case .connectionLost: showBar(message: "连接已断开")
            case .remoteFailure(let s): showBar(message: "远端命令已退出（状态 \(s)）")
            case .unknown: showBar(message: "会话已结束（状态未知）")
            }
            updateSubtitle()
        case .bell:
            NSSound.beep()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        case .desktopNotification(let title, let body):
            if !NSApp.isActive || !(view.window?.isKeyWindow ?? false) {
                NotificationPresenter.shared.post(title: title.isEmpty ? (target?.value ?? "carTerm") : title, body: body)
            }
        case .closeRequested, .closeTabRequested, .closeWindowRequested:
            onCloseTab?()
        case .newTabRequested:
            onNewTab?()
        case .newWindowRequested:
            onNewWindow?()
        case .gotoTab(let t):
            onGotoTab?(t)
        case .secureInput:
            break
        }
    }

    private static func newExitStatusPath() -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carTerm-exit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent(UUID().uuidString).path
    }

    private func showBar(message: String) {
        bar.message = message
        bar.isHidden = false
        view.window?.makeFirstResponder(bar.reconnectButton)
    }

    private func updateSubtitle() {
        guard let target else { onSubtitle?(""); return }
        var parts = [summary ?? target.value]
        if let ended {
            parts.append(ended == .clean ? "已结束" : "已断开")
        } else {
            switch connectionState {
            case .idle: break
            case .authenticating: parts.append("连接中…")
            case .ready: parts.append("已连接")
            case .disconnected: parts.append("已断开")
            case .failed(let why): parts.append("失败：\(why)")
            }
        }
        if let cmd = AppContext.shared.settings.hostSettings(for: target.value).remoteCommand, !cmd.isEmpty {
            parts.append(cmd)
        }
        onSubtitle?(parts.joined(separator: " · "))
    }
}

/// Shown in an empty tab.
@MainActor
final class PlaceholderView: NSView {
    var onChooseHost: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let title = NSTextField(labelWithString: "选择一台主机开始")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let hint = NSTextField(labelWithString: "在左侧列表双击或按回车连接；在过滤框输入 user@host 可临时连接")
        hint.textColor = .secondaryLabelColor
        let button = NSButton(title: "选择主机", target: self, action: #selector(choose))
        button.bezelStyle = .rounded
        let stack = NSStackView(views: [title, hint, button])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    @objc private func choose() { onChooseHost?() }
}

/// Bottom bar after the ssh exits. Takes first responder so keys never reach the dead
/// surface (which would otherwise ask to close on any key).
@MainActor
final class ReconnectBar: NSVisualEffectView {
    var onReconnect: (() -> Void)?
    var onClose: (() -> Void)?
    let reconnectButton = NSButton(title: "重新连接", target: nil, action: nil)
    private let label = NSTextField(labelWithString: "")

    var message: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .headerView
        blendingMode = .withinWindow
        let icon = NSImageView(image: NSImage(systemSymbolName: "bolt.horizontal.circle", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemOrange
        reconnectButton.target = self
        reconnectButton.action = #selector(reconnect)
        reconnectButton.keyEquivalent = "\r"
        reconnectButton.bezelStyle = .rounded
        let close = NSButton(title: "关闭标签页", target: self, action: #selector(closeTab))
        close.bezelStyle = .rounded
        let spacer = NSView()
        let stack = NSStackView(views: [icon, label, spacer, close, reconnectButton])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    @objc private func reconnect() { onReconnect?() }
    @objc private func closeTab() { onClose?() }
}
