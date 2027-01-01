import AppKit
import SessionCore
import SSHControl

/// The machines whose services this Mac uses besides its own (technical-design.md §23.14 第 1
/// 步): each keeps what is opened on itself, and the tabs of the machines that the user gives
/// it. Before, there was one at most, and it had everything (§23.11).
@MainActor
final class Hub {
    static let shared = Hub()
    static let didChange = Notification.Name("CarTermHubDidChange")
    static let defaults: UserDefaults = {
        #if DEBUG
        // Not the author's own.
        if DemoMode.defaults == nil, UserDefaults.standard.string(forKey: "selfTest") != nil { return UserDefaults(suiteName: "dev.carterm.CarTerm.webtest") ?? .standard }
        #endif
        return DemoMode.defaults ?? .standard
    }()

    /// By their names in the list. Of this Mac and in no settings file: a file could otherwise
    /// put a program on a server.
    private(set) var all: Hubs = Hub.kept() {
        didSet {
            guard all != oldValue else { return }
            Self.defaults.set(try? JSONEncoder().encode(all), forKey: "linkedServices")
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }
    private static func kept() -> Hubs {
        if let h = defaults.data(forKey: "linkedServices").flatMap({ try? JSONDecoder().decode(Hubs.self, from: $0) }) { return h }
        // As one of them left it; those keys stay as they are, for an older carTerm.
        let wanted = defaults.data(forKey: "serviceMachines").flatMap { try? JSONDecoder().decode([String: [String: Bool]].self, from: $0) } ?? [:]
        return Hubs(host: defaults.string(forKey: "serviceOn"), isOurs: defaults.object(forKey: "serviceIsOurs") as? Bool ?? true,
                    before: defaults.stringArray(forKey: "serviceBefore") ?? [], wanted: wanted.keys.sorted())
    }

    /// Those that this Mac has joined: their machines and this Mac's are one list (§23.12), and
    /// they can keep the tabs of others.
    var names: [String] { all.names }
    /// Those that this Mac has left, and that still have what was opened then: until that is over.
    var before: [String] { all.before }
    /// This Mac has put it there, and no other Mac uses it: then it can be taken away from here.
    /// As the service said last; before 0.17 only a Mac could put it anywhere.
    func isOurs(_ name: String) -> Bool { all.isOurs(name) }
    /// Other Macs that use it.
    private(set) var others: [String: Int] = [:]
    func heard(_ k: ServerService.Kept, from name: String) {
        all.heard(name, isOurs: k.isOnly(Self.me))
        others[name] = k.others(than: Self.me)
    }
    /// This Mac, as a service on another machine knows it.
    static var me: ServerService.Mac { .init(id: WebAccess.shared.macID, name: DemoMode.localName) }

    /// The machine goes by another name here.
    func renamed(_ old: String, _ new: String) {
        guard old != new else { return }
        HubLogins.shared.renamed(old, new)
        HubWatch.shared.renamed(old, new)
        ServerPrograms.shared.renamed(old, new)
        WebAccess.shared.renamed(old, new)
        Linked.shared.renamed(old, new)
        LinkedMachines.shared.renamed(old, new)
        if let n = others.removeValue(forKey: old) { others[new] = n }
        all.rename(old, new)
    }

    /// One more. What is open already stays where it is.
    func add(_ name: String) {
        guard !all.has(name) else { return }
        // One that is reached by its page was installed there.
        all.add(name, isOurs: AppContext.shared.target(for: name)?.page == nil)
    }
    /// This Mac does without it from now on: what it has stays there until it is closed.
    func remove(_ name: String) {
        guard all.has(name) else { return }
        let old = AppContext.shared.target(for: name)
        HubLogins.shared.forget(name)
        HubWatch.shared.forget(name)
        others[name] = nil
        all.remove(name, leaves: true)
        if let old, AppContext.shared.registry.isReady(old) { Task { await ServerPrograms.shared.leave(old) } }
    }
    /// The machine is out of the list: as when this Mac does without it, and nobody keeps its
    /// tabs.
    func gone(_ name: String) {
        remove(name)
        all.keep(name, by: nil)
        HubWatch.shared.forget(name)
    }
    /// Nothing of it is left on that one.
    func cleared(_ name: String) { all.cleared(name); LinkedMachines.shared.forget(name) }
    /// Its own program held its terminals, and is not to any more: what this Mac has put there
    /// goes once nothing of this Mac's runs there.
    func left(_ name: String) { all.left(name) }
    #if DEBUG
    /// As when there was one at most: `name` alone, or none.
    func set(_ name: String?) {
        for n in names where n != name { remove(n) }
        if let name { add(name) }
    }
    #endif

    /// All that keep their own tabs, in the order of the list: those that this Mac has joined,
    /// and those that are reached by their page (§23.13), which have nothing but their service.
    var machines: [String] { AppContext.shared.hostAliases().filter { n in all.has(n) || AppContext.shared.target(for: n)?.page != nil } }
    /// This Mac uses no service but its own: nothing looks or works otherwise than with one (§23.1).
    var isAlone: Bool { all.names.isEmpty && machines.isEmpty }
    func isJoined(_ t: SSHTarget?) -> Bool { t.map { all.has($0.value) } ?? false }
    /// Its service has what is opened on it.
    func has(_ t: SSHTarget?) -> Bool { t.map { $0.page != nil || all.has($0.value) } ?? false }
    /// By its key in the list: it keeps tabs, this Mac among them.
    func keeps(_ key: String) -> Bool { key == Machines.mac || has(Machines.target(key)) }
    /// "后台" is written on it: of this Mac only where this carTerm was built with a service.
    func isService(_ key: String) -> Bool { key == Machines.mac ? KeptPrograms.shared.canStay : has(Machines.target(key)) }
    func target(_ name: String) -> SSHTarget? { AppContext.shared.target(for: name) }

    /// Who keeps what is opened on `t`, if it is another machine than that itself: the one that
    /// the user has chosen for it, once it gets there with a key of its own.
    func keeper(for t: SSHTarget) -> SSHTarget? {
        guard t.page == nil, !t.isContainer, let k = all.keeper(of: t.value), HubLogins.shared.isReady(t.value, on: k) else { return nil }
        return target(k)
    }
    /// As the user wants it, whether it gets there yet or not.
    func chosen(for machine: String) -> String? { all.keeper(of: machine) }
    func keep(_ machine: String, by name: String?) { all.keep(machine, by: name) }
    /// It can log in there now: its tabs are that one's, unless they are another's.
    func keepIfFree(_ machine: String, by name: String) { if all.keepers[machine] == nil { all.keep(machine, by: name) } }

    /// Connected to `t`, or so now without asking anybody.
    static func reach(_ t: SSHTarget) async -> Bool {
        let c = AppContext.shared.registry.connection(for: t)
        if await c.checkOnce() { return true }
        guard t.isSSH else { return false }
        let alternates = HostAddress.parseList(AppContext.shared.settings.hostSettings(for: t.value).alternates.joined(separator: " ")).addresses
        if !alternates.isEmpty { _ = await RouteChoice(target: t).choose(alternates) { await AppContext.shared.registry.effectiveConfig(for: t) } }
        _ = await ProcessSSHRunner().run(SSHCommandLine.quietLogin(t, controlPath: AppContext.shared.controlPath))
        return await c.checkOnce()
    }
    private var observers: [NSObjectProtocol] = []
    /// At launch: what its page and its logins go by may change.
    func start() {
        for n in [SettingsStore.savedHostsDidChange, SettingsStore.hostSettingsDidChange, Palette.didChange, AppContext.profilesDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { ServerPrograms.shared.tellHub() } })
        }
        // The machines are one list with those of the other services (§23.14 第 3 步).
        for n in [SettingsStore.savedHostsDidChange, SettingsStore.hostSettingsDidChange, Self.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { LinkedMachines.shared.lookSoon() } })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { ServerPrograms.shared.lookAgain() } })
        HubWatch.shared.start()
        Linked.shared.start()
    }

    /// Since when it runs; nil: it does not, or nobody knows. `name` nil: this Mac's.
    func since(_ name: String?) -> Date? {
        guard let name else {
            return (try? FileManager.default.attributesOfItem(atPath: KeptPrograms.servicePath))?[.creationDate] as? Date
        }
        return target(name).flatMap { ServerPrograms.shared.found[$0]?.since }
    }
}

