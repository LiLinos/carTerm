import AppKit
import SessionCore
import SSHControl

/// Flat global tabs list inside the right panel (technical-design.md §25.4):
/// top "在等你" section when non-empty -> flat online tabs (unshown before shown) ->
/// offline services grouped and dimmed at the bottom.
@MainActor
final class TabsListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    private enum Row {
        case section(String)
        case offlineHeader(AllTabsMerge.OfflineGroup)
        case tab(AllTabsMerge.Tab, isOffline: Bool)
    }

    private let filter = FlatSearchField()
    private let table = KeyTableView()
    private let empty = NSTextField(labelWithString: "")
    private var rows: [Row] = []
    private var observers: [NSObjectProtocol] = []

    override func loadView() {
        let v = SolidView()
        v.color = { $0.panel }

        filter.placeholderString = L("过滤标签页")
        filter.controlSize = .small
        filter.font = Fonts.ui
        filter.delegate = self

        table.addTableColumn(NSTableColumn(identifier: .init("tab")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.tableColumns[0].resizingMask = .autoresizingMask
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        table.onKey = { [weak self] e in self?.handleKey(e) ?? false }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        empty.font = Fonts.uiSmall
        empty.alignment = .center
        empty.isHidden = true

        for sub in [filter, scroll, empty] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            filter.topAnchor.constraint(equalTo: v.topAnchor, constant: 6),
            filter.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
            filter.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6).yielding(),
            scroll.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor).yielding(),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 28),
            empty.leadingAnchor.constraint(greaterThanOrEqualTo: scroll.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -12),
        ])
        view = v
        rebuild()

        for name in [AllTabs.didChange, Palette.didChange, SettingsStore.hostSettingsDidChange, HubWatch.didChange, Linked.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            })
        }
    }

    func focus() {
        view.window?.makeFirstResponder(table)
        if table.selectedRow < 0, let first = rows.firstIndex(where: { if case .tab = $0 { return true }; return false }) {
            table.selectRowIndexes([first], byExtendingSelection: false)
        }
    }

    func focusFilter() {
        view.window?.makeFirstResponder(filter)
        filter.currentEditor()?.selectAll(nil)
    }

    func rebuild() {
        let selectedID = selectedTab?.id
        let q = filter.stringValue.trimmingCharacters(in: .whitespaces)
        let snap = AllTabs.shared.snapshot

        func matches(_ tab: AllTabsMerge.Tab) -> Bool {
            guard !q.isEmpty else { return true }
            let host = tab.host.map(Machines.name) ?? ""
            let key = PaletteKey([tab.title, host, tab.serviceName, tab.directory, tab.program, tab.detail ?? ""].joined(separator: " "))
            return PaletteMatcher.score(q, key) != nil
        }

        let waiting = snap.waiting.filter(matches)
        let online = snap.online.filter(matches)
        let offlineGroups: [(AllTabsMerge.OfflineGroup, [AllTabsMerge.Tab])] = snap.offline.compactMap { g in
            let tabs = g.tabs.filter(matches)
            return tabs.isEmpty ? nil : (g, tabs)
        }

        var next: [Row] = []
        if !waiting.isEmpty {
            next.append(.section(L("在等你")))
            next.append(contentsOf: waiting.map { .tab($0, isOffline: false) })
        }
        if !online.isEmpty {
            if !waiting.isEmpty { next.append(.section(L("其他标签页"))) }
            next.append(contentsOf: online.map { .tab($0, isOffline: false) })
        }
        for (group, tabs) in offlineGroups {
            next.append(.offlineHeader(group))
            next.append(contentsOf: tabs.map { .tab($0, isOffline: true) })
        }
        rows = next
        table.reloadData()

        empty.stringValue = q.isEmpty ? L("没有打开的标签页") : L("没有匹配的标签页")
        empty.textColor = Palette.current.inPanel(Palette.current.secondaryText)
        empty.isHidden = !rows.isEmpty

        if let selectedID, let idx = rows.firstIndex(where: { if case .tab(let t, _) = $0 { return t.id == selectedID }; return false }) {
            table.selectRowIndexes([idx], byExtendingSelection: false)
        } else if !q.isEmpty, let first = rows.firstIndex(where: { if case .tab = $0 { return true }; return false }) {
            table.selectRowIndexes([first], byExtendingSelection: false)
        }
    }

    private var selectedTab: AllTabsMerge.Tab? {
        let r = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard rows.indices.contains(r), case .tab(let tab, _) = rows[r] else { return nil }
        return tab
    }

    private var windowController: MainWindowController? {
        view.window?.windowController as? MainWindowController
    }

    // MARK: Actions & keyboard

    @objc private func rowClicked() {
        let r = table.clickedRow
        guard rows.indices.contains(r), case .tab(let tab, let isOffline) = rows[r], !isOffline else { return }
        AllTabs.shared.open(tab, in: windowController)
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 36, 76: // Return, Enter
            if let tab = selectedTab { AllTabs.shared.open(tab, in: windowController) }
            return true
        case 53: // Esc
            if !filter.stringValue.isEmpty { filter.stringValue = ""; rebuild() }
            return true
        case 51: // Backspace
            if !filter.stringValue.isEmpty { filter.stringValue.removeLast(); rebuild(); return true }
            return false
        default:
            if e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               let ch = e.characters, ch.count == 1, let s = ch.unicodeScalars.first, s.value >= 0x21 && s.value < 0x7f {
                filter.stringValue += ch
                rebuild()
                return true
            }
            return false
        }
    }

    func controlTextDidChange(_ obj: Notification) { rebuild() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let tab = selectedTab ?? rows.lazy.compactMap({ if case .tab(let t, _) = $0 { return t }; return nil }).first {
                AllTabs.shared.open(tab, in: windowController)
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            focus()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            filter.stringValue = ""
            rebuild()
            return true
        default:
            return false
        }
    }

    // MARK: Table DataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row), case .tab = rows[row] else { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 38 }
        switch rows[row] {
        case .section: return 22
        case .offlineHeader: return 26
        case .tab: return 38
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        FlatRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .section(let title):
            let id = NSUserInterfaceItemIdentifier("tabSection")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TabSectionCell ?? TabSectionCell(id: id)
            cell.configure(title: title, mark: nil, isOffline: false)
            return cell
        case .offlineHeader(let group):
            let id = NSUserInterfaceItemIdentifier("tabSection")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TabSectionCell ?? TabSectionCell(id: id)
            let since = group.awaySince.map { L("不在线 · \(HubPopover.time($0)) 起") } ?? L("不在线")
            let mark = markForService(key: group.serviceKey, id: group.serviceID)
            cell.configure(title: "\(group.serviceName) · \(since)", mark: mark, isOffline: true)
            return cell
        case .tab(let tab, let isOffline):
            let id = NSUserInterfaceItemIdentifier("tabRow")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TabRowCell ?? TabRowCell(id: id)
            let mark = markForTab(tab)
            cell.configure(tab: tab, mark: mark, isOffline: isOffline) { [weak self] in
                guard let self, let wc = self.windowController else { return }
                AllTabs.shared.takeOverOffline(tab, in: wc)
            }
            return cell
        }
    }

    private func markForService(key: String, id: String) -> HostMark {
        if let m = Linked.shared.other(key: key) ?? Linked.shared.net?.service(id), Machines.target(key) == nil && key != Machines.mac {
            return HostMark(other: m)
        }
        return AppContext.shared.sign(key)
    }

    private func markForTab(_ tab: AllTabsMerge.Tab) -> HostMark {
        if let host = tab.host, host == Machines.mac || Machines.target(host) != nil {
            return AppContext.shared.sign(host)
        }
        return markForService(key: tab.serviceKey, id: tab.serviceID)
    }

    // MARK: Context Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === table.menu else { return }
        menu.removeAllItems()
        menu.autoenablesItems = false
        guard let tab = selectedTab, let wc = windowController else { return }

        if tab.reach == .offline {
            if let hangs = tab.hangs, hangs != .here, let host = tab.host, Machines.target(host) != nil {
                let title = hangs == .ssh ? L("重新打开") : L("接管")
                menu.addItem(BlockMenuItem(title: title) { AllTabs.shared.takeOverOffline(tab, in: wc) })
            } else {
                let i = NSMenuItem(title: L("只能留在原机器上"), action: nil, keyEquivalent: "")
                i.isEnabled = false
                menu.addItem(i)
            }
            return
        }

        let openTitle = tab.isOpenInVisibleWindow ? L("切换过去") : L("打开标签页")
        menu.addItem(BlockMenuItem(title: openTitle) { AllTabs.shared.open(tab, in: wc) })

        let openWin = AllTabs.shared.findWindowSession(tab.id)
        if let (w, s, isBg) = openWin, !isBg, s.canDetachFromWindow {
            menu.addItem(BlockMenuItem(title: L("从这个窗口移出")) { w.detach(s) })
        }

        // Move to another service ("迁移到")
        if let (w, s, _) = openWin {
            let takers = Linked.shared.takers(for: s), now = s.keptBy
            if !takers.isEmpty {
                let sub = NSMenu()
                for k in Machines.services where k == now || takers.contains(k) {
                    let item = BlockMenuItem(title: Machines.name(k)) { if k != now { Linked.shared.hand(s, to: k, in: w.window) } }
                    item.attributedTitle = Machines.title(k)
                    item.state = k == now ? .on : .off
                    sub.addItem(item)
                }
                let mi = NSMenuItem(title: L("迁移到"), action: nil, keyEquivalent: "")
                mi.submenu = sub
                menu.addItem(mi)
            }
        } else if !tab.isUnjoined, !tab.readOnly, let hangs = tab.hangs, hangs != .here, let host = tab.host, Machines.target(host) != nil {
            let takers = Machines.services.filter { k in
                guard k != tab.serviceKey else { return false }
                if k == Machines.mac { return true }
                guard let t = Machines.target(k) else { return false }
                return HubWatch.shared.away(t) == nil
            }
            if !takers.isEmpty {
                let sub = NSMenu()
                for k in takers {
                    let item = BlockMenuItem(title: Machines.name(k)) {
                        if k == Machines.mac {
                            AllTabs.shared.takeOverOffline(tab, in: wc)
                        } else if let known = Linked.shared.net?.known(tab.serviceID)?.tabs.first(where: { $0.id.caseInsensitiveCompare(tab.id) == .orderedSame }) {
                            let hItem = HubHandSheet.Item(id: tab.id, title: tab.title, machine: host, hangs: hangs, session: nil, known: known)
                            Task {
                                if let why = await Linked.shared.hand(hItem, from: tab.serviceKey, to: k), let win = wc.window {
                                    HubMove.tell(L("\(Machines.name(k)) 没有接过去"), why, in: win)
                                }
                            }
                        }
                    }
                    item.attributedTitle = Machines.title(k)
                    sub.addItem(item)
                }
                let mi = NSMenuItem(title: L("迁移到"), action: nil, keyEquivalent: "")
                mi.submenu = sub
                menu.addItem(mi)
            }
        }

        // Rename
        if let (_, s, _) = openWin {
            menu.addItem(BlockMenuItem(title: L("重命名…")) { [weak self] in self?.promptRename(current: s.givenName ?? s.plainTitle, onSave: { s.rename($0) }) })
        } else if tab.origin == .deviceTab, let s = DeviceTabs.shared.sessions.first(where: { $0.id.uuidString.lowercased() == tab.id }) {
            menu.addItem(BlockMenuItem(title: L("重命名…")) { [weak self] in self?.promptRename(current: s.givenName ?? s.plainTitle, onSave: { s.rename($0) }) })
        } else if !tab.isUnjoined, let uuid = UUID(uuidString: tab.id), Machines.target(tab.serviceKey) != nil {
            menu.addItem(BlockMenuItem(title: L("重命名…")) { [weak self] in
                self?.promptRename(current: tab.title) { newName in
                    ServerPrograms.shared.rename(uuid, to: newName, on: tab.serviceKey)
                }
            })
        }

        // Close
        menu.addItem(.separator())
        if let (w, s, _) = openWin {
            menu.addItem(BlockMenuItem(title: L("关闭标签页")) { w.close(s) })
        } else if tab.origin == .deviceTab, let s = DeviceTabs.shared.sessions.first(where: { $0.id.uuidString.lowercased() == tab.id }) {
            menu.addItem(BlockMenuItem(title: L("关闭标签页")) { DeviceTabs.shared.close(s) })
        } else if !tab.isUnjoined, let uuid = UUID(uuidString: tab.id), Machines.target(tab.serviceKey) != nil {
            menu.addItem(BlockMenuItem(title: L("关闭标签页")) { [weak self] in
                guard let win = self?.view.window else { return }
                let place = tab.host.map(Machines.name) ?? tab.serviceName
                let alert = NSAlert()
                alert.messageText = L("关闭 \(place) 上的“\(tab.title)”？")
                alert.informativeText = L("远端会话会直接结束。")
                alert.addButton(withTitle: L("关闭")).hasDestructiveAction = true
                alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
                alert.beginSheetModal(for: win) { resp in
                    guard resp == .alertFirstButtonReturn else { return }
                    MainActor.assumeIsolated { ServerPrograms.shared.end(uuid, on: tab.serviceKey) }
                }
            })
        }
    }

    private func promptRename(current: String, onSave: @escaping (String?) -> Void) {
        guard let win = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L("重命名标签页")
        alert.informativeText = L("留空则恢复自动取名。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = current
        alert.accessoryView = field
        alert.addButton(withTitle: L("好"))
        alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: win) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            MainActor.assumeIsolated { onSave(text.isEmpty ? nil : text) }
        }
    }
}

