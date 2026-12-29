import AppKit
import SessionCore
import SSHControl

/// Right panel: hosts from ~/.ssh/config (technical-design.md §5.5) and connections saved in
/// carTerm (§5.10). Double-click or Return opens a tab; typing filters; Return on text with
/// `@` (user@host:port, an ssh command line) connects without saving.
@MainActor
final class SessionsPanelViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    var onConnect: ((SSHTarget) -> Void)?
    var onOpenLocal: (() -> Void)?
    /// Row id of the pinned "本机" entry.
    static let localRow = "\u{0}local"
    var onEditSettings: ((String) -> Void)?
    /// A tab for a program that the host keeps (§23.7).
    var onOpenThere: ((SSHTarget, UUID) -> Void)?
    /// The host of the tab in front (nil: this Mac, or no tab): what the header's settings
    /// button means when no host is selected in the list.
    var currentHost: (() -> String?)?

    private let filter = FlatSearchField()
    private let table = KeyTableView()
    private var allHosts: [String] = []
    private var shown: [String] = []
    private var summaries: [String: String] = [:]
    /// The row menu's 编辑连接… / 在 … 中编辑… and 删除连接…, set per host (§5.5).
    private var stillItem: NSMenuItem!
    private var editItem: NSMenuItem!
    private var deleteItem: NSMenuItem!
    /// Modification dates of the ssh config files when the list was last read (§5.5).
    private var configStamp: [String: Date] = [:]
    private var configFiles: [String] = []
    /// 在 ~/.ssh/config 中编辑…: open this file at this line in an editor.
    var onEditConfig: ((String, Int) -> Void)?
    private var observers: [NSObjectProtocol] = []

    private(set) var header: PanelHeader!

    override func loadView() {
        let v = SolidView()
        v.color = { $0.panel }
        header = PanelHeader(title: L("会话"), buttons: [
            PanelHeader.iconButton("plus", L("新建连接…"), target: self, action: #selector(newConnectionTapped)),
            PanelHeader.iconButton("gearshape", L("会话设置…"), target: self, action: #selector(menuSettings)),
            PanelHeader.iconButton("arrow.clockwise", L("重新读取 ~/.ssh/config"), target: self, action: #selector(reloadTapped)),
        ])

        filter.placeholderString = L("过滤，或输入 user@host:port 回车连接")
        filter.controlSize = .small
        filter.font = Fonts.ui
        filter.delegate = self

        table.addTableColumn(NSTableColumn(identifier: .init("host")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.tableColumns[0].resizingMask = .autoresizingMask
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let menu = NSMenu()
        menu.addItem(withTitle: L("连接（新标签页）"), action: #selector(menuConnect), keyEquivalent: "").target = self
        stillItem = menu.addItem(withTitle: L("还在服务器上运行的"), action: nil, keyEquivalent: "")
        menu.addItem(withTitle: L("会话设置…"), action: #selector(menuSettings), keyEquivalent: "").target = self
        editItem = menu.addItem(withTitle: L("编辑连接…"), action: #selector(menuEdit), keyEquivalent: "")
        editItem.target = self
        deleteItem = menu.addItem(withTitle: L("删除连接…"), action: #selector(menuDelete), keyEquivalent: "")
        deleteItem.target = self
        menu.delegate = self
        let colors = NSMenu()
        let none = colors.addItem(withTitle: L("无"), action: #selector(menuColor(_:)), keyEquivalent: "")
        none.target = self
        colors.addItem(.separator())
        for c in HostColor.allCases {
            let item = colors.addItem(withTitle: c.title, action: #selector(menuColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c.rawValue
            item.image = Self.swatch(c.nsColor)
        }
        let colorItem = menu.addItem(withTitle: L("标记颜色"), action: nil, keyEquivalent: "")
        colorItem.submenu = colors
        menu.addItem(.separator())
        menu.addItem(withTitle: L("拷贝别名"), action: #selector(menuCopy), keyEquivalent: "").target = self
        table.menu = menu
        table.onKey = { [weak self] e in self?.key(e) ?? false }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        for sub in [header, filter, scroll] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: v.topAnchor),
            header.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            filter.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            filter.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
            filter.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6).yielding(),
            scroll.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor).yielding(),
        ])
        view = v
        reload()
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: ServerPrograms.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.showStillThere() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: Palette.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.table.reloadData() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: SettingsStore.hostSettingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.table.reloadData() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: AppContext.containersDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.allHosts = AppContext.shared.hostAliases()
                self.applyFilter()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: SettingsStore.savedHostsDidChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.summaries = [:]; self?.reload() } })
    }

    func reload() {
        // An edited ssh config may describe a host differently: its summary is read again.
        configFiles = AppContext.shared.configFiles()
        let stamp = Self.stamp(configFiles)
        if stamp != configStamp { configStamp = stamp; summaries = [:] }
        allHosts = AppContext.shared.hostAliases()
        applyFilter()
        loadSummaries()
        AppContext.shared.refreshContainers()
    }

    /// Reads the list again if an ssh config file changed since (file dates only).
    func refreshIfConfigChanged() {
        if Self.stamp(configFiles) != configStamp { reload() }
    }

    private static func stamp(_ files: [String]) -> [String: Date] {
        var out: [String: Date] = [:]
        for f in files {
            out[f] = (try? FileManager.default.attributesOfItem(atPath: f)[.modificationDate] as? Date) ?? .distantPast
        }
        return out
    }

    /// `user@host` for each alias via `ssh -G` (cheap, local only), shown dimmed.
    private func loadSummaries() {
        let registry = AppContext.shared.registry!
        for alias in allHosts where summaries[alias] == nil && !alias.hasPrefix(ContainerRef.namePrefix) {
            guard let t = AppContext.shared.target(for: alias) else { continue }
            summaries[alias] = ""
            if let s = DemoMode.summary(alias) { summaries[alias] = s; continue }
            Task { [weak self] in
                let s = await registry.effectiveConfig(for: t)?.summary ?? ""
                self?.summaries[alias] = s
                if let i = self?.shown.firstIndex(of: alias) {
                    self?.table.reloadData(forRowIndexes: [i], columnIndexes: [0])
                }
            }
        }
    }

    func focus() {
        view.window?.makeFirstResponder(table)
        if table.selectedRow < 0 && !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    /// Over a maximised terminal: a few letters and Return connect.
    func focusFilter() { view.window?.makeFirstResponder(filter) }

    private func applyFilter() {
        let q = filter.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let selected = selectedAlias
        // 本机 matches in either language.
        let local = q.isEmpty || (L("本机").lowercased() + " 本机 this mac local localhost").contains(q) ? [Self.localRow] : []  // l10n: ignore
        shown = local + (q.isEmpty ? allHosts : allHosts.filter {
            $0.lowercased().contains(q) || (summaries[$0] ?? "").lowercased().contains(q)
                || (AppContext.shared.container(named: $0)?.summary.lowercased().contains(q) ?? false)
        })
        table.reloadData()
        if let selected, let i = shown.firstIndex(of: selected) {
            table.selectRowIndexes([i], byExtendingSelection: false)
        } else if !shown.isEmpty && !q.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
        }
    }

    private var selectedAlias: String? {
        let r = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        return r >= 0 && r < shown.count ? shown[r] : nil
    }

    private func connect(_ alias: String) {
        if alias == Self.localRow { onOpenLocal?(); return }
        if let t = AppContext.shared.target(for: alias) { onConnect?(t) } else { NSSound.beep() }
    }

    // MARK: Keyboard: Return connects, typing filters, Esc clears

    private func key(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 36, 76: // Return, Enter
            if let a = selectedAlias { connect(a) }
            return true
        case 53: // Esc
            if !filter.stringValue.isEmpty { filter.stringValue = ""; applyFilter() }
            return true
        default:
            break
        }
        if e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let ch = e.characters, ch.count == 1, let s = ch.unicodeScalars.first,
           s.value >= 0x21 && s.value < 0x7f {
            filter.stringValue += ch
            applyFilter()
            return true
        }
        if e.keyCode == 51, !filter.stringValue.isEmpty { // Backspace edits the filter
            filter.stringValue.removeLast()
            applyFilter()
            return true
        }
        return false
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    /// Session sources: this Mac, SSH hosts, containers (§5.11); a small gap between them.
    private static let groupGap: CGFloat = 9

    private func group(_ id: String) -> Int {
        id == Self.localRow ? 0 : id.hasPrefix(ContainerRef.namePrefix) ? 2 : 1
    }

    private func startsGroup(_ row: Int) -> Bool {
        row > 0 && row < shown.count && group(shown[row]) != group(shown[row - 1])
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tableView.rowHeight + (startsGroup(row) ? Self.groupGap : 0)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = FlatRowView()
        v.groupGap = startsGroup(row) ? Self.groupGap : 0
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("host")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? HostCell ?? HostCell(id: id)
        cell.topInset = startsGroup(row) ? Self.groupGap : 0
        if shown[row] == Self.localRow {
            cell.configure(alias: L("本机"), summary: DemoMode.localName, symbol: "laptopcomputer")
        } else if let c = AppContext.shared.container(named: shown[row]) {
            // Containers (§5.11): name, image and whether it runs.
            cell.configure(alias: c.ref.name, summary: "\(c.summary) · \(c.running ? L("运行中") : L("已停止"))",
                           mark: AppContext.shared.hostMark(shown[row]))
        } else {
            cell.configure(alias: shown[row], summary: summaries[shown[row]] ?? "", mark: AppContext.shared.hostMark(shown[row]))
        }
        return cell
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0, let a = selectedAlias else { return }
        connect(a)
    }

    // MARK: Filter field

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let q = filter.stringValue.trimmingCharacters(in: .whitespaces)
            if let a = selectedAlias ?? shown.first, !q.contains("@") {
                connect(a)
            } else if !q.isEmpty {
                quickConnect(q)
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            focus()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            filter.stringValue = ""
            applyFilter()
            return true
        default:
            return false
        }
    }

    #if DEBUG
    func setFilterForTests(_ q: String) { filter.stringValue = q; applyFilter() }
    var shownForTests: [String] { shown }
    var tableForTests: NSTableView { table }
    var filterForTests: NSTextField { filter }
    /// The row menu as it would show for the selected row: title and visibility of each item.
    func rowMenuForTests() -> [(title: String, hidden: Bool, enabled: Bool)] {
        guard let m = table.menu else { return [] }
        menuNeedsUpdate(m)
        return m.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.isHidden, validateMenuItem($0)) }
    }
    func editForTests() { menuEdit() }
    #endif

    /// ⌘F with the sessions panel focused.
    @objc func terminalFind(_ sender: Any?) {
        view.window?.makeFirstResponder(filter)
        filter.currentEditor()?.selectAll(nil)
    }

    // MARK: Menu

    @objc private func reloadTapped() { summaries = [:]; reload() }

    // MARK: Connections created in carTerm (§5.10)

    private func isSaved(_ name: String) -> Bool {
        AppContext.shared.settings.savedHosts.contains { $0.name == name }
    }

    /// `user@host[:port]` or a pasted ssh command: connect now, without saving. Anything the
    /// parser or validation rejects opens the dialog prefilled instead.
    func quickConnect(_ text: String) {
        guard let h = QuickConnect.parse(text)?.normalized, (try? h.validate()) != nil,
              !AppContext.shared.configAliases().contains(h.name) else {
            newConnection(prefill: QuickConnect.parse(text))
            return
        }
        if !isSaved(h.name) { AppContext.shared.rememberTransient(h) }
        filter.stringValue = ""
        applyFilter()
        connect(h.name)
    }

    @objc private func newConnectionTapped() { newConnection() }

    func newConnection() { newConnection(prefill: nil) }

    private func newConnection(prefill: SavedHost?) {
        guard let window = view.window else { return }
        ConnectionSheet.present(in: window, prefill: prefill) { [weak self] h, connect in
            if connect { self?.connect(h.name) }
        }
    }

    /// 编辑连接… for a connection saved in carTerm; for a host of the ssh config, its `Host`
    /// line in an editor (carTerm does not write that file, §5.5).
    @objc private func menuEdit() {
        guard let a = selectedAlias else { return }
        if let h = AppContext.shared.settings.savedHosts.first(where: { $0.name == a }) {
            if let window = view.window { ConnectionSheet.present(in: window, editing: h) { _, _ in } }
        } else if let loc = configLocation(a) {
            onEditConfig?(loc.path, loc.line)
        }
    }

    private func configLocation(_ alias: String) -> (path: String, line: Int)? {
        guard alias != Self.localRow, !alias.hasPrefix(ContainerRef.namePrefix) else { return nil }
        return AppContext.shared.configLocation(of: alias)
    }

    /// Fits the row menu to the host it is for: a saved connection can be edited and deleted
    /// here, a host of the ssh config edited in its file, 本机 and containers neither.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === table.menu else { return }
        let a = selectedAlias
        let saved = a.map(isSaved) ?? false
        let loc = saved ? nil : a.flatMap(configLocation)
        editItem.title = loc.map { L("在 \(($0.path as NSString).abbreviatingWithTildeInPath) 中编辑…") } ?? L("编辑连接…")
        editItem.isHidden = !saved && loc == nil
        deleteItem.isHidden = !saved
        showStillThere()
        // As it was when the host was asked last; what it says now follows.
        if let t = a.flatMap(AppContext.shared.target(for:)), ServerPrograms.shared.found[t] != nil { Task { await ServerPrograms.shared.refresh(t) } }
    }

    /// Programs that the host keeps and no tab here shows (§23.7).
    private func showStillThere() {
        let t = selectedAlias.flatMap(AppContext.shared.target(for:))
        let left = t.map(ServerPrograms.shared.left(on:)) ?? []
        stillItem.isHidden = left.isEmpty
        let m = NSMenu()
        for x in left {
            let i = m.addItem(withTitle: x.title.isEmpty ? x.program : x.title, action: #selector(menuStillThere(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = x.id
            i.subtitle = [x.directory, L("\(Date(timeIntervalSince1970: x.started).formatted(.relative(presentation: .named)))打开"), x.shown ? L("在别处打开着") : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
        stillItem.submenu = m
    }
    @objc private func menuStillThere(_ sender: NSMenuItem) {
        guard let t = selectedAlias.flatMap(AppContext.shared.target(for:)), let id = (sender.representedObject as? String).flatMap(UUID.init) else { return }
        onOpenThere?(t, id)
    }

    @objc private func menuDelete() {
        guard let a = selectedAlias, isSaved(a), let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L("删除连接“\(a)”？")
        alert.informativeText = L("它的颜色标记、会话设置、端口转发、收藏目录和存下的密码也会一并删除。已打开的标签页不受影响。")
        alert.addButton(withTitle: L("删除")).hasDestructiveAction = true
        alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            AppContext.shared.settings.removeHost(named: a)
            AppContext.shared.passwords.remove(a)
        }
    }
    @objc private func menuConnect() { if let a = selectedAlias { connect(a) } }
    /// 会话设置…, from a row's menu or the header's gear. The gear used to do nothing unless a
    /// host was selected in the list (the author: it would not open): without a selection it
    /// now means the host of the tab in front, and says so when there is no host at all.
    @objc private func menuSettings() {
        let fromMenu = table.clickedRow >= 0
        if let a = selectedAlias, a != Self.localRow { onEditSettings?(a); return }
        if !fromMenu, let a = currentHost?() { onEditSettings?(a); return }
        guard !fromMenu, let w = view.window else { return }
        let a = NSAlert()
        a.messageText = L("先选一台主机")
        a.informativeText = L("会话设置是每台主机各自的（连接后自动执行的命令、tmux 集成、远端 LANG）。在会话列表里选中一台主机，或者切到连着主机的标签页，再点这个按钮。本机没有会话设置。")
        a.addButton(withTitle: L("好"))
        a.beginSheetModal(for: w)
    }
    /// Sets the clicked host's colour tag (representedObject nil = none).
    @objc private func menuColor(_ sender: NSMenuItem) {
        guard let a = selectedAlias, a != Self.localRow else { return }
        let store = AppContext.shared.settings
        var h = store.hostSettings(for: a)
        h.color = (sender.representedObject as? String).flatMap(HostColor.init(rawValue:))
        store.setHostSettings(h, for: a)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(menuDelete) {
            return selectedAlias.map(isSaved) ?? false
        }
        if item.action == #selector(menuEdit) {
            guard let a = selectedAlias else { return false }
            return isSaved(a) || configLocation(a) != nil
        }
        guard item.action == #selector(menuColor(_:)) else { return true }
        guard let a = selectedAlias, a != Self.localRow else { item.state = .off; return false }
        let current = AppContext.shared.settings.hostSettings(for: a).color?.rawValue
        item.state = (item.representedObject as? String) == current ? .on : .off
        return true
    }

    static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }

    @objc private func menuCopy() {
        guard let a = selectedAlias else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(a, forType: .string)
    }
}

