import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// 设置 ▸ 外观 ▸ 某些机器另用一套 (technical-design.md §18): the looks that some of the machines
/// have in place of the one above, and which machines those are.
@MainActor
final class LooksTable: NSView, NSTableViewDataSource, NSTableViewDelegate, SettingsFindable {
    private let table = NSTableView()
    private let none = NSTextField(labelWithString: L("所有机器都用上面的外观。"))
    private let edit = NSButton(title: L("编辑…"), target: nil, action: nil), remove = NSButton(title: L("删除…"), target: nil, action: nil)
    private var looks: [Profile] = []
    private var observers: [NSObjectProtocol] = []
    private var store: SettingsStore { AppContext.shared.settings }

    init() {
        super.init(frame: .zero)
        let title = NSTextField(labelWithString: L("某些机器另用一套"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        for (id, name, width) in [("look", L("外观"), 190.0), ("what", L("配色、字体、字号"), 190.0), ("for", L("用于"), 190.0)] {
            let c = NSTableColumn(identifier: .init(id))
            (c.title, c.width) = (name, width)
            table.addTableColumn(c)
        }
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.target = self
        table.doubleAction = #selector(editTapped)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        none.textColor = .secondaryLabelColor
        let add = NSButton(title: L("添加…"), target: self, action: #selector(addTapped))
        (edit.target, edit.action) = (self, #selector(editTapped))
        (remove.target, remove.action) = (self, #selector(removeTapped))
        let buttons = NSStackView(views: [add, edit, remove])
        for v in [title, scroll, buttons, none] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor), title.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8), scroll.heightAnchor.constraint(equalToConstant: 112),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            buttons.leadingAnchor.constraint(equalTo: leadingAnchor), buttons.bottomAnchor.constraint(equalTo: bottomAnchor),
            none.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), none.centerYAnchor.constraint(equalTo: scroll.centerYAnchor, constant: 10),
        ])
        refresh()
        for n in [AppContext.profilesDidChange, SettingsStore.hostSettingsDidChange, SettingsStore.savedHostsDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } })
        }
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private var selected: Profile? { looks.indices.contains(table.selectedRow) ? looks[table.selectedRow] : nil }
    private func refresh() {
        let id = selected?.id
        looks = store.profiles
        table.reloadData()
        if let i = looks.firstIndex(where: { $0.id == id }) { table.selectRowIndexes([i], byExtendingSelection: false) }
        none.isHidden = !looks.isEmpty
        update()
    }
    private func update() { for b in [edit, remove] { b.isEnabled = selected != nil } }

    /// Those that have it, in the order of the list of machines.
    private func machines(_ p: Profile) -> [String] { MachineChecks.sorted(store.hosts(usingProfile: p.id)) }

    @objc private func addTapped() {
        guard looks.count < Profile.limit, let window else { return NSSound.beep() }
        LookSheet.present(nil, in: window)
    }
    @objc private func editTapped() {
        guard let p = selected, let window else { return }
        LookSheet.present(p, in: window)
    }
    @objc private func removeTapped() {
        guard let p = selected, let window else { return }
        let its = machines(p)
        guard !its.isEmpty else { return AppContext.shared.removeProfile(p.id) }
        HubMove.ask(L("删除“\(p.name)”？"), [L("\(MachineChecks.names(its))改用上面的外观。")], L("删除"), destroys: true, in: window) { AppContext.shared.removeProfile(p.id) }
    }

    var entries: [SettingsEntry] {
        [SettingsEntry(title: L("某些机器另用一套"), words: L("配置方案")) { [self] in self }]
            + looks.enumerated().map { i, p in
                SettingsEntry(title: p.name, words: LookSheet.summary(p)) { [weak self] in
                    self?.table.selectRowIndexes([i], byExtendingSelection: false)
                    return nil
                }
            }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { looks.count }
    func tableViewSelectionDidChange(_ notification: Notification) { update() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = looks[row], text: String
        switch tableColumn?.identifier.rawValue {
        case "look": text = p.name.isEmpty ? L("未命名") : p.name
        case "what": text = LookSheet.summary(p)
        default: text = MachineChecks.names(machines(p))
        }
        let cell = NSTableCellView(), l = NSTextField(labelWithString: text)
        l.lineBreakMode = .byTruncatingTail
        l.toolTip = text
        var views: [NSView] = [l]
        if tableColumn?.identifier.rawValue == "look" { views.insert(NSImageView(image: LookSheet.picture(p.themeID)), at: 0) }
        let s = NSStackView(views: views)
        s.spacing = 7
        s.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), s.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            s.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    #if DEBUG
    func selectForTests(_ i: Int) { table.selectRowIndexes([i], byExtendingSelection: false); update() }
    var rowsForTests: [String] { looks.map { "\($0.name) | \(LookSheet.summary($0)) | \(MachineChecks.names(machines($0)))" } }
    func editForTests() { editTapped() }
    #endif
}

