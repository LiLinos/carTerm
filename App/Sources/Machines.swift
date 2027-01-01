import AppKit
import Darwin
import SessionCore
import SSHControl
import TerminalEngine

/// This Mac, the servers and the containers, all alike (technical-design.md §23.11), by the
/// keys their settings go by.
@MainActor
enum Machines {
    static let mac = SettingsStore.localBookmarksKey

    static func key(_ t: SSHTarget?) -> String { t?.value ?? mac }
    static func target(_ key: String) -> SSHTarget? { key == mac ? nil : AppContext.shared.target(for: key) }
    static func isContainer(_ key: String) -> Bool { key.hasPrefix(ContainerRef.namePrefix) }
    /// In the order of the list.
    static var keys: [String] { [mac] + AppContext.shared.hostAliases() }
    /// What it is called where people read it.
    static func name(_ key: String) -> String {
        key == mac ? L("这台 Mac") : isContainer(key) ? String(key.dropFirst(ContainerRef.namePrefix.count)) : key
    }

    // MARK: Sessions

    private static var app: AppDelegate? { NSApp.delegate as? AppDelegate }
    static func sessions(on key: String) -> [SessionViewController] { (app?.everySession ?? []).filter { Machines.key($0.target) == key } }
    private static func left(on key: String) -> [(keeper: SSHTarget, its: ServerService.Terminal)] { target(key).map(ServerPrograms.shared.left(on:)) ?? [] }
    /// Tabs on it, wherever they are shown, and what goes on there without one.
    static func count(on key: String) -> Int { sessions(on: key).count { $0.isRunning } + left(on: key).count }
    /// What the service of the machine `hub` keeps (§23.14), by the machines it is on: tabs
    /// wherever they are shown, and what goes on without one.
    static func kept(by hub: String) -> [(key: String, count: Int)] {
        keys.compactMap { k in
            // One whose keeper is away is still that one's.
            let n = sessions(on: k).count { ($0.isRunning || $0.away != nil) && $0.keptBy == hub } + left(on: k).count { $0.keeper.value == hub }
            return n > 0 ? (k, n) : nil
        }
    }
    /// All that keep tabs: this Mac, and the machines whose services it uses.
    static var services: [String] { [mac] + Hub.shared.machines }
    /// Those and all others of the network, by their keys in the list (§23.14).
    static var everyService: [String] {
        let unused = keys.compactMap { k in Linked.shared.unused(on: k).map { (k, $0) } }
        return keys.filter { k in Hub.shared.keeps(k) || unused.contains { $0.0 == k } } + Linked.shared.others.filter { m in !unused.contains { $0.1 == m } }.map(Linked.key(other:))
    }
    /// Which carTerm a service is of; nil: nobody has said.
    static func version(_ key: String) -> String? {
        if key == mac { return ServerPrograms.version }
        let found = target(key).flatMap { ServerPrograms.shared.found[$0]?.version }.flatMap { $0.isEmpty ? nil : $0 }
        let id = (Linked.shared.other(key: key) ?? Linked.shared.unused(on: key))?.id ?? Linked.shared.id(of: key)
        return found ?? id.flatMap { Linked.shared.net?.known($0)?.version }
    }

    /// A session that no window in front shows.
    struct Running {
        var title: String
        var since: Date?
        var show: @MainActor (MainWindowController) -> Void
    }
    /// Closed with their window, opened on another device, or still there when this Mac was gone.
    static func outOfSight(on key: String) -> [Running] {
        let closed = BackgroundWindows.shared.all.flatMap { w in
            w.sessionControllers.filter { Machines.key($0.target) == key && $0.isRunning }.map { s in
                Running(title: s.plainTitle, since: s.runningSince) { _ in w.select(s); BackgroundWindows.shared.bringBack(w) }
            }
        }
        let devices = DeviceTabs.shared.sessions.filter { Machines.key($0.target) == key }.map { s in
            Running(title: s.plainTitle, since: s.runningSince) { DeviceTabs.shared.hand(s, to: $0) }
        }
        return closed + devices + left(on: key).map { keeper, x in
            Running(title: x.title.isEmpty ? x.program : x.title, since: Date(timeIntervalSince1970: x.started)) { w in
                if let t = target(key), let id = UUID(uuidString: x.id) { w.open(t, onServer: id, keeper: keeper) }
            }
        }
    }