/// Alias on the left, dimmed `user@host` on the right.
@MainActor
final class HostCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private var centres: [NSLayoutConstraint] = []
    /// A group's first row is taller: keep the content in its lower part.
    var topInset: CGFloat = 0 { didSet { centres.forEach { $0.constant = topInset / 2 } } }

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        name.font = Fonts.ui
        name.lineBreakMode = .byTruncatingTail
        detail.font = Fonts.uiSmall
        detail.lineBreakMode = .byTruncatingHead
        detail.alignment = .right
        name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for v in [icon, name, detail] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        centres = [icon, name, detail].map { $0.centerYAnchor.constraint(equalTo: centerYAnchor) }
        NSLayoutConstraint.activate(centres + [
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8).yielding(),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func configure(alias: String, summary: String, symbol: String? = nil, mark: HostMark? = nil) {
        icon.image = mark?.image(8, in: NSSize(width: 14, height: 14))
            ?? symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .regular)) }
        name.stringValue = alias
        toolTip = summary.isEmpty ? alias : "\(alias)\n\(summary)"
        let p = Palette.current
        name.textColor = p.inPanel(p.text)
        // An attributed value replaces the field's own truncation and alignment: set them here.
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingHead
        para.alignment = .right
        detail.attributedStringValue = NSAttributedString(string: summary, attributes: [.font: Fonts.uiSmall, .foregroundColor: p.inPanel(p.secondaryText),
                                                                         .paragraphStyle: para])
        icon.contentTintColor = mark == nil ? p.inPanel(p.secondaryText) : nil
    }
}

