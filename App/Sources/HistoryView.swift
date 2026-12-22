import AppKit
import SessionCore

/// Dock page: the active host's shell history (read over SFTP). Double-click inserts a
/// command into the terminal; Return runs it.
@MainActor
final class HistoryView: SolidView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var onLoad: (() async -> Result<[String], Error>)?
    /// (command, run)
    var onUse: ((String, Bool) -> Void)?

    private let filter = NSSearchField()
    private let table = KeyTableView()
    private let note = NSTextField(labelWithString: "")
    private var all: [String] = []
    private var shown: [String] = []
    private var loading = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }
        filter.placeholderString = L("过滤命令历史（↩ 填入终端，↓ 到列表）")
        filter.controlSize = .small
        filter.font = Fonts.ui
        filter.delegate = self
        let refresh = PanelHeader.iconButton("arrow.clockwise", L("重新读取"), target: self, action: #selector(reload))
        note.font = Fonts.uiSmall

        table.addTableColumn(NSTableColumn(identifier: .init("cmd")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 20
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.tableColumns[0].resizingMask = .autoresizingMask
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(insertSelected)
        table.onKey = { [weak self] e in
            guard e.keyCode == 36 || e.keyCode == 76 else { return false }
            self?.use(run: true)
            return true
        }
        let menu = NSMenu()
        menu.addItem(withTitle: L("插入到终端"), action: #selector(insertSelected), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("执行"), action: #selector(runSelected), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("拷贝"), action: #selector(copySelected), keyEquivalent: "").target = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let top = NSStackView(views: [filter, refresh, note])
        top.spacing = 6
        for v in [top, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            top.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            filter.widthAnchor.constraint(equalToConstant: 300),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        note.textColor = Palette.current.secondaryText
        table.reloadData()
    }

    @objc func reload() {
        guard !loading, let onLoad else { return }
        loading = true
        note.stringValue = L("读取中…")
        Task {
            switch await onLoad() {
            case .success(let cmds):
                all = cmds
                note.stringValue = cmds.isEmpty ? L("没有记录（shell 集成会让 bash 每条命令后写入历史）") : L("\(cmds.count) 条")
            case .failure(let e):
                all = []
                note.stringValue = L("无法读取：\(String(describing: e))")
            }
            applyFilter()
            loading = false
        }
    }

    private func applyFilter() {
        let q = filter.stringValue.lowercased()
        shown = q.isEmpty ? all : all.filter { $0.lowercased().contains(q) }
        table.reloadData()
    }

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    func focusFilter() { window?.makeFirstResponder(filter) }

    /// Return puts the first match (or the selected one) at the prompt, to look at before it
    /// runs; ↓ goes to the list, where Return runs a command.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            guard !shown.isEmpty else { return true }
            onUse?(shown[max(0, min(table.selectedRow, shown.count - 1))], false)
            return true
        case #selector(NSResponder.moveDown(_:)):
            window?.makeFirstResponder(table)
            if table.selectedRow < 0, !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
            return true
        default: return false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FlatRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cmd")
        let tf = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let t = NSTextField(labelWithString: "")
            t.identifier = id
            t.font = Fonts.mono
            t.lineBreakMode = .byTruncatingTail
            return t
        }()
        tf.stringValue = shown[row].replacingOccurrences(of: "\n", with: " ⏎ ")
        tf.textColor = Palette.current.text
        tf.toolTip = shown[row]
        return tf
    }

    private var selected: String? {
        let r = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        return r >= 0 && r < shown.count ? shown[r] : nil
    }

    private func use(run: Bool) { if let c = selected { onUse?(c, run) } }
    @objc private func insertSelected() { use(run: false) }
    @objc private func runSelected() { use(run: true) }
    @objc private func copySelected() {
        guard let c = selected else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(c, forType: .string)
    }
}
