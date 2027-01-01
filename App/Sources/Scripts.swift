import AppKit
import SessionCore

/// The user's scripts (technical-design.md §24.6) as the service has them: it reads the folder,
/// runs them and knows their commands. What the user says of them is said here.
@MainActor
final class Scripts: NSObject {
    static let shared = Scripts()
    static let didChange = Notification.Name("CarTermScriptsDidChange")

    struct Script: Equatable {
        enum State: String { case new, on, off }
        var file: String, hash: String, state: State, commands: [String], error: String?
    }
    struct Command: Equatable {
        var file: String, name: String
        /// As a trigger and `settings.json` have it.
        var key: String { file + "/" + name }
        var id: String { "script." + key }
    }
    private(set) var all: [Script] = []
    private(set) var folder = ""
    private(set) var isThere = false
    var commands: [Command] { all.flatMap { s in s.commands.map { Command(file: s.file, name: $0) } } }
    static func name(_ key: String) -> String { key.firstIndex(of: "/").map { String(key[key.index(after: $0)...]) } ?? key }

    /// 显示 ▸ 脚本: there when one has a command.
    let menuItem = NSMenuItem(title: L("脚本"), action: nil, keyEquivalent: "")
    /// What waits for an answer.
    private var logs: ((String) -> Void)?, saved: [String: (String?) -> Void] = [:]