/// "后台", on a machine whose service keeps tabs. `onClick` nil: only to be read.
@MainActor
final class HubChip: NSControl {
    var onClick: (() -> Void)? { didSet { toolTip = onClick == nil ? nil : L("看它保管着什么，添加别的后台") } }
    private let text: String
    private var isHovered = false { didSet { needsDisplay = true } }

    init(_ text: String = L("后台")) {
        self.text = text
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private var string: NSAttributedString { .init(string: text, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: Palette.current.accent]) }
    override var intrinsicContentSize: NSSize { let s = string.size(); return NSSize(width: ceil(s.width) + 10, height: 15) }

    override func draw(_ dirtyRect: NSRect) {
        let c = Palette.current.accent, r = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        c.withAlphaComponent(isHovered ? 0.3 : 0.14).setFill()
        r.fill()
        if onClick != nil { c.withAlphaComponent(0.7).setStroke(); r.stroke() }
        let s = string.size()
        string.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2))
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        if onClick != nil { addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)) }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { if let onClick { onClick() } else { super.mouseDown(with: event) } }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
}

/// What a click on the chip, or on the mark of one of them in the list, shows: how it is, what
/// it keeps, and how to use one more or one less (§23.14).
@MainActor
final class HubPopover: NSViewController {
    private static var shown: NSPopover?