    static func age(_ d: Date) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 1
        f.allowedUnits = [.day, .hour, .minute]
        var c = Calendar.current
        c.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "zh-Hans")
        f.calendar = c
        return f.string(from: max(60, -d.timeIntervalSinceNow)) ?? ""
    }

    // MARK: Menus

    /// Its mark and its name. Drawn as text: popped-up menus on this macOS draw no item images
    /// (checked with symbols and drawn swatches alike).
    static func title(_ key: String) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0), m = AppContext.shared.sign(key)
        let t = NSMutableAttributedString(string: m.glyph + "  ", attributes: [.font: font, .foregroundColor: m.color])
        t.append(.init(string: name(key), attributes: [.font: font]))
        return t
    }

    /// All of them, `current` ticked; and a new one.
    static func fill(_ menu: NSMenu, current: String?, in w: MainWindowController?, _ open: @escaping (SSHTarget?) -> Void) {
        var before: String?
        for k in keys {
            if let before, isContainer(k), !isContainer(before) { menu.addItem(.separator()) }
            let i = BlockMenuItem(title: name(k)) { open(target(k)) }
            i.attributedTitle = title(k)
            i.state = k == current ? .on : .off
            menu.addItem(i)
            before = k
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("添加机器…"), action: #selector(MainWindowController.newConnection(_:)), keyEquivalent: "").target = w   // this window's, also when it is not the active one
    }

    /// A click on the mark of a tab (`tab`), or on a machine in the list: there also what is done
    /// to the machine itself, as the page has it (§23.15).
    static func menu(_ key: String, in w: MainWindowController, tab: SessionViewController? = nil) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        /// With the keys that do the same for the tab in front.
        func add(_ title: String, as action: Selector? = nil, _ act: @escaping () -> Void) {
            let i = BlockMenuItem(title: title, act)
            if tab != nil, let action, let same = NSApp.mainMenu?.items.lazy.compactMap({ $0.submenu?.items.first { $0.action == action } }).first {
                (i.keyEquivalent, i.keyEquivalentModifierMask) = (same.keyEquivalent, same.keyEquivalentModifierMask)
            }
            m.addItem(i)
        }
        if let tab {
            let head = NSMenuItem()
            head.view = MachineHead(key, keptBy: tab.keptBy)
            m.addItem(head)
            m.addItem(.separator())
        }
        add(L("新标签页"), as: #selector(AppDelegate.newTab(_:))) { [weak w] in w?.openTab(on: key, beside: tab) }
        add(L("文件"), as: #selector(MainWindowController.toggleFilesPanel(_:))) { [weak w] in w?.showFiles(of: key, tab) }
        if tab == nil { fill(m, about: key, in: w) } else { add(L("设置…")) { [weak w] in w?.editMachine(key) } }
        let running = outOfSight(on: key)
        if !running.isEmpty {
            m.addItem(.separator())
            m.addItem(.sectionHeader(title: L("还在运行")))
            running.forEach { m.addItem(item($0, in: w)) }
        }
        // Another service, or this Mac, keeps the tab from then on (§23.14 换手).
        if let tab {
            let takers = Linked.shared.takers(for: tab), now = tab.keptBy
            if !takers.isEmpty {
                m.addItem(.separator())
                m.addItem(.sectionHeader(title: L("迁移到")))
                // All of them in their order, the one that has it ticked.
                for k in services where k == now || takers.contains(k) {
                    let i = BlockMenuItem(title: name(k)) { [weak w, weak tab] in if let tab, k != now { Linked.shared.hand(tab, to: k, in: w?.window) } }
                    i.attributedTitle = title(k)
                    i.state = k == now ? .on : .off
                    if k != now { i.toolTip = tab.hangs == .ssh ? L("在它上面重新登录。正在运行的程序不会跟过去。") : L("程序接着跑，改由它保管这个标签页。") }
                    m.addItem(i)
                }
            }
        }
        if tab != nil {
            m.addItem(.separator())
            let i = m.addItem(withTitle: L("换一台机器"), action: nil, keyEquivalent: ""), others = NSMenu()
            fill(others, current: key, in: w) { [weak w] t in w?.openTab(on: Machines.key(t), beside: tab) }
            i.submenu = others
        }
        return m
    }

    /// What is done to the machine, and last its settings and how it goes.
    private static func fill(_ m: NSMenu, about key: String, in w: MainWindowController) {
        func add(_ title: String, _ act: @escaping (NSWindow) -> Void) {
            m.addItem(BlockMenuItem(title: title) { [weak w] in if let w = w?.window { act(w) } })
        }
        let can = HubCan.all(key), t = target(key), isService = Hub.shared.keeps(key) || Linked.shared.unused(on: key) != nil
        m.addItem(.separator())
        for c in can where c != .remove && (isService || c != .join) { add(c.title) { c.act(key, in: $0) } }
        if !isService, t?.isSSH == true, !Linked.shared.isSingle {
            let keeper = NSMenuItem(title: L("标签页由谁保管"), action: nil, keyEquivalent: "")
            keeper.submenu = HubMove.keepers(of: key, in: w.window)
            m.addItem(keeper)
        }
        let color = NSMenuItem(title: L("标记颜色"), action: nil, keyEquivalent: "")
        color.submenu = colors(of: key)
        m.addItem(color)
        if !isService, let t, t.isSSH {
            add(L("以后免密登录…")) { logInByKey(t, in: $0) }
            add(L("服务器集成…")) { integrate(t, in: $0) }
        }
        m.addItem(.separator())
        add(L("设置…")) { [weak w] _ in w?.editMachine(key) }
        guard key != mac else { return }
        m.addItem(BlockMenuItem(title: L("拷贝名字")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(name(key), forType: .string)
        })
        if isService { if can.contains(.remove) { add(HubCan.remove.title) { HubCan.remove.act(key, in: $0) } } }
        else if isSaved(key) { add(L("删除机器…")) { delete(key, in: $0) } }
    }

    private static func colors(of key: String) -> NSMenu {
        let m = NSMenu(), store = AppContext.shared.settings, now = store.hostSettings(for: key).color
        for c in [nil] + HostColor.allCases.map(Optional.some) {
            let i = BlockMenuItem(title: c?.title ?? L("自动")) {
                var h = store.hostSettings(for: key)
                h.color = c
                store.setHostSettings(h, for: key)
            }
            if let c {
                let t = NSMutableAttributedString(string: "●  ", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: c.nsColor])
                t.append(.init(string: c.title, attributes: [.font: NSFont.menuFont(ofSize: 0)]))
                i.attributedTitle = t
            }
            i.state = c == now ? .on : .off
            m.addItem(i)
        }
        return m
    }

    /// One made in carTerm.
    static func isSaved(_ name: String) -> Bool { AppContext.shared.settings.savedHosts.contains { $0.name == name } }

    static func delete(_ a: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = L("删除机器“\(a)”？")
        let isPage = target(a)?.page != nil
        alert.informativeText = [isPage ? L("它的设置、端口转发和收藏一起删除。开着的标签页会断开，那边的程序照常运行。") : L("它的设置、端口转发、收藏和存下的密码一起删除，开着的标签页不受影响。"),
                                 Hub.shared.isJoined(target(a)) ? L("这台 Mac 不再用它上面的后台。") : nil].compactMap(\.self).joined(separator: "\n")
        alert.addButton(withTitle: L("删除")).hasDestructiveAction = true
        alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            AppContext.shared.remove(a)
        }
    }

    // MARK: What needs a connection to it

    /// Says so where there is none, and none can be made without asking for anything.
    private static func reached(_ t: SSHTarget, in w: NSWindow, _ go: @escaping () async -> Void) {
        Task {
            if await Hub.reach(t) { await go() } else { HubMove.tell(L("没有连着 \(t.value)"), L("先开一个它的标签页登录，再来一次。"), in: w) }
        }
    }
    static func logInByKey(_ t: SSHTarget, in w: NSWindow) {
        reached(t, in: w) { await KeyLoginFlow.run(for: t, in: w) { (NSApp.delegate as? AppDelegate)?.windowInFront { $0.generateKey() } } }
    }
    static func integrate(_ t: SSHTarget, in w: NSWindow, done: @escaping () -> Void = {}) {
        reached(t, in: w) { ServerIntegrationWindow.present(for: t, in: w, done: done) }
    }

    static func item(_ r: Running, in w: MainWindowController?, on key: String? = nil) -> NSMenuItem {
        let i = BlockMenuItem(title: r.title) { [weak w] in
            if let w { r.show(w) } else { (NSApp.delegate as? AppDelegate)?.windowInFront(r.show) }
        }
        if let s = r.since { i.badge = NSMenuItemBadge(string: age(s)) }
        i.subtitle = key.map(name)
        return i
    }
}