/// Section header row ("在等你", "其他标签页", or offline service header).
@MainActor
private final class TabSectionCell: NSTableCellView {
    private let mark = SignButton(side: 7)
    private let label = NSTextField(labelWithString: "")
    private var markWidth: NSLayoutConstraint!
    private var labelLeading: NSLayoutConstraint!

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        label.font = Fonts.uiSmall
        label.lineBreakMode = .byTruncatingTail
        for v in [mark, label] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        markWidth = mark.widthAnchor.constraint(equalToConstant: 0)
        labelLeading = label.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mark.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            markWidth,
            mark.heightAnchor.constraint(equalToConstant: 12),
            labelLeading,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding(),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    func configure(title: String, mark hostMark: HostMark?, isOffline: Bool) {
        mark.mark = hostMark
        mark.isAway = isOffline
        mark.isHidden = hostMark == nil
        markWidth.constant = hostMark == nil ? 0 : 12
        labelLeading.constant = hostMark == nil ? 0 : 5
        label.stringValue = title
        label.textColor = Palette.current.inPanel(Palette.current.secondaryText)
    }
}

/// Flat 2-line row for a single tab in the right-panel Tabs view.
@MainActor
private final class TabRowCell: NSTableCellView {
    private let mark = SignButton(side: 8)
    private let titleField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")
    private let statusDot = NSView()
    private let progressField = NSTextField(labelWithString: "")
    private let windowIcon = NSImageView()
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private var onAction: (() -> Void)?

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        titleField.font = Fonts.ui
        titleField.lineBreakMode = .byTruncatingTail
        subtitleField.font = Fonts.uiSmall
        subtitleField.lineBreakMode = .byTruncatingTail
        progressField.font = Fonts.monoDigits
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3.5

