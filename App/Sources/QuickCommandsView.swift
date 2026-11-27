import AppKit
import SessionCore

/// The saved-command list on the left of the sender page (technical-design.md §13; merged
/// into the sender 2026-11-24). Double-click or Return sends through the sender; a single
/// click loads the command into the sender's editor.
@MainActor
final class QuickCommandsView: SolidView, NSTableViewDataSource, NSTableViewDelegate {
    /// Send this command now (the sender supplies the scope).
    var onSend: ((QuickCommand) -> Void)?
    /// Load this command into the editor.
    var onPick: ((QuickCommand) -> Void)?

    private let table = KeyTableView()
    private let empty = NSTextField(wrappingLabelWithString: L("还没有快捷命令。在右侧写好命令后点“存为快捷命令”，或点下方的 +。"))
    private var commands: [QuickCommand] = []
    private var observer: NSObjectProtocol?
    private var store: SettingsStore { AppContext.shared.settings }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }
        for (id, title, width) in [("name", L("快捷命令"), 96.0), ("command", L("命令"), 150.0)] {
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
        table.action = #selector(clicked)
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
        for (t, s) in [(L("发送"), #selector(sendTapped)), (L("编辑…"), #selector(editTapped)), (L("删除"), #selector(removeTapped))] {
            menu.addItem(withTitle: t, action: s, keyEquivalent: "").target = self
        }
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        empty.font = Fonts.uiSmall
        empty.alignment = .center
        func button(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
            PanelHeader.iconButton(symbol, tip, target: self, action: action)
        }
        let add = button("plus", L("新建快捷命令"), #selector(addTapped))
        let edit = button("pencil", L("编辑"), #selector(editTapped))
        let del = button("minus", L("删除"), #selector(removeTapped))
        let up = button("arrow.up", L("上移"), #selector(upTapped))
        let down = button("arrow.down", L("下移"), #selector(downTapped))
        let controls = NSStackView(views: [add, edit, del, up, down])
        controls.spacing = 6

        for v in [scroll, controls, empty] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            controls.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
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
        empty.textColor = Palette.current.secondaryText
        table.reloadData()
    }

    func focus() {
        window?.makeFirstResponder(table)
        if table.selectedRow < 0 && !commands.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    private func reload() {
        let sel = selected?.id
        commands = store.quickCommands
        empty.isHidden = !commands.isEmpty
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
            field.stringValue = c.pressReturn ? oneLine : oneLine + L("  （不回车）")
            field.font = Fonts.mono
            field.textColor = Palette.current.secondaryText
        }
        field.toolTip = c.command
        return field
    }

    // MARK: Actions

    @objc private func clicked() { if table.clickedRow >= 0, let c = selected { onPick?(c) } }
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
    func editForTests() { if let c = selected { edit(c) } }
    #endif

    func sendSelected() {
        guard let c = selected else { NSSound.beep(); return }
        onSend?(c)
    }

    /// "存为快捷命令": the editor sheet, prefilled.
    func add(command: String, pressReturn: Bool) {
        edit(nil, prefill: QuickCommand(name: "", command: command, pressReturn: pressReturn))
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
    private func edit(_ existing: QuickCommand?, prefill: QuickCommand? = nil) {
        guard let window else { return }
        let start = existing ?? prefill
        let name = NSTextField(string: start?.name ?? "")
        name.placeholderString = L("例如：查看磁盘")
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 90))
        text.string = start?.command ?? ""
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
        let ret = NSButton(checkboxWithTitle: L("发送后回车（多行时逐行回车）"), target: nil, action: nil)
        ret.state = (start?.pressReturn ?? true) ? .on : .off
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L("名称：")), name],
            [NSTextField(labelWithString: L("命令：")), scroll],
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
        alert.messageText = existing == nil ? L("新建快捷命令") : L("编辑快捷命令")
        alert.accessoryView = grid
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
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
