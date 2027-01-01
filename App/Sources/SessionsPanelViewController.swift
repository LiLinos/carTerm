import AppKit
import SessionCore
import SSHControl

/// Right panel, the machines (technical-design.md §23.11): this Mac, hosts from ~/.ssh/config
/// (§5.5), connections saved in carTerm (§5.10) and containers. Double-click or Return opens a
/// tab; typing filters; Return on text with `@` (user@host:port, an ssh command line) connects
/// without saving. Where this Mac uses the services of other machines (§23.14) those that keep
/// tabs come first, under "后台", and each of the others says who keeps its tabs.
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
    /// In groups with their names: the services, the machines, the containers.
    private var isGrouped = false
    /// The last rows, where there are any: the devices that get in (§23.14), each in a row of
    /// its own. No machines: their keys are no names that a machine can have.
    private static func key(_ d: Linked.Device) -> String { "\u{1}" + d.id }
    private static func isDevice(_ key: String) -> Bool { key.hasPrefix("\u{1}") }
    private var devices: [Linked.Device] = []
    private func device(_ key: String) -> Linked.Device? { devices.first { Self.key($0) == key } }
    /// The services of the network that this Mac does not use (§23.14 图 3): those on a machine
    /// here, by that machine; the others have rows of their own (`Linked.key(other:)`).
    private var unused: [String: LinkedNet.Member] = [:]
    private var others: [LinkedNet.Member] = []
    private var unusedNow: [String: LinkedNet.Member] { Dictionary(allHosts.compactMap { k in Linked.shared.unused(on: k).map { (k, $0) } }, uniquingKeysWith: { a, _ in a }) }
    private var delays: Timer?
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
        ) { [weak self] _ in MainActor.assumeIsolated { self?.applyFilter() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: HubWatch.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.table.reloadData() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: Linked.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Who is in the network, on which machines, and which of them are there.
                if Linked.shared.others != self.others || self.unusedNow != self.unused || (self.isGrouped && Linked.shared.everyDevice != self.devices) {
                    self.applyFilter()
                } else if !self.others.isEmpty { self.table.reloadData() }
            }
        })
        // How far away they are, while somebody can see it.
        delays = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.measure() } }
        delays?.tolerance = 5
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
        others = Linked.shared.others
        isGrouped = !Linked.shared.isSingle
        // The services are those of the network's list: one on a machine here is that machine's
        // row, one that this Mac has no machine for gets a row by what it calls itself.
        unused = unusedNow
        let strangers = others.filter { m in !unused.values.contains(m) && (q.isEmpty || m.name.lowercased().contains(q)) }.map(Linked.key(other:))
        if isGrouped { shown = [0, 1, 2].flatMap { kind in shown.filter { self.kind($0) == kind } + (kind == 0 ? strangers : []) } }
        devices = isGrouped && q.isEmpty ? Linked.shared.everyDevice : []
        shown += devices.map(Self.key)
        table.reloadData()
        measure()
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
        guard !Self.isDevice(alias) else { return }
        // No machine here to connect to: what is known of it.
        if Linked.shared.other(key: alias) != nil {
            if let i = shown.firstIndex(of: alias), let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? HostCell { cell.showService() }
            return
        }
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

    /// Containers (§5.11) after a small gap; the groups with names (§23.14) after a larger one
    /// that has the name.
    private static let groupGap: CGFloat = 9, headGap: CGFloat = 26

    /// 0: a service of the network, or this Mac; 1: another machine; 2: a container; 3: a device.
    private func kind(_ key: String) -> Int {
        Self.isDevice(key) ? 3 : Hub.shared.keeps(key) || unused[key] != nil || Linked.shared.other(key: key) != nil ? 0 : Machines.isContainer(key) ? 2 : 1
    }

    private func startsGroup(_ row: Int) -> Bool {
        guard row < shown.count else { return false }
        if isGrouped { return row == 0 || kind(shown[row]) != kind(shown[row - 1]) }
        return row > 0 && Machines.isContainer(shown[row]) && !Machines.isContainer(shown[row - 1])
    }
    private func gap(_ row: Int) -> CGFloat { startsGroup(row) ? isGrouped ? Self.headGap : Self.groupGap : 0 }
    /// The name over the group that starts there, and how many it has.
    private func head(_ row: Int) -> (name: String, count: String)? {
        guard isGrouped, startsGroup(row) else { return nil }
        switch kind(shown[row]) {
        case 0:
            // One text, a bar between its ends, so that the name can agree with the number elsewhere.
            let both = L("后台|\(shown.count { kind($0) == 0 }) 台").split(separator: "|", maxSplits: 1).map(String.init)
            return (both.first ?? "", both.count > 1 ? both[1] : "")
        case 1: return (L("机器"), "")
        case 2: return (L("容器"), "")
        default:
            let both = L("设备|\(devices.count) 台").split(separator: "|", maxSplits: 1).map(String.init)
            return (both.first ?? "", both.count > 1 ? both[1] : "")
        }
    }

    /// A device, or a service without a machine here, is no machine to select: a click offers
    /// what can be done with it.
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard row < shown.count else { return true }
        let key = shown[row], d = device(key)
        guard d != nil || Linked.shared.other(key: key) != nil else { return true }
        if NSApp.currentEvent?.type == .leftMouseDown {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let i = self.shown.firstIndex(of: key) else { return }
                    guard let d else { return self.connect(key) }
                    let m = NSMenu(), r = self.table.rect(ofRow: i)
                    self.fill(m, for: d)
                    m.popUp(positioning: nil, at: NSPoint(x: r.minX + 24, y: r.maxY + 2), in: self.table)
                }
            }
        }
        return false
    }
    private func fill(_ menu: NSMenu, for d: Linked.Device) {
        menu.autoenablesItems = false
        let i = BlockMenuItem(title: L("移除“\(d.name)”…")) { [weak self] in
            guard let w = self?.view.window else { return }
            HubMove.ask(L("移除“\(d.name)”？"), [L("它在哪个后台上都进不来了，要用时重新配对。")], L("移除"), destroys: true, in: w) { Linked.shared.remove(d) }
        }
        i.subtitle = d.from.map { L("在 \($0) 上配对") }
        menu.addItem(i)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { tableView.rowHeight + gap(row) }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = FlatRowView()
        (v.groupGap, v.gapLine) = (gap(row), !isGrouped)
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("host")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? HostCell ?? HostCell(id: id)
        cell.topInset = gap(row)
        cell.adds = isGrouped && startsGroup(row) && kind(shown[row]) == 0
        let key = shown[row], c = AppContext.shared.container(named: key)
        if let d = device(key) {
            cell.configure(device: d.name, key: key, head: head(row))
            return cell
        }
        if let m = Linked.shared.other(key: key) {
            cell.configure(other: m, key: key, head: head(row))
            return cell
        }
        // Of a container its image and whether it runs; what this Mac is called.
        var detail = key == Machines.mac ? DemoMode.localName : c.map { "\($0.summary) · \($0.running ? L("运行中") : L("已停止"))" } ?? summaries[key] ?? ""
        var keeper: String?
        var isAway: Bool?
        if isGrouped, key != Machines.mac {
            if let m = unused[key] {
                // This Mac has no line to it: what its own service knows.
                isAway = Linked.shared.isThere(m) == false
                if isAway == true { detail = L("不在线") }
            } else if kind(key) == 0 {
                // How far away it is says more there than where it is, which the tooltip has.
                if HubWatch.shared.away(key) != nil { detail = L("不在线") } else if let d = HubWatch.shared.delay[key] { detail = HubWatch.text(d) }
            } else {
                // Only where one was chosen: the Mac that opens them needs no saying.
                keeper = Hub.shared.chosen(for: key)
            }
        }
        cell.configure(key, detail: detail, tip: summaries[key], head: head(row), isService: isGrouped && kind(key) == 0, isAway: isAway, keeper: keeper)
        return cell
    }

    private func measure() {
        guard isGrouped, let w = view.window, w.isVisible, !view.isHiddenOrHasHiddenAncestor else { return }
        HubWatch.shared.measure()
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
    /// What each row says, with the name of the group that it starts.
    var cellsForTests: [String] {
        (0..<shown.count).map { r in (head(r).map { "[\($0.name) \($0.count)] " } ?? "") + ((table.view(atColumn: 0, row: r, makeIfNecessary: true) as? HostCell)?.saidForTests ?? "?") }
    }
    /// Where the plus over the services is, in the window; nil: not shown.
    var addForTests: NSRect? {
        (0..<shown.count).lazy.compactMap { (self.table.view(atColumn: 0, row: $0, makeIfNecessary: false) as? HostCell)?.addForTests }.first
    }
    /// What a click on the row of each device offers.
    func devicesMenuForTests() -> [String] {
        devices.flatMap { d in
            let m = NSMenu()
            fill(m, for: d)
            return m.items.map { $0.title + ($0.subtitle.map { " (\($0))" } ?? "") }
        }
    }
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
        if let d = device(key) { return fill(menu, for: d) }
        if let m = Linked.shared.other(key: key) {
            menu.addItem(BlockMenuItem(title: L("移除…")) { HubMove.remove(m, called: m.name, in: w.window) })
            return
        }
        // Taken out of a menu of their own.
        let its = Machines.menu(key, in: w)
        while let i = its.items.first { its.removeItem(i); menu.addItem(i) }
        let color = NSMenuItem(title: L("标记颜色"), action: nil, keyEquivalent: "")
        color.submenu = colors(of: key)
        menu.insertItem(color, at: 3)
        if isGrouped, kind(key) == 1, Machines.target(key)?.isSSH == true {
            let keeper = NSMenuItem(title: L("标签页由谁保管"), action: nil, keyEquivalent: "")
            keeper.submenu = HubMove.keepers(of: key, in: w.window)
            menu.insertItem(keeper, at: 4)
        }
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
            if row < shown.count, !Self.isDevice(shown[row]), Linked.shared.other(key: shown[row]) == nil { (v.view(atColumn: 0) as? HostCell)?.show(count: Machines.count(on: shown[row])) }
        }
    }

    private func delete(_ a: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L("删除连接“\(a)”？")
        let isPage = Machines.target(a)?.page != nil
        alert.informativeText = [isPage ? L("它的设置、端口转发和收藏一起删除。开着的标签页会断开，那边的程序照常运行。") : L("它的设置、端口转发、收藏和存下的密码一起删除，开着的标签页不受影响。"),
                                 Hub.shared.isJoined(Machines.target(a)) ? L("这台 Mac 不再用它上面的后台。") : nil].compactMap(\.self).joined(separator: "\n")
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

/// A machine's mark in the list. With `onClick` a click on it does that; without, it is the
/// row's like the rest of it.
@MainActor
final class SignButton: NSControl {
    var mark: HostMark? { didSet { if mark != oldValue { needsDisplay = true } } }
    /// Hollow and grey: it is away (§23.14).
    var isAway = false { didSet { if isAway != oldValue { needsDisplay = true } } }
    var onClick: (() -> Void)? { didSet { updateTrackingAreas() } }
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    private let side: CGFloat

    init(side: CGFloat = 8) {
        self.side = side
        super.init(frame: .zero)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { onClick == nil ? nil : super.hitTest(point) }
    override func draw(_ dirtyRect: NSRect) {
        guard let mark else { return }
        if isHovered, onClick != nil {
            Palette.current.selection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        let path = mark.path(in: NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side))
        if isAway {
            Palette.current.secondaryText.setStroke()
            path.lineWidth = 1.2
            path.stroke()
        } else {
            mark.color.setFill()
            path.fill()
        }
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        if onClick != nil { addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)) } else { isHovered = false }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { if let onClick { onClick() } else { super.mouseDown(with: event) } }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
}

/// Mark and name on the left, "后台" on the one that has it; the dimmed address and the number
/// of its sessions on the right. Where this Mac uses the services of several machines (§23.14):
/// over the first of a group its name; on one with a service a click on the mark says how it
/// is; on another the mark of the one that keeps its tabs, before the number.
@MainActor
final class HostCell: NSTableCellView {
    private let mark = SignButton()
    private let name = NSTextField(labelWithString: "")
    private let chip = HubChip()
    private let detail = NSTextField(labelWithString: "")
    private let keeper = SignButton(side: 7)
    private let count = NSTextField(labelWithString: "")
    private let headName = NSTextField(labelWithString: ""), headCount = NSTextField(labelWithString: "")
    /// At the end of the services' heading: one more of them.
    private let add = PanelHeader.iconButton("plus", L("添加后台…"), target: nil, action: #selector(addService))
    private var headEnd: NSLayoutConstraint!
    var adds = false {
        didSet {
            (add.isHidden, headEnd.constant) = (!adds, adds ? -29 : -10)
            add.contentTintColor = Palette.current.inPanel(Palette.current.secondaryText)
        }
    }
    private var keeperWidth: NSLayoutConstraint!
    private var key = Machines.mac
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
        chip.onClick = { [weak self] in if let self { HubPopover.show(self.key, from: self.chip) } }
        let left = NSStackView(views: [mark, name, chip])
        left.spacing = 6
        left.setCustomSpacing(8, after: name)
        for l in [headName, headCount] {
            l.font = Fonts.uiSmall
            l.isHidden = true
        }
        headCount.lineBreakMode = .byTruncatingMiddle
        headCount.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add.target = self
        add.isHidden = true
        headEnd = headCount.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding()
        for v in [left, detail, keeper, count, headName, headCount, add] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        centres = [left, detail, keeper, count].map { $0.centerYAnchor.constraint(equalTo: centerYAnchor) }
        keeperWidth = keeper.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate(centres + [
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mark.widthAnchor.constraint(equalToConstant: 14),
            mark.heightAnchor.constraint(equalToConstant: 14),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: keeper.leadingAnchor, constant: -4).yielding(),
            keeperWidth, keeper.heightAnchor.constraint(equalToConstant: 16),
            keeper.trailingAnchor.constraint(equalTo: count.leadingAnchor),
            count.widthAnchor.constraint(equalToConstant: 18),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding(),
            headName.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), headName.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            headEnd, headCount.firstBaselineAnchor.constraint(equalTo: headName.firstBaselineAnchor),
            headCount.leadingAnchor.constraint(greaterThanOrEqualTo: headName.trailingAnchor, constant: 8).yielding(),
            add.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5).yielding(), add.centerYAnchor.constraint(equalTo: headName.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    @objc private func addService() {
        guard let w = window else { return }
        let n = headCount.stringValue
        HubMove.menu(in: w) { [weak self] in self?.headCount.stringValue = $0.isEmpty ? n : $0 }
            .popUp(positioning: nil, at: NSPoint(x: 0, y: add.bounds.maxY + 4), in: add)
    }

    func show(count n: Int) {
        let s = n > 0 ? "\(n)" : ""
        guard count.stringValue != s else { return }
        count.stringValue = s
        count.toolTip = n > 0 ? L("\(n) 个会话") : nil
    }

    /// `tip`: where it is, when `summary` says something else. `head`: the group that begins
    /// with it. `isService`: a click on its mark says how its service is. `keeper`: the key of
    /// the one that keeps its tabs.
    func configure(_ key: String, detail summary: String, tip: String? = nil, head: (name: String, count: String)? = nil, isService: Bool = false, isAway: Bool? = nil, keeper by: String? = nil) {
        self.key = key
        mark.mark = AppContext.shared.sign(key)
        mark.isAway = isAway ?? (isService && HubWatch.shared.away(key) != nil)
        mark.onClick = isService ? { [weak self] in if let self { HubPopover.show(key, from: self.mark) } } : nil
        mark.toolTip = isService ? L("看它保管着什么") : nil
        name.stringValue = Machines.name(key)
        // Under "后台" the word is said already.
        chip.isHidden = Linked.shared.isSingle ? !Hub.shared.isService(key) : true
        chip.needsDisplay = true
        keeper.mark = by.map(AppContext.shared.hostMark)
        keeper.isAway = by.map { HubWatch.shared.away($0) != nil } ?? false
        keeper.isHidden = by == nil
        keeperWidth.constant = by == nil ? 0 : 16
        keeper.onClick = by == nil ? nil : { [weak self] in
            guard let self else { return }
            HubMove.keepers(of: key, in: self.window).popUp(positioning: nil, at: NSPoint(x: 0, y: self.keeper.bounds.maxY + 4), in: self.keeper)
        }
        keeper.toolTip = by.map { L("标签页由 \(Machines.name($0)) 保管，点一下换") }
        show(count: Machines.count(on: key))
        let place = tip ?? summary
        toolTip = place.isEmpty ? name.stringValue : "\(name.stringValue)\n\(place)"
        let p = Palette.current
        name.textColor = p.inPanel(p.text)
        count.textColor = p.inPanel(p.text)
        detail.textColor = p.inPanel(p.secondaryText)
        for l in [headName, headCount] {
            l.isHidden = head == nil
            l.textColor = p.inPanel(p.secondaryText)
        }
        (headName.stringValue, headCount.stringValue) = (head?.name ?? "", head?.count ?? "")
        self.summary = summary
        needsLayout = true
    }

    /// A device that gets in (§23.14): a phone, a tablet or a browser, in a row of its own. No
    /// machine: a dot as those without a service have.
    func configure(device name: String, key: String, head: (name: String, count: String)?) {
        bare(key, name, .plain(tag: nil, palette: Palette.current), head: head)
    }
    /// A service of the network that this Mac does not use and has no machine for (§23.14 图
    /// 3): as it calls and draws itself; grey, its mark hollow, while it is away. A click on the
    /// mark says what is known of it.
    func configure(other m: LinkedNet.Member, key: String, head: (name: String, count: String)?) {
        let away = Linked.shared.isThere(m) == false
        bare(key, m.name, HostMark(other: m), head: head)
        mark.isAway = away
        mark.onClick = { [weak self] in self?.showService() }
        mark.toolTip = L("看它保管着什么")
        summary = away ? L("不在线") : ""
        if away { name.textColor = Palette.current.inPanel(Palette.current.secondaryText) }
    }
    /// What is known of the service in this row.
    func showService() { HubPopover.show(key, from: mark) }
    private func bare(_ key: String, _ name: String, _ sign: HostMark, head: (name: String, count: String)?) {
        self.key = key
        (mark.mark, mark.onClick, mark.toolTip, mark.isAway) = (sign, nil, nil, false)
        self.name.stringValue = name
        chip.isHidden = true
        (keeper.isHidden, keeper.onClick, keeperWidth.constant) = (true, nil, 0)
        (count.stringValue, count.toolTip) = ("", nil)
        toolTip = name
        let p = Palette.current
        self.name.textColor = p.inPanel(p.text)
        detail.textColor = p.inPanel(p.secondaryText)
        for l in [headName, headCount] {
            l.isHidden = head == nil
            l.textColor = p.inPanel(p.secondaryText)
        }
        (headName.stringValue, headCount.stringValue) = (head?.name ?? "", head?.count ?? "")
        summary = ""
        needsLayout = true
    }

    #if DEBUG
    var addForTests: NSRect? { add.isHidden ? nil : add.convert(add.bounds, to: nil) }
    var saidForTests: String {
        [mark.mark.map { ($0.isPlain ? "·" : $0.glyph) + (mark.isAway ? "○" : "") + (mark.onClick == nil ? "" : "!") } ?? "", name.stringValue, chip.isHidden ? nil : "(chip)", summary,
         keeper.isHidden ? nil : "by " + (keeper.mark?.glyph ?? "?") + (keeper.isAway ? "○" : ""), count.stringValue].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " ")
    }
    #endif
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
