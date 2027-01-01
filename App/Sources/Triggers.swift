import AppKit
import SessionCore
import SSHControl

/// What triggers did lately (technical-design.md §17.4 最近触发): for seeing whether a rule
/// works. In memory only.
@MainActor
final class TriggerLog {
    static let shared = TriggerLog()
    static let didChange = Notification.Name("CarTermTriggerLogDidChange")
    static let limit = 50

    struct Entry {
        let date: Date
        let place: String
        let rule: String
        let line: String
    }
    private(set) var entries: [Entry] = []
    /// Rules switched off for being slow, as text to show.
    private(set) var notes: [String] = []

    func fired(_ f: TriggerFiring, in place: String) {
        entries.append(Entry(date: Date(), place: place, rule: f.name, line: f.line))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// A rule took too long: `highlight` when it was the colouring (off everywhere), otherwise
    /// its actions in one terminal.
    func slow(_ id: UUID, highlight: Bool) {
        let name = AppContext.shared.triggers.first { $0.id == id }.map { $0.name.isEmpty ? $0.pattern : $0.name } ?? "?"
        let note = highlight ? L("“\(name)”的高亮匹配太慢，已停用，改过规则后恢复。") : L("“\(name)”匹配太慢，已在一个终端里停用。")
        if !notes.contains(note) { notes.append(note) }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    #if DEBUG
    func clearForTests() { entries = []; notes = [] }
    #endif

    /// Lines the triggers did not see, over every terminal open now.
    var dropped: Int { ((NSApp.delegate as? AppDelegate)?.everySession ?? []).reduce(0) { $0 + $1.triggerDropped } }

    func text() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        var out = notes
        let d = dropped
        if d > 0 { out.append(L("输出太多时有 \(d) 行没有参加匹配。")) }
        out += entries.reversed().map { "\(f.string(from: $0.date))  \($0.place)  [\($0.rule)]  \($0.line)" }
        return out.isEmpty ? L("还没有触发过。") : out.joined(separator: "\n")
    }
}

/// 设置 ▸ 终端 ▸ 触发器: the rules, the form for the selected one, and what fired lately
/// (technical-design.md §17.4).
@MainActor
final class TriggersEditor: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static var current: TriggersEditor?
    private let sheet: NSWindow
    private let table = NSTableView()
    private var rules: [Trigger]
    private let removeButton = NSButton(title: "−", target: nil, action: nil)

    private let name = NSTextField()
    private let pattern = NSTextField()
    private let problem = NSTextField(labelWithString: "")
    private let sample = NSTextField()
    private let sampleResult = NSTextField(labelWithString: "")
    private let ignoreCase = NSButton(checkboxWithTitle: L("忽略大小写"), target: nil, action: nil)
    private let instant = NSButton(checkboxWithTitle: L("不等换行（Password: 这类后面不换行的提示）"), target: nil, action: nil)
    private let foreground = NSPopUpButton()
    private let background = NSPopUpButton()
    private let notify = NSButton(checkboxWithTitle: L("发系统通知"), target: nil, action: nil)
    private let notifyWhen = NSPopUpButton()
    private let markTab = NSButton(checkboxWithTitle: L("标记标签页"), target: nil, action: nil)
    private let bell = NSButton(checkboxWithTitle: L("响铃"), target: nil, action: nil)
    /// Which command of a script (§24.6); there only when there are any.
    private let script = NSPopUpButton()
    private var scriptRow: NSGridRow?
    /// Which machines it is for: all, only some, all but some; and those.
    private let scope = NSPopUpButton(), machines = NSButton(title: "", target: nil, action: nil)
    private let log = NSTextView()
    private var form: [NSControl] = []
    private var logObserver: NSObjectProtocol?

    static func present(in window: NSWindow, done: @escaping () -> Void = {}) {
        let e = TriggersEditor()
        current = e
        window.beginSheet(e.sheet) { _ in
            if let o = current?.logObserver { NotificationCenter.default.removeObserver(o) }
            current = nil
            done()
        }
    }