/// The first row of a tab's machine menu: whose it is, and where that is another machine, whose
/// service keeps the tab.
@MainActor
private final class MachineHead: NSView {
    init(_ key: String, keptBy keeper: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 230, height: 26))
        autoresizingMask = .width
        let mark = HostMarkView(), name = NSTextField(labelWithString: Machines.name(key))
        mark.mark = AppContext.shared.sign(key)
        name.font = .menuFont(ofSize: 0)
        name.lineBreakMode = .byTruncatingTail
        var right: [NSView] = []
        if keeper != key, !Hub.shared.isAlone {
            let m = AppContext.shared.hostMark(keeper)
            let by = NSMutableAttributedString(string: m.glyph + " ", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: m.color])
            by.append(.init(string: L("由 \(Machines.name(keeper)) 保管"), attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor]))
            right = [NSTextField(labelWithAttributedString: by)]
        } else if Hub.shared.isService(key) {
            right = [HubChip(Linked.shared.isSingle ? L("后台在这里") : L("后台"))]
        }
        let row = NSStackView(views: [mark, name, NSView()] + right)
        row.spacing = 7
        row.frame = bounds.insetBy(dx: 14, dy: 0)
        row.autoresizingMask = [.width, .height]
        mark.widthAnchor.constraint(equalToConstant: 12).isActive = true
        mark.heightAnchor.constraint(equalToConstant: 12).isActive = true
        addSubview(row)
        setFrameSize(NSSize(width: max(230, row.fittingSize.width + 28), height: 26))
    }
    required init?(coder: NSCoder) { fatalError("not supported") }
}

extension SessionViewController {
    /// What is in front there has run since; of a server only its ssh is known.
    var runningSince: Date? {
        (liveSurface?.foregroundProcess?.pid).flatMap(TerminalSurface.since)
    }
}
