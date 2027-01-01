import AppKit
import SessionCore
import SSHControl

/// Dock page "端口转发" (technical-design.md §5.7): one line per port of the active host,
/// forwarded or only listening there, and a field to name a port or narrow the list.
@MainActor
final class PortForwardsView: SolidView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    private var manager: PortForwards?
    private var observer: UUID?
    private var listeners: [RemoteListener] = []
    private var rows: [PortRow] = []
    private var listenerTimer: Timer?
    private var visible = false

    /// Esc with nothing typed: back to the terminal. (Over a maximised terminal the window
    /// puts the panel away before it gets here.)
    var onEscape: (() -> Void)?

    /// Self-tests bring their own: the general one is the author's.
    var pasteboard = NSPasteboard.general

    private let field = FlatSearchField()
    private let table = KeyTableView()
    private let note = NSTextField(labelWithString: "")
    private let message = NSTextField(labelWithString: "")
    private let content = NSView()
    private var addButton: NSButton!

    /// Something asked to be selected once it is in the list (a forwarding being set up).
    private var wantedSelection: PortForward?
    /// What the listeners' reading has to say, and a passing word over it.
    private var status = ""
    private var flash: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }
        field.placeholderString = L("输入端口，↩ 转发；或过滤")
        field.toolTip = L("3000 转发服务器的 3000 端口；也可以写 8080:3000、db:5432、8080:db:5432、-R 9000:localhost:3000、-D 1080")
        field.controlSize = .small
        field.font = Fonts.ui
        field.delegate = self
        addButton = PanelHeader.iconButton("plus", L("新建转发…"), target: self, action: #selector(newForward))
        note.font = Fonts.uiSmall
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        table.addTableColumn(NSTableColumn(identifier: .init("port")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 22
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.tableColumns[0].resizingMask = .autoresizingMask
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.onKey = { [weak self] e in self?.key(e) ?? false }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let top = NSStackView(views: [field, addButton, note])
        top.spacing = 6
        for v in [top, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        message.font = Fonts.ui
        message.alignment = .center
        for v in [content, message] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let wide = field.widthAnchor.constraint(equalToConstant: 300)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            wide,
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            top.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -8).yielding(),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor).yielding(),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        bind(nil, isLocal: false)
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        let p = Palette.current
        note.textColor = p.secondaryText
        message.textColor = p.secondaryText
        addButton?.contentTintColor = p.secondaryText
        let sel = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(sel, byExtendingSelection: false)
    }

    /// The lines end where the page does, also when it gets narrower: their buttons are there.
    override func layout() {
        super.layout()
        table.sizeLastColumnToFit()
    }

    /// The page has the keyboard: in the field, or (nothing to type there) wherever Esc works.
    func focus() { window?.makeFirstResponder(manager == nil ? table : field) }

    // MARK: Binding

    /// The active tab's host (nil: no tab, or a local tab).
    func bind(_ m: PortForwards?, isLocal: Bool, isContainer: Bool = false) {
        if m != nil, m === manager { return }        // another tab of the same host
        if let manager, let observer { manager.removeObserver(observer) }
        manager = m
        observer = m?.observe { [weak self] in self?.rebuild() }
        listeners = []
        status = ""
        flash = nil
        wantedSelection = nil
        field.stringValue = ""
        content.isHidden = m == nil
        message.isHidden = m != nil
        message.stringValue = isLocal ? L("本机标签页没有端口转发")
            : isContainer ? L("容器的端口在创建时映射，这里不提供端口转发")
            : L("打开一个远程主机的标签页后在这里管理端口转发")
        rebuild()
        showNote()
        if visible { refreshListeners() }
    }

    /// Shown or hidden as the dock page changes; the listener list refreshes while shown.
    func setVisible(_ v: Bool) {
        visible = v
        isHidden = !v
        listenerTimer?.invalidate()
        listenerTimer = nil
        guard v else { return }
        refreshListeners()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.listenerTick() } }
        RunLoop.main.add(t, forMode: .common)
        listenerTimer = t
    }

    /// The list is read from the server (an ssh and a command there each time): only while
    /// somebody can see it. Left open on this page with carTerm in the background, it asked
    /// every five seconds for as long as the app ran.
    private func listenerTick() {
        var seen = NSApp.isActive && window?.occlusionState.contains(.visible) == true
        #if DEBUG
        // Self-tests launched from a shell are never the active app.
        if UserDefaults.standard.bool(forKey: "selfTestIgnoreActive") { seen = true }
        #endif
        if seen { refreshListeners() } else { stale = true }
    }
    /// A refresh was skipped while out of sight: the next look gets a fresh list.
    private var stale = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        guard window != nil else { return }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.visible, self.stale else { return }
                self.refreshListeners()
            }
        }
    }
    private var activeObserver: NSObjectProtocol?

    private func refreshListeners() {
        stale = false
        guard let m = manager else { return }
        Task { [weak self] in
            let r = await m.listeners()
            guard let self, self.manager === m else { return }
            switch r {
            case .success(let l):
                self.listeners = l
                self.status = l.isEmpty || l.contains(where: { $0.process != nil }) ? "" : L("进程名只显示自己用户的")
            case .failure(.notConnected):
                self.listeners = []
                self.status = L("未连接")
            case .failure(.command(let why)):
                self.status = L("读取失败：\(why.prefix(60))")
            }
            self.rebuild()
            self.showNote()
        }
    }

    private func showNote() {
        guard let m = manager else { return }
        note.stringValue = flash ?? ([m.target.value, status].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    private func say(_ s: String) {
        flash = s
        showNote()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.flash == s else { return }
            self.flash = nil
            self.showNote()
        }
    }

    // MARK: The list

    /// The rows for what is known and typed now. The selection stays on what it was on; while
    /// something is typed it starts on the first line, which is what Return takes.
    private func rebuild(typed: Bool = false) {
        let before = table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow] : nil
        let new = manager.map { m in
            PortRow.rows(items: m.items, listeners: listeners, query: field.stringValue) { m.suggestedForward(for: $0) }
        } ?? []
        if new != rows {
            rows = new
            table.reloadData()
        }
        var target: Int?
        if let f = wantedSelection {
            target = rows.firstIndex { $0.item?.forward == f }
            if target != nil { wantedSelection = nil }
        } else if typed {
            target = field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty || rows.isEmpty ? nil : 0
        }
        if target == nil, !typed, let before {
            target = rows.firstIndex { $0.item != nil && $0.item?.forward == before.item?.forward }
                ?? rows.firstIndex { $0.destination != nil && $0.destination == before.destination }
        }
        if let target {
            if table.selectedRow != target { table.selectRowIndexes([target], byExtendingSelection: false) }
            table.scrollRowToVisible(target)
        } else if table.selectedRow >= 0 {
            table.deselectAll(nil)
        }
    }

    func controlTextDidChange(_ obj: Notification) { wantedSelection = nil; rebuild(typed: true) }

    private func clearField() {
        guard !field.stringValue.isEmpty else { return }
        field.stringValue = ""
        field.currentEditor()?.string = ""
    }

    // MARK: Actions

    enum Action {
        case open, copy, stop, start, forward
        var title: String {
            switch self {
            case .open: L("打开")
            case .copy: L("拷贝")
            case .stop: L("停止")
            case .start: L("启动")
            case .forward: L("转发")
            }
        }
    }

    private func actions(_ r: PortRow) -> [Action] {
        guard let it = r.item else { return [.forward] }
        switch it.state {
        case .running: return it.forward.kind == .local ? [.open, .copy, .stop] : [.copy, .stop]
        case .starting: return []
        case .stopped, .failed: return [.start]
        }
    }

    private func title(_ a: Action, _ r: PortRow) -> String {
        if a == .start, case .failed = r.item?.state { return L("重试") }
        return a.title
    }

    /// Where it is reached: on this Mac, or (-R) on the server.
    private static func address(_ f: PortForward) -> String { "localhost:\(f.listenPort)" }

    private func perform(_ a: Action, _ r: PortRow, thenOpen: Bool = false) {
        guard let m = manager else { return }
        switch a {
        case .open:
            if let f = r.item?.forward { open(f) }
        case .copy:
            guard let f = r.item?.forward else { return }
            pasteboard.clearContents()
            pasteboard.setString(Self.address(f), forType: .string)
            say(L("已拷贝 \(Self.address(f))"))
        case .stop:
            if let f = r.item?.forward { Task { await m.stop(f) } }
        case .start, .forward:
            guard let f = r.item?.forward ?? r.proposal ?? r.listener.map({ m.suggestedForward(for: $0) }) else { return }
            wantedSelection = f
            clearField()
            rebuild()
            // What goes wrong is written in its line.
            Task { [weak self] in
                let why = r.item == nil ? await m.add(f) : await m.start(f)
                if why == nil, thenOpen { self?.open(f) }
            }
        }
    }

    private func open(_ f: PortForward) {
        let scheme = [443, 8443].contains(f.hostPort) ? "https" : "http"
        guard f.kind == .local, let url = URL(string: "\(scheme)://\(Self.address(f))") else { return }
        #if DEBUG
        if let openedForTests { openedForTests(url); return }
        #endif
        NSWorkspace.shared.open(url)
    }

    private func row(at i: Int) -> PortRow? { i >= 0 && i < rows.count ? rows[i] : nil }

    /// Return, or a double-click: forward it, or start it again; running, look at it.
    private func activate(_ i: Int) {
        guard let r = row(at: i), let a = actions(r).first, a != .copy else { NSSound.beep(); return }
        if a == .open { clearField(); rebuild() }
        perform(a, r)
    }

    @objc private func doubleClicked() { if table.clickedRow >= 0 { activate(table.clickedRow) } }

    private func copySelected() -> Bool {
        guard let r = row(at: table.selectedRow), actions(r).contains(.copy) else { return false }
        perform(.copy, r)
        return true
    }

    /// ⌘C from the list.
    @objc func copy(_ sender: Any?) { if !copySelected() { NSSound.beep() } }

    /// ⌘C from the field with nothing selected in it: the line's address.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, event.charactersIgnoringModifiers == "c",
           let e = field.currentEditor(), e === window?.firstResponder, e.selectedRange.length == 0, copySelected() { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func key(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 36, 76:
            if !e.isARepeat { activate(table.selectedRow) }
            return true
        case 51, 117:
            if let r = row(at: table.selectedRow), actions(r).contains(.stop) { perform(.stop, r) } else { NSSound.beep() }
            return true
        case 53:
            onEscape?()
            return true
        case 126 where table.selectedRow <= 0:
            focus()
            return true
        default: return false
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.isARepeat == true { return true }
            activate(table.selectedRow)
            return true
        case #selector(NSResponder.cancelOperation(_:)) where field.stringValue.isEmpty:
            onEscape?()
            return true
        case #selector(NSResponder.moveDown(_:)):
            guard !rows.isEmpty else { return true }
            window?.makeFirstResponder(table)
            if table.selectedRow < 0 { table.selectRowIndexes([0], byExtendingSelection: false) }
            return true
        default: return false
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu, for: table.clickedRow) }

    private func fill(_ menu: NSMenu, for i: Int) {
        menu.removeAllItems()
        guard let m = manager, let r = row(at: i) else { return }
        for a in actions(r) {
            menu.addItem(BlockMenuItem(title: a == .copy ? L("拷贝地址") : title(a, r)) { [weak self] in self?.perform(a, r) })
        }
        guard let it = r.item else {
            menu.addItem(BlockMenuItem(title: L("转发并打开")) { [weak self] in self?.perform(.forward, r, thenOpen: true) })
            let f = r.proposal ?? r.listener.map { m.suggestedForward(for: $0) }
            menu.addItem(BlockMenuItem(title: L("选择本机端口…")) { [weak self] in self?.form(f, focusListen: true) })
            return
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(BlockMenuItem(title: L("编辑…")) { [weak self] in self?.form(it.forward, auto: it.autoStart, replacing: it.forward) })
        let auto = BlockMenuItem(title: L("连接后自动启动")) { m.setAutoStart(it.forward, !it.autoStart) }
        auto.state = it.autoStart ? .on : .off
        menu.addItem(auto)
        menu.addItem(.separator())
        menu.addItem(BlockMenuItem(title: L("删除")) { Task { await m.remove(it.forward) } })
    }

    // MARK: New and edited ones

    private static let kinds: [PortForward.Kind] = [.local, .remote, .dynamic]
    /// The open form's target fields: a SOCKS proxy has none.
    private var targetFields: [NSTextField] = []

    @objc private func newForward() { form(nil) }

    @objc private func kindChosen(_ p: NSPopUpButton) {
        targetFields.forEach { $0.isEnabled = Self.kinds[max(0, p.indexOfSelectedItem)] != .dynamic }
    }

    private func form(_ f: PortForward?, auto autoStart: Bool = false, replacing old: PortForward? = nil, focusListen: Bool = false, problem: String? = nil) {
        guard let m = manager, let window else { return }
        let kind = NSPopUpButton()
        kind.addItems(withTitles: [L("本机端口 → 服务器上的地址（-L）"), L("服务器端口 → 本机的地址（-R）"), L("本机 SOCKS 代理（-D）")])
        kind.selectItem(at: f.flatMap { Self.kinds.firstIndex(of: $0.kind) } ?? 0)
        kind.target = self
        kind.action = #selector(kindChosen(_:))
        func number(_ n: Int?) -> String { n.map { $0 > 0 ? String($0) : "" } ?? "" }
        let listen = NSTextField(string: number(f?.listenPort))
        listen.placeholderString = L("留空则自动选择")
        let host = NSTextField(string: f.map(\.host) ?? "localhost")
        let port = NSTextField(string: number(f?.hostPort))
        port.placeholderString = L("例如 3000")
        let auto = NSButton(checkboxWithTitle: L("连接后自动启动"), target: nil, action: nil)
        auto.state = autoStart ? .on : .off
        for f in [listen, host, port] { f.widthAnchor.constraint(equalToConstant: 200).isActive = true }
        targetFields = [host, port]
        kindChosen(kind)
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L("类型：")), kind],
            [NSTextField(labelWithString: L("目标地址：")), host],
            [NSTextField(labelWithString: L("目标端口：")), port],
            [NSTextField(labelWithString: L("监听端口：")), listen],
            [NSGridCell.emptyContentView, auto],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        let a = NSAlert()
        a.messageText = old == nil ? L("新建端口转发（\(m.target.value)）") : L("编辑端口转发（\(m.target.value)）")
        a.informativeText = problem ?? L("本机一侧只监听 127.0.0.1。目标地址按发起连接的一端解析：-L 在服务器上，-R 在本机。")
        a.accessoryView = grid
        a.addButton(withTitle: old == nil ? L("启动") : L("保存"))
        a.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        a.window.initialFirstResponder = focusListen ? listen : port
        a.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            func value(_ t: NSTextField) -> Int { Int(t.stringValue.trimmingCharacters(in: .whitespaces)) ?? (t.stringValue.isEmpty ? 0 : -1) }
            var new = PortForward(kind: Self.kinds[max(0, kind.indexOfSelectedItem)], listenPort: value(listen),
                                  host: host.stringValue.trimmingCharacters(in: .whitespaces), hostPort: value(port))
            if new.kind == .dynamic { new.host = "localhost"; new.hostPort = 0 }
            let typed = new                      // what comes back when it cannot be
            if new.listenPort == 0 {
                switch new.kind {
                case .local: new.listenPort = new.hostPort > 0 ? m.suggestedForward(for: RemoteListener(address: new.host, port: new.hostPort)).listenPort : 0
                case .remote: new.listenPort = new.hostPort
                case .dynamic: new.listenPort = 1080
                }
            }
            let on = auto.state == .on
            guard new.isValid else {
                self.form(typed, auto: on, replacing: old, problem: L("端口应在 1–65535 之间，目标地址只能包含字母、数字和 . - _ :"))
                return
            }
            self.wantedSelection = new
            self.clearField()
            Task {
                if let old { await m.replace(old, with: new, autoStart: on) } else { _ = await m.add(new, autoStart: on) }
            }
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FlatRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = rows[row], p = Palette.current
        let v = PortRowView()
        let loud = r.isBackground ? p.secondaryText : p.text
        switch r.item?.state {
        case .running: v.dot.stringValue = "●"; v.dot.textColor = p.good
        case .starting: v.dot.stringValue = "…"; v.dot.textColor = p.secondaryText
        case .stopped: v.dot.stringValue = "○"; v.dot.textColor = p.secondaryText
        case .failed: v.dot.stringValue = "✕"; v.dot.textColor = p.bad
        case nil: v.dot.stringValue = ""
        }
        let f = r.item?.forward ?? r.proposal
        switch f?.kind {
        case .dynamic: v.port.stringValue = "SOCKS"; v.name.stringValue = L("代理")
        case .remote: v.port.stringValue = String(f!.listenPort); v.name.stringValue = L("反向")
        case .local, nil:
            v.port.stringValue = (f?.hostPort ?? r.listener?.port).map { String($0) } ?? ""
            v.name.stringValue = r.listener?.process ?? (f == nil || r.destination?.host == "localhost" ? "" : f!.host)
        }
        v.port.textColor = loud
        v.name.textColor = loud
        v.address.textColor = p.secondaryText
        if let f {
            var s = f.kind == .remote ? f.summary : Self.address(f)
            switch r.item?.state {
            case .running: v.address.textColor = p.text
            case .starting: s += " · " + L("启动中")
            case .stopped: s += " · " + L("已停止")
            case .failed(let why): s = why.split(whereSeparator: \.isNewline).joined(separator: " "); v.address.textColor = p.bad
            case nil: s = L("新建：") + s
            }
            if r.item?.autoStart == true { s += " · " + L("自动") }
            v.address.stringValue = s
        } else if let l = r.listener, l.forwardHost != "localhost" {
            v.address.stringValue = L("只在 \(l.address) 上")
        }
        v.name.toolTip = v.name.stringValue.isEmpty ? nil : v.name.stringValue
        v.address.toolTip = v.address.stringValue.isEmpty ? nil : v.address.stringValue
        v.setActions(actions(r).map { a in
            (title(a, r), { [weak self] in self?.perform(a, r) })
        })
        return v
    }

    #if DEBUG
    var rowsForTests: [PortRow] { rows }
    var itemsForTests: [PortForwards.Item] { manager?.items ?? [] }
    var listenersForTests: [RemoteListener] { listeners }
    var fieldForTests: NSTextField { field }
    var tableForTests: NSTableView { table }
    var noteForTests: String { note.stringValue }
    var openedForTests: ((URL) -> Void)?
    /// As the page reads: dot, port, name, address, actions; ">" before the selected line.
    var linesForTests: [String] {
        rows.indices.map { i in
            guard let v = table.view(atColumn: 0, row: i, makeIfNecessary: true) as? PortRowView else { return "?" }
            return (i == table.selectedRow ? ">" : "") + v.textForTests
        }
    }
    func newForwardForTests() { newForward() }
    func menuForTests(row i: Int) -> NSMenu { let m = NSMenu(); fill(m, for: i); return m }
    func pressForTests(_ title: String, row i: Int) { (table.view(atColumn: 0, row: i, makeIfNecessary: true) as? PortRowView)?.pressForTests(title) }
    #endif
}

