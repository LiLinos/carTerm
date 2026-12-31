import AppKit
import SessionCore
import SSHControl

/// Having the service on another machine, or here again (technical-design.md §23.11).
@MainActor
enum HubMove {
    /// Where it can go; `say`: how it stands meanwhile, for whoever shows the menu.
    static func menu(in w: NSWindow, say: @escaping (String) -> Void) -> NSMenu {
        let m = NSMenu(), now = Hub.shared.key
        for k in Machines.keys where !Machines.isContainer(k) && (k != Machines.mac || KeptPrograms.shared.canStay) {
            let i = BlockMenuItem(title: Machines.name(k)) {
                guard k != now else { return }
                guard let t = Machines.target(k) else { return back(in: w) }
                say(L("正在看 \(k)…"))
                Task { await begin(t, in: w); say("") }
            }
            i.attributedTitle = Machines.title(k)
            i.state = k == now ? .on : .off
            m.addItem(i)
        }
        if PageJoin.isPossible {
            m.addItem(.separator())
            m.addItem(BlockMenuItem(title: L("用网址接上别的电脑…")) { say(""); PageJoin.show(in: w) })
        }
        return m
    }

    /// Whether it can go there, then what goes with it.
    static func begin(_ t: SSHTarget, in w: NSWindow) async {
        let host = t.value
        func no(_ why: String) { tell(L("后台不能放到 \(host)"), why, in: w) }
        guard await Hub.reach(t) else {
            if AppContext.shared.registry.connection(for: t).isUnpaired { return PageJoin.again(t, in: w) }
            return no(t.page == nil ? L("没有连着它。先开一个它的标签页登录，再来换。") : L("连不上它。它开着吗？两边的 Tailscale 都连着吗？"))
        }
        switch await ServerPrograms.shared.canTake(t) {
        case let why?: no(why)
        // It has one: this Mac joins those that use it.
        case nil where ServerPrograms.shared.found[t]?.build.isEmpty == false: await HubJoin.show(t, in: w)
        case nil: await HubSheet.show(t, isMove: true, in: w)
        }
    }

    /// What is kept elsewhere stays there until it is closed.
    static func back(in w: NSWindow) {
        guard let old = Hub.shared.host else { return }
        let n = kept
        ask(L("把后台放回这台 Mac？"), [L("以后的会话由这台 Mac 保管，关机就断开。"), n > 0 ? L("现在的 \(n) 个会话留在 \(old)，直到关掉。") : nil], L("放回来"), in: w) { Hub.shared.set(nil) }
    }

    /// Taken away, if it is only this Mac's; else this Mac goes, and all stays as it is there.
    static func stop(in w: NSWindow) {
        guard let t = Hub.shared.target else { return }
        let host = t.value, n = kept
        guard Hub.shared.isOurs else {
            return ask(L("不再用 \(host) 上的后台？"), [L("那边什么都不动，正在运行的照常运行。"), L("以后的会话由这台 Mac 保管，关机就断开。")], L("不再用"), in: w) { Hub.shared.set(nil) }
        }
        let devices = WebAccess.shared.pageDevices.count
        ask(L("停止 \(host) 上的后台？"), [n > 0 ? L("上面的 \(n) 个会话会结束。") : nil, L("放在那边的程序和密钥会删掉，后台回到这台 Mac。"), devices > 0 ? L("配对过的 \(devices) 台设备要重新配对。") : nil], L("停止"), destroys: true, in: w) {
            Task {
                guard await Hub.reach(t) else { return tell(L("没有连着 \(host)"), L("它关着的话，用“换到别的机器…”换回这台 Mac。"), in: w) }
                if let why = await ServerPrograms.shared.remove(from: t) { return tell(L("\(host)：没有删掉"), why, in: w) }
                Hub.shared.set(nil)
                Hub.shared.cleared(host)
            }
        }
    }

    /// What it keeps now.
    static var kept: Int { Machines.keys.reduce(0) { $0 + Machines.kept($1) } }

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

/// What it means that the machine has the service, and which others it may log in to.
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

    /// `isMove`: it goes there now; else only the list.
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
            let isRed = AgentService.shared.isProduction(t), hadIt = !isMove && logins.isWanted(name)
            r.set(on: hadIt || isMove && !isRed, hadIt ? (logins.isReady(name) ? L("能登录") : L("下次连接时加上")) : isRed ? L("红色主机，默认不加") : way.jumps.isEmpty ? L("加上它的公钥") : L("加上它的公钥，跳板机也加"))
            return r
        }
        build()
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        let title = NSTextField(wrappingLabelWithString: isMove ? L("把后台放到 \(hub.value)？") : L("\(hub.value) 能登录的机器"))
        title.font = .boldSystemFont(ofSize: 14)
        let stack = NSStackView(views: [title])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        if isMove {
            let n = HubMove.kept, old = Hub.shared.host
            let said = [L("以后的会话由它保管，Mac 关机也不断"), n == 0 ? nil : old.map { L("现在的 \(n) 个会话留在 \($0)，直到关掉") } ?? L("现在的 \(n) 个会话留在这台 Mac，直到关掉"),
                        L("它会替你登录下面的机器，别选多人共用的"), WebAccess.shared.isOn ? L("手机和网页要重新配对一次") : nil]
            said.compactMap(\.self).forEach { stack.addArrangedSubview(Self.point($0)) }
        }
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

        let what = NSButton(title: L("会在上面放什么？"), target: self, action: #selector(about))
        what.isBordered = false
        what.contentTintColor = .linkColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        cancel.target = self; cancel.action = #selector(close(_:)); cancel.keyEquivalent = "\u{1b}"
        go.title = isMove ? L("放过去") : L("保存")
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
            mark.mark = given ?? AppContext.shared.hostMark(name)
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
        HubMove.tell(L("会在 \(hub.value) 上放什么"), [
            L("都在 ~/.carterm/ 里，不需要管理员权限，“停止…”时一起删掉："),
            (ServerPrograms.shared.isToDownload(for: hub) ? L("· 后台程序，约 6 MB，先从 GitHub 下载") : L("· 后台程序，约 6 MB")) + "\n" + L("· 一把只给它用的密钥，和怎么登录你的机器") + "\n" + L("· 打开了网页访问时还有网页，约 3 MB"),
            L("机器列表和网页的配色在 ~/.config/carterm/ 里，停止后留着。"),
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
                    (problem.stringValue, problem.isHidden) = (why ?? L("程序放不上去。"), why?.isEmpty == true)
                    for r in rows { r.set(ways.contains(r.name) ? "" : L("只有这台 Mac 够得着"), enabled: ways.contains(r.name)) }
                    (go.isEnabled, cancel.isEnabled) = (true, true)
                    return
                }
                Hub.shared.set(hub.value)
            }
            for r in others { HubLogins.shared.drop(r.name) }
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