/// One of them, new or changed. Nothing is changed before "好".
@MainActor
final class LookSheet: NSObject {
    private static var current: LookSheet?
    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    private let name = NSTextField(), theme = NSPopUpButton(), font = NSPopUpButton(), size = NSPopUpButton()
    private let machines: MachineChecks
    private let had: Profile?
    private var done: (Profile) -> Void = { _ in }

    /// `machine`: is to have it. `done`: once it is there.
    static func present(_ p: Profile?, for machine: String? = nil, in window: NSWindow, done: @escaping (Profile) -> Void = { _ in }) {
        let s = LookSheet(p, for: machine)
        s.done = done
        current = s
        window.beginSheet(s.sheet) { _ in current = nil }
        s.sheet.makeFirstResponder(s.name)
    }

    private static let sizes: [Double] = [10, 11, 12, 13, 14, 15, 16, 17, 18, 20, 22, 24]

    private init(_ p: Profile?, for machine: String?) {
        had = p
        let store = AppContext.shared.settings, all = store.profiles
        machines = MachineChecks(checked: (p.map { store.hosts(usingProfile: $0.id) } ?? []).union(machine.map { [$0] } ?? [])) { m in
            store.hostSettings(for: m).profile.flatMap { id in id == p?.id ? nil : all.first { $0.id == id } }.map { L("现用：\($0.name)") }
        }
        super.init()
        for popup in [theme, font, size] { popup.addItem(withTitle: L("同上面的外观")) }
        func add(_ popup: NSPopUpButton, _ title: String, _ value: Any) { popup.addItem(withTitle: title); popup.lastItem?.representedObject = value }
        for (id, title) in PreferencesWindowController.themeChoices { add(theme, title, id) }
        for f in [TerminalConfig.defaultFontFamily] + PreferencesWindowController.monospacedFamilies().filter({ $0 != TerminalConfig.defaultFontFamily }) { add(font, f, f) }
        for s in Set(Self.sizes + [p?.fontSize].compactMap(\.self)).sorted() { add(size, "\(s.formatted()) pt", s) }
        func pick<T: Equatable>(_ popup: NSPopUpButton, _ v: T?) { popup.selectItem(at: v.flatMap { v in popup.itemArray.firstIndex { $0.representedObject as? T == v } } ?? 0) }
        pick(theme, p?.themeID)
        pick(font, p?.fontFamily)
        pick(size, p?.fontSize)
        name.stringValue = p?.name ?? ""
        name.placeholderString = L("留空则用配色的名字")

        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        let grid = NSGridView(views: [
            [label(L("名称：")), name], [label(L("配色：")), theme], [label(L("字体：")), font], [label(L("字号：")), size], [label(L("用于：")), machines],
        ])
        grid.rowSpacing = 9
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.cell(for: machines)?.row?.rowAlignment = .none
        grid.cell(for: machines)?.row?.cell(at: 0).yPlacement = .top
        for c in [name, theme, font] as [NSView] { c.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        machines.widthAnchor.constraint(equalToConstant: 280).isActive = true
        machines.heightAnchor.constraint(equalToConstant: 156).isActive = true
        let cancel = NSButton(title: L("取消"), target: self, action: #selector(close)), ok = NSButton(title: L("好"), target: self, action: #selector(okTapped))
        cancel.keyEquivalent = "\u{1b}"
        ok.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.setViews([cancel, ok], in: .trailing)
        let v = NSView()
        for s in [grid, buttons] as [NSView] { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 20), grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            buttons.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 18), buttons.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: grid.trailingAnchor), buttons.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
        ])
        sheet.contentView = v
        sheet.setContentSize(v.fittingSize)
    }

    @objc private func close() { sheet.sheetParent?.endSheet(sheet) }
    @objc private func okTapped() {
        var p = had ?? Profile(name: "")
        p.themeID = theme.selectedItem?.representedObject as? String
        p.fontFamily = font.selectedItem?.representedObject as? String
        p.fontSize = size.selectedItem?.representedObject as? Double
        let typed = name.stringValue.trimmingCharacters(in: .whitespaces)
        p.name = typed.isEmpty ? Self.parts(p).first ?? L("未命名") : typed
        let ctx = AppContext.shared, was = ctx.settings.hosts(usingProfile: p.id)
        var all = ctx.settings.profiles
        if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p } else { all.append(p) }
        for m in machines.checked.subtracting(was) { ctx.settings.setProfile(p.id, forHost: m) }
        for m in was.subtracting(machines.checked) { ctx.settings.setProfile(nil, forHost: m) }
        // Terminals of all these take their look anew.
        ctx.updateProfiles(all)
        close()
        done(p)
    }

    /// "Solarized Light · Menlo · 15 pt": what it does not change is left out.
    static func summary(_ p: Profile) -> String { parts(p).joined(separator: " · ") }
    private static func parts(_ p: Profile) -> [String] {
        [p.themeID.map { AppContext.themeNames[$0] ?? $0 }, p.fontFamily, p.fontSize.map { "\($0.formatted()) pt" }].compactMap(\.self)
    }
    /// The theme in small: its background with some of its colours on it. nil: that of the preferences.
    static func picture(_ id: String?) -> NSImage {
        let ctx = AppContext.shared, dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let t = id.map { TerminalTheme.resolved($0, dark: dark) } ?? ctx.currentTheme(ctx.settings.preferences)
        let back = Palette(theme: t).terminalBackground, dots = [1, 2, 4, 5].compactMap { t.palette.indices.contains($0) ? NSColor(hex: t.palette[$0]) : nil }
        return NSImage(size: NSSize(width: 36, height: 16), flipped: false) { r in
            back.setFill()
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            p.fill()
            NSColor.separatorColor.setStroke()
            p.stroke()
            for (i, c) in dots.enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: NSRect(x: 5 + CGFloat(i) * 7, y: 5.5, width: 5, height: 5)).fill()
            }
            return true
        }
    }

    #if DEBUG
    static var currentForTests: LookSheet? { current }
    func setForTests(name n: String, theme id: String?, size s: Double?, machines: Set<String>) {
        name.stringValue = n
        theme.selectItem(at: theme.itemArray.firstIndex { ($0.representedObject as? String) == id && id != nil } ?? 0)
        size.selectItem(at: size.itemArray.firstIndex { ($0.representedObject as? Double) == s && s != nil } ?? 0)
        self.machines.checked = machines
    }
    func okForTests() { okTapped() }
    func cancelForTests() { close() }
    var machinesForTests: MachineChecks { machines }
    #endif
}

