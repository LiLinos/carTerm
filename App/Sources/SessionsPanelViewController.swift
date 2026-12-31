import AppKit
import SessionCore
import SSHControl

/// Right panel, the machines (technical-design.md §23.11): this Mac, hosts from ~/.ssh/config
/// (§5.5), connections saved in carTerm (§5.10) and containers. Double-click or Return opens a
/// tab; typing filters; Return on text with `@` (user@host:port, an ssh command line) connects
/// without saving.
@MainActor
final class SessionsPanelViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    var onConnect: ((SSHTarget) -> Void)?
    var onOpenLocal: (() -> Void)?
    /// That of the tab in front: what the header's settings button means when none is
    /// selected in the list.
    var currentMachine: (() -> String)?

    private let filter = FlatSearchField()
    private let table = KeyTableView()
    private var allHosts: [String] = []
    private var shown: [String] = []
    private var summaries: [String: String] = [:]
    /// Modification dates of the ssh config files when the list was last read (§5.5).
    private var configStamp: [String: Date] = [:]
    private var configFiles: [String] = []
    private var observers: [NSObjectProtocol] = []

    private(set) var header: PanelHeader!

    override func loadView() {
        let v = SolidView()
        v.color = { $0.panel }
        header = PanelHeader(title: L("机器"), buttons: [
            PanelHeader.iconButton("plus", L("新建连接…"), target: self, action: #selector(newConnectionTapped)),
            PanelHeader.iconButton("gearshape", L("机器设置…"), target: self, action: #selector(settingsTapped)),
        ])

        filter.placeholderString = L("过滤，或输入 user@host 回车连接")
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
        menu.delegate = self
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
        ) { [weak self] _ in MainActor.assumeIsolated { self?.countSoon() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: Hub.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.table.reloadData() } })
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
            summaries[alias] = t.page?.short ?? ""
            if let s = DemoMode.summary(alias) { summaries[alias] = s; continue }
            guard t.isSSH else { continue }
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
        // This Mac matches in either language.
        let local = q.isEmpty || "这台 mac 本机 this mac local localhost \(DemoMode.localName.lowercased())".contains(q) ? [Machines.mac] : []  // l10n: ignore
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
        if alias == Machines.mac { onOpenLocal?(); return }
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

    /// Containers (§5.11) after a small gap.
    private static let groupGap: CGFloat = 9

    private func startsGroup(_ row: Int) -> Bool {
        row > 0 && row < shown.count && Machines.isContainer(shown[row]) && !Machines.isContainer(shown[row - 1])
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
        let key = shown[row], c = AppContext.shared.container(named: key)
        // Of a container its image and whether it runs; what this Mac is called.
        cell.configure(key, detail: key == Machines.mac ? DemoMode.localName : c.map { "\($0.summary) · \($0.running ? L("运行中") : L("已停止"))" } ?? summaries[key] ?? "")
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
    func countForTests() { showCounts() }
    /// The row menu as it would show for the selected row: title and visibility of each item.
    func rowMenuForTests() -> [(title: String, hidden: Bool, enabled: Bool)] {
        guard let m = table.menu else { return [] }
        menuNeedsUpdate(m)
        return m.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.isHidden, $0.isEnabled) }
    }
    #endif

    /// ⌘F with the sessions panel focused.
    @objc func terminalFind(_ sender: Any?) {
        view.window?.makeFirstResponder(filter)
        filter.currentEditor()?.selectAll(nil)
    }

    // MARK: Menu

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
        MachineSettings.presentNew(in: window, prefill: prefill) { [weak self] h in self?.connect(h.name) }
    }

    /// The machine's own menu, and what is done to its row.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === table.menu else { return }
        menu.removeAllItems()
        menu.autoenablesItems = false
        guard let key = selectedAlias, let w = view.window?.windowController as? MainWindowController else { return }
        // Taken out of a menu of their own.
        let its = Machines.menu(key, in: w)
        while let i = its.items.first { its.removeItem(i); menu.addItem(i) }
        let color = NSMenuItem(title: L("标记颜色"), action: nil, keyEquivalent: "")
        color.submenu = colors(of: key)
        menu.insertItem(color, at: 3)
        guard key != Machines.mac else { return }
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem(title: L("拷贝名字")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Machines.name(key), forType: .string)
        })
        if isSaved(key) { menu.addItem(BlockMenuItem(title: L("删除…")) { [weak self] in self?.delete(key) }) }
        // As it was when the host was asked last; what it says now follows.
        if let t = Machines.target(key), ServerPrograms.shared.found[t] != nil { Task { await ServerPrograms.shared.refresh(t) } }
    }

    private func colors(of key: String) -> NSMenu {
        let m = NSMenu(), store = AppContext.shared.settings, now = store.hostSettings(for: key).color
        for c in [nil] + HostColor.allCases.map(Optional.some) {
            let i = BlockMenuItem(title: c?.title ?? L("自动")) {
                var h = store.hostSettings(for: key)
                h.color = c
                store.setHostSettings(h, for: key)
            }
            if let c {
                let t = NSMutableAttributedString(string: "●  ", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: c.nsColor])
                t.append(.init(string: c.title, attributes: [.font: NSFont.menuFont(ofSize: 0)]))
                i.attributedTitle = t
            }
            i.state = c == now ? .on : .off
            m.addItem(i)
        }
        return m
    }

    // MARK: How many sessions

    private var countPending = false
    /// Tabs come and go in many places, several at once.
    func countSoon() {
        guard !countPending else { return }
        countPending = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.countPending = false; self?.showCounts() } }
    }
    private func showCounts() {
        table.enumerateAvailableRowViews { [shown] v, row in
            if row < shown.count { (v.view(atColumn: 0) as? HostCell)?.show(count: Machines.count(on: shown[row])) }
        }
    }

    private func delete(_ a: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L("删除连接“\(a)”？")
        let isPage = Machines.target(a)?.page != nil
        alert.informativeText = [isPage ? L("它的设置、端口转发和收藏一起删除。开着的标签页会断开，那边的程序照常运行。") : L("它的设置、端口转发、收藏和存下的密码一起删除，开着的标签页不受影响。"),
                                 Hub.shared.host == a ? L("后台回到这台 Mac。") : nil].compactMap(\.self).joined(separator: "\n")
        alert.addButton(withTitle: L("删除")).hasDestructiveAction = true
        alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            AppContext.shared.remove(a)
        }
    }
    /// The header's gear: the machine selected in the list, else that of the tab in front.
    @objc private func settingsTapped() {
        guard let w = view.window?.windowController as? MainWindowController else { return }
        w.editMachine(selectedAlias ?? currentMachine?() ?? Machines.mac)
    }

}

