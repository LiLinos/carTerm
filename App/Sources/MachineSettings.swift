import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Where the settings of a machine are (technical-design.md §23.11): a page of the settings for
/// those that there are, a sheet for a new one.
@MainActor
enum MachineSettings {
    typealias Page = MachineForm.Page
    private static var sheet: MachineForm?

    /// In the settings, with that machine chosen.
    static func present(_ key: String, page: Page? = nil) {
        guard let p = (NSApp.delegate as? AppDelegate)?.showSettings(.machines) else { return }
        p.machines.show(key, page: page)
    }
    /// `connects`: it is connected to at once, and need not stay in the list.
    static func presentNew(in window: NSWindow, prefill: SavedHost? = nil, connects: Bool = true, done: @escaping (_ host: SavedHost) -> Void) {
        guard sheet == nil else { return }
        let f = MachineForm(key: nil, prefill: prefill, connects: connects), w = NSWindow(contentViewController: f)
        w.styleMask = [.titled]
        f.done = done
        sheet = f
        window.beginSheet(w) { _ in sheet = nil }
        f.begin()
    }

    #if DEBUG
    /// The one that is in front: of the sheet, else of the page.
    static var currentForTests: MachineForm? { sheet ?? (NSApp.delegate as? AppDelegate)?.preferencesForTests.flatMap { $0.window?.isVisible == true ? $0.machines.formForTests : nil } }
    static var windowForTests: NSWindow? { currentForTests?.view.window }
    /// The sheet goes; the settings close, with nothing saved.
    static func endForTests() {
        let isSheet = sheet != nil
        currentForTests?.cancelForTests()
        if !isSheet { (NSApp.delegate as? AppDelegate)?.preferencesForTests?.window?.close() }
    }
    #endif
}

/// The settings of a machine, the same for all of them: how it is reached, how its terminals
/// look, what they start with. Also for a new connection (§5.10), of which there is only the
/// first. A host of ~/.ssh/config shows what that file says of it: carTerm does not write
/// there (§5.5).
@MainActor
final class MachineForm: NSViewController, NSTextFieldDelegate {
    enum Page: Int, CaseIterable {
        case connection, look, start
        var title: String { switch self { case .connection: L("连接"); case .look: L("外观"); case .start: L("启动") } }
    }
    private let pages: [Page]
    private let segments = NSSegmentedControl()
    private var parts: [Page: NSView] = [:]
    private final class Holder: NSView { override var isFlipped: Bool { true } }
    private let holder = Holder()

    /// nil: a new connection.
    let key: String?
    private let connects: Bool
    /// As the lists had it when this was made.
    private let had: (SavedHost?, HostSettings)
    /// What it says now differs from what was there: then it can be saved, and put back.
    private(set) var isDirty = false { didSet { for b in [back, ok] where key != nil { b.isEnabled = isDirty } } }
    private var asShown: [String] = []
    private let back = NSButton(title: L("还原"), target: nil, action: nil), ok = NSButton(title: L("保存"), target: nil, action: nil)
    /// One made in carTerm.
    private let editing: SavedHost?
    /// It has no ssh (§23.13): only what it is called and how it looks can be changed here.
    private var isPage: Bool { editing?.page != nil }
    /// Its line in the ssh config.
    private let config: (path: String, line: Int)?
    /// The machine as it is called from then on.
    var done: (_ host: SavedHost) -> Void = { _ in }
    /// Of one that there is: saved under that name; or it is to be shown anew.
    var onSaved: (String) -> Void = { _ in }, onBack: () -> Void = {}

    private let host = NSTextField(), user = NSTextField(), port = NSTextField()
    private let alternates = NSTextField()
    private let password: PasswordRow
    private let identity = NSTextField()
    private let jump = NSTextField()
    /// Adds a carTerm connection or ~/.ssh/config host to the jump list (§5.10).
    private let jumpPicker = NSPopUpButton(frame: .zero, pullsDown: true)
    /// 代理 (§5.10): the kind, then its address or command.
    private let proxyKind = NSPopUpButton()
    private let proxyValue = NSTextField()
    private let proxyValueLabel = NSTextField(labelWithString: "")
    private let proxyHint = NSTextField(wrappingLabelWithString: "")
    /// What was typed for addresses and for commands, kept while switching between them.
    private var proxyStash: [Bool: String] = [:]
    /// The value field currently holds a command, not an address.
    private var showingCommand = false
    private var grid: NSGridView!
    private let name = NSTextField()
    private let save = NSButton(checkboxWithTitle: L("加到机器列表"), target: nil, action: nil)
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var lastHostLength = 0

