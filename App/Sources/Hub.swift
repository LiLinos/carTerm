import AppKit
import SessionCore
import SSHControl

/// The one machine that has the service and with it the sessions (technical-design.md §23.11):
/// this Mac, or a server that the user chose.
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

    /// Its name in the list; nil: this Mac. Of this Mac and in no settings file: a file could
    /// otherwise put a program on a server.
    private(set) var host: String? = defaults.string(forKey: "serviceOn") {
        didSet {
            Self.defaults.set(host, forKey: "serviceOn")
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }
    /// This Mac has put it there, and no other Mac uses it: then it can be taken away from here.
    /// As the service said last; before 0.17 only a Mac could put it anywhere.
    private(set) var isOurs = defaults.object(forKey: "serviceIsOurs") as? Bool ?? true { didSet { Self.defaults.set(isOurs, forKey: "serviceIsOurs") } }
    /// Other Macs that use it.
    private(set) var others = 0
    func heard(_ k: ServerService.Kept) { (isOurs, others) = (k.isOnly(Self.me), k.others(than: Self.me)) }
    /// This Mac, as a service on another machine knows it.
    static var me: ServerService.Mac { .init(id: WebAccess.shared.macID, name: DemoMode.localName) }

    /// Those that had it before, and still have what was opened then: until that is over.
    private(set) var before: [String] = defaults.stringArray(forKey: "serviceBefore") ?? [] { didSet { Self.defaults.set(before, forKey: "serviceBefore") } }
    /// The machine goes by another name here.
    func renamed(_ old: String, _ new: String) {
        guard old != new else { return }
        HubLogins.shared.renamed(old, new)
        ServerPrograms.shared.renamed(old, new)
        before = before.map { $0 == old ? new : $0 }
        if host == old { WebAccess.shared.hubRenamed(new); host = new }
    }
    /// From now on: what is there already stays where it is.
    func set(_ name: String?) {
        guard host != name else { return }
        before = (before + [host].compactMap(\.self)).filter { $0 != name }
        let old = target
        HubLogins.shared.forget()
        // One that is reached by its page was installed there.
        (host, isOurs, others) = (name, name.flatMap(AppContext.shared.target)?.page == nil, 0)
        WebAccess.shared.hubChanged()
        if let old, AppContext.shared.registry.isReady(old) { Task { await ServerPrograms.shared.leave(old) } }
    }
    /// Nothing of it is left on that one.
    func cleared(_ name: String) { before.removeAll { $0 == name }; HubLogins.shared.cleared(name) }

    /// In the list: this Mac has one only if this carTerm was built with it.
    var key: String? { host ?? (KeptPrograms.shared.canStay ? Machines.mac : nil) }
    var target: SSHTarget? { host.flatMap { AppContext.shared.target(for: $0) } }
    func isOn(_ t: SSHTarget?) -> Bool { host != nil && t?.value == host }
    /// Who keeps what is opened on `t`, if it is another machine than that itself: the one with
    /// the service, once it gets there with a key of its own.
    func keeper(for t: SSHTarget) -> SSHTarget? { host != nil && t.page == nil && !isOn(t) && HubLogins.shared.isReady(t.value) ? target : nil }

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
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { ServerPrograms.shared.lookAgain() } })
        look()
    }
    /// How things stand on it is known, also with no tab there.
    func look() {
        guard let t = target else { return }
        Task { if await Self.reach(t) { ServerPrograms.shared.connected(t) } }
    }

    /// Since when it runs; nil: it does not, or nobody knows.
    var since: Date? {
        guard let host else {
            return (try? FileManager.default.attributesOfItem(atPath: KeptPrograms.servicePath))?[.creationDate] as? Date
        }
        return AppContext.shared.target(for: host).flatMap { ServerPrograms.shared.found[$0]?.since }
    }
}

/// "后台", on the machine that has it. `onClick` nil: only to be read.
@MainActor
final class HubChip: NSControl {
    var onClick: (() -> Void)? { didSet { toolTip = onClick == nil ? nil : L("看它保管着什么，换到别的机器") } }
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

/// What a click on the chip shows: what it has, and how to have it elsewhere.
@MainActor
final class HubPopover: NSViewController {
    private static var shown: NSPopover?

    static func show(from v: NSView) {
        shown?.close()
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = HubPopover()
        shown = p
        p.show(relativeTo: v.bounds, of: v, preferredEdge: .minX)
        if let t = Hub.shared.target { Task { if await Hub.reach(t) { await ServerPrograms.shared.refresh(t) } } }
    }

