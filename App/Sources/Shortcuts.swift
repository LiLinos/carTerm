import AppKit
import SessionCore

/// Every command whose shortcut can be changed (technical-design.md §16.2): the menu's
/// commands, found in the menu as built, and a few that only a terminal handles. The user's
/// changes live in `SettingsStore.shortcuts`; this applies them to the menu and writes the
/// terminal's key bindings.
@MainActor
final class ShortcutCenter {
    static let shared = ShortcutCenter()

    struct Entry {
        let id: String
        let title: String
        /// The menu it is in, or 终端.
        let category: String
        let defaultCombo: KeyCombo?
        let terminalAction: String?
        let builtIn: [KeyCombo]
        weak var item: NSMenuItem?
        /// What the menu item was built with, put back when the shortcut is the default again.
        let originalKey: String
        let originalMask: NSEvent.ModifierFlags
    }

    var entries: [Entry] { own + scripts }
    private var own: [Entry] = []
    private(set) var scripts: [Entry] = []

    /// Items macOS puts into the menus itself (dictation, the character palette, the window
    /// list): not carTerm's commands. Its fn-key shortcuts (fn F, fn E, fn D) mark more of them.
    private static let systemAdded: Set<String> = ["startDictation:", "orderFrontCharacterPalette:", "makeKeyAndOrderFront:"]

    /// Reads the menu as built: its key equivalents are the defaults.
    func install(menu: NSMenu) {
        var found: [Entry] = []
        var seen: [String: Int] = [:]
        for top in menu.items {
            guard let sub = top.submenu else { continue }
            for item in sub.items {
                guard !item.isSeparatorItem, item.submenu == nil, let action = item.action else { continue }
                let name = NSStringFromSelector(action)
                if Self.systemAdded.contains(name) || item.keyEquivalentModifierMask.contains(.function) { continue }
                seen[name, default: 0] += 1
                let id = "menu." + name + (seen[name]! > 1 ? "#\(seen[name]!)" : "")
                found.append(Entry(id: id, title: item.title, category: sub.title,
                                   defaultCombo: Self.combo(key: item.keyEquivalent, mask: item.keyEquivalentModifierMask),
                                   terminalAction: nil, builtIn: [], item: item,
                                   originalKey: item.keyEquivalent, originalMask: item.keyEquivalentModifierMask))
            }
        }
        own = found + Self.terminalEntries
    }

    /// The commands that scripts have added (§24.6), with their items in the menu.
    func add(scripts items: [(id: String, item: NSMenuItem)]) {
        scripts = items.map {
            Entry(id: $0.id, title: $0.item.title, category: L("脚本"), defaultCombo: nil, terminalAction: nil, builtIn: [], item: $0.item, originalKey: "", originalMask: [])
        }
        let c = AppContext.shared
        if scripts.contains(where: { c.settings.shortcuts.isChanged($0.id) }) { c.updateShortcuts(c.settings.shortcuts) }
    }

    /// Handled by the terminal alone: no menu item. Moving between split areas and tmux panes
    /// is ⌃⌘arrows and resizing ⌃⇧⌘arrows (§13 快捷键); libghostty's own keys for them are
    /// ⌥⌘arrows and ⌃⌘arrows.
    private static var terminalEntries: [Entry] {
        func entry(_ id: String, _ title: String, _ action: String, _ d: KeyCombo, builtIn: [KeyCombo]) -> Entry {
            Entry(id: "terminal." + id, title: title, category: L("终端"), defaultCombo: d, terminalAction: action, builtIn: builtIn,
                  item: nil, originalKey: "", originalMask: [])
        }
        var out: [Entry] = []
        let names = [("left", L("移到左边的窗格或区域"), L("向左调整大小")), ("right", L("移到右边的窗格或区域"), L("向右调整大小")),
                     ("up", L("移到上边的窗格或区域"), L("向上调整大小")), ("down", L("移到下边的窗格或区域"), L("向下调整大小"))]
        for (d, title, _) in names {
            out.append(entry("goto_split:\(d)", title, "goto_split:\(d)", KeyCombo(d, command: true, control: true),
                             builtIn: [KeyCombo(d, command: true, option: true)]))
        }
        for (d, _, title) in names {
            out.append(entry("resize_split:\(d)", title, "resize_split:\(d),10", KeyCombo(d, command: true, control: true, shift: true),
                             builtIn: [KeyCombo(d, command: true, control: true)]))
        }
        out.append(entry("increase_font_size", L("放大字号"), "increase_font_size:1", KeyCombo("=", command: true), builtIn: [KeyCombo("=", command: true)]))
        out.append(entry("decrease_font_size", L("缩小字号"), "decrease_font_size:1", KeyCombo("-", command: true), builtIn: [KeyCombo("-", command: true)]))
        out.append(entry("reset_font_size", L("还原字号"), "reset_font_size", KeyCombo("0", command: true), builtIn: [KeyCombo("0", command: true)]))
        out.append(entry("clear_screen", L("清屏"), "clear_screen", KeyCombo("k", command: true), builtIn: [KeyCombo("k", command: true)]))
        // Tabs by number and scrolling: libghostty's own keys, with no menu item.
        for n in 1...8 {
            let key = KeyCombo(String(n), command: true)
            out.append(entry("goto_tab:\(n)", L("切换到第 \(n) 个标签页"), "goto_tab:\(n)", key, builtIn: [key]))
        }
        for (id, title, key) in [("last_tab", L("切换到最后一个标签页"), "9"), ("scroll_to_top", L("滚动到顶部"), "home"),
                                 ("scroll_to_bottom", L("滚动到底部"), "end"), ("scroll_page_up", L("向上翻一页"), "pageup"),
                                 ("scroll_page_down", L("向下翻一页"), "pagedown")] {
            let combo = KeyCombo(key, command: true)
            out.append(entry(id, title, id, combo, builtIn: [combo]))
        }
        return out
    }