/// One port: state, number, program, address on this Mac; what can be done with it at the end.
@MainActor
private final class PortRowView: NSView {
    let dot = NSTextField(labelWithString: ""), port = NSTextField(labelWithString: "")
    let name = NSTextField(labelWithString: ""), address = NSTextField(labelWithString: "")
    private var buttons: [RowActionButton] = []

    init() {
        super.init(frame: .zero)
        dot.font = Fonts.uiSmall
        dot.alignment = .center
        port.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        name.font = Fonts.ui
        address.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        for l in [dot, port, name, address] {
            l.lineBreakMode = .byTruncatingTail
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func setActions(_ list: [(String, () -> Void)]) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = list.map { RowActionButton($0.0, $0.1) }
        buttons.forEach(addSubview)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        func place(_ l: NSView, _ x: CGFloat, _ w: CGFloat) {
            let h = min(bounds.height, ceil(l.fittingSize.height))
            l.frame = NSRect(x: x, y: floor((bounds.height - h) / 2), width: max(0, w), height: h)
        }
        var right = bounds.width - 6
        for b in buttons.reversed() {
            let w = ceil(b.intrinsicContentSize.width) + 12
            right -= w
            b.frame = NSRect(x: right, y: 0, width: w, height: bounds.height)
        }
        place(dot, 6, 16)
        place(port, 28, 52)
        // From the row's width alone, so that the addresses line up whatever can be done.
        let nameWidth = min(170, max(60, (bounds.width - 84) * 0.26))
        place(name, 84, min(nameWidth, right - 84 - 6))
        let x = 84 + nameWidth + 10
        place(address, x, right - x - 8)
    }

    #if DEBUG
    var textForTests: String {
        ([dot, port, name, address].map(\.stringValue) + ["[" + buttons.map(\.title).joined(separator: " ") + "]"]).joined(separator: "|")
    }
    func pressForTests(_ title: String) { buttons.first { $0.title == title }?.performClick(nil) }
    #endif
}

/// A word that does something: quiet until the mouse is on it.
@MainActor
private final class RowActionButton: NSButton {
    private let run: () -> Void
    private var hovered = false { didSet { paint() } }

    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        font = Fonts.ui
        refusesFirstResponder = true
        target = self
        action = #selector(pressed)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func paint() {
        contentTintColor = nil
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Fonts.ui, .foregroundColor: hovered ? Palette.current.accent : Palette.current.secondaryText])
    }

    @objc private func pressed() { run() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
}
