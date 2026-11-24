import AppKit
import SessionCore
import SSHControl

/// 新建连接 / 编辑连接 (technical-design.md §5.10): a connection kept in carTerm's own
/// settings, never in ~/.ssh/config.
@MainActor
final class ConnectionSheet: NSWindowController, NSTextFieldDelegate {
    /// `connect` is false when an existing connection was only edited.
    typealias Done = (_ host: SavedHost, _ connect: Bool) -> Void

    private static var current: ConnectionSheet?

    static func present(in window: NSWindow, editing: SavedHost? = nil, prefill: SavedHost? = nil, done: @escaping Done) {
        guard current == nil else { return }
        let s = ConnectionSheet(editing: editing, prefill: prefill, done: done)
        current = s
        window.beginSheet(s.window!) { _ in current = nil }
        s.window?.makeFirstResponder(s.host)
    }

    private let editing: SavedHost?
    private let done: Done

    private let host = NSTextField()
    private let user = NSTextField()
    private let port = NSTextField()
    private let identity = NSTextField()
    private let jump = NSTextField()
    private let name = NSTextField()
    private let save = NSButton(checkboxWithTitle: "保存到会话列表", target: nil, action: nil)
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var lastHostLength = 0

    private init(editing: SavedHost?, prefill: SavedHost?, done: @escaping Done) {
        self.editing = editing
        self.done = done
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: w)
        build()
        if let h = editing ?? prefill { fill(h) }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        host.placeholderString = "主机名或 IP；也可粘贴 user@host:port 或整条 ssh 命令"
        user.placeholderString = "留空则用本机用户名或 ~/.ssh/config 中的设置"
        port.placeholderString = "22"
        identity.placeholderString = "可选，例如 ~/.ssh/id_ed25519"
        jump.placeholderString = "可选，例如 user@bastion:22"
        for f in [host, user, port, identity, jump, name] {
            f.delegate = self
            f.translatesAutoresizingMaskIntoConstraints = false
            if f !== identity { f.widthAnchor.constraint(equalToConstant: f === port ? 80 : 300).isActive = true }
        }
        let choose = NSButton(title: "选择…", target: self, action: #selector(chooseIdentity))
        let identityRow = NSStackView(views: [identity, choose])
        identity.widthAnchor.constraint(equalToConstant: 226).isActive = true
        save.state = .on
        save.isHidden = editing != nil
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = 400
        problem.isHidden = true

        let title = NSTextField(labelWithString: editing == nil ? "新建连接" : "编辑连接")
        title.font = .boldSystemFont(ofSize: 13)
        let note = NSTextField(wrappingLabelWithString: "保存在 carTerm 自己的设置里，不修改 ~/.ssh/config。口令在连接后的终端里输入。")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.preferredMaxLayoutWidth = 420

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "主机："), host],
            [NSTextField(labelWithString: "用户："), user],
            [NSTextField(labelWithString: "端口："), port],
            [NSTextField(labelWithString: "私钥文件："), identityRow],
            [NSTextField(labelWithString: "跳板机："), jump],
            [NSTextField(labelWithString: "名称："), name],
            [NSGridCell.emptyContentView, save],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelTapped))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: editing == nil ? "连接" : "保存", target: self, action: #selector(okTapped))
        ok.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, ok])

        let stack = NSStackView(views: [title, note, grid, problem, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(4, after: title)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
        window?.contentView = v
        updateNamePlaceholder()
    }

    private func fill(_ h: SavedHost) {
        host.stringValue = h.hostName
        user.stringValue = h.user ?? ""
        port.stringValue = h.port.map(String.init) ?? ""
        identity.stringValue = h.identityFile ?? ""
        jump.stringValue = h.proxyJump ?? ""
        name.stringValue = editing == nil ? "" : h.name
        lastHostLength = host.stringValue.count
        updateNamePlaceholder()
    }

    /// The form as entered. `port` stays nil when blank; a non-number is reported.
    private func current() -> SavedHost? {
        let p = port.stringValue.trimmingCharacters(in: .whitespaces)
        var portValue: Int?
        if !p.isEmpty {
            guard let n = Int(p) else { return nil }
            portValue = n
        }
        return SavedHost(name: name.stringValue, hostName: host.stringValue, user: user.stringValue, port: portValue,
                         identityFile: identity.stringValue, proxyJump: jump.stringValue).normalized
    }

    private func updateNamePlaceholder() {
        let d = current()?.defaultName ?? ""
        name.placeholderString = d.isEmpty ? "可选，默认 user@host" : "默认：\(d)"
    }

    /// A paste (or anything longer than one keystroke) into 主机 that looks like
    /// `user@host:port` or an ssh command is split into the fields.
    private func splitHostFieldIfPasted(force: Bool) {
        let text = host.stringValue
        defer { lastHostLength = host.stringValue.count }
        guard force || text.count - lastHostLength > 1 else { return }
        guard let p = QuickConnect.parse(text), p.hostName != text.trimmingCharacters(in: .whitespaces) else { return }
        host.stringValue = p.hostName
        if let u = p.user { user.stringValue = u }
        if let n = p.port { port.stringValue = String(n) }
        if let i = p.identityFile { identity.stringValue = i }
        if let j = p.proxyJump { jump.stringValue = j }
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === host { splitHostFieldIfPasted(force: false) }
        problem.isHidden = true
        updateNamePlaceholder()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === host { splitHostFieldIfPasted(force: true); updateNamePlaceholder() }
    }

    @objc private func chooseIdentity() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = "选择私钥文件（carTerm 只记录路径，交给 ssh 使用）"
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh")
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            let home = NSHomeDirectory()
            self.identity.stringValue = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        }
    }

    private func show(_ message: String) {
        problem.stringValue = message
        problem.isHidden = false
    }

    @objc private func okTapped() {
        splitHostFieldIfPasted(force: true)
        guard let h = current() else { show(SavedHost.Problem.badPort.description); return }
        do { try h.validate() } catch { show(error.description); return }
        let ctx = AppContext.shared
        if ctx.configAliases().contains(h.name) {
            show("~/.ssh/config 里已有同名主机“\(h.name)”，请换一个名称。"); return
        }
        if h.name != editing?.name, ctx.settings.savedHosts.contains(where: { $0.name == h.name }) {
            show("已有名为“\(h.name)”的连接，请换一个名称。"); return
        }
        if let editing {
            ctx.settings.saveHost(h, replacing: editing.name)
        } else if save.state == .on {
            ctx.settings.saveHost(h)
        } else {
            ctx.rememberTransient(h)
        }
        close(then: { self.done(h, self.editing == nil) })
    }

    @objc private func cancelTapped() { close(then: {}) }

    private func close(then action: @escaping () -> Void) {
        guard let w = window, let parent = w.sheetParent else { return }
        parent.endSheet(w)
        action()
    }
}