    var bindings: [ShortcutBinding] {
        entries.map { ShortcutBinding(id: $0.id, defaultCombo: $0.defaultCombo, terminalAction: $0.terminalAction, builtIn: $0.builtIn) }
    }

    /// The shortcut in effect for a command; nil for none.
    func combo(for e: Entry) -> KeyCombo? {
        AppContext.shared.settings.shortcuts.combo(for: e.id, default: e.defaultCombo)
    }

    /// As menus show it, for a hint; nil when the command has none.
    func display(_ id: String) -> String? { entries.first { $0.id == id }.flatMap(combo(for:))?.display }

    /// For the terminal's configuration.
    func keybindLines() -> [String] {
        ShortcutConfig.keybindLines(bindings, AppContext.shared.settings.shortcuts)
    }

    /// Puts the shortcuts in effect on the menu items. Items never changed keep exactly what
    /// they were built with.
    func applyToMenu() {
        defer { QuickTerminal.shared.updateHotKey() }
        let map = AppContext.shared.settings.shortcuts
        for e in entries {
            guard let item = e.item else { continue }
            if map.isChanged(e.id) {
                let c = map.combo(for: e.id, default: e.defaultCombo)
                item.keyEquivalent = c.map(Self.menuKey) ?? ""
                item.keyEquivalentModifierMask = c.map(Self.mask) ?? []
            } else {
                item.keyEquivalent = e.originalKey
                item.keyEquivalentModifierMask = e.originalMask
            }
        }
    }

    // MARK: Keys

    private static let special: [(name: String, character: Int)] = [
        ("left", NSLeftArrowFunctionKey), ("right", NSRightArrowFunctionKey), ("up", NSUpArrowFunctionKey), ("down", NSDownArrowFunctionKey),
        ("return", 0x0D), ("tab", 0x09), ("space", 0x20), ("escape", 0x1B), ("delete", 0x08), ("forwarddelete", NSDeleteFunctionKey),
        ("home", NSHomeFunctionKey), ("end", NSEndFunctionKey), ("pageup", NSPageUpFunctionKey), ("pagedown", NSPageDownFunctionKey),
    ] + (1...12).map { ("f\($0)", NSF1FunctionKey + $0 - 1) }

    /// Characters typed with Shift on a US layout, as menus sometimes write them ("{" for ⇧[).
    private static let shifted: [Character: Character] = [
        "{": "[", "}": "]", "+": "=", "_": "-", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "|": "\\", "~": "`",
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
    ]

    /// A menu item's key equivalent as a combo; nil when it has none.
    static func combo(key: String, mask: NSEvent.ModifierFlags) -> KeyCombo? {
        guard let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1 else { return nil }
        var c = KeyCombo("", command: mask.contains(.command), control: mask.contains(.control), option: mask.contains(.option), shift: mask.contains(.shift))
        if let s = special.first(where: { $0.character == Int(scalar.value) }) ?? (scalar.value == 0x7F ? ("delete", 0x7F) : nil) {
            c.key = s.name
        } else if let base = shifted[Character(scalar)] {
            c.key = String(base); c.shift = true
        } else {
            let ch = String(scalar)
            if ch != ch.lowercased() { c.shift = true }
            c.key = ch.lowercased()
        }
        return c
    }

    static func menuKey(_ c: KeyCombo) -> String {
        if let s = special.first(where: { $0.name == c.key }), let u = UnicodeScalar(s.character) { return String(Character(u)) }
        return c.key
    }

