import AppKit
import SessionCore
import TerminalEngine

/// Bottom dock under the terminal (WindTerm-style): transfers, a local shell, the command
/// sender (with saved commands), history, port forwards.
@MainActor
final class BottomDockViewController: NSViewController {
    enum Page: Int, CaseIterable {
        // Raw values are saved (bottomDockPage): never renumber. 4 was 快捷命令, now part of
        // the sender (2026-11-24).
        case transfers = 0, localShell = 1, sender = 2, history = 3, forwards = 5
        static let mergedQuickPage = 4
        var title: String {
            switch self {
            case .forwards: L("端口转发")
            case .transfers: L("传输")
            case .history: L("历史")
            case .localShell: L("本机 Shell")
            case .sender: L("发送器")
            }
        }
    }

    /// Sends text to sessions chosen by scope; returns how many sessions received it.
    var onSend: ((String, SenderView.Scope, Bool) -> Int)?
    var onCollapse: (() -> Void)?
    let history = HistoryView()

    private(set) var page: Page = .transfers
    /// Horizontal margin of the dock's tab row and pages (it spans the whole window).
    static let sideInset: CGFloat = 12
    private var zoomButton: NSButton!
    weak var zoomTarget: AnyObject? { didSet { zoomButton?.target = zoomTarget } }

    /// The dock fills the terminal area (pane zoom); the header button shows "restore".
    func setZoomed(_ z: Bool) {
        guard let zoomButton else { return }
        zoomButton.image = NSImage(systemSymbolName: z ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                   accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        zoomButton.toolTip = z ? L("还原（⇧⌘↩）") : L("最大化底部面板（⇧⌘↩）")
    }
    private let header = SolidView()
    private var tabButtons: [FlatTabButton] = []
    private let content = NSView()
    private let transfers = TransferPanelView()
    private let shell = LocalShellView()
    let sender = SenderView()
    let forwards = PortForwardsView()
    private var observers: [NSObjectProtocol] = []

    override func loadView() {
        let v = SolidView()
        v.color = { $0.panel }
        header.color = { $0.chrome }

        let tabs = NSStackView()
        tabs.spacing = 0
        for p in Page.allCases {
            let b = FlatTabButton(title: p.title) { [weak self] in self?.show(p) }
            tabButtons.append(b)
            tabs.addArrangedSubview(b)
        }
        let collapse = PanelHeader.iconButton("chevron.down", L("隐藏底部面板（⌃⌘B）"), target: self, action: #selector(collapseTapped))
        zoomButton = PanelHeader.iconButton("arrow.up.left.and.arrow.down.right", L("最大化底部面板（⇧⌘↩）"), target: nil,
                                            action: #selector(MainWindowController.zoomDock(_:)))
        let top = SeparatorLine(vertical: false)
        let bottom = SeparatorLine(vertical: false)
        for sub in [top, tabs, zoomButton, collapse, bottom] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 26),
            top.topAnchor.constraint(equalTo: header.topAnchor),
            top.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            tabs.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Self.sideInset - 4),
            tabs.topAnchor.constraint(equalTo: top.bottomAnchor),
            tabs.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            collapse.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -(Self.sideInset - 2)),
            collapse.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            zoomButton.trailingAnchor.constraint(equalTo: collapse.leadingAnchor, constant: -2),
            zoomButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            bottom.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            bottom.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: header.trailingAnchor),
        ])

        for sub in [header, content] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: v.topAnchor),
            header.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            content.topAnchor.constraint(equalTo: header.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            content.bottomAnchor.constraint(equalTo: v.bottomAnchor).yielding(),
        ])
        for page in [transfers, shell, sender, history, forwards] as [NSView] {
            page.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(page)
            // The dock spans the window: keep its pages off the window's edges. The shell fills
            // it, its text in line with the terminal's above.
            let inset = page === shell ? 0 : Self.sideInset
            // A page that needs more room than there is runs past the edge by itself; it does
            // not make all of them wider than the dock, their right ends out of sight.
            let end = page.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset)
            end.priority = NSLayoutConstraint.Priority(998)
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: content.topAnchor, constant: page === shell ? 0 : 4),
                page.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
                end,
                page.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: page === shell ? 0 : -2),
            ])
        }
        view = v

        transfers.onCancel = { $0.cancel() }
        transfers.onRetry = { job in
            AppContext.shared.registry.allSFTPServices.first { $0.queue.jobs.contains { $0 === job } }?.queue.retry(job)
        }
        transfers.onClear = { AppContext.shared.registry.allSFTPServices.forEach { $0.queue.clearFinished() } }
        transfers.onReveal = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        sender.onSend = { [weak self] text, scope, newline in self?.onSend?(text, scope, newline) ?? 0 }

        observers.append(NotificationCenter.default.addObserver(
            forName: TransferQueue.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reloadTransfers() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: Palette.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.updateTabs() } })

        let raw = UserDefaults.standard.integer(forKey: "bottomDockPage")
        let saved = raw == Page.mergedQuickPage ? .sender : Page(rawValue: raw) ?? .transfers
        show(saved, focus: false)
        reloadTransfers()
    }

    func show(_ p: Page, focus: Bool = true) {
        page = p
        UserDefaults.standard.set(p.rawValue, forKey: "bottomDockPage")
        transfers.isHidden = p != .transfers
        shell.setVisible(p == .localShell)
        sender.isHidden = p != .sender
        history.isHidden = p != .history
        forwards.setVisible(p == .forwards && !view.isHidden)
        if p == .history { history.reload() }
        updateTabs()
        if isPeeked { takeKeyboard(); return }
        guard focus else { return }
        switch p {
        case .localShell: shell.focus()
        case .sender: sender.focus()
        case .forwards: forwards.focus()
        case .transfers, .history: break
        }
    }

    /// Over a maximised terminal (§13 聚焦模式里的面板): the page shown has the keyboard, so
    /// that Esc can put the panel away.
    var isPeeked = false

    func takeKeyboard() {
        switch page {
        case .localShell: shell.focus()
        case .sender: sender.focus()
        case .history: history.focusFilter()
        case .forwards: forwards.focus()
        case .transfers: view.window?.makeFirstResponder(transfers)
        }
    }

    var localShell: LocalShellView { shell }

    /// The dock became visible or hidden (the local shell stops rendering when hidden).
    func dockVisibilityChanged(_ visible: Bool) {
        shell.setVisible(visible && page == .localShell)
        forwards.setVisible(visible && page == .forwards)
    }

    private func updateTabs() {
        for (b, p) in zip(tabButtons, Page.allCases) { b.isSelected = p == page }
    }

    private func reloadTransfers() {
        let services = AppContext.shared.registry.allSFTPServices
        var hostOf: [UUID: String] = [:]
        var jobs: [TransferJob] = []
        for s in services {
            for j in s.queue.jobs { hostOf[j.id] = s.target.value; jobs.append(j) }
        }
        transfers.hostLabel = { hostOf[$0.id] }
        transfers.update(jobs: jobs)
        let active = jobs.filter { !$0.state.isFinished }.count
        tabButtons.first?.title = active > 0 ? L("传输 (\(active))") : L("传输")
    }

    @objc private func collapseTapped() { onCollapse?() }

    /// For the next run (technical-design.md §20).
    var shellToKeep: LocalShellView { shell }
    #if DEBUG
    var shellForTests: LocalShellView { shell }
    #endif

    /// The window is closing.
    func close() { shell.close() }

    #if DEBUG
    #endif
}

