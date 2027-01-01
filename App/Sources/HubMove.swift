import AppKit
import SessionCore
import SSHControl

/// Using the service of one more machine, or of one less (technical-design.md §23.14; with one
/// at most it was moved there and back, §23.11).
@MainActor
enum HubMove {
    /// Those that can be added; `say`: how it stands meanwhile, for whoever shows the menu.
    static func menu(in w: NSWindow, say: @escaping (String) -> Void) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for k in Machines.keys where !Machines.isContainer(k) {
            guard let t = Machines.target(k), !Hub.shared.isJoined(t) else { continue }
            let i = BlockMenuItem(title: Machines.name(k)) {
                say(L("正在看 \(k)…"))
                Task { await begin(t, in: w); say("") }
            }
            i.attributedTitle = Machines.title(k)
            m.addItem(i)
        }
        if m.items.isEmpty { m.addItem(withTitle: L("还没有别的机器"), action: nil, keyEquivalent: "").isEnabled = false }
        if PageJoin.isPossible {
            m.addItem(.separator())
            m.addItem(BlockMenuItem(title: L("通过网址添加…")) { say(""); PageJoin.show(in: w) })
        }
        return m
    }

    /// Whether it can have one, then what goes with it.
    static func begin(_ t: SSHTarget, in w: NSWindow) async {
        let host = t.value
        func no(_ why: String) { tell(L("后台不能部署到 \(host)"), why, in: w) }
        guard await Hub.reach(t) else {
            if AppContext.shared.registry.connection(for: t).isUnpaired { return PageJoin.again(t, in: w) }
            return no(t.page == nil ? L("没有连着它。先开一个它的标签页登录，再来加。") : L("连不上它。它开着吗？两边的 Tailscale 都连着吗？"))
        }
        switch await ServerPrograms.shared.canTake(t) {
        case let why?: no(why)
        // It has one: this Mac joins those that use it.
        case nil where ServerPrograms.shared.found[t]?.build.isEmpty == false: await HubJoin.show(t, in: w)
        case nil: await HubSheet.show(t, isMove: true, in: w)
        }
    }

    /// Out of the network (§23.14 移除), with a say about where its tabs go (图 3). It is by
    /// itself from then on; this Mac does without it, and what this Mac alone has put there
    /// goes once nothing of this Mac's runs there (`ServerPrograms.clear`).
    static func take(_ host: String, in w: NSWindow) {
        guard Hub.shared.has(Hub.shared.target(host)) else { return }
        HubHandSheet.show(host, taking: true, in: w)
    }
    /// A service that this Mac does not use leaves the network (§23.14 图 3): its tabs are not
    /// this Mac's to move, so there is no table; the devices that it has let in go with it
    /// unless the user says otherwise.
    static func remove(_ m: LinkedNet.Member, called name: String, in w: NSWindow?) {
        guard let w else { return }
        let a = NSAlert(), n = Linked.shared.net?.devices(by: m.id).count ?? 0
        a.messageText = L("移除“\(name)”？")
        // What stays elsewhere.
        if let tabs = Linked.shared.kept(by: m), tabs > 0 { a.informativeText = L("它保管的 \(tabs) 个标签页保留在它上面。") }
        a.addButton(withTitle: L("移除")).hasDestructiveAction = true
        a.addButton(withTitle: L("取消"))
        if n > 0 {
            a.showsSuppressionButton = true
            a.suppressionButton?.title = L("同时移除经它加入的 \(n) 台设备")
            a.suppressionButton?.state = .on
        }
        a.beginSheetModal(for: w) { r in
            guard r == .alertFirstButtonReturn else { return }
            let along = a.suppressionButton?.state != .off
            Task { if let why = await Linked.shared.takeOut(m, along: along) { tell(L("没有移除成功"), why, in: w) } }
        }
    }
    /// Its tabs go elsewhere, as before its machine is shut down; it stays in the network.
    static func hand(_ host: String, in w: NSWindow) {
        guard Hub.shared.has(Hub.shared.target(host)) else { return }
        HubHandSheet.show(host, taking: false, in: w)
    }

    /// What its service keeps now.
    static func kept(_ key: String) -> Int { Machines.kept(by: key).reduce(0) { $0 + $1.count } }

    // MARK: Who keeps the tabs of a machine without a service

    /// The one that opens them, as with any terminal, or one of those that this Mac has joined.
    static func keepers(of machine: String, in w: NSWindow?) -> NSMenu {
        let m = NSMenu(), now = Hub.shared.chosen(for: machine)
        m.autoenablesItems = false
        m.addItem(.sectionHeader(title: L("\(Machines.name(machine)) 的标签页由谁保管")))
        let own = BlockMenuItem(title: L("打开它的那一台")) { Hub.shared.keep(machine, by: nil) }
        own.state = now == nil ? .on : .off
        m.addItem(own)
        for name in Hub.shared.names {
            let i = BlockMenuItem(title: Machines.name(name)) { keep(machine, by: name, in: w) }
            i.attributedTitle = Machines.title(name)
            i.state = now == name ? .on : .off
            m.addItem(i)
        }
        return m
    }

    /// It has to get in there with a key of its own first: asked once.
    static func keep(_ machine: String, by hub: String, in w: NSWindow?) {
        guard Hub.shared.chosen(for: machine) != hub else { return }
        if HubLogins.shared.isReady(machine, on: hub) { return Hub.shared.keep(machine, by: hub) }
        guard let w = w ?? NSApp.mainWindow, let t = Hub.shared.target(hub) else { return }
        ask(L("让 \(hub) 保管 \(machine) 的标签页？"), [L("会在 \(machine) 上加一把 \(hub) 的公钥。")], L("加上"), in: w) {
            // As the user wants it, whether it gets in yet or not.
            Hub.shared.keep(machine, by: hub)
            Task {
                switch await HubLogins.shared.add(machine, from: t) {
                case .ready: break
                case .later: tell(L("下次连上 \(machine) 时加上公钥"), L("在那之前，它的标签页照旧由这台 Mac 保管。"), in: w)
                case .failed(let why):
                    HubLogins.shared.drop(machine, on: hub)
                    tell(L("\(hub) 登录不了 \(machine)"), why, in: w)
                }
            }
        }
    }

    static func ask(_ title: String, _ said: [String?], _ go: String, destroys: Bool = false, in w: NSWindow, _ act: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = said.compactMap(\.self).joined(separator: "\n")
        a.addButton(withTitle: go).hasDestructiveAction = destroys
        a.addButton(withTitle: L("取消"))
        a.beginSheetModal(for: w) { if $0 == .alertFirstButtonReturn { act() } }
    }
    static func tell(_ title: String, _ why: String, in w: NSWindow) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = why
        a.beginSheetModal(for: w)
    }
}