    private var color: HostColor?
    private var swatches: [Swatch] = []
    /// Which of the looks it has (§18); nil: that of the preferences.
    private let look = NSPopUpButton()
    private let command = NSTextField(), tmux = NSTextField(), lang = NSTextField()
    /// "断线后程序继续运行" (§23.14): only for a machine that is reached by ssh and has no service.
    private let holds = NSButton(checkboxWithTitle: L("断线后程序继续运行"), target: nil, action: nil)
    private var canHold: Bool {
        guard let key, key != Machines.mac, !isPage, let t = Machines.target(key) else { return false }
        return t.isSSH && !Hub.shared.isJoined(t)
    }

    init(key: String?, prefill: SavedHost? = nil, connects: Bool = true) {
        let ctx = AppContext.shared
        (self.key, self.connects) = (key, connects)
        had = Self.stored(key)
        editing = key.flatMap { k in ctx.settings.savedHosts.first { $0.name == k } }
        config = editing != nil ? nil : key.flatMap { $0 == Machines.mac || Machines.isContainer($0) ? nil : ctx.configLocation(of: $0) }
        pages = key.map(Self.pages) ?? [.connection]
        password = PasswordRow(name: key, width: Self.width)
        super.init(nibName: nil, bundle: nil)
        build()
        if let h = editing ?? prefill { fill(h) }
        if editing == nil, let key, let t = ctx.target(for: key) { showConfig(of: t) }
        if let key { fill(ctx.settings.hostSettings(for: key)) }
        asShown = said
    }
    static func pages(of key: String) -> [Page] { key == Machines.mac || Machines.isContainer(key) ? [.look, .start] : [.connection, .look, .start] }
    var segmentsView: NSView { segments }
    private static func stored(_ key: String?) -> (SavedHost?, HostSettings) {
        let s = AppContext.shared.settings
        return key.map { k in (s.savedHosts.first { $0.name == k }, s.hostSettings(for: k)) } ?? (nil, HostSettings())
    }
    /// It was changed somewhere else meanwhile.
    var isOld: Bool { had != Self.stored(key) }
    /// Everything that can be changed here.
    private var said: [String] {
        [host, user, port, alternates, identity, jump, proxyValue, name, command, tmux, lang].map(\.stringValue)
            + ["\(proxyKind.indexOfSelectedItem)", color?.rawValue ?? "", chosenLook?.uuidString ?? "", "\(holds.state.rawValue)", "\(password.isChanged)"]
    }
    private func changed() {
        problem.isHidden = true
        isDirty = key != nil && said != asShown
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private static let width: CGFloat = 330
    /// Of the whole form.
    static let formWidth: CGFloat = 72 + 6 + width

    private func build() {
        for p in pages {
            let v = switch p { case .connection: connectionPage(); case .look: lookPage(); case .start: startPage() }
            v.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(v)
            NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: holder.topAnchor), v.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                                         v.trailingAnchor.constraint(equalTo: holder.trailingAnchor)])
            parts[p] = v
        }
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = 400
        problem.isHidden = true

        let title = NSTextField(labelWithString: key.map(Machines.name) ?? L("添加机器"))
        title.font = .boldSystemFont(ofSize: 14)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let head = NSStackView(views: [title])
        head.spacing = 7
        if let key {
            let mark = HostMarkView()
            mark.mark = AppContext.shared.sign(key)
            for a in [mark.widthAnchor, mark.heightAnchor] { a.constraint(equalToConstant: 12).isActive = true }
            head.insertArrangedSubview(mark, at: 0)
            if Hub.shared.isService(key) { head.addArrangedSubview(HubChip()) }
        }
        segments.segmentCount = pages.count
        for (i, p) in pages.enumerated() {
            segments.setLabel(p.title, forSegment: i)
            segments.setWidth(max(70, ceil(pages.map { ($0.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width }.max()! + 20)), forSegment: i)
        }
        segments.target = self
        segments.action = #selector(pageChosen)
        segments.isHidden = pages.count < 2

        back.target = self
        ok.target = self
        ok.action = #selector(okTapped)
        ok.keyEquivalent = "\r"
        if key == nil {
            (back.title, back.action, back.keyEquivalent) = (L("取消"), #selector(cancelTapped), "\u{1b}")
            ok.title = connects ? L("连接") : L("添加")
        } else { back.action = #selector(backTapped) }
        isDirty = false
        // As wide as the form (the stack's alignment holds its left edge, the constraint below
        // its right one), the buttons at the right end.
        let buttons = NSStackView()
        buttons.setViews([back, ok], in: .trailing)
        if let config {
            let edit = LinkButton(L("在 \((config.path as NSString).abbreviatingWithTildeInPath) 中编辑…")) {
                (NSApp.delegate as? AppDelegate)?.windowInFront { $0.editLocal(config.path, line: config.line) }
            }
            edit.lineBreakMode = .byTruncatingMiddle
            edit.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            buttons.setViews([edit], in: .leading)
        }

        let v = NSView()
        view = v
        // A sheet is as high as what is in it. On the page what does not fit is scrolled to.
        var middle: NSView = holder
        if key != nil {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = holder
            holder.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                holder.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), holder.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                holder.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            ])
            scroll.setContentHuggingPriority(.init(1), for: .vertical)
            middle = scroll
        }
        let stack = NSStackView(views: [head, segments, middle, problem, buttons]), edge: CGFloat = key == nil ? 20 : 0
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: edge),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: edge),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -edge),
            stack.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: key == nil ? -16 : 0),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            middle.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ] + (key == nil ? [v.widthAnchor.constraint(equalToConstant: 480)] : []))
        if pages.contains(.connection) { updateNamePlaceholder(); updateProxyRows() }
    }
    /// Once it is in a window.
    func begin(_ page: Page? = nil, focus: Bool = true) { show(page.flatMap { pages.contains($0) ? $0 : nil } ?? pages[0], focus: focus) }
    private(set) var shown: Page = .connection

    private var shownPage: NSLayoutConstraint?
    private func show(_ p: Page, focus: Bool = true) {
        guard let v = parts[p], let i = pages.firstIndex(of: p) else { return }
        shown = p
        segments.selectedSegment = i
        for (q, w) in parts { w.isHidden = q != p }
        shownPage?.isActive = false
        shownPage = holder.bottomAnchor.constraint(equalTo: v.bottomAnchor)
        shownPage?.isActive = true
        fitWindow()
        let first: NSView? = switch p { case .connection: host.isEditable ? host : alternates; case .look: nil; case .start: command }
        if focus { view.window?.makeFirstResponder(first) }
        if p == .connection { lookAtIntegration() }
    }
    @objc private func pageChosen() { show(pages[segments.selectedSegment]) }

    /// Labels at the right of the first column, fields of one width.
    private func form(_ rows: [[NSView]]) -> NSGridView {
        let g = NSGridView(views: rows)
        g.column(at: 0).xPlacement = .trailing
        g.column(at: 0).width = 72
        // The fields end where the buttons do, whichever rows are shown.
        g.column(at: 1).width = Self.width
        g.rowAlignment = .firstBaseline
        g.rowSpacing = 8
        return g
    }
    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.textColor = .secondaryLabelColor
        return l
    }
    private func fields(_ all: [NSTextField]) {
        for f in all {
            f.delegate = self
            f.lineBreakMode = .byTruncatingTail
            f.usesSingleLineMode = true
            f.cell?.isScrollable = true
        }
    }

    // MARK: 连接

    private func connectionPage() -> NSView {
        host.placeholderString = L("地址、user@host:port 或整条 ssh 命令")
        user.placeholderString = L("留空则用 ~/.ssh/config 或这台 Mac 的用户名")
        port.placeholderString = "22"
        alternates.placeholderString = L("连不上时依次试，用空格分隔")
        alternates.toolTip = L("例如 192.168.1.20 nas.example.com:2222")
        identity.placeholderString = L("留空则用默认的密钥")
        jump.placeholderString = L("不经跳板机")
        jump.toolTip = L("按经过的顺序写 [user@]host[:port]，用逗号隔开")
        buildJumpPicker()
        proxyKind.addItems(withTitles: Self.proxyKinds.map(\.title))
        proxyKind.target = self
        proxyKind.action = #selector(proxyKindChanged)
        proxyKind.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        proxyHint.textColor = .secondaryLabelColor
        proxyHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        proxyHint.preferredMaxLayoutWidth = Self.width
        proxyValueLabel.textColor = .secondaryLabelColor
        fields([host, user, port, alternates, identity, jump, proxyValue, name])
        password.field.delegate = self
        let choose = NSButton(title: L("选择…"), target: self, action: #selector(chooseIdentity))
        keyLogin.target = self
        keyLogin.action = #selector(logInByKey)
        integrated.textColor = .secondaryLabelColor
        let integrate = NSButton(title: L("服务器集成…"), target: self, action: #selector(integrateTapped)), integration = NSStackView(views: [integrate, integrated])
        // Field plus button rows end where the other fields do.
        let hostRow = NSStackView(views: [host, label(L("端口")), port]), identityRow = NSStackView(views: [identity, choose]), jumpRow = NSStackView(views: [jump, jumpPicker])
        port.widthAnchor.constraint(equalToConstant: 56).isActive = true
        for (row, field) in [(hostRow, host), (identityRow, identity), (jumpRow, jump)] {
            row.alignment = .firstBaseline
            row.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        save.state = .on
        save.target = self
        save.action = #selector(saveToggled)
        let grid = form([
            [label(L("地址")), hostRow],
            [label(L("备用地址")), alternates],
            [label(L("用户")), user],
            [label(L("密码")), password],
            [NSGridCell.emptyContentView, keyLogin],
            [label(L("密钥")), identityRow],
            [label(L("经过")), jumpRow],
            [label(L("代理")), proxyKind],
            [proxyValueLabel, proxyValue],
            [NSGridCell.emptyContentView, proxyHint],
            [label(L("名称")), name],
            [NSGridCell.emptyContentView, save],
            [label(L("集成")), integration],
        ])
        self.grid = grid
        // The row, not the button: the grid shows what is in its visible rows.
        grid.cell(for: save)?.row?.isHidden = key != nil || !connects
        for v in [keyLogin, integration] as [NSView] { grid.cell(for: v)?.row?.isHidden = reached == nil }
        if isPage {
            for v in [alternates, user, password, identityRow, jumpRow, proxyKind] as [NSView] { grid.cell(for: v)?.row?.isHidden = true }
            // This Mac was paired with that address: another one is joined anew.
            for v in hostRow.arrangedSubviews.dropFirst() { v.isHidden = true }
            (host.isEditable, host.isSelectable, host.isBezeled, host.drawsBackground) = (false, true, false, false)
        }
        // Under its own name in the ssh config, or not in the list at all.
        if key != nil, editing == nil {
            for v in [name, proxyKind] as [NSView] { grid.cell(for: v)?.row?.isHidden = true }
            for f in [host, user, port, identity, jump] { f.isEditable = false; f.isSelectable = true; f.isBezeled = false; f.drawsBackground = false; f.placeholderString = "" }
            choose.isHidden = true
            jumpPicker.isHidden = true
        }
        return grid
    }

    /// What ssh makes of the host's entry in its config.
    private func showConfig(of t: SSHTarget) {
        guard !t.isContainer else { return }
        Task { [weak self] in
            guard let c = await AppContext.shared.registry.effectiveConfig(for: t), let self else { return }
            self.host.stringValue = c.hostname ?? ""
            self.user.stringValue = c.user ?? ""
            self.port.stringValue = c.port.map(String.init) ?? ""
            // Without one of its own ssh names all it would try.
            self.identity.stringValue = c.identityFiles.count == 1 ? c.identityFiles[0] : L("默认的密钥")
            self.jump.stringValue = c.proxyJump ?? c.proxyCommand ?? L("不经跳板机")
            // No changes of the user's.
            for (i, f) in [self.host, self.user, self.port].enumerated() { self.asShown[i] = f.stringValue }
            (self.asShown[4], self.asShown[5]) = (self.identity.stringValue, self.jump.stringValue)
        }
    }

    // What is done on the machine itself, at once (§5.4, §7.3).
    private let keyLogin = NSButton(title: L("以后免密登录…"), target: nil, action: nil), integrated = NSTextField(labelWithString: "")
    /// One there is that is reached by ssh.
    private var reached: SSHTarget? { key.flatMap(Machines.target).flatMap { $0.isSSH ? $0 : nil } }
    @objc private func logInByKey() { if let t = reached, let w = view.window { Machines.logInByKey(t, in: w) } }
    @objc private func integrateTapped() {
        guard let t = reached, let w = view.window else { return }
        Machines.integrate(t, in: w) { [weak self] in self?.lookAtIntegration() }
    }
    private func lookAtIntegration() {
        guard let t = reached else { return }
        Task { [weak self] in
            let s = await ServerIntegrationWindow.state(of: t)
            self?.integrated.stringValue = s ?? ""
        }
    }

    @objc private func saveToggled() { password.isEnabled = save.state == .on }

    // MARK: 外观

    /// One of the colours for the machine's mark; nil: that of its name.
    private final class Swatch: NSControl {
        let color: HostColor?
        private let shown: NSColor
        var isOn = false { didSet { needsDisplay = true } }
        init(_ c: HostColor?, _ shown: NSColor) {
            (color, self.shown) = (c, shown)
            super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
            toolTip = c.map { $0 == .red ? L("红色：生产机，程序动它之前先问，手机上只能看") : $0.title } ?? L("自动")
            setAccessibilityLabel(c?.title ?? L("自动"))
            setAccessibilityRole(.radioButton)
        }
        required init?(coder: NSCoder) { fatalError("not supported") }
        override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }
        override func draw(_ dirtyRect: NSRect) {
            let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: color == nil ? 5 : 4, dy: color == nil ? 5 : 4))
            // Hollow: a colour that is not the user's own choice.
            if color == nil { shown.setStroke(); dot.lineWidth = 2; dot.stroke() } else { shown.setFill(); dot.fill() }
            guard isOn else { return }
            Palette.current.accent.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
            ring.lineWidth = 1.5
            ring.stroke()
        }
        override func mouseDown(with event: NSEvent) { sendAction(action, to: target) }
        override func accessibilityPerformPress() -> Bool { sendAction(action, to: target) }
    }

    private func lookPage() -> NSView {
        let auto = HostMark(key ?? "", tag: nil, palette: Palette.current).color
        swatches = [Swatch(nil, auto)] + HostColor.allCases.map { Swatch($0, $0.nsColor) }
        for s in swatches { s.target = self; s.action = #selector(colorChosen(_:)) }
        let row = NSStackView(views: swatches)
        row.spacing = 3
        look.target = self
        look.action = #selector(lookChosen)
        look.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        let g = form([[label(L("颜色")), row], [label(L("外观")), look]])
        g.cell(for: row)?.row?.yPlacement = .center
        g.cell(for: row)?.row?.rowAlignment = .none
        return g
    }

    /// `id`: the one it has, or is to have.
    private func fillLooks(_ id: UUID?) {
        look.removeAllItems()
        look.addItem(withTitle: L("默认"))
        for p in AppContext.shared.settings.profiles {
            look.addItem(withTitle: p.name)
            look.lastItem?.representedObject = p.id
        }
        look.menu?.addItem(.separator())
        look.addItem(withTitle: L("新建一套…"))
        look.lastItem?.tag = 1
        look.selectItem(at: id.flatMap { id in look.itemArray.firstIndex { $0.representedObject as? UUID == id } } ?? 0)
        chosenLook = look.selectedItem?.representedObject as? UUID
    }
    private var chosenLook: UUID?
    @objc private func lookChosen() {
        guard look.selectedItem?.tag == 1 else { chosenLook = look.selectedItem?.representedObject as? UUID; return changed() }
        fillLooks(chosenLook)
        guard let key, let window = view.window else { return }
        LookSheet.present(nil, for: key, in: window) { [weak self] p in self?.fillLooks(AppContext.shared.settings.hostSettings(for: key).profile == p.id ? p.id : self?.chosenLook) }
    }

    @objc private func colorChosen(_ s: Swatch) { pick(s.color); changed() }
    private func pick(_ c: HostColor?) {
        color = c
        for s in swatches { s.isOn = s.color == c }
    }

    // MARK: 启动

    private func startPage() -> NSView {
        command.placeholderString = L("登录 shell")
        command.toolTip = L("例如 tmux new -A -s main")
        tmux.placeholderString = L("不用")
        tmux.toolTip = L("填会话名：它的每个窗口显示为一个标签页")
        lang.placeholderString = L("不设置")
        lang.toolTip = L("服务器自己设了语言时以它为准")
        fields([command, tmux, lang])
        holds.target = self
        holds.action = #selector(holdsTapped)
        let what = NSTextField(labelWithString: L("会在它上面放一个约 8 MB 的程序"))
        what.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        what.textColor = .secondaryLabelColor
        what.lineBreakMode = .byTruncatingTail
        let hold = NSStackView(views: [holds, what])
        hold.orientation = .vertical
        hold.alignment = .leading
        hold.spacing = 3
        let g = form([[label(L("命令")), command], [label("tmux"), tmux], [label(L("语言")), lang], [NSView(), hold]])
        g.cell(for: hold)?.row?.isHidden = !canHold
        g.cell(for: hold)?.row?.topPadding = 4
        g.cell(for: lang)?.row?.isHidden = key == Machines.mac || isPage
        // Its service has every tab itself, and no tmux of its own.
        g.cell(for: tmux)?.row?.isHidden = isPage
        return g
    }

    private func fill(_ s: HostSettings) {
        alternates.stringValue = s.alternates.joined(separator: " ")
        pick(s.color)
        fillLooks(s.profile)
        command.stringValue = s.remoteCommand ?? ""
        tmux.stringValue = s.tmuxSession ?? ""
        lang.stringValue = s.remoteLang ?? ""
        holds.state = s.keepsPrograms ? .on : .off
        startChanged()
    }
    @objc private func holdsTapped() { changed() }
    private func startChanged() { command.isEnabled = tmux.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }

    /// As left on all pages; nil: something in it does not fit, and the page it is on is shown.
    private func settings(_ s: HostSettings) -> HostSettings? {
        var s = s
        func text(_ f: NSTextField) -> String? { let t = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        let parsed = HostAddress.parseList(alternates.stringValue)
        guard parsed.invalid.isEmpty else { show(.connection); show(L("备用地址无效：\(parsed.invalid.joined(separator: "  "))")); return nil }
        s.alternates = parsed.addresses.map(\.description)
        guard key != nil else { return s }
        if let t = text(tmux), !TmuxCommand.isValidSessionName(t) { show(.start); show(L("会话名只能用字母、数字、- 和 _")); return nil }
        s.color = color
        s.profile = chosenLook
        (s.remoteCommand, s.tmuxSession) = (text(command), text(tmux))
        if key != Machines.mac { s.remoteLang = text(lang) }
        if canHold { s.keepsPrograms = holds.state == .on }
        return s
    }

    // MARK: 跳板机

    private func buildJumpPicker() {
        let menu = NSMenu()
        menu.addItem(withTitle: L("选择…"), action: nil, keyEquivalent: "")
        let ctx = AppContext.shared
        let saved = ctx.settings.savedHosts.filter { $0.name != editing?.name && $0.page == nil }.map(\.name)
        let config = ctx.configAliases()
        func section(_ title: String, _ names: [String]) {
            guard !names.isEmpty else { return }
            if menu.items.count > 1 { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: title))
            for n in names {
                let item = NSMenuItem(title: n, action: #selector(addJump(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = n
                menu.addItem(item)
            }
        }
        section(L("carTerm 中的连接（带上它的私钥）"), saved)
        section("~/.ssh/config", config)
        if menu.items.count == 1 {
            let none = NSMenuItem(title: L("没有可选的机器"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        jumpPicker.menu = menu
        jumpPicker.toolTip = L("添加一台跳板机，排在已有的后面")
    }

    @objc private func addJump(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let current = jump.stringValue.trimmingCharacters(in: .whitespaces)
        jump.stringValue = current.isEmpty ? name : current + "," + name
        updateProxyRows()
        changed()
    }

    // MARK: 代理

    private static let proxyKinds: [(kind: SSHProxy.Kind?, title: String)] = [
        (nil, L("不使用")), (.http, L("HTTP 代理")), (.socks5, L("SOCKS5 代理")), (.socks4, L("SOCKS4 代理")),
        (.command, L("自定义命令（ProxyCommand）")),
    ]

    private var selectedProxyKind: SSHProxy.Kind? { Self.proxyKinds[max(0, proxyKind.indexOfSelectedItem)].kind }

    private func selectProxy(_ p: SSHProxy?) {
        proxyKind.selectItem(at: Self.proxyKinds.firstIndex { $0.kind == p?.kind } ?? 0)
        proxyValue.stringValue = p?.value ?? ""
        updateProxyRows()
    }

    @objc private func proxyKindChanged() {
        // Addresses and commands are different things: keep each while switching.
        let wasCommand = showingCommand
        let isCommand = selectedProxyKind == .command
        if wasCommand != isCommand {
            proxyStash[wasCommand] = proxyValue.stringValue
            proxyValue.stringValue = proxyStash[isCommand] ?? ""
        }
        updateProxyRows()
        changed()
        if selectedProxyKind != nil { view.window?.makeFirstResponder(proxyValue) }
    }

    private func updateProxyRows() {
        let kind = selectedProxyKind
        for v in [proxyValue, proxyHint] { grid.cell(for: v)?.row?.isHidden = kind == nil }
        showingCommand = kind == .command
        proxyValueLabel.stringValue = kind == .command ? L("代理命令") : L("代理地址")
        proxyValue.placeholderString = switch kind {
        case .http: L("例如 proxy.example.com:8080")
        case .socks4: L("例如 127.0.0.1:1080")
        case .command: L("例如 /opt/homebrew/bin/cloudflared access ssh --hostname %h")
        default: L("例如 127.0.0.1:7890")
        }
        var hint = kind == .command
            ? L("%h、%p 是主机和端口；程序写完整路径。")
            : L("不支持要用户名和口令的代理。")
        if !jump.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { hint += L("有跳板机时，代理用于连接第一台跳板机。") }
        proxyHint.stringValue = hint
        fitWindow()
    }

    /// Rows came or went: the sheet takes the height its content needs.
    private func fitWindow() {
        guard key == nil, let w = view.window, let v = w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        let size = NSSize(width: w.contentRect(forFrameRect: w.frame).width, height: v.fittingSize.height)
        if abs(size.height - v.frame.height) > 0.5 { w.setContentSize(size) }
    }

    /// The program of a custom command must be found with the PATH a Finder-launched app
    /// has (§5.10). Returns a message, after putting the full path in the field when known.
    private func checkProxyCommand(_ p: SSHProxy?) -> String? {
        guard let name = p?.bareCommandName else { return nil }
        let fm = FileManager.default
        if ["/usr/bin", "/bin", "/usr/sbin", "/sbin"].contains(where: { fm.isExecutableFile(atPath: "\($0)/\(name)") }) { return nil }
        guard let found = ["/opt/homebrew/bin", "/usr/local/bin"].map({ "\($0)/\(name)" }).first(where: fm.isExecutableFile) else {
            return L("找不到命令“\(name)”，请写完整路径。")
        }
        let v = proxyValue.stringValue.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix(name) { proxyValue.stringValue = found + v.dropFirst(name.count) }
        return L("找不到 \(name)，已换成 \(found)，确认后再点一次。")
    }

    private func fill(_ h: SavedHost) {
        host.stringValue = h.hostName
        user.stringValue = h.user ?? ""
        port.stringValue = h.port.map(String.init) ?? ""
        identity.stringValue = h.identityFile ?? ""
        jump.stringValue = h.proxyJump ?? ""
        selectProxy(h.proxy)
        name.stringValue = editing == nil ? "" : h.name
        lastHostLength = host.stringValue.count
        updateNamePlaceholder()
    }

    /// The form as entered. `port` stays nil when blank; a non-number is reported.
    private func current() -> SavedHost? {
        let p = port.stringValue.trimmingCharacters(in: .whitespaces)
        var portValue: Int?
        if !p.isEmpty {
            guard let n = Int(p) else { return nil }
            portValue = n
        }
        return SavedHost(name: name.stringValue, hostName: host.stringValue, user: user.stringValue, port: portValue,
                         identityFile: identity.stringValue, proxyJump: jump.stringValue,
                         proxy: selectedProxyKind.map { SSHProxy($0, proxyValue.stringValue) }, service: editing?.service).normalized
    }

    private func updateNamePlaceholder() {
        let d = current()?.defaultName ?? ""
        name.placeholderString = d.isEmpty ? L("可选，默认 user@host") : L("默认：\(d)")
    }

    /// A paste (or anything longer than one keystroke) into 主机 that looks like
    /// `user@host:port` or an ssh command is split into the fields.
    private func splitHostFieldIfPasted(force: Bool) {
        let text = host.stringValue
        defer { lastHostLength = host.stringValue.count }
        guard !isPage, force || text.count - lastHostLength > 1 else { return }
        guard let p = QuickConnect.parse(text), p.hostName != text.trimmingCharacters(in: .whitespaces) else { return }
        host.stringValue = p.hostName
        if let u = p.user { user.stringValue = u }
        if let n = p.port { port.stringValue = String(n) }
        if let i = p.identityFile { identity.stringValue = i }
        if let j = p.proxyJump { jump.stringValue = j }
        if let x = p.proxy { selectProxy(x) }
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === host { splitHostFieldIfPasted(force: false) }
        if (obj.object as? NSTextField) === jump { updateProxyRows() }
        if (obj.object as? NSTextField) === tmux { startChanged() }
        updateNamePlaceholder()
        changed()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === host { splitHostFieldIfPasted(force: true); updateNamePlaceholder(); changed() }
    }

    @objc private func chooseIdentity() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.message = L("选择私钥文件（只记录路径）")
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh")
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            let home = NSHomeDirectory()
            self.identity.stringValue = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
            self.changed()
        }
    }

    private func show(_ message: String) {
        problem.stringValue = message
        problem.isHidden = false
        fitWindow()
    }

    @objc private func okTapped() { save(then: nil) }
    /// Whether all of it could be kept; `then`: in place of `onSaved`.
    @discardableResult
    func save(then: (() -> Void)?) -> Bool {
        let store = AppContext.shared.settings
        guard let s = settings(key.map(store.hostSettings(for:)) ?? HostSettings()) else { return false }
        // Not one that is written down here: only what carTerm adds to it.
        if let key, editing == nil {
            if pages.contains(.connection) { do { try password.save(as: key) } catch { show(.connection); show(error.description); return false } }
            keep(s, for: key)
            saved(key, then)
            return true
        }
        if let bad = connect(s, then) { show(.connection); show(bad); return false }
        return true
    }
    private func saved(_ name: String, _ then: (() -> Void)?) {
        isDirty = false
        if let then { then() } else { onSaved(name) }
    }

    private func keep(_ s: HostSettings, for key: String) {
        let store = AppContext.shared.settings, old = store.hostSettings(for: key)
        guard s != old else { return }
        store.setHostSettings(s, for: key)
        if s.keepsPrograms != old.keepsPrograms { ServerPrograms.shared.wishChanged(key, in: view.window) }
        // Terminals of it take their look anew.
        if s.profile != old.profile { NotificationCenter.default.post(name: AppContext.profilesDidChange, object: nil) }
    }

    /// A connection of carTerm's own, new or changed; says what is wrong with it.
    private func connect(_ s: HostSettings, _ then: (() -> Void)?) -> String? {
        splitHostFieldIfPasted(force: true)
        guard let h = current() else { return SavedHost.Problem.badPort.description }
        let ctx = AppContext.shared
        // The address of a page: digits come next, in a sheet of their own.
        if key == nil, h.page != nil, PageJoin.isPossible, let w = view.window?.sheetParent {
            close { PageJoin.show(in: w, address: h.hostName) }
            return nil
        }
        do { try h.validate(savedHosts: ctx.settings.savedHosts.filter { $0.name != editing?.name }) } catch { return error.description }
        if selectedProxyKind != nil, h.proxy == nil {
            return selectedProxyKind == .command ? SavedHost.Problem.badProxyCommand.description : SavedHost.Problem.badProxy.description
        }
        if let message = checkProxyCommand(h.proxy) { return message }
        if ctx.configAliases().contains(h.name) { return L("~/.ssh/config 里已有同名的“\(h.name)”，请换一个名称。") }
        if h.name != editing?.name, ctx.settings.savedHosts.contains(where: { $0.name == h.name }) { return L("已有名为“\(h.name)”的连接，请换一个名称。") }
        do { try password.save(as: h.name) } catch { return error.description }
        if let editing {
            ctx.settings.saveHost(h, replacing: editing.name)
            Hub.shared.renamed(editing.name, h.name)
        } else if save.state == .on {
            ctx.settings.saveHost(h)
        } else {
            ctx.rememberTransient(h)
        }
        if editing != nil || save.state == .on { keep(s, for: h.name) }
        if key == nil { close { self.done(h) } } else { saved(h.name, then) }
        return nil
    }

    @objc private func cancelTapped() { close {} }
    @objc private func backTapped() { onBack() }

    private func close(_ action: @escaping () -> Void) {
        guard let w = view.window, let parent = w.sheetParent else { return }
        parent.endSheet(w)
        action()
    }
}

#if DEBUG
extension MachineForm {
    func setProxyForTests(_ kind: SSHProxy.Kind?, _ value: String) {
        proxyKind.selectItem(at: Self.proxyKinds.firstIndex { $0.kind == kind } ?? 0)
        proxyKindChanged()
        proxyValue.stringValue = value
        updateProxyRows()
        changed()
    }

    var jumpPickerForTests: NSPopUpButton { jumpPicker }

    func pickJumpForTests(_ name: String) {
        if let item = jumpPicker.menu?.items.first(where: { $0.representedObject as? String == name }) { addJump(item) }
    }

    var passwordForTests: PasswordRow { password }
    func setPasswordForTests(_ s: String) { password.field.stringValue = s; changed() }
    func setSavedForTests(_ on: Bool) { if (save.state == .on) != on { save.performClick(nil) } }

    func setFieldsForTests(host h: String? = nil, jump j: String? = nil, name n: String? = nil) {
        if let n { name.stringValue = n }
        if let j { jump.stringValue = j; updateProxyRows() }
        if let h { host.stringValue = h; splitHostFieldIfPasted(force: true); updateNamePlaceholder() }
        changed()
    }

    func showForTests(_ p: Page) { show(p) }
    /// "断线后程序继续运行": whether the machine can have it, and whether it is on.
    var holdsForTests: String { canHold ? holds.state == .on ? "on" : "off" : "not offered" }
    func setHoldsForTests(_ on: Bool) { holds.state = on ? .on : .off; changed() }
    func pressOKForTests() { okTapped() }
    /// The sheet closes; on the page what was changed is put back.
    func cancelForTests() { if key == nil { cancelTapped() } else { backTapped() } }

    var stateForTests: String {
        "host=\(host.stringValue) user=\(user.stringValue) jump=\(jump.stringValue) proxy=\(proxyKind.titleOfSelectedItem ?? "") "
            + "value=\(proxyValue.stringValue) problem=\(problem.isHidden ? "-" : problem.stringValue) height=\(Int(view.window?.frame.height ?? 0))\(key == nil ? "" : isDirty ? " changed" : " as it was")"
    }
}
#endif