/// Mark and name on the left, "后台" on the one that has it; the dimmed address and the number
/// of its sessions on the right.
@MainActor
final class HostCell: NSTableCellView {
    private let mark = HostMarkView()
    private let name = NSTextField(labelWithString: "")
    private let chip = HubChip()
    private let detail = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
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
        count.font = Fonts.monoDigits
        count.alignment = .right
        name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentHuggingPriority(.defaultLow, for: .horizontal)
        chip.onClick = { [weak self] in if let self { HubPopover.show(from: self.chip) } }
        let left = NSStackView(views: [mark, name, chip])
        left.spacing = 6
        left.setCustomSpacing(8, after: name)
        for v in [left, detail, count] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        centres = [left, detail, count].map { $0.centerYAnchor.constraint(equalTo: centerYAnchor) }
        NSLayoutConstraint.activate(centres + [
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mark.widthAnchor.constraint(equalToConstant: 14),
            mark.heightAnchor.constraint(equalToConstant: 14),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: count.leadingAnchor, constant: -4).yielding(),
            count.widthAnchor.constraint(equalToConstant: 18),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding(),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(count n: Int) {
        let s = n > 0 ? "\(n)" : ""
        guard count.stringValue != s else { return }
        count.stringValue = s
        count.toolTip = n > 0 ? L("\(n) 个会话") : nil
    }

    func configure(_ key: String, detail summary: String) {
        mark.mark = AppContext.shared.hostMark(key)
        name.stringValue = Machines.name(key)
        chip.isHidden = Hub.shared.key != key
        chip.needsDisplay = true
        show(count: Machines.count(on: key))
        toolTip = summary.isEmpty ? name.stringValue : "\(name.stringValue)\n\(summary)"
        let p = Palette.current
        name.textColor = p.inPanel(p.text)
        count.textColor = p.inPanel(p.text)
        detail.textColor = p.inPanel(p.secondaryText)
        self.summary = summary
        needsLayout = true
    }

    private var summary = ""
    /// The user goes first when there is no room for all of it.
    override func layout() {
        super.layout()
        let left = chip.isHidden ? name : chip
        let room = detail.frame.maxX - convert(NSPoint(x: left.bounds.maxX, y: 0), from: left).x - 8
        let whole = (summary as NSString).size(withAttributes: [.font: Fonts.uiSmall]).width + 4 <= room
        let s = whole ? summary : summary.split(separator: "@", maxSplits: 1).last.map(String.init) ?? ""
        if detail.stringValue != s { detail.stringValue = s }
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