    func take(_ v: JSONValue) {
        let now = (v["list"]?.list ?? []).compactMap { s -> Script? in
            guard let file = s["file"]?.string else { return nil }
            return Script(file: file, hash: s["hash"]?.string ?? "", state: s["state"]?.string.flatMap(Script.State.init) ?? .new,
                          commands: (s["commands"]?.list ?? []).compactMap(\.string), error: s["error"]?.string)
        }
        isThere = v["list"] != nil
        folder = v["folder"]?.string ?? folder
        let had = commands
        all = now
        if had != commands { fitMenu() }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
    func fitMenu() {
        let menu = NSMenu(title: menuItem.title)
        let items = commands.map { c -> (id: String, item: NSMenuItem) in
            let i = menu.addItem(withTitle: c.name, action: #selector(chosen(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = c.id
            return (c.id, i)
        }
        menuItem.submenu = menu
        menuItem.isHidden = items.isEmpty
        ShortcutCenter.shared.add(scripts: items)
    }
    @objc private func chosen(_ i: NSMenuItem) {
        let app = NSApp.delegate as? AppDelegate
        if let id = i.representedObject as? String { run(id, tab: (app?.keyWindowController ?? app?.frontWindowController)?.activeSession?.id) }
    }

    /// `text`: what it is given beside the tab.
    func run(_ id: String, tab: UUID?, text: String? = nil) {
        guard let c = commands.first(where: { $0.id == id }) else { return }
        AgentService.shared.script("run", ["file": .string(c.file), "command": .string(c.name), "tab": tab.map { .string($0.uuidString.lowercased()) } ?? .null,
                                           "text": text.map { .string($0) } ?? .null])
    }
    /// This version of it.
    func allow(_ s: Script) { AgentService.shared.script("allow", ["file": .string(s.file), "hash": .string(s.hash)]) }
    func set(_ s: Script, on: Bool) { AgentService.shared.script("off", ["file": .string(s.file), "off": .bool(!on)]) }
    func remove(_ s: Script) { AgentService.shared.script("remove", ["file": .string(s.file)]) }
    /// A new one; `done`: why not.
    func create(_ file: String, done: @escaping (String?) -> Void) {
        saved[file] = done
        let text = """
        local c = require "carterm"

        -- \(L("命令面板里多一条命令，也可以在“快捷键”里给它配快捷键"))
        c.command("\(L("新命令"))", function(tab)
          c.notify(tab and tab.name or c.here().machine)
        end)

        """
        AgentService.shared.script("save", ["file": .string(file), "text": .string(text)])
    }
    func log(_ done: @escaping (String) -> Void) {
        logs = done
        AgentService.shared.script("log")
    }
    func heard(_ v: JSONValue) {
        switch v["do"]?.string {
        case "log":
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            logs?((v["list"]?.list ?? []).map { l in
                let file = l["file"]?.string ?? "", text = l["text"]?.string ?? ""
                return "\(f.string(from: Date(timeIntervalSince1970: Double(l["at"]?.int ?? 0))))  \(text.hasPrefix(file + ":") ? "" : file + "  ")\(text)"
            }.joined(separator: "\n"))
            logs = nil
        case "saved": saved.removeValue(forKey: v["file"]?.string ?? "")?(v["why"]?.string.map(Self.why))
        default: break
        }
    }
    private static func why(_ s: String) -> String {
        switch s {
        case "large": L("太长")
        case "taken": L("已经有这个文件")
        case "changed": L("这个文件在别处改过了")
        case "name": L("文件名要以 .lua 结尾，不能有 / 等符号")
        default: s
        }
    }
    /// In a tab's editor.
    func edit(_ file: String) {
        let path = (folder as NSString).appendingPathComponent(file)
        guard let w = NSApp.orderedWindows.lazy.compactMap({ $0.windowController as? MainWindowController }).first else {
            NSWorkspace.shared.open(URL(fileURLWithPath: path)); return
        }
        w.window?.makeKeyAndOrderFront(nil)
        w.editLocal(path, line: nil)
    }
}

/// 设置 ▸ 脚本: each with its commands and what went wrong last; whether it runs.
@MainActor
final class ScriptsPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate, SettingsFindable {
    private let table = NSTableView(), none = NSTextField(labelWithString: L("没有脚本"))
    private let add = NSButton(title: L("新建…"), target: nil, action: nil), edit = NSButton(title: L("编辑"), target: nil, action: nil)
    private let remove = NSButton(title: L("删除"), target: nil, action: nil)
    private let output = NSButton(title: L("输出"), target: nil, action: nil), open = NSButton(title: L("打开文件夹"), target: nil, action: nil)
    private var all: [Scripts.Script] = [], observer: NSObjectProtocol?
    private var selected: Scripts.Script? { all.indices.contains(table.selectedRow) ? all[table.selectedRow] : nil }

    override func loadView() {
        view = NSView()
        for (id, title, width) in [("name", L("名称"), 250.0), ("commands", L("命令"), 210.0), ("state", L("启用"), 90.0)] {
            let c = NSTableColumn(identifier: .init(id))
            (c.title, c.width) = (title, width)
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        (table.target, table.doubleAction) = (self, #selector(editTapped))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        none.textColor = .secondaryLabelColor
        for (b, a) in [(add, #selector(addTapped)), (edit, #selector(editTapped)), (remove, #selector(removeTapped)), (output, #selector(outputTapped)), (open, #selector(openTapped))] {
            (b.target, b.action) = (self, a)
        }
        let left = NSStackView(views: [add, edit, remove]), right = NSStackView(views: [output, open])
        for v in [scroll, none, left, right] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            none.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), none.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            left.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10), left.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            right.centerYAnchor.constraint(equalTo: left.centerYAnchor), right.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            left.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
        ])
        reload()
        observer = NotificationCenter.default.addObserver(forName: Scripts.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
    }
    private func reload() {
        let now = selected?.file
        all = Scripts.shared.all
        table.reloadData()
        if let i = all.firstIndex(where: { $0.file == now }) ?? (all.isEmpty ? nil : 0) { table.selectRowIndexes([i], byExtendingSelection: false) }
        none.isHidden = !all.isEmpty
        update()
    }
    private func update() {
        for b in [edit, remove] { b.isEnabled = selected != nil }
        for b in [add, output, open] { b.isEnabled = Scripts.shared.isThere }
    }
    var entries: [SettingsEntry] {
        _ = view
        return [SettingsEntry(title: L("新建脚本")) { [weak self] in self?.add }]
            + all.map { s in SettingsEntry(title: s.file, words: L("脚本") + " " + s.commands.joined(separator: " ")) { [weak self] in
                if let self, let i = all.firstIndex(where: { $0.file == s.file }) { table.selectRowIndexes([i], byExtendingSelection: false) }
                return nil
            } }
    }

    // MARK: Deeds

    @objc private func addTapped() {
        guard let w = view.window else { return }
        let a = NSAlert(), name = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        a.messageText = L("新建脚本")
        name.placeholderString = L("名称")
        a.accessoryView = name
        a.addButton(withTitle: L("新建"))
        a.addButton(withTitle: L("取消"))
        a.window.initialFirstResponder = name
        a.beginSheetModal(for: w) { [weak self] r in
            var file = name.stringValue.trimmingCharacters(in: .whitespaces)
            guard r == .alertFirstButtonReturn, !file.isEmpty else { return }
            if !file.hasSuffix(".lua") { file += ".lua" }
            Scripts.shared.create(file) { why in
                guard let why else { return Scripts.shared.edit(file) }
                self?.says(L("没能新建“\(file)”"), why)
            }
        }
    }
    private func says(_ title: String, _ more: String) {
        guard let w = view.window else { return }
        let a = NSAlert()
        (a.messageText, a.informativeText) = (title, more)
        a.beginSheetModal(for: w)
    }
    @objc private func editTapped() { if let s = selected { Scripts.shared.edit(s.file) } }
    @objc private func removeTapped() {
        guard let s = selected, let w = view.window else { return }
        let a = NSAlert()
        a.messageText = L("删除“\(s.file)”？")
        a.informativeText = L("其他后台上的也一起删除。")
        a.addButton(withTitle: L("删除")).hasDestructiveAction = true
        a.addButton(withTitle: L("取消"))
        a.beginSheetModal(for: w) { if $0 == .alertFirstButtonReturn { Scripts.shared.remove(s) } }
    }
    @objc private func openTapped() {
        let u = URL(fileURLWithPath: Scripts.shared.folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        NSWorkspace.shared.open(u)
    }
    /// What they have printed, and what went wrong.
    @objc private func outputTapped() {
        Scripts.shared.log { [weak self] s in
            guard let self, output.window != nil else { return }
            let scroll = NSTextView.scrollableTextView(), c = NSViewController(), p = NSPopover()
            guard let t = scroll.documentView as? NSTextView else { return }
            t.string = s.isEmpty ? L("还没有输出") : s
            t.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            t.isEditable = false
            t.drawsBackground = false
            scroll.drawsBackground = false
            t.textContainerInset = NSSize(width: 6, height: 8)
            scroll.frame = NSRect(x: 0, y: 0, width: 520, height: 260)
            c.view = scroll
            c.preferredContentSize = scroll.frame.size
            p.behavior = .transient
            p.contentViewController = c
            p.show(relativeTo: output.bounds, of: output, preferredEdge: .maxY)
            t.scrollToEndOfDocument(nil)
        }
    }
    @objc private func allowTapped(_ b: NSButton) { if all.indices.contains(b.tag) { Scripts.shared.allow(all[b.tag]) } }
    @objc private func toggled(_ b: NSButton) { if all.indices.contains(b.tag) { Scripts.shared.set(all[b.tag], on: b.state == .on) } }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { all.count }
    func tableViewSelectionDidChange(_ notification: Notification) { update() }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { all[row].error == nil ? 28 : 44 }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let s = all[row], cell = NSTableCellView(), content: NSView
        func label(_ t: String) -> NSTextField {
            let l = NSTextField(labelWithString: t)
            l.lineBreakMode = .byTruncatingTail
            l.toolTip = t
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return l
        }
        switch tableColumn?.identifier.rawValue {
        case "name":
            let v = NSStackView(views: [label(s.file)])
            (v.orientation, v.alignment, v.spacing) = (.vertical, .leading, 1)
            if let e = s.error {
                let l = label(e)
                l.textColor = Palette.current.warn
                l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                v.addArrangedSubview(l)
            }
            content = v
        case "commands": content = label(s.commands.joined(separator: L("、")))
        default:
            let b = s.state == .new ? NSButton(title: L("允许"), target: self, action: #selector(allowTapped(_:)))
                : NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
            b.state = s.state == .on ? .on : .off
            b.tag = row
            b.controlSize = .small
            content = b
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), content.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