/// Flat text tab in the dock header.
@MainActor
final class FlatTabButton: NSView {
    var title: String { didSet { label.stringValue = title } }
    var isSelected = false { didSet { refresh() } }
    /// Optional status dot beside the title (e.g. orange dot on "标签页" when an off-screen tab waits, §25.4).
    var badgeColor: NSColor? = nil { didSet { if badgeColor != oldValue { refresh() } } }
    private let label = NSTextField(labelWithString: "")
    private let dot = NSView()
    private let underline = NSView()
    private let action: () -> Void
    private var dotWidth: NSLayoutConstraint!
    private var dotSpacing: NSLayoutConstraint!

    init(title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
        super.init(frame: .zero)
        label.stringValue = title
        label.font = Fonts.uiSmall
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.isHidden = true
        underline.wantsLayer = true
        for v in [label, dot, underline] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        dotWidth = dot.widthAnchor.constraint(equalToConstant: 0)
        dotSpacing = dot.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dotSpacing,
            dotWidth,
            dot.heightAnchor.constraint(equalToConstant: 6),
            dot.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            underline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            underline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            underline.bottomAnchor.constraint(equalTo: bottomAnchor),
            underline.heightAnchor.constraint(equalToConstant: 2),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func refresh() {
        let p = Palette.current
        label.textColor = isSelected ? p.text : p.secondaryText
        dot.isHidden = badgeColor == nil
        dotWidth.constant = badgeColor == nil ? 0 : 6
        dotSpacing.constant = badgeColor == nil ? 0 : 5
        dot.layer?.backgroundColor = (badgeColor ?? .clear).cgColor
        // Yellow: the current one, here as in the tabs above. Magenta: something wants attention.
        underline.layer?.backgroundColor = (isSelected ? p.accent(in: window) : .clear).cgColor
    }

    override func mouseDown(with event: NSEvent) { action() }
    /// Whether the window is in front is known from here on.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refresh() }
}

/// A local login shell, started the first time the page is shown and restartable.
@MainActor
final class LocalShellView: SolidView {
    private var surface: TerminalSurface?
    private var events: Task<Void, Never>?
    private let exited = NSStackView()
    private var visible = false
    /// The dock shell's own search, independent of the tabs' (technical-design.md §4.6).
    let search = TerminalSearch()
    private let scrollBar = TerminalScrollBar()
    /// A shortcut that is about tabs or windows, which libghostty takes first.
    var onWindowEvent: ((TerminalEvent) -> Void)?
    /// A path clicked in it: the file, on this Mac.
    var onOpenPath: ((ClickedPath) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.terminalBackground }
        let label = NSTextField(labelWithString: L("本机 shell 已退出"))
        label.font = Fonts.ui
        label.textColor = Palette.current.secondaryText
        let restart = NSButton(title: L("重新启动"), target: self, action: #selector(restart))
        restart.controlSize = .small
        restart.keyEquivalent = "\r"
        exited.setViews([label, restart], in: .center)
        exited.orientation = .vertical
        exited.isHidden = true
        exited.translatesAutoresizingMaskIntoConstraints = false
        addSubview(exited)
        NSLayoutConstraint.activate([
            exited.centerXAnchor.constraint(equalTo: centerXAnchor),
            exited.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        search.install(in: self)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func setVisible(_ v: Bool) {
        visible = v
        isHidden = !v
        if v && surface == nil && exited.isHidden { start() }
        surface?.isHidden = !v
    }

    func focus() { surface?.focus() }

    #if DEBUG
    var surfaceForTests: TerminalSurface? { surface }
    #endif

    // MARK: Over to the next run (technical-design.md §20)

    private(set) var id = UUID()
    /// A program runs in it, besides the shell.
    var isBusy: Bool { surface != nil && exited.isHidden && surface?.atShellPrompt != true }
    var savedProgram: SavedProgram? { surface == nil ? nil : SavedProgram(id: id) }
    func handOver(soon: Bool) async { _ = await surface?.handOver(reports: [], soon: soon) }
    func adopt(_ p: SavedProgram, _ held: LeftProgram) {
        // One that the window's own settings showed as it was made.
        if surface != nil { stop() }
        guard let s = TerminalEngine.shared.adoptSurface(held, showing: KeptPrograms.shared.isShowing) else { KeptPrograms.shared.end(held); return }
        id = p.id
        show(s.surface)
    }

    private func start() {
        id = UUID()
        guard let s = TerminalEngine.shared.makeSurface(command: DemoMode.localShellCommand, environment: AgentService.shared.environment(tab: id.uuidString.lowercased()),
                                                        workingDirectory: DemoMode.home, id: id) else { return }
        show(s)
    }

    private func show(_ s: TerminalSurface) {
        KeptPrograms.shared.changed()
        surface = s
        exited.isHidden = true
        let tv = s.view
        tv.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tv, positioned: .below, relativeTo: exited)
        NSLayoutConstraint.activate([
            tv.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            tv.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            tv.trailingAnchor.constraint(equalTo: trailingAnchor),
            tv.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        s.isHidden = !visible
        scrollBar.install(in: self, over: s.view)
        scrollBar.onScroll = { [weak s] in s?.runBindingAction("scroll_to_row:\($0)") }
        search.attach(s)
        events = Task { [weak self] in
            for await e in s.events {
                self?.handle(e)
            }
        }
    }

    private func handle(_ e: TerminalEvent) {
        switch e {
        case .childExited: stop()
        case .zoomRequested: (window?.windowController as? MainWindowController)?.toggleZoom(nil)
        case .bell: Bell.ring()
        case .desktopNotification(let title, let body):
            if !NSApp.isActive || !visible || window?.isKeyWindow != true {
                NotificationPresenter.shared.post(title: title.isEmpty ? L("本机 Shell") : title, body: body, session: id)
            }
        case .openLink(let s, let click):
            switch TerminalLink.reported(s) {
            case let path? where path.isPath: open([path], at: nil)
            default: Links.open(s, on: click, in: window) { Links.hand(over: $0) }
            }
        case .linkHovered(let s): LinkHint.show(s, over: self)
        case .scrollbar(let total, let offset, let length): scrollBar.update(total: total, offset: offset, length: length)
        case .commandClicked(let c):
            let readings = TerminalLink.readings(rows: c.rows, index: c.index, column: c.column, columns: c.columns, reported: c.reported)
            if case .url(let s)? = readings.first { Links.open(s, in: window) { Links.hand(over: $0) } } else { open(readings, at: (c.screenRow, c.column)) }
        case .newTabRequested, .newWindowRequested, .closeRequested, .closeTabRequested, .closeWindowRequested, .gotoTab, .commandPaletteRequested,
             .newSplit, .gotoSplit, .resizeSplit, .equalizeSplits: onWindowEvent?(e)
        default: search.handle(e)
        }
    }

    private func open(_ links: [TerminalLink], at cell: (row: Int, column: Int)?) {
        guard !links.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            let bases = await ClickedPath.localBases(surface?.tmuxClient, surface?.foregroundDirectory, links, at: cell)
            if let p = await ClickedPath.find(links, in: LocalBackend(), from: bases) { onOpenPath?(p) }
            else if let m = ClickedPath.missing(links) { HintBar.notFound(m, in: self) }
        }
    }

    private func stop() {
        KeptPrograms.shared.changed()
        events?.cancel()
        surface?.view.removeFromSuperview()
        surface?.close()
        surface = nil
        exited.isHidden = false
    }

    /// The window is closing: the shell goes with it (it would otherwise run on, with its
    /// terminal, until the app quits; the app stays open without windows).
    func close() { if surface != nil { stop() } }

    @objc func quickPick(_ sender: Any?) {
        guard let surface else { return }
        QuickPick.start(on: surface, cursor: surface.cursorRow, palette: Palette.current) { [weak self] p in
            switch p.kind {
            case .url: Links.open(p.text, in: self?.window) { Links.hand(over: $0) }
            case .path: self?.open([.path(candidates: [p.text], line: p.line, column: p.column)], at: p.spans.first.map { ($0.row, $0.column) })
            default: return false
            }
            return true
        }
    }
    @objc func copyLastOutput(_ sender: Any?) { if let surface { QuickPick.copyLastOutput(of: surface, Palette.current) } }
    /// §14.8.
    @objc func handToAgent(_ sender: Any?) {
        guard let surface else { return }
        let sel = surface.selectedPiece, last = sel == nil && !surface.isAlternateScreen ? surface.lastOutput() : nil
        var what = (sel?.text ?? last?.text).map {
            Handoff(place: L("这台 Mac"), directory: surface.foregroundDirectory.map(SessionViewController.shortPath),
                    command: last.flatMap { $0.command.isEmpty ? nil : Handoff.withoutPrompt($0.command) }, text: $0)
        }
        if let d = sel?.diff, let f = d.file { what?.file = f; what?.line = d.line }
        AgentHandoff.ask(what, selected: sel?.rows, isSelection: sel != nil, from: nil, over: surface, in: self)
    }

    @objc func terminalFind(_ sender: Any?) { search.find() }
    @objc func terminalFindSelection(_ sender: Any?) { search.findSelection() }
    @objc func terminalFindNext(_ sender: Any?) { search.next() }
    @objc func terminalFindPrevious(_ sender: Any?) { search.previous() }

    @objc private func restart() {
        exited.isHidden = true
        start()
        focus()
    }
}

/// Command sender (technical-design.md §13): saved commands on the left, a free-form editor
/// on the right, one "发送到" for both. Sends to the current tab, this window's tabs or every
/// tab.
@MainActor
final class SenderView: SolidView {
    enum Scope: Int, CaseIterable {
        case current, window, all
        var title: String {
            switch self {
            case .current: L("当前标签页")
            case .window: L("本窗口全部标签页")
            case .all: L("所有窗口的全部标签页")
            }
        }
    }

    var onSend: ((String, Scope, Bool) -> Int)?
    let quick = QuickCommandsView()
    private let text = SenderTextView()
    private let scope = NSPopUpButton()
    private let perLine = NSButton(checkboxWithTitle: L("逐行发送并回车"), target: nil, action: nil)
    private let result = NSTextField(labelWithString: "")
    private static let listWidth: CGFloat = 260

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }
        text.font = Fonts.mono
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.allowsUndo = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.onSend = { [weak self] in self?.send() }
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true

        for s in Scope.allCases { scope.addItem(withTitle: s.title) }
        scope.controlSize = .small
        scope.selectItem(at: UserDefaults.standard.integer(forKey: "senderScope"))
        scope.target = self
        scope.action = #selector(scopeChanged)
        perLine.controlSize = .small
        perLine.state = .on
        let send = NSButton(title: L("发送 ⌘↩"), target: self, action: #selector(sendTapped))
        send.controlSize = .small
        let clear = NSButton(title: L("清空"), target: self, action: #selector(clear))
        clear.controlSize = .small
        let save = NSButton(title: L("存为快捷命令"), target: self, action: #selector(saveTapped))
        save.controlSize = .small
        result.font = Fonts.uiSmall
        result.lineBreakMode = .byTruncatingTail
        result.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // The buttons keep their titles; the result note gives way first (English is longer).
        let sendTo = NSTextField(labelWithString: L("发送到："))
        for v in [sendTo, perLine, save, clear, send] as [NSView] { v.setContentCompressionResistancePriority(.required, for: .horizontal) }
        let controls = NSStackView(views: [sendTo, scope, perLine, result, spacer, save, clear, send])
        controls.spacing = 8
        controls.views.forEach { ($0 as? NSTextField)?.font = Fonts.uiSmall }

        quick.onSend = { [weak self] c in self?.deliver(c.command, perLine: c.pressReturn, label: "“\(c.name)”") }
        quick.onPick = { [weak self] c in self?.load(c) }
        let divider = SeparatorLine(vertical: true)

        for v in [quick, divider, scroll, controls] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            quick.topAnchor.constraint(equalTo: topAnchor),
            quick.leadingAnchor.constraint(equalTo: leadingAnchor),
            quick.bottomAnchor.constraint(equalTo: bottomAnchor),
            quick.widthAnchor.constraint(equalToConstant: Self.listWidth),
            divider.topAnchor.constraint(equalTo: topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: quick.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            controls.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 8),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        text.textColor = Palette.current.text
        text.insertionPointColor = Palette.current.text
        result.textColor = Palette.current.secondaryText
    }

    func focus() { window?.makeFirstResponder(text) }

    /// "This window" is what is in front of the user: of several workspaces, that one (§13 工作区).
    func setSeveralWorkspaces(_ on: Bool) {
        scope.item(at: Scope.window.rawValue)?.title = on ? L("本工作区全部标签页") : Scope.window.title
    }

    @objc private func scopeChanged() { UserDefaults.standard.set(scope.indexOfSelectedItem, forKey: "senderScope") }
    @objc private func sendTapped() { send() }
    @objc private func clear() { text.string = ""; result.stringValue = "" }

    @objc private func saveTapped() {
        let cmd = text.string.trimmingCharacters(in: .newlines)
        guard !cmd.isEmpty else { NSSound.beep(); return }
        quick.add(command: cmd, pressReturn: perLine.state == .on)
    }

    /// A saved command into the editor, undoable (⌘Z brings back what was there).
    private func load(_ c: QuickCommand) {
        let all = NSRange(location: 0, length: (text.string as NSString).length)
        if text.shouldChangeText(in: all, replacementString: c.command) {
            text.replaceCharacters(in: all, with: c.command)
            text.didChangeText()
        }
        perLine.state = c.pressReturn ? .on : .off
        result.stringValue = ""
    }

    private func send() {
        guard !text.string.isEmpty else { NSSound.beep(); return }
        deliver(text.string, perLine: perLine.state == .on, label: nil)
    }

    private func deliver(_ command: String, perLine: Bool, label: String?) {
        guard let sc = Scope(rawValue: scope.indexOfSelectedItem) else { NSSound.beep(); return }
        let n = onSend?(command, sc, perLine) ?? 0
        result.stringValue = n == 0 ? L("没有可发送的会话")
            : label.map { L("\($0)已发送到 \(n) 个会话") } ?? L("已发送到 \(n) 个会话")
    }

    #if DEBUG
    var resultForTests: String { result.stringValue }
    var textForTests: String { text.string }
    func setTextForTests(_ s: String) { text.string = s }
    #endif
}

/// Cmd+Return sends.
@MainActor
final class SenderTextView: NSTextView {
    var onSend: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) && (event.keyCode == 36 || event.keyCode == 76) {
            onSend?()
            return
        }
        super.keyDown(with: event)
    }
}