/// All machines with a box each, for what is for some of them.
@MainActor
final class MachineChecks: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var checked: Set<String> { didSet { table.reloadData() } }
    var onChange: () -> Void = {}
    private let table = NSTableView(), keys: [String], note: (String) -> String?

    /// `note`: what is to be known of one before it is ticked.
    init(checked: Set<String>, note: @escaping (String) -> String? = { _ in nil }) {
        self.checked = checked
        self.note = note
        // One that is named and not there just now (a container, an alias taken out of the file) too.
        keys = Self.sorted(Set(Machines.keys).union(checked))
        super.init(frame: .zero)
        table.addTableColumn(NSTableColumn(identifier: .init("machine")))
        table.headerView = nil
        table.rowHeight = 22
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// In the order of the list of machines; those that are not in it at the end.
    static func sorted(_ s: some Collection<String>) -> [String] {
        let all = Machines.keys, its = Set(s)
        return all.filter(its.contains) + its.subtracting(all).sorted()
    }
    static func names(_ s: some Collection<String>) -> String { sorted(s).map(title).joined(separator: L("、")) }
    static func title(_ key: String) -> String { Machines.isContainer(key) ? L("容器 \(Machines.name(key))") : Machines.name(key) }

    func numberOfRows(in tableView: NSTableView) -> Int { keys.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let k = keys[row], b = NSButton(checkboxWithTitle: Self.title(k) + (note(k).map { L("（\($0)）") } ?? ""), target: self, action: #selector(toggled(_:)))
        b.state = checked.contains(k) ? .on : .off
        b.lineBreakMode = .byTruncatingTail
        b.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(b)
        NSLayoutConstraint.activate([
            b.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), b.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            b.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
    @objc private func toggled(_ b: NSButton) {
        let row = table.row(for: b)
        guard keys.indices.contains(row) else { return }
        if b.state == .on { checked.insert(keys[row]) } else { checked.remove(keys[row]) }
        onChange()
    }

    #if DEBUG
    var titlesForTests: [String] { keys.map { Self.title($0) + (note($0).map { "（\($0)）" } ?? "") } }      // l10n: ignore
    #endif
}