    /// `key`: this Mac, a machine whose service keeps tabs, or a service of the network without
    /// a machine here (`Linked.key(other:)`).
    static func show(_ key: String, from v: NSView) {
        shown?.close()
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = HubPopover(key)
        shown = p
        p.show(relativeTo: v.bounds, of: v, preferredEdge: .minX)
        if let t = Machines.target(key) {
            Task {
                guard await Hub.reach(t) else { return }
                await ServerPrograms.shared.refresh(t)
                // How its page stands now, which it says only when asked.
                if WebAccess.shared.isOn, Hub.shared.isJoined(t) { await ServerPrograms.shared.page(on: t) }
            }
        }
        HubWatch.shared.measure()
    }

    private let key: String
    private var target: SSHTarget? { Machines.target(key) }
    /// One of the network that this Mac does not use: without a machine here, or on one.
    private var other: LinkedNet.Member? { Linked.shared.other(key: key) ?? (Hub.shared.has(target) ? nil : Linked.shared.unused(on: key)) }
    init(_ key: String) {
        self.key = key
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private let status = NSTextField(labelWithString: ""), keeps = NSTextField(labelWithString: "")
    /// Why it is not in one network with this Mac's service (§23.14), while that is so.
    private let linked = NSTextField(wrappingLabelWithString: "")
    /// Why devices do not see what it keeps, while web access is on and its page cannot be given
    /// out there, and what helps: a line to copy, or a page of Tailscale's (§23.14).
    private let page = NSTextField(wrappingLabelWithString: ""), pageHelp = NSButton(title: "", target: nil, action: nil)
    private var noPage: ServerPrograms.NoPage? { WebAccess.shared.isOn ? WebAccess.shared.ways[key].flatMap { $0.address.isTrouble ? ServerPrograms.trouble($0) : nil } : nil }
    /// While the one there is older than this carTerm, or does not know this Mac any more.
    private let old = NSTextField(labelWithString: ""), newer = NSButton(title: L("再试…"), target: nil, action: nil)
    private lazy var older = NSStackView(views: [old, newer])
    private var observers: [NSObjectProtocol] = []
    /// Each line may be as wide as it is, while it is shown: one that is hidden would still
    /// make the popover as wide as itself.
    private var fits: [(view: NSView, limit: NSLayoutConstraint)] = []

    override func loadView() {
        let hub = Hub.shared, isJoined = hub.isJoined(target)
        let stranger = Linked.shared.other(key: key)
        let mark = HostMarkView(), name = NSTextField(labelWithString: stranger?.name ?? Machines.name(key))
        mark.mark = stranger.map(HostMark.init(other:)) ?? AppContext.shared.hostMark(key)
        mark.isAway = other.map { Linked.shared.isThere($0) == false } ?? false
        for a in [mark.widthAnchor, mark.heightAnchor] { a.constraint(equalToConstant: 12).isActive = true }
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let title = NSStackView(views: [mark, name, HubChip()])
        title.spacing = 7
        for l in [status, keeps] { l.font = Fonts.ui }
        keeps.textColor = .secondaryLabelColor
        var buttons: [NSButton] = []
        let take = { NSButton(title: L("移除后台…"), target: self, action: #selector(self.stop(_:))) }
        if stranger != nil {
            // No way from this Mac to it: it can only leave the list.
            buttons = [take()]
        } else if key == Machines.mac {
            buttons = [NSButton(title: L("添加后台…"), target: self, action: #selector(choose(_:)))]
        } else if other != nil {
            // One of the network that this Mac does not use: it can use it, and it can leave from here too.
            buttons = [NSButton(title: L("接入…"), target: self, action: #selector(join(_:))), take()]
        } else if isJoined || Linked.shared.isMember(key) {
            // Both with the sheet about where its tabs go (§23.14 图 3).
            let hand = NSButton(title: L("迁移标签页…"), target: self, action: #selector(hand(_:)))
            // Removed on another machine, and still used by this Mac.
            buttons = Linked.shared.isOut(key) ? [NSButton(title: L("重新加入"), target: self, action: #selector(letIn(_:))), take()] : [hand, take()]
        } else if target?.page != nil, Linked.shared.isOut(key) {
            buttons = [NSButton(title: L("重新加入"), target: self, action: #selector(letIn(_:)))]
        } else if target?.page == nil {
            buttons = [NSButton(title: L("接入…"), target: self, action: #selector(join(_:)))]
        }
        linked.font = Fonts.ui
        linked.textColor = Palette.current.warn
        linked.lineBreakMode = .byWordWrapping
        linked.maximumNumberOfLines = 3
        linked.preferredMaxLayoutWidth = 300
        page.font = Fonts.ui
        page.textColor = Palette.current.warn
        page.lineBreakMode = .byWordWrapping
        page.maximumNumberOfLines = 4
        page.preferredMaxLayoutWidth = 300
        page.isSelectable = true
        pageHelp.target = self
        pageHelp.action = #selector(helpPage(_:))
        pageHelp.isBordered = false
        pageHelp.contentTintColor = .linkColor
        let logins = NSButton(title: L("能登录的机器…"), target: self, action: #selector(logins(_:)))
        logins.isBordered = false
        logins.contentTintColor = .linkColor
        logins.isHidden = !isJoined
        old.font = Fonts.ui
        newer.target = self
        newer.action = #selector(update(_:))
        newer.isBordered = false
        newer.contentTintColor = .linkColor
        let s = NSStackView(views: [title, status, keeps, linked, page, pageHelp, older, logins, NSStackView(views: buttons)])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 7
        s.setCustomSpacing(12, after: isJoined ? logins : keeps)
        s.translatesAutoresizingMaskIntoConstraints = false
        // As the outermost view the stack is as wide as its buttons, and longer lines stick out.
        view = NSView()
        view.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: view.topAnchor, constant: 14), view.bottomAnchor.constraint(equalTo: s.bottomAnchor, constant: 14),
            s.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), view.trailingAnchor.constraint(equalTo: s.trailingAnchor, constant: 16),
        ])
        fits = s.arrangedSubviews.map { ($0, $0.trailingAnchor.constraint(lessThanOrEqualTo: s.trailingAnchor)) }
        update()
        for n in [ServerPrograms.didChange, HubWatch.didChange, Hub.didChange, Linked.didChange, WebAccess.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.update() } })
        }
    }

    /// "在线 · 3 ms · 开了 12 天", and "保管 3 个标签页：1 个自己的，2 个连着 gpu-01".
    static func said(_ key: String) -> (status: String, isThere: Bool, keeps: String) {
        let hub = Hub.shared, t = Machines.target(key), away = HubWatch.shared.away(key)
        // One that this Mac does not use: as much as its own service knows of it.
        if let m = Linked.shared.other(key: key) ?? (hub.has(t) ? nil : Linked.shared.unused(on: key)) {
            let there = Linked.shared.isThere(m), n = Linked.shared.kept(by: m)
            let how = there == true ? L("在线") : there == false ? Linked.shared.awaySince(m).map { L("不在线（\(Self.time($0)) 起）") } ?? L("不在线") : L("现在没有连着它")
            // Of one that was never heard nothing is known of its tabs.
            return (how, there == true, n == nil ? "" : n == 0 ? L("没有保管标签页") : L("保管 \(n!) 个标签页"))
        }
        let there = t.map { AppContext.shared.registry.connection(for: $0).state == .ready } ?? true
        let how = t == nil ? L("运行中") : away.map { L("不在线（\(Self.time($0)) 起）") } ?? (there ? L("在线") : L("现在没有连着它"))
        let others = hub.others[key] ?? 0
        let status = [how, there ? HubWatch.shared.delay[key].map { HubWatch.text($0) } : nil, others > 0 ? L("另有 \(others) 台 Mac 在用") : nil,
                      away == nil ? hub.since(t == nil ? nil : key).map { L("开了 \(Machines.age($0))") } : nil].compactMap(\.self).joined(separator: " · ")
        let all = Machines.kept(by: key), n = all.reduce(0) { $0 + $1.count }
        let parts = all.map { $0.key == key ? L("\($0.count) 个自己的") : L("\($0.count) 个连着 \(Machines.name($0.key))") }
        let keeps = n == 0 ? L("没有保管标签页") : all.count == 1 && all[0].key == key ? L("保管 \(n) 个标签页") : L("保管 \(n) 个标签页：\(parts.joined(separator: L("，")))")
        return (status, there && away == nil, keeps)
    }
    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M-d HH:mm"
        return f.string(from: d)
    }

    private func update() {
        let p = Palette.current, said = Self.said(key)
        let t = NSMutableAttributedString(string: "●  ", attributes: [.foregroundColor: said.isThere ? p.good : p.warn, .font: NSFont.systemFont(ofSize: 9), .baselineOffset: 1])
        t.append(.init(string: busy.isEmpty ? said.status : busy, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: Fonts.ui]))
        status.attributedStringValue = t
        keeps.stringValue = said.keeps
        keeps.isHidden = said.keeps.isEmpty
        linked.stringValue = Linked.shared.trouble[key] ?? ""
        linked.isHidden = linked.stringValue.isEmpty
        let no = noPage
        page.stringValue = no.map { L("手机和网页上看不到它保管的标签页：\($0.why)") + ($0.line.map { "\n" + $0 } ?? "") } ?? ""
        page.isHidden = no == nil
        pageHelp.title = no?.line != nil ? L("拷贝这一行") : no?.go ?? ""
        pageHelp.isHidden = no?.line == nil && no?.url == nil
        defer { for f in fits { f.limit.isActive = !f.view.isHidden } }
        let servers = ServerPrograms.shared
        older.isHidden = !isUnpaired && (!(target.map { Hub.shared.isJoined($0) && servers.isToDownload(for: $0) } ?? false) || !servers.isComing && servers.missed == nil)
        old.stringValue = isUnpaired ? L("它不再认识这台 Mac") : servers.isComing ? L("正在下载新版，现在的照常用") : L("还是旧版，新版没有下载下来")
        old.textColor = servers.isComing ? .secondaryLabelColor : p.warn
        old.toolTip = servers.missed
        newer.title = isUnpaired ? L("重新配对…") : L("再试…")
        newer.isHidden = servers.isComing
    }
    private var isUnpaired: Bool { target.map { $0.page != nil && AppContext.shared.registry.connection(for: $0).isUnpaired } ?? false }

    /// What is being done just now.
    private var busy = "" { didSet { update() } }
    /// Sheets come on the window that the popover belongs to.
    private var host_: NSWindow? { view.window?.parent ?? NSApp.mainWindow }

    @objc private func choose(_ b: NSButton) {
        guard let w = host_ else { return }
        HubMove.menu(in: w) { [weak self] in
            self?.busy = $0
            if $0.isEmpty { Self.shown?.close() }
        }.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.maxY + 4), in: b)
    }
    @objc private func update(_ b: NSButton) {
        guard let w = host_, let t = target else { return }
        let again = isUnpaired
        Self.shown?.close()
        if again { return PageJoin.again(t, in: w) }
        Task { if await Hub.reach(t) { await ServerPrograms.shared.update(t, in: w) } }
    }
    @objc private func stop(_ b: NSButton) {
        guard let w = host_ else { return }
        let m = other
        Self.shown?.close()
        if let m { HubMove.remove(m, called: Linked.shared.other(key: key)?.name ?? Machines.name(key), in: w) } else { HubMove.take(key, in: w) }
    }
    @objc private func hand(_ b: NSButton) { if let w = host_ { Self.shown?.close(); HubMove.hand(key, in: w) } }
    @objc private func helpPage(_ b: NSButton) {
        guard let no = noPage else { return }
        if let l = no.line {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(l, forType: .string)
        } else if let u = no.url { NSWorkspace.shared.open(u) }
    }
    @objc private func letIn(_ b: NSButton) {
        Self.shown?.close()
        Task { await Linked.shared.letIn(key) }
    }
    @objc private func join(_ b: NSButton) {
        guard let w = host_, let t = target else { return }
        Self.shown?.close()
        Task { await HubMove.begin(t, in: w) }
    }
    @objc private func logins(_ b: NSButton) {
        guard let w = host_, let t = target else { return }
        Self.shown?.close()
        Task { await HubSheet.show(t, isMove: false, in: w) }
    }
}
