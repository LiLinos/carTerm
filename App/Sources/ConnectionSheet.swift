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
    private let password: PasswordRow
    private let identity = NSTextField()
    private let jump = NSTextField()
    /// Adds a carTerm connection or ~/.ssh/config host to the jump list (§5.10).
    private let jumpPicker = NSPopUpButton(frame: .zero, pullsDown: true)
    /// 代理 (§5.10): the kind, then its address or command.
    private let proxyKind = NSPopUpButton()
    private let proxyValue = NSTextField()
    private let proxyValueLabel = NSTextField(labelWithString: L("代理地址："))
    private let proxyHint = NSTextField(wrappingLabelWithString: "")
    /// What was typed for addresses and for commands, kept while switching between them.
    private var proxyStash: [Bool: String] = [:]
    /// The value field currently holds a command, not an address.
    private var showingCommand = false
    private var grid: NSGridView!
    private let name = NSTextField()
    private let save = NSButton(checkboxWithTitle: L("保存到会话列表"), target: nil, action: nil)
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var lastHostLength = 0

    private init(editing: SavedHost?, prefill: SavedHost?, done: @escaping Done) {
        self.editing = editing
        self.done = done
        password = PasswordRow(name: editing?.name, width: 300)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: w)
        build()
        if let h = editing ?? prefill { fill(h) }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        host.placeholderString = L("主机、user@host:port 或整条 ssh 命令")
        user.placeholderString = L("留空则用本机用户名或 ~/.ssh/config 中的设置")
        port.placeholderString = "22"
        identity.placeholderString = L("可选，例如 ~/.ssh/id_ed25519")
        jump.placeholderString = L("可选，多台用逗号隔开")
        jump.toolTip = L("按经过的顺序填写 [user@]host[:port]，多台用逗号隔开。右边可以选 carTerm 中的连接（连同它的用户、端口和私钥）或 ~/.ssh/config 里的主机。")
        buildJumpPicker()
        proxyKind.addItems(withTitles: Self.proxyKinds.map(\.title))
        proxyKind.target = self
        proxyKind.action = #selector(proxyKindChanged)
        proxyHint.textColor = .secondaryLabelColor
        proxyHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        proxyHint.preferredMaxLayoutWidth = 300
        for f in [host, user, port, identity, jump, proxyValue, name] {
            f.delegate = self
            f.translatesAutoresizingMaskIntoConstraints = false
            if f !== identity, f !== jump { f.widthAnchor.constraint(equalToConstant: f === port ? 80 : 300).isActive = true }
        }
        let choose = NSButton(title: L("选择…"), target: self, action: #selector(chooseIdentity))
        // Field plus button rows end where the other fields do.
        let identityRow = NSStackView(views: [identity, choose])
        let jumpRow = NSStackView(views: [jump, jumpPicker])
        for (row, field) in [(identityRow, identity), (jumpRow, jump)] {
            row.widthAnchor.constraint(equalToConstant: 300).isActive = true
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        password.field.delegate = self
        save.state = .on
        save.target = self
        save.action = #selector(saveToggled)
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = 400
        problem.isHidden = true

        let title = NSTextField(labelWithString: editing == nil ? L("新建连接") : L("编辑连接"))
        title.font = .boldSystemFont(ofSize: 13)
        let note = NSTextField(wrappingLabelWithString: L("存在 carTerm 自己的设置里，不改 ~/.ssh/config；密码存进钥匙串。"))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.preferredMaxLayoutWidth = 420
        note.setContentCompressionResistancePriority(.required, for: .vertical)

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L("主机：")), host],
            [NSTextField(labelWithString: L("用户：")), user],
            [NSTextField(labelWithString: L("端口：")), port],
            [NSTextField(labelWithString: L("密码：")), password],
            [NSTextField(labelWithString: L("私钥文件：")), identityRow],
            [NSTextField(labelWithString: L("跳板机：")), jumpRow],
            [NSTextField(labelWithString: L("代理：")), proxyKind],
            [proxyValueLabel, proxyValue],
            [NSGridCell.emptyContentView, proxyHint],
            [NSTextField(labelWithString: L("名称：")), name],
            [NSGridCell.emptyContentView, save],
        ])
        self.grid = grid
        // The row, not the button: the grid shows what is in its visible rows.
        grid.cell(for: save)?.row?.isHidden = editing != nil
        grid.column(at: 0).xPlacement = .trailing
        // The fields end where the buttons do, whichever rows are shown.
        grid.column(at: 1).width = 300
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8

        let cancel = NSButton(title: L("取消"), target: self, action: #selector(cancelTapped))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: editing == nil ? L("连接") : L("保存"), target: self, action: #selector(okTapped))
        ok.keyEquivalent = "\r"
        // As wide as the sheet (the stack's alignment holds its left edge, the constraint below
        // its right one), the buttons at the right end.
        let buttons = NSStackView()
        buttons.setViews([cancel, ok], in: .trailing)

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
            grid.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
        window?.contentView = v
        updateNamePlaceholder()
        updateProxyRows()
    }

    @objc private func saveToggled() { password.isEnabled = save.state == .on }

    // MARK: 跳板机

    private func buildJumpPicker() {
        let menu = NSMenu()
        menu.addItem(withTitle: L("选择…"), action: nil, keyEquivalent: "")
        let ctx = AppContext.shared
        let saved = ctx.settings.savedHosts.map(\.name).filter { $0 != editing?.name }
        let config = ctx.configAliases()
        func section(_ title: String, _ names: [String]) {
            guard !names.isEmpty else { return }
            if menu.items.count > 1 { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: title))
            for n in names {
                let item = NSMenuItem(title: n, action: #selector(addJump(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = n
                menu.addItem(item)
            }
        }
        section(L("carTerm 中的连接（带上它的私钥）"), saved)
        section("~/.ssh/config", config)
        if menu.items.count == 1 {
            let none = NSMenuItem(title: L("没有可选的主机"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        jumpPicker.menu = menu
        jumpPicker.toolTip = L("添加一台跳板机，排在已有的后面")
    }

    @objc private func addJump(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let current = jump.stringValue.trimmingCharacters(in: .whitespaces)
        jump.stringValue = current.isEmpty ? name : current + "," + name
        problem.isHidden = true
        updateProxyRows()
    }

    // MARK: 代理

    private static let proxyKinds: [(kind: SSHProxy.Kind?, title: String)] = [
        (nil, L("不使用")), (.http, L("HTTP 代理")), (.socks5, L("SOCKS5 代理")), (.socks4, L("SOCKS4 代理")),
        (.command, L("自定义命令（ProxyCommand）")),
    ]

    private var selectedProxyKind: SSHProxy.Kind? { Self.proxyKinds[max(0, proxyKind.indexOfSelectedItem)].kind }

    private func selectProxy(_ p: SSHProxy?) {
        proxyKind.selectItem(at: Self.proxyKinds.firstIndex { $0.kind == p?.kind } ?? 0)
        proxyValue.stringValue = p?.value ?? ""
        updateProxyRows()
    }

    @objc private func proxyKindChanged() {
        // Addresses and commands are different things: keep each while switching.
        let wasCommand = showingCommand
        let isCommand = selectedProxyKind == .command
        if wasCommand != isCommand {
            proxyStash[wasCommand] = proxyValue.stringValue
            proxyValue.stringValue = proxyStash[isCommand] ?? ""
        }
        problem.isHidden = true
        updateProxyRows()
        if selectedProxyKind != nil { window?.makeFirstResponder(proxyValue) }
    }

    private func updateProxyRows() {
        let kind = selectedProxyKind
        for v in [proxyValue, proxyHint] { grid.cell(for: v)?.row?.isHidden = kind == nil }
        showingCommand = kind == .command
        proxyValueLabel.stringValue = kind == .command ? L("代理命令：") : L("代理地址：")
        proxyValue.placeholderString = switch kind {
        case .http: L("例如 proxy.example.com:8080")
        case .socks4: L("例如 127.0.0.1:1080")
        case .command: L("例如 /opt/homebrew/bin/cloudflared access ssh --hostname %h")
        default: L("例如 127.0.0.1:7890")
        }
        var hint = kind == .command
            ? L("%h、%p 是要连接的主机和端口。程序不在 /usr/bin 等系统目录时请写完整路径。")
            : L("用 macOS 自带的 nc 连接，不支持需要用户名和口令的代理。")
        if !jump.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { hint += L("有跳板机时，代理用于连接第一台跳板机。") }
        proxyHint.stringValue = hint
        fitWindow()
    }

    /// Rows came or went: the sheet takes the height its content needs.
    private func fitWindow() {
        guard let w = window, let v = w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        let size = NSSize(width: w.contentRect(forFrameRect: w.frame).width, height: v.fittingSize.height)
        if abs(size.height - v.frame.height) > 0.5 { w.setContentSize(size) }
    }

    /// The program of a custom command must be found with the PATH a Finder-launched app
    /// has (§5.10). Returns a message, after putting the full path in the field when known.
    private func checkProxyCommand(_ p: SSHProxy?) -> String? {
        guard let name = p?.bareCommandName else { return nil }
        let fm = FileManager.default
        if ["/usr/bin", "/bin", "/usr/sbin", "/sbin"].contains(where: { fm.isExecutableFile(atPath: "\($0)/\(name)") }) { return nil }
        guard let found = ["/opt/homebrew/bin", "/usr/local/bin"].map({ "\($0)/\(name)" }).first(where: fm.isExecutableFile) else {
            return L("找不到命令“\(name)”，请写完整路径。")
        }
        let v = proxyValue.stringValue.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix(name) { proxyValue.stringValue = found + v.dropFirst(name.count) }
        return L("从访达打开的 carTerm 找不到 \(name)，已换成完整路径 \(found)，确认后再点一次。")
    }

    private func fill(_ h: SavedHost) {
        host.stringValue = h.hostName
        user.stringValue = h.user ?? ""
        port.stringValue = h.port.map(String.init) ?? ""
        identity.stringValue = h.identityFile ?? ""
        jump.stringValue = h.proxyJump ?? ""
        selectProxy(h.proxy)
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
                         identityFile: identity.stringValue, proxyJump: jump.stringValue,
                         proxy: selectedProxyKind.map { SSHProxy($0, proxyValue.stringValue) }).normalized
    }

    private func updateNamePlaceholder() {
        let d = current()?.defaultName ?? ""
        name.placeholderString = d.isEmpty ? L("可选，默认 user@host") : L("默认：\(d)")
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
        if let x = p.proxy { selectProxy(x) }
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === host { splitHostFieldIfPasted(force: false) }
        if (obj.object as? NSTextField) === jump { updateProxyRows() }
        problem.isHidden = true
        updateNamePlaceholder()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === host { splitHostFieldIfPasted(force: true); updateNamePlaceholder() }
    }

    @objc private func chooseIdentity() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = L("选择私钥文件（carTerm 只记录路径，交给 ssh 使用）")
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
        fitWindow()
    }

    @objc private func okTapped() {
        splitHostFieldIfPasted(force: true)
        guard let h = current() else { show(SavedHost.Problem.badPort.description); return }
        let ctx = AppContext.shared
        do { try h.validate(savedHosts: ctx.settings.savedHosts.filter { $0.name != editing?.name }) } catch { show(error.description); return }
        if selectedProxyKind != nil, h.proxy == nil {
            show(selectedProxyKind == .command ? SavedHost.Problem.badProxyCommand.description : SavedHost.Problem.badProxy.description)
            return
        }
        if let message = checkProxyCommand(h.proxy) { show(message); return }
        if ctx.configAliases().contains(h.name) {
            show(L("~/.ssh/config 里已有同名主机“\(h.name)”，请换一个名称。")); return
        }
        if h.name != editing?.name, ctx.settings.savedHosts.contains(where: { $0.name == h.name }) {
            show(L("已有名为“\(h.name)”的连接，请换一个名称。")); return
        }
        do { try password.save(as: h.name) } catch { show(error.description); return }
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

#if DEBUG
extension ConnectionSheet {
    static var currentForTests: ConnectionSheet? { current }

    func setProxyForTests(_ kind: SSHProxy.Kind?, _ value: String) {
        proxyKind.selectItem(at: Self.proxyKinds.firstIndex { $0.kind == kind } ?? 0)
        proxyKindChanged()
        proxyValue.stringValue = value
        updateProxyRows()
    }

    var jumpPickerForTests: NSPopUpButton { jumpPicker }

    func pickJumpForTests(_ name: String) {
        if let item = jumpPicker.menu?.items.first(where: { $0.representedObject as? String == name }) { addJump(item) }
    }

    var passwordForTests: PasswordRow { password }
    func setSavedForTests(_ on: Bool) { if (save.state == .on) != on { save.performClick(nil) } }

    func setFieldsForTests(host h: String? = nil, jump j: String? = nil, name n: String? = nil) {
        if let n { name.stringValue = n }
        if let j { jump.stringValue = j; updateProxyRows() }
        if let h { host.stringValue = h; splitHostFieldIfPasted(force: true); updateNamePlaceholder() }
    }

    func pressOKForTests() { okTapped() }
    func cancelForTests() { cancelTapped() }

    var stateForTests: String {
        "host=\(host.stringValue) user=\(user.stringValue) jump=\(jump.stringValue) proxy=\(proxyKind.titleOfSelectedItem ?? "") "
            + "value=\(proxyValue.stringValue) problem=\(problem.isHidden ? "-" : problem.stringValue) height=\(Int(window?.frame.height ?? 0))"
    }
}
#endif