/// What it means that the machine gets a service, and which others that may log in to.
@MainActor
final class HubSheet: NSWindowController {
    private static var current: HubSheet?

    private let hub: SSHTarget, isMove: Bool
    private var rows: [Row] = []
    /// Those that it can get to.
    private let ways: Set<String>
    private let problem = NSTextField(wrappingLabelWithString: "")
    private let cancel = NSButton(title: L("取消"), target: nil, action: nil), go = NSButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    static let width: CGFloat = 420

    /// `isMove`: one is put there now; else only the list.
    static func show(_ hub: SSHTarget, isMove: Bool, in w: NSWindow) async {
        let ways = await HubLogins.shared.handovers(to: hub)
        let s = HubSheet(hub, isMove: isMove, ways)
        current = s
        await w.beginSheet(s.window!)
        current = nil
    }

    private init(_ hub: SSHTarget, isMove: Bool, _ ways: [SSHHandover]) {
        (self.hub, self.isMove) = (hub, isMove)
        self.ways = Set(ways.map(\.name))
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width + 40, height: 300), styleMask: [.titled], backing: .buffered, defer: false))
        let ctx = AppContext.shared, logins = HubLogins.shared
        rows = ctx.hostAliases().filter { $0 != hub.value }.compactMap { name in
            guard let t = ctx.target(for: name), t.isSSH else { return nil }
            let r = Row(name)
            guard let way = ways.first(where: { $0.name == name }) else {
                r.set(on: false, L("只有这台 Mac 够得着"), enabled: false)
                return r
            }
            let isRed = AgentService.shared.isProduction(t), hadIt = !isMove && logins.isWanted(name, on: hub.value)
            // Another one keeps its tabs already: that stays so.
            let other = Hub.shared.chosen(for: name).flatMap { $0 == hub.value ? nil : $0 }
            r.set(on: hadIt || isMove && !isRed && other == nil,
                  hadIt ? (logins.isReady(name, on: hub.value) ? L("能登录") : L("下次连接时加上")) : isRed ? L("红色主机，默认不加") : other.map { L("现在由 \($0) 保管") } ?? (way.jumps.isEmpty ? L("加上它的公钥") : L("加上它的公钥，跳板机也加")))
            return r
        }
        build()
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        let title = NSTextField(wrappingLabelWithString: isMove ? L("在 \(hub.value) 上部署后台？") : L("\(hub.value) 能登录的机器"))
        title.font = .boldSystemFont(ofSize: 14)
        let stack = NSStackView(views: [title])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        if !rows.isEmpty {
            let what = NSTextField(labelWithString: L("让它能登录"))
            what.textColor = .secondaryLabelColor
            stack.setCustomSpacing(14, after: stack.arrangedSubviews.last!)
            if isMove { stack.addArrangedSubview(what) }
            stack.addArrangedSubview(Self.list(rows, atMost: 8))
        }
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = Self.width
        problem.isHidden = true
        stack.addArrangedSubview(problem)

        let what = NSButton(title: L("会部署哪些内容？"), target: self, action: #selector(about))
        what.isBordered = false
        what.contentTintColor = .linkColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        cancel.target = self; cancel.action = #selector(close(_:)); cancel.keyEquivalent = "\u{1b}"
        go.title = isMove ? L("部署") : L("保存")
        go.target = self; go.action = #selector(goTapped); go.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.setViews([what], in: .leading)
        buttons.setViews([spinner, cancel, go], in: .trailing)
        stack.setCustomSpacing(16, after: problem.isHidden ? stack.arrangedSubviews[stack.arrangedSubviews.count - 2] : problem)
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        stack.setCustomSpacing(10, after: title)
        let v = Self.sheet(stack)
        window?.contentView = v
        window?.setContentSize(v.fittingSize)
        window?.initialFirstResponder = go
    }

    /// One line of what it means.
    static func point(_ s: String) -> NSView {
        let l = NSTextField(wrappingLabelWithString: "·  " + s)
        l.isSelectable = false
        l.preferredMaxLayoutWidth = width
        return l
    }
    static func sheet(_ stack: NSStackView) -> NSView {
        stack.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        return v
    }

    /// In the order of the machines; more than fit are scrolled to.
    static func list(_ rows: [NSView], atMost: Int) -> NSView {
        let s = FlippedStack(views: rows)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 0
        s.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        s.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.documentView = s
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.current.terminalBackground
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 6
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = Palette.current.hover.cgColor
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), s.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            s.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: CGFloat(min(rows.count, atMost)) * Row.height + 12), scroll.widthAnchor.constraint(equalToConstant: width),
        ] + rows.map { $0.widthAnchor.constraint(equalTo: s.widthAnchor) })
        return scroll
    }
    private final class FlippedStack: NSStackView { override var isFlipped: Bool { true } }

    /// One machine: whether the key is to go there, and how that went.
    final class Row: NSView {
        static let height: CGFloat = 28
        let name: String
        private let tick = NSButton(checkboxWithTitle: "", target: nil, action: nil), note = NSTextField(labelWithString: ""), label: NSTextField
        var isOn: Bool { tick.state == .on && tick.isEnabled }

        /// `detail`: only to be read, with no box to tick.
        init(_ name: String, _ given: HostMark? = nil, detail: String? = nil) {
            self.name = name
            label = NSTextField(labelWithString: name)
            super.init(frame: .zero)
            let mark = HostMarkView()
            mark.mark = given ?? AppContext.shared.sign(name)
            for a in [mark.widthAnchor, mark.heightAnchor] { a.constraint(equalToConstant: 12).isActive = true }
            tick.setAccessibilityLabel(name)
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            note.textColor = .secondaryLabelColor
            note.lineBreakMode = .byTruncatingTail
            note.setContentCompressionResistancePriority(.init(260), for: .horizontal)
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
            let space = NSView()
            space.setContentHuggingPriority(.init(1), for: .horizontal)
            tick.isHidden = detail != nil
            note.stringValue = detail ?? ""
            let s = NSStackView(views: [tick, mark, label, space, note])
            s.spacing = 8
            s.translatesAutoresizingMaskIntoConstraints = false
            addSubview(s)
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: Self.height), s.centerYAnchor.constraint(equalTo: centerYAnchor),
                s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            ])
        }
        required init?(coder: NSCoder) { fatalError("not supported") }

        func set(on: Bool? = nil, _ s: String, enabled: Bool = true, bad: Bool = false) {
            if let on { tick.state = on ? .on : .off }
            tick.isEnabled = enabled
            label.textColor = enabled || tick.state == .on ? .labelColor : .secondaryLabelColor
            note.stringValue = s
            note.toolTip = s
            note.textColor = bad ? .systemRed : .secondaryLabelColor
        }
        #if DEBUG
        var saidForTests: String { "\(name):\(tick.state == .on ? "on" : "off"):\(note.stringValue)" }
        #endif
    }

    @objc private func close(_ sender: Any?) {
        guard let w = window, let parent = w.sheetParent else { return }
        parent.endSheet(w)
    }

    @objc private func about() {
        guard let w = window else { return }
        HubMove.tell(L("会在 \(hub.value) 上部署的内容"), [
            L("都在 ~/.carterm/ 里，不需要管理员权限，“移除后台…”以后一起删掉："),
            (ServerPrograms.shared.isToDownload(for: hub) ? L("· 后台程序，约 8 MB，先从 GitHub 下载") : L("· 后台程序，约 8 MB")) + "\n" + L("· 一把只给它用的密钥，和怎么登录你的机器") + "\n" + L("· 打开了网页访问时还有网页，约 3 MB"),
            L("机器列表在 ~/.config/carterm/ 里，移除以后留着。"),
            L("开机后自己起来，用你自己的 systemd 用户服务；没有就在 crontab 里加一行。"),
            L("那台是 Windows 的 WSL2 时，Windows 的开始菜单和启动应用里各放一个 carTerm。"),
            L("勾选的机器上：~/.ssh/authorized_keys 末尾加一行它的公钥。"),
        ].joined(separator: "\n\n"), in: w)
    }

    @objc private func goTapped() {
        guard !isDone else { return close(nil) }
        let wanted = rows.filter(\.isOn), others = rows.filter { !$0.isOn }
        for r in rows { r.set(r.isOn ? L("等着加公钥") : "", enabled: false) }
        (go.isEnabled, cancel.isEnabled) = (false, false)
        problem.isHidden = true
        spinner.startAnimation(nil)
        Task {
            defer { spinner.stopAnimation(nil); fit() }
            if isMove {
                let why = await ServerPrograms.shared.setUp(hub, in: window)
                guard ServerPrograms.shared.found[hub]?.build.isEmpty == false else {
                    (problem.stringValue, problem.isHidden) = (why ?? L("程序没有部署成功。"), why?.isEmpty == true)
                    for r in rows { r.set(ways.contains(r.name) ? "" : L("只有这台 Mac 够得着"), enabled: ways.contains(r.name)) }
                    (go.isEnabled, cancel.isEnabled) = (true, true)
                    return
                }
                Hub.shared.add(hub.value)
                // One network first: it goes by the network's list of machines (§23.14 第 3 步).
                await HubLogins.shared.tell(hub)
                await Linked.shared.link(hub, again: true)
            }
            for r in others { HubLogins.shared.drop(r.name, on: hub.value) }
            var allWell = true
            for r in wanted {
                r.set(L("正在加…"), enabled: false)
                switch await HubLogins.shared.add(r.name, from: hub) {
                case .ready: r.set(L("能登录"), enabled: false)
                case .later: r.set(L("下次连接时加上"), enabled: false)
                case .failed(let why): allWell = false; r.set(why, enabled: false, bad: true)
                }
            }
            await ServerPrograms.shared.page(on: hub)
            await Linked.shared.link(hub, again: true)
            isDone = true
            if allWell { return close(nil) }
            (problem.stringValue, problem.isHidden) = (L("红字的机器照旧由这台 Mac 直接连。"), false)
            go.title = L("好")
            go.isEnabled = true
        }
    }
    private var isDone = false
    private func fit() { if let v = window?.contentView { window?.setContentSize(v.fittingSize) } }

    #if DEBUG
    static var currentForTests: HubSheet? { current }
    var rowsForTests: [String] { rows.map(\.saidForTests) }
    var problemForTests: String? { problem.isHidden ? nil : problem.stringValue }
    func goForTests() { goTapped() }
    #endif
}