        windowIcon.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        actionButton.bezelStyle = .rounded
        actionButton.controlSize = .mini
        actionButton.font = Fonts.uiSmall
        actionButton.target = self
        actionButton.action = #selector(actionTapped)

        let trailing = NSStackView(views: [statusDot, progressField, windowIcon, actionButton])
        trailing.spacing = 5
        trailing.alignment = .centerY
        trailing.detachesHiddenViews = true
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for v in [mark, titleField, subtitleField, trailing] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mark.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            mark.widthAnchor.constraint(equalToConstant: 12),
            mark.heightAnchor.constraint(equalToConstant: 12),
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),
            titleField.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 6),
            titleField.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -6),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding(),
            trailing.centerYAnchor.constraint(equalTo: titleField.centerYAnchor),
            subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
            subtitleField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding(),
            subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 1),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    @objc private func actionTapped() { onAction?() }

    func configure(tab: AllTabsMerge.Tab, mark hostMark: HostMark, isOffline: Bool, onAction: @escaping () -> Void) {
        self.onAction = onAction
        let p = Palette.current
        mark.mark = hostMark
        mark.isAway = isOffline
        titleField.stringValue = tab.title
        titleField.textColor = isOffline ? p.inPanel(p.secondaryText) : p.inPanel(p.text)

        // Subtitle: waiting/error detail takes priority; else machine · keeper · directory/program.
        if !isOffline, let state = tab.state, state == .blocked || state == .error {
            let head = tab.words ?? (state == .blocked ? L("在等你") : L("出错了"))
            let text = tab.detail.flatMap { $0.isEmpty ? nil : L("\(head)：\(DisplayText.oneLine($0, limit: 60))") } ?? head
            subtitleField.stringValue = text
            subtitleField.textColor = state == .blocked ? p.warn : p.bad
        } else {
            let hostName = tab.host.map(Machines.name)
            let showHost = hostName != nil && hostName != tab.title ? hostName : nil
            let showKeeper: String? = {
                if tab.origin == .deviceTab { return L("设备上开的") }
                if tab.isInBackgroundWindow { return L("后台窗口") }
                if tab.serviceKey != (tab.host ?? Machines.mac) { return tab.serviceName }
                if showHost == nil && tab.serviceName != tab.title { return tab.serviceName }
                return nil
            }()
            let place = !tab.directory.isEmpty ? SessionViewController.shortPath(tab.directory) : (!tab.program.isEmpty && tab.program != tab.title ? tab.program : nil)
            let shownNote = tab.shownElsewhere ? L("正在别处显示") : nil
            subtitleField.stringValue = [showHost, showKeeper, place, shownNote].compactMap { $0 }.joined(separator: " · ")
            subtitleField.textColor = p.inPanel(p.secondaryText)
        }

        // Trailing indicators / offline action button
        if isOffline {
            statusDot.isHidden = true
            progressField.isHidden = true
            windowIcon.isHidden = true
            if let hangs = tab.hangs, hangs != .here, let host = tab.host, Machines.target(host) != nil {
                actionButton.title = hangs == .ssh ? L("重新打开") : L("接管")
                actionButton.isHidden = false
            } else {
                actionButton.isHidden = true
            }
        } else {
            actionButton.isHidden = true
            let dotColor: NSColor? = {
                switch tab.state {
                case .blocked?: return p.warn
                case .error?: return p.bad
                case .done?, .attention?: return p.accent2
                case .working?: return tab.progress == nil ? p.accent : nil
                default: return nil
                }
            }()
            statusDot.isHidden = dotColor == nil
            statusDot.layer?.backgroundColor = (dotColor ?? .clear).cgColor
            if let prog = tab.progress, prog >= 0 {
                progressField.stringValue = "\(prog)%"
                progressField.textColor = p.inPanel(p.secondaryText)
                progressField.isHidden = false
            } else {
                progressField.isHidden = true
            }
            windowIcon.isHidden = !tab.isOpenInVisibleWindow
            windowIcon.contentTintColor = p.inPanel(p.secondaryText)
            windowIcon.toolTip = L("已在这个 Mac 的窗口中打开")
        }

        let tipParts = [tab.title, subtitleField.stringValue.isEmpty ? nil : subtitleField.stringValue, tab.readOnly ? L("只读（红色机器）") : nil].compactMap { $0 }
        toolTip = tipParts.joined(separator: "\n")
    }
}