    private let status = NSTextField(labelWithString: "")
    /// While the one there is older than this carTerm, or does not know this Mac any more.
    private let old = NSTextField(labelWithString: ""), newer = NSButton(title: L("再试…"), target: nil, action: nil)
    private lazy var older = NSStackView(views: [old, newer])
    private var observer: NSObjectProtocol?

    override func loadView() {
        let hub = Hub.shared
        let title = NSTextField(labelWithString: hub.host.map { L("后台在 \($0)") } ?? L("后台在这台 Mac"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let what = NSTextField(labelWithString: L("会话都由它保管，它关机就全部断开。"))
        what.font = Fonts.ui
        status.font = Fonts.ui
        let move = NSButton(title: L("换到别的机器…"), target: self, action: #selector(choose(_:)))
        let stop = NSButton(title: hub.isOurs ? L("停止…") : L("这台 Mac 不再用它…"), target: self, action: #selector(stop(_:)))
        // This Mac's ends with carTerm: ⌘Q asks.
        stop.isHidden = hub.host == nil
        let logins = NSButton(title: L("能登录的机器…"), target: self, action: #selector(logins(_:)))
        logins.isBordered = false
        logins.contentTintColor = .linkColor
        logins.isHidden = hub.host == nil
        old.font = Fonts.ui
        newer.target = self
        newer.action = #selector(update(_:))
        newer.isBordered = false
        newer.contentTintColor = .linkColor
        let s = NSStackView(views: [title, what, status, older, logins, NSStackView(views: [move, stop])])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 7
        s.setCustomSpacing(12, after: hub.host == nil ? status : logins)
        s.translatesAutoresizingMaskIntoConstraints = false
        // As the outermost view the stack is as wide as its buttons, and longer lines stick out.
        view = NSView()
        view.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: view.topAnchor, constant: 14), view.bottomAnchor.constraint(equalTo: s.bottomAnchor, constant: 14),
            s.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), view.trailingAnchor.constraint(equalTo: s.trailingAnchor, constant: 16),
        ] + s.arrangedSubviews.map { $0.trailingAnchor.constraint(lessThanOrEqualTo: s.trailingAnchor) })
        update()
        observer = NotificationCenter.default.addObserver(forName: ServerPrograms.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }

    private func update() {
        let hub = Hub.shared, p = Palette.current
        let there = hub.target.map { AppContext.shared.registry.connection(for: $0).state == .ready } ?? true
        let n = HubMove.kept
        let said = [busy.isEmpty ? there ? L("运行中") : L("现在没有连着它") : busy, busy.isEmpty ? L("\(n) 个会话") : nil, busy.isEmpty && hub.others > 0 ? L("另有 \(hub.others) 台 Mac 在用") : nil, busy.isEmpty ? hub.since.map { L("开了 \(Machines.age($0))") } : nil].compactMap(\.self).joined(separator: " · ")
        let t = NSMutableAttributedString(string: "●  ", attributes: [.foregroundColor: there ? p.good : p.warn, .font: NSFont.systemFont(ofSize: 9), .baselineOffset: 1])
        t.append(.init(string: said, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: Fonts.ui]))
        status.attributedStringValue = t
        let servers = ServerPrograms.shared
        older.isHidden = !isUnpaired && (!(hub.target.map(servers.isToDownload) ?? false) || !servers.isComing && servers.missed == nil)
        old.stringValue = isUnpaired ? L("它不再认识这台 Mac") : servers.isComing ? L("正在下载新版，现在的照常用") : L("还是旧版，新版没有下载下来")
        old.textColor = servers.isComing ? .secondaryLabelColor : p.warn
        old.toolTip = servers.missed
        newer.title = isUnpaired ? L("重新配对…") : L("再试…")
        newer.isHidden = servers.isComing
    }
    private var isUnpaired: Bool { Hub.shared.target.map { $0.page != nil && AppContext.shared.registry.connection(for: $0).isUnpaired } ?? false }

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
        guard let w = host_, let t = Hub.shared.target else { return }
        let again = isUnpaired
        Self.shown?.close()
        if again { return PageJoin.again(t, in: w) }
        Task { if await Hub.reach(t) { await ServerPrograms.shared.update(t, in: w) } }
    }
    @objc private func stop(_ b: NSButton) { if let w = host_ { Self.shown?.close(); HubMove.stop(in: w) } }
    @objc private func logins(_ b: NSButton) {
        guard let w = host_, let t = Hub.shared.target else { return }
        Self.shown?.close()
        Task { await HubSheet.show(t, isMove: false, in: w) }
    }
}