/// Table/outline views that offer key events to a handler first.
@MainActor
final class KeyTableView: NSTableView {
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

@MainActor
final class KeyOutlineView: NSOutlineView {
    var onKey: ((NSEvent) -> Bool)?

    /// The arrows in the grey of the icons: AppKit's own are the brightest thing in the panel.
    override func makeView(withIdentifier id: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        let v = super.makeView(withIdentifier: id, owner: owner)
        if id == NSOutlineView.disclosureButtonIdentifier, let b = v as? NSButton {
            let size = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            b.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(size)
            b.alternateImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(size)
            b.contentTintColor = Palette.current.inPanel(Palette.current.secondaryText)
        }
        return v
    }

    /// A drag is over the outline (ours or from Finder). Hovering a folder during a drag
    /// must not spring-load it open; the drop highlight is enough (author, M4).
    private(set) var isDragDestination = false

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isDragDestination = true
        return super.draggingEntered(sender)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDragDestination = false
        super.draggingExited(sender)
    }
    // NSOutlineView does not implement draggingEnded: (only NSDraggingDestination declares
    // it). AppKit sends it because we do; forwarding to super unconditionally raised
    // "unrecognized selector" and crashed at the end of a drag (M4).
    override func draggingEnded(_ sender: any NSDraggingInfo) {
        isDragDestination = false
        if NSOutlineView.instancesRespond(to: #selector(NSDraggingDestination.draggingEnded(_:))) {
            super.draggingEnded(sender)
        }
    }
    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        isDragDestination = false
        super.concludeDragOperation(sender)
    }
    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}
