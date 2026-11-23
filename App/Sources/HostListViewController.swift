import AppKit
import SSHControl

/// Sidebar: hosts from ~/.ssh/config (technical-design.md §5.5) with a filter field that
/// also accepts an ad-hoc `user@host`.
@MainActor
final class HostListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    /// (target, openInNewTab)
    var onConnect: ((SSHTarget, Bool) -> Void)?
    var onEditSettings: ((String) -> Void)?

    private let filter = NSSearchField()
    private let table = NSTableView()
    private var allHosts: [String] = []
    private var shown: [String] = []
    private var activationObserver: NSObjectProtocol?

    override func loadView() {
        let v = NSView()

        filter.placeholderString = "过滤，或输入 user@host"
        filter.delegate = self
        filter.sendsSearchStringImmediately = true
        filter.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: .init("host"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.menu = makeMenu()

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        v.addSubview(filter)
        v.addSubview(scroll)
        NSLayoutConstraint.activate([
            filter.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor, constant: 8),
            filter.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 10),
            filter.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        view = v
        reload()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
    }

    func reload() {
        allHosts = AppContext.shared.hostAliases()
        applyFilter()
    }

    func focusFilter() {
        view.window?.makeFirstResponder(filter)
    }

    private func applyFilter() {
        let q = filter.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let selected = selectedAlias
        shown = q.isEmpty ? allHosts : allHosts.filter { $0.lowercased().contains(q) }
        table.reloadData()
        if let selected, let i = shown.firstIndex(of: selected) {
            table.selectRowIndexes([i], byExtendingSelection: false)
        }
    }

    private var selectedAlias: String? {
        let r = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        return r >= 0 && r < shown.count ? shown[r] : nil
    }

    private func connect(_ alias: String, newTab: Bool) {
        do {
            onConnect?(try SSHTarget(alias), newTab)
        } catch {
            NSSound.beep()
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let image = NSImageView(image: NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil) ?? NSImage())
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingTail
            image.translatesAutoresizingMaskIntoConstraints = false
            text.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(image); c.addSubview(text)
            c.imageView = image; c.textField = text
            // Fixed icon size; the label takes the remaining width (an unconstrained
            // NSImageView stretches and draws the symbol centred, misaligning rows).
            image.setContentHuggingPriority(.required, for: .horizontal)
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                image.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                text.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = shown[row]
        return cell
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0, let a = selectedAlias else { return }
        connect(a, newTab: false)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, let a = selectedAlias { // Return / Enter
            connect(a, newTab: event.modifierFlags.contains(.command))
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Filter field

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let q = filter.stringValue.trimmingCharacters(in: .whitespaces)
            if shown.count >= 1 && !q.contains("@") {
                connect(table.selectedRow >= 0 ? shown[table.selectedRow] : shown[0], newTab: false)
            } else if !q.isEmpty {
                connect(q, newTab: false) // ad-hoc user@host, validated by SSHTarget
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            if !shown.isEmpty {
                let next = min(table.selectedRow + 1, shown.count - 1)
                table.selectRowIndexes([max(next, 0)], byExtendingSelection: false)
                table.scrollRowToVisible(max(next, 0))
            }
            return true
        case #selector(NSResponder.moveUp(_:)):
            if table.selectedRow > 0 {
                table.selectRowIndexes([table.selectedRow - 1], byExtendingSelection: false)
                table.scrollRowToVisible(table.selectedRow)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            filter.stringValue = ""
            applyFilter()
            return true
        default:
            return false
        }
    }

    // MARK: Context menu

    private func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "连接", action: #selector(menuConnect), keyEquivalent: "").target = self
        m.addItem(withTitle: "在新标签页中连接", action: #selector(menuConnectNewTab), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "会话设置…", action: #selector(menuSettings), keyEquivalent: "").target = self
        m.addItem(withTitle: "拷贝别名", action: #selector(menuCopy), keyEquivalent: "").target = self
        return m
    }

    @objc private func menuConnect() { if let a = selectedAlias { connect(a, newTab: false) } }
    @objc private func menuConnectNewTab() { if let a = selectedAlias { connect(a, newTab: true) } }
    @objc private func menuSettings() { if let a = selectedAlias { onEditSettings?(a) } }
    @objc private func menuCopy() {
        guard let a = selectedAlias else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(a, forType: .string)
    }
}
