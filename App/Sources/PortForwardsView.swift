import AppKit
import SessionCore
import SSHControl

/// Dock page "端口转发" (technical-design.md §5.7): the active host's forwardings on top,
/// the ports listening on the server below.
@MainActor
final class PortForwardsView: SolidView, NSTableViewDataSource, NSTableViewDelegate {
    private var manager: PortForwards?
    private var observer: UUID?
    private var items: [PortForwards.Item] = []
    private var listeners: [RemoteListener] = []
    private var listenerTimer: Timer?
    private var visible = false

    private let forwardsTable = KeyTableView()
    private let listenersTable = KeyTableView()
    private let title = NSTextField(labelWithString: "")
    private let listenTitle = NSTextField(labelWithString: L("服务器上监听的端口"))
    private let message = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private var toggleButton: NSButton!
    private var content: NSView!

    func focus() { window?.makeFirstResponder(forwardsTable) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }
        // Spelled out: Swift 6.3 (Xcode 26) inferred the mixed literals as [Any].
        let tables: [(NSTableView, [(String, String, CGFloat)])] = [
            (forwardsTable, [("state", L("状态"), 90), ("forward", L("转发"), 300), ("auto", L("自动启动"), 70)]),
            (listenersTable, [("port", L("端口"), 70), ("address", L("监听地址"), 160), ("process", L("进程"), 160)]),
        ]
        for (t, cols) in tables {
            for (id, name, w) in cols {
                let c = NSTableColumn(identifier: .init(id))
                c.title = name
                c.width = w
                t.addTableColumn(c)
            }
            t.style = .plain
            t.backgroundColor = .clear
            t.rowHeight = 22
            t.intercellSpacing = NSSize(width: 6, height: 0)
            t.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            t.dataSource = self
            t.delegate = self
            t.target = self
        }
        forwardsTable.doubleAction = #selector(toggleSelected)
        forwardsTable.onKey = { [weak self] e in
            switch e.keyCode {
            case 36, 76: self?.toggleSelected(); return true
            case 51, 117: self?.removeSelected(); return true
            default: return false
            }
        }
        listenersTable.doubleAction = #selector(forwardListener)
        let fMenu = NSMenu()
        for (t, s) in [(L("启动 / 停止"), #selector(toggleSelected)), (L("在浏览器中打开"), #selector(openSelected)),
                       (L("拷贝本机地址"), #selector(copySelected)), (L("删除"), #selector(removeSelected))] {
            fMenu.addItem(withTitle: t, action: s, keyEquivalent: "").target = self
        }
        forwardsTable.menu = fMenu
        let lMenu = NSMenu()
        lMenu.addItem(withTitle: L("转发到本机"), action: #selector(forwardListener), keyEquivalent: "").target = self
        listenersTable.menu = lMenu

        func scroll(_ t: NSTableView) -> NSScrollView {
            let s = NSScrollView()
            s.documentView = t
            s.hasVerticalScroller = true
            s.autohidesScrollers = true
            s.drawsBackground = false
            return s
        }
        func small(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.controlSize = .small
            return b
        }
        toggleButton = small(L("启动"), #selector(toggleSelected))
        let forwardBar = NSStackView(views: [title, NSView(), small(L("新建转发…"), #selector(newForward)), toggleButton,
                                             small(L("打开"), #selector(openSelected)), small(L("删除"), #selector(removeSelected))])
        forwardBar.spacing = 6
        let listenBar = NSStackView(views: [listenTitle, note, NSView(), small(L("刷新"), #selector(refreshListeners)),
                                            small(L("转发到本机"), #selector(forwardListener))])
        listenBar.spacing = 6
        for l in [title, listenTitle] { l.font = Fonts.header }
        note.font = Fonts.uiSmall
        for bar in [forwardBar, listenBar] { bar.views[bar === forwardBar ? 1 : 2].setContentHuggingPriority(.defaultLow, for: .horizontal) }

        let top = scroll(forwardsTable), bottom = scroll(listenersTable)
        let c = NSView()
        for v in [forwardBar, top, listenBar, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(v)
        }
        NSLayoutConstraint.activate([
            forwardBar.topAnchor.constraint(equalTo: c.topAnchor, constant: 4),
            forwardBar.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8),
            forwardBar.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            top.topAnchor.constraint(equalTo: forwardBar.bottomAnchor, constant: 2),
            top.leadingAnchor.constraint(equalTo: c.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            top.heightAnchor.constraint(equalTo: bottom.heightAnchor),
            listenBar.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
            listenBar.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 8),
            listenBar.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
            bottom.topAnchor.constraint(equalTo: listenBar.bottomAnchor, constant: 2),
            bottom.leadingAnchor.constraint(equalTo: c.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: c.bottomAnchor),
        ])
        content = c
        message.font = Fonts.ui
        message.alignment = .center
        for v in [c, message] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            c.topAnchor.constraint(equalTo: topAnchor),
            c.leadingAnchor.constraint(equalTo: leadingAnchor),
            c.trailingAnchor.constraint(equalTo: trailingAnchor),
            c.bottomAnchor.constraint(equalTo: bottomAnchor),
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
        for l in [title, listenTitle] { l.textColor = p.secondaryText }
        note.textColor = p.secondaryText
        message.textColor = p.secondaryText
        forwardsTable.reloadData()
        listenersTable.reloadData()
    }

    // MARK: Binding

    /// The active tab's host (nil: no tab, or a local tab).
    func bind(_ m: PortForwards?, isLocal: Bool, isContainer: Bool = false) {
        if let manager, let observer { manager.removeObserver(observer) }
        manager = m
        observer = m?.observe { [weak self] in self?.reload() }
        listeners = []
        listenersTable.reloadData()
        content.isHidden = m == nil
        message.isHidden = m != nil
        message.stringValue = isLocal ? L("本机标签没有端口转发")
            : isContainer ? L("容器的端口在创建时映射，这里不提供端口转发")
            : L("打开一个远程主机的标签页后在这里管理端口转发")
        title.stringValue = m.map { L("\($0.target.value) 的端口转发") } ?? ""
        reload()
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

    private func reload() {
        let sel = selectedItem?.forward
        items = manager?.items ?? []
        forwardsTable.reloadData()
        if let sel, let i = items.firstIndex(where: { $0.forward == sel }) {
            forwardsTable.selectRowIndexes([i], byExtendingSelection: false)
        }
        updateButtons()
    }

    private func updateButtons() {
        let s = selectedItem?.state
        toggleButton.title = s == .running || s == .starting ? L("停止") : L("启动")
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

    @objc func refreshListeners() {
        stale = false
        guard let m = manager else { return }
        Task { [weak self] in
            let r = await m.listeners()
            guard let self, self.manager === m else { return }
            switch r {
            case .success(let l):
                if l != self.listeners {
                    let sel = self.selectedListener
                    self.listeners = l
                    self.listenersTable.reloadData()
                    if let sel, let i = l.firstIndex(of: sel) { self.listenersTable.selectRowIndexes([i], byExtendingSelection: false) }
                }
                self.note.stringValue = l.contains(where: { $0.process != nil }) ? "" : L("（进程名只显示自己用户的）")
            case .failure(.notConnected):
                self.note.stringValue = L("（未连接）")
            case .failure(.command(let why)):
                self.note.stringValue = L("（读取失败：\(why.prefix(60))）")
            }
        }
    }

    // MARK: Selection and actions

    private func row(_ t: NSTableView) -> Int { t.clickedRow >= 0 ? t.clickedRow : t.selectedRow }
    private var selectedItem: PortForwards.Item? {
        let r = row(forwardsTable)
        return r >= 0 && r < items.count ? items[r] : nil
    }
    private var selectedListener: RemoteListener? {
        let r = row(listenersTable)
        return r >= 0 && r < listeners.count ? listeners[r] : nil
    }

    @objc func toggleSelected() {
        guard let m = manager, let it = selectedItem else { return }
        Task {
            if it.state == .running || it.state == .starting { await m.stop(it.forward) }
            else if let err = await m.start(it.forward) { self.showError(L("无法启动转发"), err) }
        }
    }

    @objc func openSelected() {
        guard let f = selectedItem?.forward, f.kind == .local,
              let url = URL(string: "http://localhost:\(f.listenPort)") else { NSSound.beep(); return }
        NSWorkspace.shared.open(url)
    }

    @objc private func copySelected() {
        guard let f = selectedItem?.forward, f.kind != .remote else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("127.0.0.1:\(f.listenPort)", forType: .string)
    }

    @objc func removeSelected() {
        guard let m = manager, let it = selectedItem else { return }
        Task { await m.remove(it.forward) }
    }

    @objc func forwardListener() {
        guard let m = manager, let l = selectedListener else { NSSound.beep(); return }
        let f = m.suggestedForward(for: l)
        Task {
            if let err = await m.add(f) { self.showError(L("无法转发端口 \(l.port)"), err) }
        }
    }

    @objc func newForward() {
        guard let m = manager, let window else { return }
        let kind = NSPopUpButton()
        kind.addItems(withTitles: [L("本机端口 → 服务器上的地址（-L）"), L("服务器端口 → 本机的地址（-R）"), L("本机 SOCKS 代理（-D）")])
        let listen = NSTextField(string: "8080")
        let host = NSTextField(string: "localhost")
        let port = NSTextField(string: "")
        port.placeholderString = L("例如 3000")
        let auto = NSButton(checkboxWithTitle: L("连接后自动启动"), target: nil, action: nil)
        for f in [listen, host, port] { f.widthAnchor.constraint(equalToConstant: 200).isActive = true }
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L("类型：")), kind],
            [NSTextField(labelWithString: L("监听端口：")), listen],
            [NSTextField(labelWithString: L("目标地址：")), host],
            [NSTextField(labelWithString: L("目标端口：")), port],
            [NSGridCell.emptyContentView, auto],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        let a = NSAlert()
        a.messageText = L("新建端口转发（\(m.target.value)）")
        a.informativeText = L("本机一侧只监听 127.0.0.1。目标地址按发起连接的一端解析：-L 在服务器上，-R 在本机。")
        a.accessoryView = grid
        a.addButton(withTitle: L("启动"))
        a.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        a.window.initialFirstResponder = port
        a.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            let k: PortForward.Kind = [.local, .remote, .dynamic][max(0, kind.indexOfSelectedItem)]
            let f = PortForward(kind: k, listenPort: Int(listen.stringValue) ?? 0,
                                host: host.stringValue.trimmingCharacters(in: .whitespaces), hostPort: Int(port.stringValue) ?? 0)
            guard f.isValid else { self.showError(L("参数无效"), L("端口应在 1–65535 之间，目标地址只能包含字母、数字和 . - _ :")); return }
            Task { if let err = await m.add(f, autoStart: auto.state == .on) { self.showError(L("无法启动转发"), err) } }
        }
    }

    private func showError(_ title: String, _ detail: String) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.beginSheetModal(for: window)
    }

    #if DEBUG
    var itemsForTests: [PortForwards.Item] { items }
    var listenersForTests: [RemoteListener] { listeners }
    func selectListenerForTests(port: Int) {
        if let i = listeners.firstIndex(where: { $0.port == port }) { listenersTable.selectRowIndexes([i], byExtendingSelection: false) }
    }
    func selectForwardForTests(_ f: PortForward) {
        if let i = items.firstIndex(where: { $0.forward == f }) { forwardsTable.selectRowIndexes([i], byExtendingSelection: false) }
    }
    #endif

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === forwardsTable ? items.count : listeners.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FlatRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn?.identifier.rawValue ?? ""
        let p = Palette.current
        if tableView === forwardsTable, id == "auto" {
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(autoToggled(_:)))
            b.state = items[row].autoStart ? .on : .off
            b.tag = row
            return b
        }
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        f.font = Fonts.ui
        f.textColor = p.text
        if tableView === forwardsTable {
            let it = items[row]
            switch id {
            case "state":
                switch it.state {
                case .running: f.stringValue = L("● 运行中"); f.textColor = Palette.current.good
                case .starting: f.stringValue = L("… 启动中")
                case .stopped: f.stringValue = L("○ 已停止"); f.textColor = p.secondaryText
                case .failed(let why): f.stringValue = L("✕ 失败"); f.textColor = Palette.current.warn; f.toolTip = why
                }
            default:
                f.stringValue = it.forward.summary
                f.font = Fonts.mono
            }
        } else {
            let l = listeners[row]
            switch id {
            case "port": f.stringValue = String(l.port); f.font = Fonts.monoDigits
            case "address": f.stringValue = l.address; f.font = Fonts.mono; f.textColor = p.secondaryText
            default: f.stringValue = l.process ?? "—"; f.textColor = l.process == nil ? p.secondaryText : p.text
            }
        }
        return f
    }

    @objc private func autoToggled(_ b: NSButton) {
        guard let m = manager, b.tag < items.count else { return }
        m.setAutoStart(items[b.tag].forward, b.state == .on)
    }
}
