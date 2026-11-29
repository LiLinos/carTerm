import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// 设置 ▸ 配置方案 (technical-design.md §18.3): the profiles on the left; on the right the
/// selected one's look, its triggers, and the hosts that use it.
@MainActor
final class ProfilesPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let list = NSTableView()
    private let hosts = NSTableView()
    private let removeButton = NSButton(title: "−", target: nil, action: nil)
    private let name = NSTextField()
    private let theme = NSPopUpButton()
    private let font = NSPopUpButton()
    private let size = NSPopUpButton()
    private let triggers = NSButton(title: "", target: nil, action: nil)
    private let lookHint = NSTextField(labelWithString: "")
    private let hostsHint = NSTextField(labelWithString: "")
    private var profiles: [Profile] = []
    private var hostRows: [(key: String, title: String)] = []
    private var observers: [NSObjectProtocol] = []

    private static let sizes: [Double] = [10, 11, 12, 13, 14, 15, 16, 17, 18, 20, 22, 24]

    private var store: SettingsStore { AppContext.shared.settings }
    /// Row 0 is the default profile.
    private var selected: Profile? {
        let r = list.selectedRow
        return r >= 1 && r - 1 < profiles.count ? profiles[r - 1] : nil
    }

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 470))

        func column(_ t: NSTableView, _ id: String, _ width: CGFloat) {
            let c = NSTableColumn(identifier: .init(id))
            c.width = width
            t.addTableColumn(c)
        }
        column(list, "name", 150)
        column(hosts, "host", 380)
        for t in [list, hosts] {
            t.headerView = nil
            t.dataSource = self
            t.delegate = self
            t.rowHeight = 22
        }
        list.allowsEmptySelection = false
        hosts.selectionHighlightStyle = .none
        func scroller(_ t: NSTableView) -> NSScrollView {
            let s = NSScrollView()
            s.documentView = t
            s.hasVerticalScroller = true
            s.borderType = .bezelBorder
            s.translatesAutoresizingMaskIntoConstraints = false
            return s
        }
        let listScroll = scroller(list), hostScroll = scroller(hosts)
        let add = NSButton(title: "+", target: self, action: #selector(addProfile))
        removeButton.target = self
        removeButton.action = #selector(removeProfile)
        for b in [add, removeButton] { b.bezelStyle = .smallSquare; b.widthAnchor.constraint(equalToConstant: 24).isActive = true }
        let buttons = NSStackView(views: [add, removeButton])
        buttons.spacing = 0

        theme.addItem(withTitle: L("同默认方案"))
        for (id, title) in PreferencesWindowController.themeChoices {
            theme.addItem(withTitle: title)
            theme.lastItem?.representedObject = id
        }
        font.addItem(withTitle: L("同默认方案"))
        font.addItem(withTitle: L("默认（JetBrains Mono）"))
        font.lastItem?.representedObject = TerminalConfig.defaultFontFamily
        for f in PreferencesWindowController.monospacedFamilies() where f != TerminalConfig.defaultFontFamily {
            font.addItem(withTitle: f)
            font.lastItem?.representedObject = f
        }
        size.addItem(withTitle: L("同默认方案"))
        for s in Self.sizes {
            size.addItem(withTitle: "\(Int(s)) pt")
            size.lastItem?.representedObject = s
        }
        for p in [theme, font, size] { p.target = self; p.action = #selector(lookChanged) }
        name.delegate = self
        triggers.target = self
        triggers.action = #selector(showTriggers)
        triggers.bezelStyle = .rounded
        for h in [lookHint, hostsHint] { h.font = .systemFont(ofSize: 11); h.textColor = .secondaryLabelColor; h.lineBreakMode = .byTruncatingTail }

        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.alignment = .right
            return l
        }
        let none = NSGridCell.emptyContentView
        let grid = NSGridView(views: [
            [label(L("名称：")), name],
            [label(L("配色：")), theme],
            [label(L("字体：")), font],
            [label(L("字号：")), size],
            [none, lookHint],
            [label(L("输出：")), triggers],
            [label(L("用于：")), hostsHint],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        name.widthAnchor.constraint(equalToConstant: 260).isActive = true

        for sub in [listScroll, buttons, grid, hostScroll] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            listScroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            listScroll.widthAnchor.constraint(equalToConstant: 170),
            listScroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: 1),
            buttons.leadingAnchor.constraint(equalTo: listScroll.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 18),
            grid.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 18),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),
            hostScroll.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 6),
            hostScroll.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            hostScroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            hostScroll.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
        ])
        view = v
        preferredContentSize = v.frame.size
        reload(select: 0)
        // Rules edited in the sheet, hosts added or removed elsewhere.
        for n in [AppContext.profilesDidChange, AppContext.triggersDidChange, SettingsStore.savedHostsDidChange, AppContext.containersDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    private func reload(select row: Int) {
        profiles = store.profiles
        list.reloadData()
        list.selectRowIndexes([min(max(0, row), profiles.count)], byExtendingSelection: false)
        show()
    }

    /// The same selection, with what changed elsewhere.
    private func refresh() {
        guard isViewLoaded else { return }
        let id = selected?.id
        profiles = store.profiles
        list.reloadData()
        let row = id.flatMap { id in profiles.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        list.selectRowIndexes([row], byExtendingSelection: false)
        show()
    }

    private func show() {
        let p = selected
        let isDefault = p == nil
        removeButton.isEnabled = !isDefault
        name.isEnabled = !isDefault
        if view.window?.firstResponder !== name.currentEditor() { name.stringValue = p?.name ?? L("默认方案") }
        for c in [theme, font, size] { c.isEnabled = !isDefault }
        func pick(_ popup: NSPopUpButton, where match: (Any?) -> Bool) {
            popup.selectItem(at: popup.itemArray.firstIndex { $0.representedObject != nil && match($0.representedObject) } ?? 0)
        }
        pick(theme) { ($0 as? String) == p?.themeID && p?.themeID != nil }
        pick(font) { ($0 as? String) == p?.fontFamily && p?.fontFamily != nil }
        pick(size) { ($0 as? Double) == p?.fontSize && p?.fontSize != nil }
        lookHint.stringValue = isDefault ? L("默认方案的配色、字体和字号在“外观”页设置。") : ""
        let count = (p?.triggers ?? AppContext.shared.triggers).count
        triggers.title = L("触发器…（\(count) 条）")
        hostsHint.stringValue = isDefault ? L("没有指定方案的主机都用默认方案。") : L("勾选的主机用这个方案；一台主机只属于一个方案。")
        let ctx = AppContext.shared
        // Containers are listed under their own name, as in the sessions panel.
        hostRows = [(SettingsStore.localBookmarksKey, L("本机"))]
            + ctx.hostAliases().map { ($0, $0.hasPrefix(ContainerRef.namePrefix) ? L("容器 \($0.dropFirst(ContainerRef.namePrefix.count))") : $0) }
        hosts.reloadData()
    }

    private func update(_ change: (inout Profile) -> Void) {
        guard let p = selected, let i = profiles.firstIndex(where: { $0.id == p.id }) else { return }
        change(&profiles[i])
        AppContext.shared.updateProfiles(profiles)
    }

    @objc private func lookChanged() {
        update {
            $0.themeID = theme.selectedItem?.representedObject as? String
            $0.fontFamily = font.selectedItem?.representedObject as? String
            $0.fontSize = size.selectedItem?.representedObject as? Double
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === name else { return }
        update { $0.name = name.stringValue }
        list.reloadData(forRowIndexes: [list.selectedRow], columnIndexes: [0])
    }

    @objc private func addProfile() {
        guard profiles.count < Profile.limit else { NSSound.beep(); return }
        // As iTerm2 does: a new profile starts as a copy of the default one (its triggers;
        // the look stays "same as the default" until changed).
        let copy = AppContext.shared.triggers.map { t -> Trigger in var t = t; t.id = UUID(); return t }
        var all = store.profiles
        all.append(Profile(name: L("新方案"), triggers: copy))
        AppContext.shared.updateProfiles(all)
        reload(select: all.count)
        view.window?.makeFirstResponder(name)
    }

    @objc private func removeProfile() {
        guard let p = selected else { return }
        let row = list.selectedRow
        AppContext.shared.removeProfile(p.id)
        reload(select: row - 1)
    }

    @objc private func showTriggers() {
        guard let w = view.window else { return }
        TriggersEditor.present(in: w, profile: selected?.id)
    }

    @objc private func hostToggled(_ sender: NSButton) {
        let row = hosts.row(for: sender)
        guard row >= 0, row < hostRows.count, let p = selected else { return }
        AppContext.shared.setProfile(sender.state == .on ? p.id : nil, forHost: hostRows[row].key)
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === list ? profiles.count + 1 : hostRows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let content: NSView
        if tableView === list {
            let title = row == 0 ? L("默认方案") : (profiles[row - 1].name.isEmpty ? L("未命名") : profiles[row - 1].name)
            let l = NSTextField(labelWithString: title)
            l.lineBreakMode = .byTruncatingTail
            content = l
        } else {
            let h = hostRows[row]
            let p = selected
            let assigned = store.hostSettings(for: h.key).profile.flatMap { id in profiles.first { $0.id == id } }
            var title = h.title
            // Which other profile has it, so ticking it here is seen to take it away there.
            if let assigned, assigned.id != p?.id { title += L("（现用：\(assigned.name)）") }
            let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(hostToggled(_:)))
            b.state = p != nil && assigned?.id == p?.id ? .on : .off
            b.isEnabled = p != nil
            b.lineBreakMode = .byTruncatingTail
            content = b
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            content.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === list { show() }
    }

    #if DEBUG
    func addForTests() { addProfile() }
    func removeForTests() { removeProfile() }
    func selectForTests(_ row: Int) { list.selectRowIndexes([row], byExtendingSelection: false); show() }
    func setLookForTests(theme id: String?, size s: Double?) {
        theme.selectItem(at: theme.itemArray.firstIndex { ($0.representedObject as? String) == id && id != nil } ?? 0)
        size.selectItem(at: size.itemArray.firstIndex { ($0.representedObject as? Double) == s && s != nil } ?? 0)
        lookChanged()
    }
    func renameForTests(_ s: String) { name.stringValue = s; update { $0.name = s } }
    var hostTitlesForTests: [String] { hostRows.map(\.title) }
    var triggersTitleForTests: String { triggers.title }
    #endif
}
