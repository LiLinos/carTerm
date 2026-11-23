import AppKit
import SessionCore

/// Dock page "快捷命令" (technical-design.md §13): saved commands sent like the sender does —
/// to the current tab, this window's tabs or every tab. Double-click or "发送" sends.
@MainActor
final class QuickCommandsView: SolidView, NSTableViewDataSource, NSTableViewDelegate {
    /// Same delivery as the sender: (text, scope, line by line with Return) → sessions reached.
    var onSend: ((String, SenderView.Scope, Bool) -> Int)?

    private let table = KeyTableView()
    private let scope = NSPopUpButton()
    private let result = NSTextField(labelWithString: "")
    private var commands: [QuickCommand] = []
    private var observer: NSObjectProtocol?
    private var store: SettingsStore { AppContext.shared.settings }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }
        for (id, title, width) in [("name", "名称", 160.0), ("command", "命令", 400.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            c.resizingMask = id == "command" ? .autoresizingMask : .userResizingMask
            table.addTableColumn(c)
        }
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 20
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.onKey = { [weak self] e in
            guard let self else { return false }
            switch e.keyCode {
            case 36, 76: self.sendSelected(); return true      // Return
            case 51, 117: self.remove(); return true          // Delete, Forward Delete
            default: return false
            }
        }
        let menu = NSMenu()
        for (t, s) in [("发送", #selector(sendTapped)), ("编辑…", #selector(editTapped)), ("删除", #selector(removeTapped))] {
            menu.addItem(withTitle: t, action: s, keyEquivalent: "").target = self
        }
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        for s in SenderView.Scope.allCases { scope.addItem(withTitle: s.title) }
        scope.controlSize = .small
        scope.selectItem(at: UserDefaults.standard.integer(forKey: "quickCommandScope"))
        scope.target = self
        scope.action = #selector(scopeChanged)
        result.font = Fonts.uiSmall
        func button(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
            PanelHeader.iconButton(symbol, tip, target: self, action: action)
        }
        let add = button("plus", "新建快捷命令", #selector(addTapped))
        let edit = button("pencil", "编辑", #selector(editTapped))
        let del = button("minus", "删除", #selector(removeTapped))
        let up = button("arrow.up", "上移", #selector(upTapped))
        let down = button("arrow.down", "下移", #selector(downTapped))
        let send = NSButton(title: "发送 ↩", target: self, action: #selector(sendTapped))
        send.controlSize = .small
        let label = NSTextField(labelWithString: "发送到：")
        label.font = Fonts.uiSmall
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [add, edit, del, up, down, label, scope, result, spacer, send])
        controls.spacing = 6
        controls.setCustomSpacing(14, after: down)

        for v in [scroll, controls] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        observer = NotificationCenter.default.addObserver(
            forName: SettingsStore.quickCommandsDidChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        reload()
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        result.textColor = Palette.current.secondaryText
        table.reloadData()
    }

    func focus() {
        window?.makeFirstResponder(table)
        if table.selectedRow < 0 && !commands.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    private func reload() {
        let sel = selected?.id
        commands = store.quickCommands
        table.reloadData()
        if let sel, let i = commands.firstIndex(where: { $0.id == sel }) {
            table.selectRowIndexes([i], byExtendingSelection: false)
        }
    }

    private var selected: QuickCommand? {
        let r = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        return r >= 0 && r < commands.count ? commands[r] : nil
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { commands.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FlatRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let isName = tableColumn?.identifier.rawValue == "name"
        let id = NSUserInterfaceItemIdentifier(isName ? "qname" : "qcmd")
        let field = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        let c = commands[row]
        if isName {
            field.stringValue = c.name
            field.font = Fonts.ui
            field.textColor = Palette.current.text
        } else {
            let oneLine = c.command.replacingOccurrences(of: "\n", with: " ⏎ ")
            field.stringValue = c.pressReturn ? oneLine : oneLine + "  （不回车）"
            field.font = Fonts.mono
            field.textColor = Palette.current.secondaryText
        }
        field.toolTip = c.command
        return field
    }

    // MARK: Actions

    @objc private func scopeChanged() { UserDefaults.standard.set(scope.indexOfSelectedItem, forKey: "quickCommandScope") }
    @objc private func doubleClicked() { if table.clickedRow >= 0 { sendSelected() } }
    @objc private func sendTapped() { sendSelected() }
    @objc private func addTapped() { edit(nil) }
    @objc private func editTapped() { if let c = selected { edit(c) } }
    @objc private func removeTapped() { remove() }
    @objc private func upTapped() { move(by: -1) }
    @objc private func downTapped() { move(by: 1) }

    #if DEBUG
    func selectForTests(_ id: UUID) {
        if let i = commands.firstIndex(where: { $0.id == id }) { table.selectRowIndexes([i], byExtendingSelection: false) }
    }
    var resultForTests: String { result.stringValue }
    func editForTests() { if let c = selected { edit(c) } }
    #endif

    func sendSelected() {
        guard let c = selected, let sc = SenderView.Scope(rawValue: scope.indexOfSelectedItem) else { NSSound.beep(); return }
        let n = onSend?(c.command, sc, c.pressReturn) ?? 0
        result.stringValue = n == 0 ? "没有可发送的会话" : "“\(c.name)”已发送到 \(n) 个会话"
    }

    private func remove() {
        guard let c = selected else { return }
        store.quickCommands.removeAll { $0.id == c.id }
    }

    private func move(by d: Int) {
        guard let c = selected else { return }
        var list = store.quickCommands
        guard let i = list.firstIndex(where: { $0.id == c.id }), list.indices.contains(i + d) else { return }
        list.swapAt(i, i + d)
        store.quickCommands = list
        table.selectRowIndexes([i + d], byExtendingSelection: false)
    }

    /// Sheet with name, command (multi-line) and the Return option. nil = new command.
    private func edit(_ existing: QuickCommand?) {
        guard let window else { return }
        let name = NSTextField(string: existing?.name ?? "")
        name.placeholderString = "例如：查看磁盘"
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 90))
        text.string = existing?.command ?? ""
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.autoresizingMask = [.width]
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 90))
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let ret = NSButton(checkboxWithTitle: "发送后回车（多行时逐行回车）", target: nil, action: nil)
        ret.state = (existing?.pressReturn ?? true) ? .on : .off
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "名称："), name],
            [NSTextField(labelWithString: "命令："), scroll],
            [NSGridCell.emptyContentView, ret],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.row(at: 1).yPlacement = .top
        grid.rowSpacing = 8
        name.widthAnchor.constraint(equalToConstant: 380).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 380).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 90).isActive = true
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)

        let alert = NSAlert()
        alert.messageText = existing == nil ? "新建快捷命令" : "编辑快捷命令"
        alert.accessoryView = grid
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            let cmd = text.string.trimmingCharacters(in: .newlines)
            guard !cmd.isEmpty else { return }
            let title = name.stringValue.trimmingCharacters(in: .whitespaces)
            let c = QuickCommand(id: existing?.id ?? UUID(),
                                 name: title.isEmpty ? String(cmd.prefix(30)) : title,
                                 command: cmd, pressReturn: ret.state == .on)
            var list = self.store.quickCommands
            if let i = list.firstIndex(where: { $0.id == c.id }) { list[i] = c } else { list.append(c) }
            self.store.quickCommands = list
            if let i = list.firstIndex(where: { $0.id == c.id }) { self.table.selectRowIndexes([i], byExtendingSelection: false) }
        }
    }
}
