import AppKit
import SessionCore
import SSHControl

/// The bottom of the Files panel: 收藏 (this target's bookmarks) and 最近 (directories worked
/// in on any host), each collapsible (technical-design.md §6.4 收藏与最近).
@MainActor
final class PlacesView: SolidView {
    /// Bookmark list key of the panel's target (alias, `docker:<name>` or the local key); nil
    /// when the panel shows nothing.
    var host: String? { didSet { if host != oldValue { reload() } } }
    /// The panel's directory: its bookmark row is marked.
    var currentDir: String? { didSet { if currentDir != oldValue { bookmarks.reloadRows() } } }
    /// The panel's home directory, for `~/…` in bookmark paths.
    var home: String? { didSet { if home != oldValue { bookmarks.reloadRows() } } }

    private func short(_ path: String) -> String {
        guard let home, home != "/", path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    var onOpenBookmark: ((String) -> Void)?
    var onTerminalHere: ((String) -> Void)?
    /// `newTab`: always a new tab, even when one on that host is open.
    var onOpenRecent: ((RecentDirectory, _ newTab: Bool) -> Void)?

    private let bookmarks = PlacesSection(title: L("收藏"), defaultsKey: "placesBookmarksCollapsed",
                                          empty: L("右键文件夹“加入收藏”，或点 +"))
    private let recent = PlacesSection(title: L("最近"), defaultsKey: "placesRecentCollapsed",
                                       empty: L("在某个目录里运行 vim、claude 之类的程序，它就会出现在这里"))
    private var marks: [Bookmark] = []
    private var recents: [RecentDirectory] = []
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }
        let top = SeparatorLine(vertical: false)
        let middle = SeparatorLine(vertical: false)
        let add = PanelHeader.iconButton("plus", L("添加收藏"), target: self, action: #selector(showAddMenu(_:)))
        bookmarks.accessory = add
        let stack = NSStackView(views: [top, bookmarks, middle, recent])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for v in [top, bookmarks, middle, recent] as [NSView] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        bookmarks.row = { [weak self] i in self?.bookmarkRow(i) ?? PlacesSection.Row(title: "") }
        bookmarks.onClick = { [weak self] i in
            guard let self, i < self.marks.count else { return }
            self.onOpenBookmark?(self.marks[i].path)
        }
        bookmarks.menuFor = { [weak self] i in self?.bookmarkMenu(i) }
        recent.row = { [weak self] i in self?.recentRow(i) ?? PlacesSection.Row(title: "") }
        recent.onClick = { [weak self] i in
            guard let self, i < self.recents.count else { return }
            self.onOpenRecent?(self.recents[i], false)
        }
        recent.menuFor = { [weak self] i in self?.recentMenu(i) }

        observer = NotificationCenter.default.addObserver(forName: SettingsStore.placesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        bookmarks.paletteChanged()
        recent.paletteChanged()
    }

    func reload() {
        let store = AppContext.shared.settings
        marks = host.map { store.bookmarkEntries(for: $0) } ?? []
        recents = store.recentDirectories()
        bookmarks.count = host == nil ? nil : marks.count
        recent.count = recents.count
    }

    // MARK: Rows

    private func bookmarkRow(_ i: Int) -> PlacesSection.Row {
        let b = marks[i]
        let here = b.path == currentDir
        return PlacesSection.Row(title: b.title, detail: b.name == nil ? nil : short(b.path),
                                 symbol: here ? "star.fill" : "star", tint: here ? Palette.current.accent : nil,
                                 emphasized: here, tooltip: short(b.path))
    }

    private func recentRow(_ i: Int) -> PlacesSection.Row {
        let r = recents[i]
        let who = Self.hostTitle(r.host)
        let color = r.host == SettingsStore.localBookmarksKey ? nil : AppContext.shared.settings.hostSettings(for: r.host).color?.nsColor
        return PlacesSection.Row(title: RemotePathName.of(r.path), detail: who, symbol: Self.hostSymbol(r.host),
                                 tint: color, emphasized: false, tooltip: "\(who) · \(r.path)")
    }

    static func hostTitle(_ host: String) -> String {
        if host == SettingsStore.localBookmarksKey { return L("本机") }
        if host.hasPrefix(ContainerRef.namePrefix) { return String(host.dropFirst(ContainerRef.namePrefix.count)) }
        return host
    }

    static func hostSymbol(_ host: String) -> String {
        if host == SettingsStore.localBookmarksKey { return "laptopcomputer" }
        if host.hasPrefix(ContainerRef.namePrefix) { return "shippingbox" }
        return AppContext.shared.settings.savedHosts.contains { $0.name == host } ? "server.rack" : "terminal"
    }

    // MARK: Bookmark actions

    @objc private func showAddMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let here = currentDir
        let already = here.map { d in marks.contains { $0.path == d } } ?? true
        let a = menu.addItem(withTitle: L("收藏当前目录"), action: #selector(addCurrent), keyEquivalent: "")
        a.target = self
        a.isEnabled = host != nil && here != nil && !already
        let b = menu.addItem(withTitle: L("输入路径…"), action: #selector(addTyped), keyEquivalent: "")
        b.target = self
        b.isEnabled = host != nil
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func addCurrent() {
        guard let host, let d = currentDir else { return }
        AppContext.shared.settings.addBookmark(d, for: host)
    }

    @objc private func addTyped() {
        guard let host else { return }
        ask(title: L("添加收藏"), path: currentDir ?? "", name: "", askPath: true) { path, name in
            guard path.hasPrefix("/") || path.hasPrefix("~") else { NSSound.beep(); return }
            AppContext.shared.settings.addBookmark(path, name: name, for: host)
        }
    }

    private func bookmarkMenu(_ i: Int) -> NSMenu? {
        guard i < marks.count else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: @escaping () -> Void, enabled: Bool = true) {
            let item = ClosureMenuItem(title: title, run: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let b = marks[i]
        add(L("进入")) { [weak self] in self?.onOpenBookmark?(b.path) }
        add(L("在此处打开新终端")) { [weak self] in self?.onTerminalHere?(b.path) }
        menu.addItem(.separator())
        add(L("重命名…")) { [weak self] in self?.rename(i) }
        add(L("上移"), { [weak self] in self?.move(i, by: -1) }, enabled: i > 0)
        add(L("下移"), { [weak self] in self?.move(i, by: 1) }, enabled: i < marks.count - 1)
        menu.addItem(.separator())
        add(L("取消收藏")) { [weak self] in
            guard let self, let host = self.host else { return }
            AppContext.shared.settings.toggleBookmark(b.path, for: host)
        }
        return menu
    }

    private func rename(_ i: Int) {
        guard let host, i < marks.count else { return }
        let b = marks[i]
        ask(title: L("重命名收藏"), path: b.path, name: b.name ?? "", askPath: false) { _, name in
            AppContext.shared.settings.addBookmark(b.path, name: name, for: host)
        }
    }

    private func move(_ i: Int, by d: Int) {
        guard let host, marks.indices.contains(i), marks.indices.contains(i + d) else { return }
        var list = marks
        list.swapAt(i, i + d)
        AppContext.shared.settings.setBookmarks(list, for: host)
    }

    /// Path (when `askPath`) and an optional name.
    private func ask(title: String, path: String, name: String, askPath: Bool, done: @escaping (String, String) -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = askPath ? L("服务器上的绝对路径，或以 ~ 开头。名称可以留空。") : path
        let pathField = NSTextField(string: path)
        let nameField = NSTextField(string: name)
        nameField.placeholderString = L("名称（可选，默认是目录名）")
        for f in [pathField, nameField] { f.frame = NSRect(x: 0, y: 0, width: 300, height: 22) }
        let box = NSStackView(views: askPath ? [pathField, nameField] : [nameField])
        box.orientation = .vertical
        box.spacing = 8
        box.frame = NSRect(x: 0, y: 0, width: 300, height: askPath ? 52 : 22)
        a.accessoryView = box
        a.addButton(withTitle: L("确定"))
        a.addButton(withTitle: L("取消"))
        a.window.initialFirstResponder = askPath ? pathField : nameField
        let finish: (NSApplication.ModalResponse) -> Void = { resp in
            guard resp == .alertFirstButtonReturn else { return }
            done(pathField.stringValue.trimmingCharacters(in: .whitespaces), nameField.stringValue)
        }
        if let w = window { a.beginSheetModal(for: w, completionHandler: finish) } else { finish(a.runModal()) }
    }

    // MARK: Recent actions

    private func recentMenu(_ i: Int) -> NSMenu? {
        guard i < recents.count else { return nil }
        let r = recents[i]
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: L("打开")) { [weak self] in self?.onOpenRecent?(r, false) })
        menu.addItem(ClosureMenuItem(title: L("在新标签中打开")) { [weak self] in self?.onOpenRecent?(r, true) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: L("从最近中移除")) { AppContext.shared.settings.removeRecent(host: r.host, path: r.path) })
        menu.addItem(ClosureMenuItem(title: L("清空最近")) { AppContext.shared.settings.clearRecent() })
        return menu
    }

    // MARK: Tests

    var bookmarkTitlesForTests: [String] { marks.map(\.title) }
    var recentTitlesForTests: [String] { recents.map { "\(Self.hostTitle($0.host)):\($0.path)" } }
    func clickBookmarkForTests(_ i: Int) { bookmarks.onClick?(i) }
    func clickRecentForTests(_ i: Int) { recent.onClick?(i) }
    var collapsedForTests: (Bool, Bool) { (bookmarks.collapsed, recent.collapsed) }
    func toggleForTests(recent r: Bool) { (r ? recent : bookmarks).toggle() }
}

/// A folder's name for a list row (`/` stays `/`).
enum RemotePathName {
    static func of(_ path: String) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        if trimmed == "/" || trimmed == "~" { return trimmed }
        return (trimmed as NSString).lastPathComponent
    }
}

/// A menu item that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func fire() { run() }
}

