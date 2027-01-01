import AppKit
import SessionCore
import SSHControl

/// 设置 ▸ 后台 (technical-design.md §23.14): every service with how it is; what can be done with
/// the chosen one; and one more.
@MainActor
final class ServicesPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate, SettingsFindable {
    private let table = NSTableView(), add = NSButton(title: L("添加后台"), target: nil, action: nil)
    private let busy = NSTextField(labelWithString: ""), deeds = NSStackView(), troubles = HubTroubles(width: 560)
    private var keys: [String] = [], can: [HubCan] = []
    private var observers: [NSObjectProtocol] = []
    private var selected: String? { keys.indices.contains(table.selectedRow) ? keys[table.selectedRow] : nil }

    override func loadView() {
        view = NSView()
        for (id, title, width) in [("name", L("名称"), 190.0), ("how", L("状态"), 158.0), ("delay", L("延迟"), 64.0), ("version", L("版本"), 72.0), ("tabs", L("标签页数"), 66.0)] {
            let c = NSTableColumn(identifier: .init(id))
            (c.title, c.width) = (title, width)
            table.addTableColumn(c)
        }
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        (add.target, add.action) = (self, #selector(addTapped(_:)))
        busy.textColor = .secondaryLabelColor
        busy.lineBreakMode = .byTruncatingTail
        busy.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let left = NSStackView(views: [add, busy])
        for v in [scroll, left, deeds, troubles] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            left.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10), left.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            deeds.centerYAnchor.constraint(equalTo: left.centerYAnchor), deeds.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: deeds.leadingAnchor, constant: -12),
            troubles.topAnchor.constraint(equalTo: left.bottomAnchor, constant: 12), troubles.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            troubles.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor), troubles.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
        ])
        reload()
        for n in [ServerPrograms.didChange, HubWatch.didChange, Hub.didChange, Linked.didChange, WebAccess.didChange, SettingsStore.savedHostsDidChange, SettingsStore.hostSettingsDidChange, Palette.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } })
        }
    }

    /// How they are now is asked once it can be seen, as their cards do (`HubPopover`).
    override func viewDidAppear() {
        super.viewDidAppear()
        HubWatch.shared.measure()
        for t in Hub.shared.machines.compactMap(Hub.shared.target) {
            Task {
                guard await Hub.reach(t) else { return }
                await ServerPrograms.shared.refresh(t)
                if WebAccess.shared.isOn, Hub.shared.isJoined(t) { await ServerPrograms.shared.page(on: t) }
            }
        }
    }

    private func reload() {
        let now = selected
        keys = Machines.everyService
        table.reloadData()
        if let i = keys.firstIndex(where: { $0 == now }) ?? (keys.isEmpty ? nil : 0) { table.selectRowIndexes([i], byExtendingSelection: false) }
        update()
    }
    private func update() {
        let now = selected.map(HubCan.all) ?? []
        if now != can {
            can = now
            deeds.setViews(now.map { c in
                let b = NSButton(title: c.title, target: self, action: #selector(chosen(_:)))
                b.cell?.representedObject = c
                return b
            }, in: .trailing)
        }
        troubles.show(selected.map(HubTrouble.all) ?? []) { [weak self] t in if let w = self?.view.window { t.act(w) } }
    }

    func select(_ key: String) {
        _ = view
        if let i = keys.firstIndex(of: key) { table.selectRowIndexes([i], byExtendingSelection: false); table.scrollRowToVisible(i) }
    }
    @objc private func chosen(_ b: NSButton) {
        if let c = b.cell?.representedObject as? HubCan, let key = selected, let w = view.window { c.act(key, in: w) }
    }
    @objc private func addTapped(_ b: NSButton) {
        guard let w = view.window else { return }
        HubMove.menu(in: w) { [weak self] in self?.busy.stringValue = $0 }.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.maxY + 4), in: b)
    }

    var entries: [SettingsEntry] {
        _ = view
        return [SettingsEntry(title: L("添加后台"), words: L("后台")) { [weak self] in self?.add }]
            + keys.map { k in SettingsEntry(title: Linked.shared.other(key: k)?.name ?? Machines.name(k), words: L("后台")) { [weak self] in self?.select(k); return nil } }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { keys.count }
    func tableViewSelectionDidChange(_ notification: Notification) { update() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let key = keys[row], said = HubPopover.said(key)
        var text = "", isBad = false
        switch tableColumn?.identifier.rawValue {
        case "name": return SettingsCell(key)
        case "how": (text, isBad) = (said.how, !said.isThere)
        case "delay": text = said.isThere ? HubWatch.text(HubWatch.shared.delay[key]) : ""
        case "version":
            text = Machines.version(key) ?? ""
            isBad = !text.isEmpty && ServerService.isNewer(ServerPrograms.version, than: text)
        default: text = said.tabs.map { "\($0)" } ?? ""
        }
        let cell = NSTableCellView(), l = NSTextField(labelWithString: text)
        l.textColor = isBad ? Palette.current.warn : .labelColor
        l.lineBreakMode = .byTruncatingTail
        l.toolTip = text
        l.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), l.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            l.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    #if DEBUG
    var rowsForTests: [String] {
        keys.indices.map { r in table.tableColumns.map { c in
            let v = tableView(table, viewFor: c, row: r) as? NSTableCellView
            return (v?.textField ?? v?.subviews.first as? NSTextField)?.stringValue ?? ""
        }.joined(separator: " | ") + " -> " + HubCan.all(keys[r]).map(\.title).joined(separator: " ") }
    }
    #endif
}