    private override init() {
        rules = AppContext.shared.triggers
        sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        build()
        if !rules.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        show()
        refreshLog()
        logObserver = NotificationCenter.default.addObserver(forName: TriggerLog.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLog() }
        }
    }

    private static let colorTitles: [(TriggerColor, String)] = [
        (.red, L("红")), (.orange, L("橙")), (.yellow, L("黄")), (.green, L("绿")), (.blue, L("蓝")), (.magenta, L("洋红")), (.cyan, L("青")),
    ]

    private func build() {
        for (id, title, width) in [("on", L("启用"), 44.0), ("name", L("名称"), 170.0), ("pattern", L("正则"), 180.0), ("does", L("动作"), 90.0), ("for", L("用于"), 120.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            table.addTableColumn(c)
        }
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let add = NSButton(title: "+", target: self, action: #selector(addRule))
        removeButton.target = self
        removeButton.action = #selector(removeRule)
        for b in [add, removeButton] { b.bezelStyle = .smallSquare; b.widthAnchor.constraint(equalToConstant: 24).isActive = true }
        let buttons = NSStackView(views: [add, removeButton])
        buttons.spacing = 0

        let dark = Palette.current.isDark
        for (popup, isBackground) in [(foreground, false), (background, true)] {
            popup.addItem(withTitle: L("不改"))
            for (c, title) in Self.colorTitles {
                popup.addItem(withTitle: title)
                let rgb = isBackground ? c.background(dark: dark) : c.foreground(dark: dark)
                popup.lastItem?.image = NSImage.swatch(NSColor(
                    srgbRed: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255, blue: CGFloat(rgb & 0xff) / 255, alpha: 1))
                popup.lastItem?.representedObject = c.rawValue
            }
        }
        notifyWhen.addItems(withTitles: [L("标签页不在眼前时"), L("总是")])
        scope.addItems(withTitles: [L("所有机器"), L("只用于"), L("除了")])
        scope.target = self
        scope.action = #selector(scopeChosen)
        machines.target = self
        machines.action = #selector(chooseMachines)
        machines.lineBreakMode = .byTruncatingTail
        machines.widthAnchor.constraint(lessThanOrEqualToConstant: 380).isActive = true
        name.placeholderString = L("给自己看的名字")
        pattern.placeholderString = L("例如 \\b(error|failed)\\b")
        pattern.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        sample.placeholderString = L("粘贴一行输出，看这条规则是否匹配")
        sample.font = pattern.font
        for f in [name, pattern, sample] { f.delegate = self }
        problem.textColor = .systemRed
        for l in [problem, sampleResult] { l.font = .systemFont(ofSize: 11); l.lineBreakMode = .byTruncatingTail }
        form = [name, pattern, sample, ignoreCase, instant, foreground, background, notify, notifyWhen, markTab, bell, script, scope]
        for c in [ignoreCase, instant, foreground, background, notify, notifyWhen, markTab, bell, script] as [NSControl] {
            c.target = self
            c.action = #selector(formChanged)
        }

        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.alignment = .right
            return l
        }
        func row(_ views: [NSView]) -> NSStackView {
            let r = NSStackView(views: views)
            r.spacing = 8
            return r
        }
        let none = NSGridCell.emptyContentView
        let grid = NSGridView(views: [
            [label(L("名称：")), name],
            [label(L("正则：")), pattern],
            [none, problem],
            [label(L("试一行：")), sample],
            [none, sampleResult],
            [label(L("匹配：")), row([ignoreCase, instant])],
            [label(L("高亮：")), row([NSTextField(labelWithString: L("文字")), foreground, NSTextField(labelWithString: L("背景")), background])],
            [label(L("通知：")), row([notify, notifyWhen])],
            [label(L("其他：")), row([markTab, bell])],
            [label(L("脚本：")), script],
            [label(L("用于：")), row([scope, machines])],
        ])
        scriptRow = grid.cell(for: script)?.row
        grid.rowSpacing = 6
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        for f in [name, pattern, sample] { f.widthAnchor.constraint(equalToConstant: 500).isActive = true }

        let hint = NSTextField(wrappingLabelWithString: L("输出里有一行匹配时执行。通知里会写出那一行；vim 等全屏程序里不匹配。"))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let logTitle = NSTextField(labelWithString: L("最近触发"))
        logTitle.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        logTitle.textColor = .secondaryLabelColor
        log.isEditable = false
        log.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        log.textContainerInset = NSSize(width: 4, height: 4)
        log.isVerticallyResizable = true
        log.autoresizingMask = [.width]
        let logScroll = NSScrollView()
        logScroll.documentView = log
        logScroll.hasVerticalScroller = true
        logScroll.borderType = .bezelBorder
        let done = NSButton(title: L("完成"), target: self, action: #selector(close))
        done.keyEquivalent = "\r"

        let v = NSView()
        for sub in [scroll, buttons, grid, hint, logTitle, logScroll, done] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
            scroll.heightAnchor.constraint(equalToConstant: 152),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -1),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            grid.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 12),
            grid.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor),
            hint.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            logTitle.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 12),
            logTitle.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            logScroll.topAnchor.constraint(equalTo: logTitle.bottomAnchor, constant: 4),
            logScroll.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            logScroll.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            logScroll.heightAnchor.constraint(equalToConstant: 96),
            done.topAnchor.constraint(equalTo: logScroll.bottomAnchor, constant: 12),
            done.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
        ])
        sheet.contentView = v
    }

    private var selected: Int? {
        let r = table.selectedRow
        return r >= 0 && r < rules.count ? r : nil
    }

    private static func summary(_ t: Trigger) -> String {
        var parts: [String] = []
        if t.highlights { parts.append(L("高亮")) }
        if t.notify != nil { parts.append(L("通知")) }
        if t.markTab { parts.append(L("标记")) }
        if t.bell { parts.append(L("响铃")) }
        if t.run != nil { parts.append(L("脚本")) }
        return parts.isEmpty ? "—" : parts.joined(separator: " ")    // l10n: ignore
    }
    private static func places(_ t: Trigger) -> String {
        if let o = t.only { return o.isEmpty ? "—" : MachineChecks.names(o) }    // l10n: ignore
        return t.except.map { L("除了 \(MachineChecks.names($0))") } ?? L("所有机器")
    }

    /// The form shows the selected rule (or is switched off with none).
    private func show() {
        let t = selected.map { rules[$0] }
        for c in form { c.isEnabled = t != nil }
        removeButton.isEnabled = t != nil
        name.stringValue = t?.name ?? ""
        pattern.stringValue = t?.pattern ?? ""
        ignoreCase.state = t?.ignoreCase == true ? .on : .off
        instant.state = t?.instant == true ? .on : .off
        func pick(_ popup: NSPopUpButton, _ c: TriggerColor?) {
            popup.selectItem(at: c.flatMap { c in Self.colorTitles.firstIndex { $0.0 == c } }.map { $0 + 1 } ?? 0)
        }
        pick(foreground, t?.foreground)
        pick(background, t?.background)
        notify.state = t?.notify != nil ? .on : .off
        notifyWhen.selectItem(at: t?.notify == .always ? 1 : 0)
        markTab.state = t?.markTab == true ? .on : .off
        bell.state = t?.bell == true ? .on : .off
        // One whose script is not there stays what it is.
        var commands = Scripts.shared.commands.map(\.key)
        if let r = t?.run, !commands.contains(r) { commands.append(r) }
        script.removeAllItems()
        script.addItem(withTitle: L("不运行"))
        for c in commands { script.menu?.addItem(withTitle: Scripts.name(c), action: nil, keyEquivalent: "").representedObject = c }
        script.selectItem(at: t?.run.flatMap(commands.firstIndex).map { $0 + 1 } ?? 0)
        scriptRow?.isHidden = commands.isEmpty
        scope.selectItem(at: t?.only != nil ? 1 : t?.except != nil ? 2 : 0)
        showMachines()
        check()
    }

    // MARK: 用于

    private func showMachines() {
        let t = selected.map { rules[$0] }, its = t?.only ?? t?.except
        machines.isHidden = its == nil
        machines.title = its?.isEmpty == false ? MachineChecks.names(its!) : L("选择机器…")
        machines.toolTip = its?.isEmpty == false ? machines.title : nil
    }
    @objc private func scopeChosen() {
        guard let i = selected else { return }
        let its = rules[i].only ?? rules[i].except ?? []
        set(scope.indexOfSelectedItem, its, of: i)
        if scope.indexOfSelectedItem > 0, its.isEmpty {
            sheet.contentView?.layoutSubtreeIfNeeded()
            chooseMachines()
        }
    }
    /// 1: for these only, 2: for all but these, 0: for all.
    private func set(_ kind: Int, _ its: [String], of i: Int) {
        rules[i].only = kind == 1 ? its.sorted() : nil
        rules[i].except = kind == 2 ? its.sorted() : nil
        save()
        table.reloadData(forRowIndexes: [i], columnIndexes: IndexSet(0..<table.numberOfColumns))
        showMachines()
    }
    @objc private func chooseMachines() {
        guard let i = selected else { return }
        let list = MachineChecks(checked: Set(rules[i].only ?? rules[i].except ?? [])), c = NSViewController(), p = NSPopover()
        list.onChange = { [weak self, weak list] in
            guard let self, let list, rules.indices.contains(i) else { return }
            set(scope.indexOfSelectedItem, Array(list.checked), of: i)
        }
        c.view = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 230))
        list.frame = c.view.bounds.insetBy(dx: 12, dy: 12)
        list.autoresizingMask = [.width, .height]
        c.view.addSubview(list)
        p.behavior = .transient
        p.contentViewController = c
        p.show(relativeTo: machines.bounds, of: machines, preferredEdge: .maxY)
    }

    /// The pattern's problem, and whether the sample line matches.
    private func check() {
        guard let i = selected else { problem.stringValue = ""; sampleResult.stringValue = ""; notifyWhen.isEnabled = false; return }
        let t = rules[i]
        notifyWhen.isEnabled = t.notify != nil
        if t.pattern.isEmpty {
            problem.stringValue = L("还没有写正则，这条规则不生效。")
        } else if let p = t.patternProblem {
            problem.stringValue = L("正则写得不对，这条规则不生效：\(p)")
        } else {
            problem.stringValue = ""
        }
        let line = sample.stringValue
        if line.isEmpty || t.patternProblem != nil {
            sampleResult.stringValue = ""
        } else if let r = t.firstMatch(in: line) {
            sampleResult.stringValue = L("匹配：“\(String(line[r]))”")
            sampleResult.textColor = .systemGreen
        } else {
            sampleResult.stringValue = L("不匹配")
            sampleResult.textColor = .secondaryLabelColor
        }
    }

    /// Reads the form into the selected rule and saves.
    @objc private func formChanged() {
        guard let i = selected else { return }
        var t = rules[i]
        t.name = name.stringValue
        t.pattern = pattern.stringValue
        t.ignoreCase = ignoreCase.state == .on
        t.instant = instant.state == .on
        t.foreground = (foreground.selectedItem?.representedObject as? String).flatMap(TriggerColor.init(rawValue:))
        t.background = (background.selectedItem?.representedObject as? String).flatMap(TriggerColor.init(rawValue:))
        t.notify = notify.state == .on ? (notifyWhen.indexOfSelectedItem == 1 ? .always : .whenAway) : nil
        t.markTab = markTab.state == .on
        t.bell = bell.state == .on
        t.run = script.selectedItem?.representedObject as? String
        rules[i] = t
        save()
        table.reloadData(forRowIndexes: [i], columnIndexes: IndexSet(0..<table.numberOfColumns))
        check()
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === sample { check() } else { formChanged() }
    }

    /// "除了" nobody is for all.
    private func save() {
        AppContext.shared.updateTriggers(rules.map { var t = $0; if t.except?.isEmpty == true { t.except = nil }; return t })
    }

    private func refreshLog() { log.string = TriggerLog.shared.text() }

    @objc private func addRule() {
        guard rules.count < Trigger.limit else { NSSound.beep(); return }
        rules.append(Trigger(name: L("新规则")))
        save()
        table.reloadData()
        table.selectRowIndexes([rules.count - 1], byExtendingSelection: false)
        table.scrollRowToVisible(rules.count - 1)
        show()
        sheet.makeFirstResponder(pattern)
    }

    @objc private func removeRule() {
        guard let i = selected else { return }
        rules.remove(at: i)
        save()
        table.reloadData()
        if !rules.isEmpty { table.selectRowIndexes([min(i, rules.count - 1)], byExtendingSelection: false) }
        show()
    }

    @objc private func toggled(_ sender: NSButton) {
        let i = table.row(for: sender)
        guard i >= 0, i < rules.count else { return }
        rules[i].enabled = sender.state == .on
        save()
    }

    @objc private func close() {
        sheet.makeFirstResponder(nil)
        sheet.sheetParent?.endSheet(sheet)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rules.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = rules[row]
        let cell = NSTableCellView()
        let content: NSView
        switch tableColumn?.identifier.rawValue {
        case "on":
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
            b.state = t.enabled ? .on : .off
            content = b
        case "name":
            content = NSTextField(labelWithString: t.name)
        case "pattern":
            let l = NSTextField(labelWithString: t.pattern)
            l.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            if t.patternProblem != nil { l.textColor = .systemRed }
            content = l
        case "for":
            content = NSTextField(labelWithString: Self.places(t))
            content.toolTip = Self.places(t)
        default:
            content = NSTextField(labelWithString: Self.summary(t))
        }
        (content as? NSTextField)?.lineBreakMode = .byTruncatingTail
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            content.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { show() }

    #if DEBUG
    static var currentForTests: TriggersEditor? { current }
    var rulesForTests: [Trigger] { rules }
    var sheetForTests: NSWindow { sheet }
    func selectForTests(_ i: Int) { table.selectRowIndexes([i], byExtendingSelection: false); show() }
    func setPatternForTests(_ p: String) { pattern.stringValue = p; formChanged() }
    func setSampleForTests(_ s: String) { sample.stringValue = s; check() }
    var problemForTests: String { problem.stringValue }
    var sampleResultForTests: String { sampleResult.stringValue }
    func addForTests() { addRule() }
    func removeForTests() { removeRule() }
    func closeForTests() { close() }
    var logForTests: String { log.string }
    func setScopeForTests(_ kind: Int, _ its: [String]) { if let i = selected { scope.selectItem(at: kind); set(kind, its, of: i) } }
    var placesForTests: [String] { rules.map(Self.places) }
    #endif
}
