import AppKit
import SessionCore
import SSHControl

/// 设置 ▸ 机器 (technical-design.md §23.11): all machines on the left, the settings of the chosen
/// one on the right.
@MainActor
final class MachinesPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate, SettingsFindable, SettingsLeaving {
    private let list = NSTableView(), place = NSView()
    private let remove = NSButton(title: "−", target: nil, action: nil)
    private var keys: [String] = []
    /// One that is not in the list of machines, opened from its tab: here while it is shown.
    private var guest: String?
    /// The table looks for a row to select by itself as it is filled anew: that is no click.
    private var isListing = false
    private var form: MachineForm?
    private var observers: [NSObjectProtocol] = []
    private var window: NSWindow? { view.window }

    override func loadView() {
        view = NSView()
        list.addTableColumn(NSTableColumn(identifier: .init("machine")))
        list.headerView = nil
        list.rowHeight = 24
        list.dataSource = self
        list.delegate = self
        list.allowsEmptySelection = false
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        let add = NSButton(title: "+", target: self, action: #selector(addTapped))
        add.toolTip = L("添加机器…")
        remove.toolTip = L("删除机器…")
        (remove.target, remove.action) = (self, #selector(removeTapped))
        for b in [add, remove] { b.bezelStyle = .smallSquare; b.widthAnchor.constraint(equalToConstant: 24).isActive = true }
        let buttons = NSStackView(views: [add, remove])
        buttons.spacing = 0
        for v in [scroll, buttons, place] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 14), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            scroll.widthAnchor.constraint(equalToConstant: 168),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -1), buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
            place.topAnchor.constraint(equalTo: scroll.topAnchor), place.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 20),
            place.widthAnchor.constraint(equalToConstant: MachineForm.formWidth), place.bottomAnchor.constraint(equalTo: buttons.bottomAnchor),
        ])
        reload()
        for n in [SettingsStore.savedHostsDidChange, SettingsStore.hostSettingsDidChange, AppContext.profilesDidChange, Hub.didChange, Linked.didChange, Palette.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } })
        }
    }

    /// The list as it is now, and the form with it, unless something is being written there.
    private func reload() {
        let now = form?.key
        if now != guest { guest = nil }
        relist()
        if let now, keys.contains(now) {
            mark(now)
            if form?.isOld == true, form?.isDirty == false { open(now, form?.shown) }
        } else { open(keys.first ?? Machines.mac, nil) }
    }
    private func relist() {
        let all = Machines.keys
        keys = all + [guest].compactMap { $0 }.filter { !all.contains($0) }
        isListing = true
        list.reloadData()
        if let now = form?.key { mark(now) }
        isListing = false
    }
    private func mark(_ key: String) {
        if let i = keys.firstIndex(of: key), list.selectedRow != i { list.selectRowIndexes([i], byExtendingSelection: false); list.scrollRowToVisible(i) }
        remove.isEnabled = Machines.isSaved(key)
    }

    /// With what is unsaved settled first.
    func show(_ key: String, page: MachineForm.Page? = nil) {
        _ = view
        leave { [weak self] in
            guard let self else { return }
            if !keys.contains(key) { guest = key; relist() }
            open(key, page)
            focus()
        }
    }
    private func open(_ key: String, _ page: MachineForm.Page?) {
        form?.view.removeFromSuperview()
        form?.removeFromParent()
        let f = MachineForm(key: key)
        f.onSaved = { [weak self, weak f] name in self?.reloadAfter(name, f?.shown) }
        f.onBack = { [weak self, weak f] in self?.open(key, f?.shown) }
        addChild(f)
        f.view.translatesAutoresizingMaskIntoConstraints = false
        place.addSubview(f.view)
        NSLayoutConstraint.activate([
            f.view.topAnchor.constraint(equalTo: place.topAnchor), f.view.bottomAnchor.constraint(equalTo: place.bottomAnchor),
            f.view.leadingAnchor.constraint(equalTo: place.leadingAnchor), f.view.trailingAnchor.constraint(equalTo: place.trailingAnchor),
        ])
        form = f
        mark(key)
        f.begin(page, focus: false)
    }
    private func reloadAfter(_ name: String, _ page: MachineForm.Page?) {
        relist()
        open(keys.contains(name) ? name : keys.first ?? Machines.mac, page)
    }
    private func focus() { window?.makeFirstResponder(list) }

    /// What was changed and not saved is asked about.
    func leave(_ go: @escaping () -> Void) {
        guard let form, form.isDirty, let window, let key = form.key else { return go() }
        let a = NSAlert()
        a.messageText = L("保存对“\(Machines.name(key))”的改动？")
        a.addButton(withTitle: L("保存"))
        a.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        a.addButton(withTitle: L("不保存"))
        a.beginSheetModal(for: window) { [weak self] r in
            switch r {
            case .alertFirstButtonReturn: form.save { [weak self] in self?.reloadAfter(key, form.shown); go() }
            case .alertThirdButtonReturn: self?.open(key, form.shown); go()
            default: break
            }
        }
    }

    @objc private func addTapped() {
        guard let window else { return }
        leave { MachineSettings.presentNew(in: window, connects: false) { [weak self] h in self?.reloadAfter(h.name, nil) } }
    }
    @objc private func removeTapped() { if let window, let key = form?.key { Machines.delete(key, in: window) } }

    var entries: [SettingsEntry] {
        _ = view
        let fields: [(String, MachineForm.Page)] = [
            (L("地址"), .connection), (L("备用地址"), .connection), (L("用户"), .connection), (L("密码"), .connection), (L("密钥"), .connection),
            (L("跳板机"), .connection), (L("代理"), .connection), (L("以后免密登录…"), .connection), (L("服务器集成…"), .connection),
            (L("颜色"), .look), (L("启动时的命令"), .start), (L("tmux 会话"), .start), (L("断线后程序继续运行"), .start),
        ]
        return keys.map { k in SettingsEntry(title: Machines.name(k)) { [weak self] in self?.show(k); return nil } }
            // Of the one that is chosen, if it has such a page; else of the first that has.
            + fields.map { title, page in
                SettingsEntry(title: title, words: L("机器")) { [weak self] in
                    guard let self, let key = form.map(\.key).flatMap({ k in k.flatMap { MachineForm.pages(of: $0).contains(page) ? $0 : nil } }) ?? keys.first(where: { MachineForm.pages(of: $0).contains(page) }) else { return nil }
                    show(key, page: page)
                    return form?.segmentsView
                }
            }
    }

    // MARK: The list

    func numberOfRows(in tableView: NSTableView) -> Int { keys.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { SettingsCell(keys[row]) }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard !isListing, form?.isDirty == true, keys[row] != form?.key else { return true }
        let key = keys[row]
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.show(key) } }
        return false
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isListing, keys.indices.contains(list.selectedRow), keys[list.selectedRow] != form?.key else { return }
        open(keys[list.selectedRow], form?.shown)
    }

    #if DEBUG
    var formForTests: MachineForm? { form }
    var keysForTests: [String] { keys }
    var rowForTests: String { keys.indices.contains(list.selectedRow) ? keys[list.selectedRow] : "-" }
    #endif
}

/// A machine or a service in a table of the settings: its mark and its name.
@MainActor
final class SettingsCell: NSTableCellView {
    init(_ key: String) {
        super.init(frame: .zero)
        let other = Linked.shared.other(key: key), mark = HostMarkView(), name = NSTextField(labelWithString: other?.name ?? Machines.name(key))
        mark.mark = other.map(HostMark.init(other:)) ?? AppContext.shared.sign(key)
        for a in [mark.widthAnchor, mark.heightAnchor] { a.constraint(equalToConstant: 12).isActive = true }
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolTip = name.stringValue
        textField = name
        let s = NSStackView(views: [mark, name])
        s.spacing = 7
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), s.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            s.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not supported") }
}