/// One collapsible list: a header row (chevron, title, count, accessory) over at most five
/// visible rows.
@MainActor
final class PlacesSection: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    struct Row {
        var title: String
        var detail: String? = nil
        var symbol: String = "folder"
        var tint: NSColor? = nil
        var emphasized = false
        var tooltip: String? = nil
    }

    static let rowHeight: CGFloat = 22
    static let headerHeight: CGFloat = 24
    static let visibleRows = 5

    var row: ((Int) -> Row)?
    var onClick: ((Int) -> Void)?
    var menuFor: ((Int) -> NSMenu?)?
    /// Number of rows; nil hides the list's content (no target).
    var count: Int? = 0 { didSet { layoutRows() } }
    var accessory: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let a = accessory { headerStack.addArrangedSubview(a) }
        }
    }
    private(set) var collapsed: Bool

    private let defaultsKey: String
    private let chevron = NSImageView()
    private let titleLabel: NSTextField
    private let countLabel = NSTextField(labelWithString: "")
    private let headerStack = NSStackView()
    private let header = NSView()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let emptyLabel: NSTextField
    private var listHeight: NSLayoutConstraint!

    init(title: String, defaultsKey: String, empty: String) {
        self.defaultsKey = defaultsKey
        collapsed = UserDefaults.standard.bool(forKey: defaultsKey)
        titleLabel = NSTextField(labelWithString: title)
        emptyLabel = NSTextField(labelWithString: empty)
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        countLabel.font = Fonts.uiSmall
        emptyLabel.font = Fonts.uiSmall
        emptyLabel.lineBreakMode = .byTruncatingTail
        chevron.imageScaling = .scaleProportionallyDown
        chevron.widthAnchor.constraint(equalToConstant: 12).isActive = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for v in [chevron, titleLabel, countLabel, spacer] as [NSView] { headerStack.addArrangedSubview(v) }
        headerStack.spacing = 5
        headerStack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 6)
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerStack)
        header.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(headerClicked)))
        header.toolTip = L("点按折叠或展开")

        let c = NSTableColumn(identifier: .init("place"))
        table.addTableColumn(c)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        for v in [header, scroll, emptyLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            headerStack.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerStack.topAnchor.constraint(equalTo: header.topAnchor),
            headerStack.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            listHeight,
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 25),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        paletteChanged()
        layoutRows()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func paletteChanged() {
        let p = Palette.current
        titleLabel.textColor = p.secondaryText
        countLabel.textColor = p.secondaryText.withAlphaComponent(0.7)
        emptyLabel.textColor = p.secondaryText.withAlphaComponent(0.8)
        chevron.contentTintColor = p.secondaryText
        table.reloadData()
    }

    func toggle() {
        collapsed.toggle()
        UserDefaults.standard.set(collapsed, forKey: defaultsKey)
        layoutRows()
    }

    func reloadRows() { table.reloadData() }

    private func layoutRows() {
        let n = count ?? 0
        let symbol = collapsed ? "chevron.right" : "chevron.down"
        chevron.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        countLabel.stringValue = count.map { $0 > 0 ? "\($0)" : "" } ?? ""
        let rows = collapsed ? 0 : max(count == nil ? 0 : 1, min(n, Self.visibleRows))
        listHeight.constant = CGFloat(rows) * Self.rowHeight
        scroll.isHidden = collapsed
        emptyLabel.isHidden = collapsed || n > 0 || count == nil
        table.reloadData()
    }

    @objc private func headerClicked() { toggle() }

    @objc private func rowClicked() {
        let r = table.clickedRow
        guard r >= 0 else { return }
        onClick?(r)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let r = table.clickedRow
        guard r >= 0, let m = menuFor?(r) else { return }
        for item in m.items { m.removeItem(item); menu.addItem(item) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { count ?? 0 }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FlatRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row i: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("place")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? PlaceCell ?? PlaceCell(id: id)
        if let r = row?(i) { cell.configure(r) }
        return cell
    }
}

@MainActor
private final class PlaceCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        // One line; a long name or path ends in "…".
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [icon, label] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8).yielding(),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func configure(_ r: PlacesSection.Row) {
        let p = Palette.current
        icon.image = NSImage(systemSymbolName: r.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        icon.contentTintColor = r.tint ?? p.secondaryText
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let s = NSMutableAttributedString(string: r.title, attributes: [
            .paragraphStyle: para,
            .font: r.emphasized ? NSFont.systemFont(ofSize: Fonts.ui.pointSize, weight: .semibold) : Fonts.ui,
            .foregroundColor: r.emphasized ? p.accent : p.text,
        ])
        if let d = r.detail {
            s.append(NSAttributedString(string: "  " + d, attributes: [.font: Fonts.uiSmall, .foregroundColor: p.secondaryText, .paragraphStyle: para]))
        }
        label.attributedStringValue = s
        toolTip = r.tooltip
    }
}
