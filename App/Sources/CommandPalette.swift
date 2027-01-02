import AppKit
import SessionCore
import SSHControl

/// ⇧⌘P (technical-design.md §13 命令面板): one search box over the menu commands, open tabs,
/// hosts, quick commands, bookmarks and recent folders. Type (text or pinyin), ↑↓, ↩.
@MainActor
final class CommandPalette: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    static let shared = CommandPalette()

    enum Kind: Int {
        case tab, command, host, quick, bookmark, recent, script
        var symbol: String {
            switch self {
            case .tab: return "macwindow"
            case .command: return "command"
            case .host: return "server.rack"
            case .quick: return "bolt"
            case .bookmark: return "star"
            case .recent: return "clock"
            case .script: return "scroll"
            }
        }
    }

    struct Item {
        var kind: Kind
        var title: String
        /// Where it belongs (menu, host, …), shown small after the title.
        var label: String
        /// Right-aligned: a shortcut, a path, a command.
        var detail: String
        /// For “recently used”; nil: not remembered (tabs).
        var id: String?
        var key: PaletteKey
        /// A tab that has something for the user: its colour. Those come first.
        var tint: NSColor? = nil
        var run: () -> Void
    }

    private var panel: PalettePanel?
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: L("没有匹配的项目"))
    private var items: [Item] = []
    private var shown: [Item] = []
    private weak var owner: MainWindowController?
    private static let width: CGFloat = 600
    private static let rowHeight: CGFloat = 30
    private static let maxRows = 11

    var isShown: Bool { panel?.isVisible == true }

    func toggle(in wc: MainWindowController) {
        if isShown { close(); return }
        show(in: wc)
    }

    func show(in wc: MainWindowController) {
        guard let parent = wc.window else { return }
        owner = wc
        // Collected while the main window is still key, so menu validation sees its responders.
        items = Self.collect(for: wc)
        let p = panel ?? makePanel()
        panel = p
        field.stringValue = ""
        filter()
        let f = parent.frame
        let h = panelHeight
        p.setFrame(NSRect(x: f.midX - Self.width / 2, y: f.maxY - 90 - h, width: Self.width, height: h), display: false)
        p.level = parent.level
        p.alphaValue = Motion.isReduced ? 1 : 0
        parent.addChildWindow(p, ordered: .above)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
        guard !Motion.isReduced else { return }
        // Once it is drawn: that takes longer than a frame, and the clock would run meanwhile.
        p.displayIfNeeded()
        DispatchQueue.main.async {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = Motion.fade
                c.timingFunction = Motion.fading
                p.animator().alphaValue = 1
            }
        }
    }

    func close() {
        guard let p = panel, p.isVisible else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        owner?.window?.makeKeyAndOrderFront(nil)
    }

    #if DEBUG
    var alphaForTests: Double { Double(panel?.alphaValue ?? -1) }
    func typeForTests(_ s: String) { field.stringValue = s; filter() }
    var shownForTests: [(kind: Kind, title: String, detail: String)] { shown.map { ($0.kind, $0.title, $0.detail) } }
    func runSelectedForTests() { runSelected() }
    #endif

    // MARK: Items

    private static func collect(for wc: MainWindowController) -> [Item] {
        AllTabs.shared.refresh()
        var out: [Item] = []
        let ctx = AppContext.shared
        // Open tabs, every window (not the one in front of the user).
        let windows = (NSApp.delegate as? AppDelegate)?.windowControllers ?? [wc]
        // Those that wait for the user first, then the ones used last (§13 跳到在等你的标签).
        let tabs = windows.enumerated().flatMap { wi, w in w.sessionControllers.filter { !(w === wc && $0 === w.activeSession) }.map { (wi, w, $0) } }
        let app = NSApp.delegate as? AppDelegate
        var listedIDs = Set(tabs.map { $0.2.id.uuidString.lowercased() })
        if let frontID = wc.activeSession?.id.uuidString.lowercased() { listedIDs.insert(frontID) }
        func place(_ s: SessionViewController) -> (Int, Date, Int) {
            (s.waiting?.rank ?? .max, s.waiting?.since ?? .distantPast, app?.recency(of: s.id) ?? .max)
        }
        for (wi, w, s) in tabs.sorted(by: { place($0.2) < place($1.2) }) {
            let window = windows.count > 1 ? [L("窗口 \(wi + 1)")] : []
            let host = (w.workspaceName(of: s).map { [$0] } ?? []) + (s.tabTitle == s.displayName ? [] : [s.displayName])
            out.append(Item(kind: .tab, title: s.tabTitle, label: s.programStatus?.words ?? (s.waiting == nil ? L("标签页") : L("有铃声或通知")),
                            detail: (window + host).joined(separator: " · "), id: nil, key: PaletteKey(s.tabTitle + " " + s.displayName),
                            tint: s.waiting == nil ? nil : s.programStatus?.color ?? Palette.current.accent2) { [weak w, weak s] in
                guard let w, let s else { return }
                w.select(s)
            })
        }
        // Tabs out of sight: BackgroundWindows, DeviceTabs, and online tabs on other services (§25.4).
        for tab in AllTabs.shared.outOfSight where !listedIDs.contains(tab.id) {
            let hostName = tab.host.map(Machines.name)
            let keeperPart = (tab.serviceKey != (tab.host ?? Machines.mac) && tab.origin != .deviceTab) ? tab.serviceName : nil
            let label = tab.words ?? (tab.origin == .deviceTab ? L("设备上开的") : tab.isInBackgroundWindow ? L("后台窗口") : tab.serviceName)
            let detail = [hostName == tab.title ? nil : hostName, keeperPart, tab.shownElsewhere ? L("正在别处显示") : nil].compactMap { $0 }.joined(separator: " · ")
            let tint: NSColor? = {
                switch tab.state {
                case .blocked?: return Palette.current.warn
                case .error?: return Palette.current.bad
                case .done?, .attention?: return Palette.current.accent2
                default: return nil
                }
            }()
            let searchText = [tab.title, hostName ?? "", tab.serviceName, tab.directory].joined(separator: " ")
            out.append(Item(kind: .tab, title: tab.title, label: label, detail: detail, id: nil,
                            key: PaletteKey(searchText), tint: tint) { [weak wc] in
                AllTabs.shared.open(tab, in: wc)
            })
        }
        // Menu commands that can run now in this window; the app menu (About, Hide, Quit) last.
        let menus = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu)
        for menu in menus.dropFirst() + menus.prefix(1) {
            (menu.delegate as? ShellMenuFitter)?.fit(menu, to: wc.activeSession)
            for i in menu.items where !i.isSeparatorItem && !i.isHidden && i.submenu == nil {
                guard let action = i.action, action != #selector(NSWindow.makeKeyAndOrderFront(_:)),
                      action != #selector(MainWindowController.showCommandPalette(_:)),
                      let target = target(for: action, item: i, in: wc), enabled(i, target: target) else { continue }
                out.append(Item(kind: .command, title: i.title, label: menu.title, detail: shortcut(i), id: "cmd:\(menu.title)/\(i.title)",
                                key: PaletteKey(i.title)) { [weak i, weak target] in
                    guard let i, let target else { return }
                    NSApp.sendAction(action, to: target, from: i)
                })
            }
        }
        // Of the scripts (§24.6).
        for x in ShortcutCenter.shared.scripts {
            out.append(Item(kind: .script, title: x.title, label: L("脚本"), detail: ShortcutCenter.shared.combo(for: x)?.display ?? "", id: x.id, key: PaletteKey(x.title)) { [weak wc] in
                Scripts.shared.run(x.id, tab: wc?.activeSession?.id)
            })
        }
        // Hosts and containers.
        for alias in ctx.hostAliases() {
            guard let t = ctx.target(for: alias) else { continue }
            let detail = t.isContainer ? L("容器") : t.page?.short ?? ctx.savedHost(named: alias)?.hostName ?? ""
            out.append(Item(kind: .host, title: alias, label: L("连接"), detail: detail, id: "host:\(alias)",
                            key: PaletteKey(alias)) { [weak wc] in wc?.connect(to: t) })
        }
        // Quick commands, typed into the current tab.
        for q in ctx.settings.quickCommands {
            out.append(Item(kind: .quick, title: q.name, label: L("快捷命令"), detail: q.command.replacingOccurrences(of: "\n", with: " ⏎ "),
                            id: "quick:\(q.id.uuidString)", key: PaletteKey(q.name + " " + q.command)) { [weak wc] in
                wc?.runQuickCommand(q)
            })
        }
        // The files panel's bookmarks (its host), then recent folders anywhere.
        let host = wc.filesHostKey
        for b in ctx.settings.bookmarkEntries(for: host) {
            out.append(Item(kind: .bookmark, title: b.title, label: L("收藏"), detail: b.path, id: "mark:\(host):\(b.path)",
                            key: PaletteKey(b.title + " " + b.path)) { [weak wc] in wc?.openFolderInFiles(b.path) })
        }
        for r in ctx.settings.recentDirectories() {
            let name = (r.path as NSString).lastPathComponent.isEmpty ? r.path : (r.path as NSString).lastPathComponent
            let isLocal = r.host == SettingsStore.localBookmarksKey, where_ = isLocal ? L("这台 Mac") : r.host
            out.append(Item(kind: .recent, title: name, label: L("最近"), detail: "\(where_) · \(isLocal ? SessionViewController.shortPath(r.path) : r.path)", id: "recent:\(r.host):\(r.path)",
                            key: PaletteKey(name + " " + r.path + " " + where_)) { [weak wc] in wc?.openRecent(r, newTab: false) })
        }
        return out
    }

    /// Who would get a menu command in this window: the item's own target, else the window's
    /// responder chain (terminal, tab, window, its controller), then the app. Worked out here
    /// rather than left to AppKit, which asks the key window — the palette, while it is open.
    static func target(for action: Selector, item: NSMenuItem, in wc: MainWindowController) -> AnyObject? {
        if let t = item.target { return t.responds(to: action) ? t : nil }
        var r: NSResponder? = wc.window?.firstResponder
        while let x = r {
            if x.responds(to: action) { return x }
            r = x.nextResponder
        }
        let rest: [AnyObject?] = [wc.window, wc, NSApp, NSApp.delegate]
        return rest.compactMap { $0 }.first { $0.responds(to: action) }
    }

    static func enabled(_ item: NSMenuItem, target: AnyObject) -> Bool {
        if let v = target as? NSMenuItemValidation { return v.validateMenuItem(item) }
        if let v = target as? NSUserInterfaceValidations { return v.validateUserInterfaceItem(item) }
        return true
    }

    /// ⌃⌥⇧⌘ and the key, as menus show it.
    static func shortcut(_ i: NSMenuItem) -> String {
        var k = i.keyEquivalent
        guard !k.isEmpty else { return "" }
        var m = i.keyEquivalentModifierMask
        let shifted: [String: String] = ["{": "[", "}": "]", "<": ",", ">": ".", "?": "/", "+": "="]
        if let base = shifted[k] { k = base; m.insert(.shift) }
        if k != k.lowercased() { m.insert(.shift) }
        var s = ""
        if m.contains(.control) { s += "⌃" }
        if m.contains(.option) { s += "⌥" }
        if m.contains(.shift) { s += "⇧" }
        if m.contains(.command) { s += "⌘" }
        switch k {
        case "\r": s += "↩"
        case "\u{1b}": s += "⎋"
        case " ": s += "Space"
        // AppKit's private-use characters for these keys have no glyph of their own.
        case "\u{F700}": s += "↑"
        case "\u{F701}": s += "↓"
        case "\u{F702}": s += "←"
        case "\u{F703}": s += "→"
        default: s += k.uppercased()
        }
        return s
    }

    // MARK: Filtering

    private func filter() {
        let q = field.stringValue
        let recent = AppContext.shared.settings.paletteRecent
        let rank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var scored: [(Item, Int, Int)] = []
        for (n, it) in items.enumerated() {
            guard var s = PaletteMatcher.score(q, it.key) else { continue }
            if let id = it.id, let r = rank[id] { s += (q.isEmpty ? 10_000 : 60) - r * 2 }
            if it.tint != nil, q.isEmpty { s += 20_000 }
            scored.append((it, s, n))
        }
        scored.sort { a, b in a.1 != b.1 ? a.1 > b.1 : a.2 < b.2 }
        shown = scored.map(\.0)
        if let a = address(q) { shown.insert(a, at: 0) }
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false); table.scrollRowToVisible(0) }
        empty.isHidden = !shown.isEmpty
        resize()
    }

    /// An address typed in: connecting to it (§13 菜单与连接入口). A name alone is searched for.
    private func address(_ q: String) -> Item? {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard q.contains("@") || q.hasPrefix("ssh "), let h = QuickConnect.parse(q)?.normalized, (try? h.validate()) != nil else { return nil }
        return Item(kind: .host, title: L("连接 \(h.name)"), label: "", detail: "ssh", id: nil, key: PaletteKey(q)) { [weak owner] in owner?.connect(typed: q) }
    }

    private var panelHeight: CGFloat {
        52 + CGFloat(max(1, min(shown.count, Self.maxRows))) * Self.rowHeight + 10
    }

    private func resize() {
        guard let p = panel, p.isVisible else { return }
        var f = p.frame
        let h = panelHeight
        f.origin.y += f.height - h
        f.size.height = h
        p.setFrame(f, display: true)
    }

    private func runSelected() {
        let row = table.selectedRow
        guard shown.indices.contains(row) else { return }
        let it = shown[row]
        if let id = it.id {
            var r = AppContext.shared.settings.paletteRecent
            r.removeAll { $0 == id }
            r.insert(id, at: 0)
            AppContext.shared.settings.paletteRecent = r
        }
        appLog.info("palette: \(it.label, privacy: .public) › \(it.title, privacy: .public)")
        close()
        // After the window has the keyboard back: menu actions go down its responder chain.
        DispatchQueue.main.async { it.run() }
    }

    // MARK: Panel

    private func makePanel() -> PalettePanel {
        let p = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                             styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        // It has a fade of its own.
        p.animationBehavior = .none
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
        p.isMovable = false
        p.hidesOnDeactivate = true
        #if DEBUG
        // Self-tests never activate the app.
        if UserDefaults.standard.string(forKey: "selfTest") != nil { p.hidesOnDeactivate = false }
        #endif
        p.isReleasedWhenClosed = false
        p.delegate = self
        let bg = SolidView()
        bg.color = { $0.chrome }
        p.contentView = bg

        field.placeholderString = L("命令、标签页、机器、目录，或 user@host…（支持拼音）")
        field.font = .systemFont(ofSize: 16)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let line = NSBox()
        line.boxType = .separator

        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        empty.textColor = .secondaryLabelColor
        empty.isHidden = true

        for v in [icon, field, line, scroll, empty] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            bg.addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: bg.topAnchor, constant: 14),
            line.topAnchor.constraint(equalTo: bg.topAnchor, constant: 51),
            line.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -6),
            empty.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 18),
            empty.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 10),
        ])
        return p
    }

    @objc private func clicked() {
        guard table.clickedRow >= 0 else { return }
        table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
        runSelected()
    }

    func windowDidResignKey(_ notification: Notification) {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTest") != nil { return }
        #endif
        close()
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveUp(_:)): move(-1); return true
        case #selector(NSResponder.moveDown(_:)): move(1); return true
        case #selector(NSResponder.insertNewline(_:)): runSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    private func move(_ d: Int) {
        guard !shown.isEmpty else { return }
        let r = (max(table.selectedRow, 0) + d + shown.count) % shown.count
        table.selectRowIndexes([r], byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FlatRowView() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: PaletteCell.id, owner: nil) as? PaletteCell) ?? PaletteCell()
        cell.show(shown[row])
        return cell
    }
}

private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PaletteCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("PaletteCell")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        icon.contentTintColor = .secondaryLabelColor
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 11)
        label.textColor = .tertiaryLabelColor
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        detail.alignment = .right
        for v in [icon, title, label, detail] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            label.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.45),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(_ it: CommandPalette.Item) {
        // Most of the list is commands: one mark for all of them would say nothing.
        icon.isHidden = it.kind == .command && it.tint == nil
        icon.image = NSImage(systemSymbolName: it.tint == nil ? it.kind.symbol : "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: it.tint == nil ? 13 : 9, weight: .regular))
        icon.contentTintColor = it.tint ?? .secondaryLabelColor
        label.textColor = it.tint ?? .tertiaryLabelColor
        title.stringValue = it.title
        label.stringValue = it.label
        detail.stringValue = it.detail
    }
}