    static func mask(_ c: KeyCombo) -> NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        if c.command { m.insert(.command) }
        if c.control { m.insert(.control) }
        if c.option { m.insert(.option) }
        if c.shift { m.insert(.shift) }
        return m
    }

    static let keyCodes: [UInt16: String] = [
        123: "left", 124: "right", 125: "down", 126: "up", 36: "return", 76: "return", 48: "tab", 49: "space", 53: "escape",
        51: "delete", 117: "forwarddelete", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
    ]

    /// The combo a key press stands for; nil for a modifier on its own.
    static func combo(from e: NSEvent) -> KeyCombo? {
        let m = e.modifierFlags
        var c = KeyCombo("", command: m.contains(.command), control: m.contains(.control), option: m.contains(.option), shift: m.contains(.shift))
        if let name = keyCodes[e.keyCode] {
            c.key = name
        } else if let base = e.characters(byApplyingModifiers: [])?.lowercased(), base.unicodeScalars.count == 1,
                  let s = base.unicodeScalars.first, s.value > 0x20, s.value != 0x7F, s.value < 0xF700 {
            c.key = base
        } else {
            return nil
        }
        return c
    }
}

/// 设置 ▸ 快捷键: the commands by menu, each with its shortcut; record, clear, restore (§16.2).
@MainActor
final class ShortcutsPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, SettingsFindable {
    private enum Row {
        case header(String)
        case entry(ShortcutCenter.Entry)
    }

    private let table = NSTableView()
    private let search = NSSearchField()
    private let record = NSButton(title: L("录制快捷键"), target: nil, action: nil)
    private let clear = NSButton(title: L("清除"), target: nil, action: nil)
    private let restore = NSButton(title: L("恢复默认"), target: nil, action: nil)
    private let restoreAll = NSButton(title: L("全部恢复默认"), target: nil, action: nil)
    private let hint = NSTextField(labelWithString: "")
    private var rows: [Row] = []
    private var monitor: Any?
    private var recordingID: String?

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 560))
        search.placeholderString = L("搜索命令或快捷键")
        search.delegate = self
        let name = NSTableColumn(identifier: .init("name"))
        name.title = L("命令")
        name.width = 380
        let key = NSTableColumn(identifier: .init("key"))
        key.title = L("快捷键")
        key.width = 170
        table.addTableColumn(name)
        table.addTableColumn(key)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.doubleAction = #selector(startRecording)
        table.target = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        // Always there: with the system's overlay scroller nothing says the list goes on, and
        // the commands of the lower menus (显示: the panels) were taken to be missing.
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.borderType = .bezelBorder
        table.floatsGroupRows = true
        for (b, a) in [(record, #selector(startRecording)), (clear, #selector(clearShortcut)), (restore, #selector(restoreDefault)),
                       (restoreAll, #selector(restoreEverything))] {
            b.target = self
            b.action = a
            b.bezelStyle = .rounded
        }
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.lineBreakMode = .byTruncatingTail
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [record, clear, restore, spacer, restoreAll])
        buttons.spacing = 8
        for x in [search, scroll, buttons, hint] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            search.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            search.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            hint.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            hint.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
        ])
        view = v
        reload()
        observer = NotificationCenter.default.addObserver(forName: Scripts.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.recordingID == nil { self.reload(keeping: self.selected?.id) } }
        }
    }
    private var observer: NSObjectProtocol?

    /// The commands; one that is chosen is selected in the list.
    var entries: [SettingsEntry] {
        ShortcutCenter.shared.entries.map { e in
            SettingsEntry(title: e.title, words: ShortcutCenter.shared.combo(for: e)?.display ?? "") { [weak self] in
                self?.search.stringValue = ""
                self?.reload(keeping: e.id)
                return nil
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopRecording()
    }

    private var map: ShortcutMap { AppContext.shared.settings.shortcuts }

    func reload(keeping id: String? = nil) {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let center = ShortcutCenter.shared
        var out: [Row] = []
        var category = ""
        for e in center.entries {
            if !q.isEmpty {
                let shown = center.combo(for: e)?.display.lowercased() ?? ""
                guard e.title.lowercased().contains(q) || shown.contains(q) || e.category.lowercased().contains(q) else { continue }
            }
            if e.category != category { category = e.category; out.append(.header(category)) }
            out.append(.entry(e))
        }
        rows = out
        table.reloadData()
        if let id, let i = rows.firstIndex(where: { if case .entry(let e) = $0 { return e.id == id }; return false }) {
            table.selectRowIndexes([i], byExtendingSelection: false)
            table.scrollRowToVisible(i)
        }
        update()
    }

    private var selected: ShortcutCenter.Entry? {
        let r = table.selectedRow
        guard r >= 0, r < rows.count, case .entry(let e) = rows[r] else { return nil }
        return e
    }

    private func update() {
        let e = selected
        record.isEnabled = e != nil
        record.title = recordingID != nil ? L("按下新的快捷键…（Esc 取消）") : L("录制快捷键")
        clear.isEnabled = e.map { ShortcutCenter.shared.combo(for: $0) != nil } ?? false
        restore.isEnabled = e.map { map.isChanged($0.id) } ?? false
        restoreAll.isEnabled = !map.overrides.isEmpty
        if recordingID == nil { hint.stringValue = L("双击一个命令，按下新的组合键（带 ⌘ 或 ⌃）") }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .header = rows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        switch rows[row] {
        case .header(let title):
            label.stringValue = title
            label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
        case .entry(let e):
            if tableColumn?.identifier.rawValue == "key" {
                let c = ShortcutCenter.shared.combo(for: e)
                label.stringValue = c?.display ?? "—"
                label.textColor = c == nil ? .tertiaryLabelColor : .labelColor
                if map.isChanged(e.id) { label.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
            } else {
                label.stringValue = e.title
            }
        }
        let cell = NSTableCellView()
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        stopRecording()
        update()
    }

    func controlTextDidChange(_ obj: Notification) { reload(keeping: selected?.id) }

    // MARK: Changing a shortcut

    @objc private func startRecording() {
        guard recordingID == nil, let e = selected else { stopRecording(); return }
        recordingID = e.id
        hint.stringValue = L("正在为“\(e.title)”录制…")
        // The next key press is the shortcut: it must not reach the menu or the table.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.recorded(event) ?? false }
            return taken ? nil : event
        }
        update()
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recordingID = nil
        update()
    }

    /// A key press while recording; true when it was taken as (an attempt at) the shortcut.
    private func recorded(_ event: NSEvent) -> Bool {
        guard let id = recordingID, event.window === view.window else { return false }
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            stopRecording()
            return true
        }
        guard let c = ShortcutCenter.combo(from: event) else { return true }
        guard c.isUsable else {
            hint.stringValue = L("“\(c.display)”不能用：要带 ⌘ 或 ⌃，否则会挡住正常打字。")
            NSSound.beep()
            return true
        }
        stopRecording()
        assign(c, to: id)
        return true
    }

    /// Gives `combo` to the command, asking first if another command has it.
    func assign(_ combo: KeyCombo, to id: String, confirmed: Bool = false) {
        let center = ShortcutCenter.shared
        guard let e = center.entries.first(where: { $0.id == id }) else { return }
        var m = map
        let users = ShortcutConfig.users(of: combo, except: id, center.bindings, m)
        if !users.isEmpty, !confirmed {
            let names = users.compactMap { u in center.entries.first { $0.id == u }?.title }.joined(separator: "、")  // l10n: ignore
            let a = NSAlert()
            a.messageText = L("“\(combo.display)”已经是“\(names)”的快捷键")
            a.informativeText = L("改给“\(e.title)”的话，“\(names)”就没有快捷键了。")
            a.addButton(withTitle: L("改给它"))
            a.addButton(withTitle: L("取消"))
            let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
                if r == .alertFirstButtonReturn { self?.assign(combo, to: id, confirmed: true) }
            }
            if let w = view.window { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
            return
        }
        for u in users {
            if let other = center.entries.first(where: { $0.id == u }) { m.set(nil, for: u, default: other.defaultCombo) }
        }
        m.set(combo, for: id, default: e.defaultCombo)
        AppContext.shared.updateShortcuts(m)
        reload(keeping: id)
    }

    @objc private func clearShortcut() {
        guard let e = selected else { return }
        stopRecording()
        var m = map
        m.set(nil, for: e.id, default: e.defaultCombo)
        AppContext.shared.updateShortcuts(m)
        reload(keeping: e.id)
    }

    @objc private func restoreDefault() {
        guard let e = selected else { return }
        stopRecording()
        // The default may be in use by another command now: that one gives it up.
        if let d = e.defaultCombo { assign(d, to: e.id) } else {
            var m = map
            m.reset(e.id)
            AppContext.shared.updateShortcuts(m)
            reload(keeping: e.id)
        }
    }

    @objc private func restoreEverything() {
        stopRecording()
        AppContext.shared.updateShortcuts(ShortcutMap())
        reload(keeping: selected?.id)
    }

    #if DEBUG
    var rowTitlesForTests: [String] {
        rows.map {
            switch $0 {
            case .header(let t): return "[\(t)]"
            case .entry(let e): return "\(e.title) = \(ShortcutCenter.shared.combo(for: e)?.display ?? "—")"
            }
        }
    }
    func searchForTests(_ q: String) { search.stringValue = q; reload() }
    func selectForTests(_ id: String) { reload(keeping: id) }
    func recordForTests() { startRecording() }
    var isRecordingForTests: Bool { recordingID != nil }
    var tableForTests: NSTableView { table }
    var hintForTests: String { hint.stringValue }
    #endif
}
