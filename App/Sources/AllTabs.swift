import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Single source of truth for all terminal tabs across this Mac and every service of the network
/// (technical-design.md §25.2): Mac windows (including `BackgroundWindows`), `DeviceTabs`, live
/// `watch` streams from active services, and mesh `known` snapshots for offline/unjoined services.
@MainActor
final class AllTabs {
    static let shared = AllTabs()
    static let didChange = Notification.Name("CarTermAllTabsDidChange")

    private(set) var snapshot = AllTabsMerge.Result(all: [], waiting: [], online: [], offline: [])
    private var observers: [NSObjectProtocol] = []
    private var scheduled = false
    /// Tabs for which we have already posted a remote blocked notification: `id -> waitingSince`.
    private var notifiedBlocked: [String: Date] = [:]

    var all: [AllTabsMerge.Tab] { snapshot.all }
    var waiting: [AllTabsMerge.Tab] { snapshot.waiting }
    var online: [AllTabsMerge.Tab] { snapshot.online }
    var offline: [AllTabsMerge.OfflineGroup] { snapshot.offline }

    /// Online blocked tabs not currently visible on screen (tab bar strip, right-panel orange dot).
    var waitingOffScreen: [AllTabsMerge.Tab] {
        snapshot.waiting.filter { !$0.isOnScreen }
    }

    /// Online tabs with any notice (`blocked`/`error`/`done`/`attention`) not currently on screen.
    var waitingForJump: [AllTabsMerge.Tab] {
        snapshot.all.filter { $0.reach != .offline && !$0.isOnScreen && $0.state != nil && $0.state != .working }
    }

    /// Online tabs not currently open in any visible Mac window (for ⇧⌘P and "还在运行").
    var outOfSight: [AllTabsMerge.Tab] {
        snapshot.all.filter { $0.reach != .offline && !$0.isOpenInVisibleWindow }
    }

    /// Online tabs not in a visible Mac window belonging to machine `key` (or kept on `key`).
    func outOfSight(on key: String) -> [AllTabsMerge.Tab] {
        outOfSight.filter { tab in
            if let host = tab.host { return host == key }
            return tab.serviceKey == key
        }
    }

    /// False on a single Mac with no other services and no external/device tabs (§23.1, §25.1).
    var hasExternalTabs: Bool {
        !Linked.shared.isSingle || !DeviceTabs.shared.sessions.isEmpty || snapshot.all.contains { $0.serviceKey != Machines.mac }
    }

    /// Starts observing all data sources.
    func start() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            ServerPrograms.didChange,
            Hub.didChange,
            HubWatch.didChange,
            Linked.didChange,
            DeviceTabs.didChange,
            BackgroundWindows.didChange,
            CenterViewController.closedDidChange,
            SettingsStore.hostSettingsDidChange,
            SettingsStore.savedHostsDidChange,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AllTabs.shared.refreshSoon() }
            })
        }
        refresh()
    }

    func refreshSoon() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.scheduled = false
                self.refresh()
            }
        }
    }

    func refresh() {
        let next = AllTabsMerge.merge(
            collectInputs(),
            closingIDs: Set(CenterViewController.closingIDs.map { $0.uuidString.lowercased() }),
            pendingEndIDs: ServerPrograms.shared.pendingEndIDs
        )
        guard next != snapshot else { return }
        let oldWaiting = Set(snapshot.waiting.filter { !$0.isOnScreen }.map(\.id))
        snapshot = next
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        let newWaiting = Set(next.waiting.filter { !$0.isOnScreen }.map(\.id))
        if oldWaiting != newWaiting {
            (NSApp.delegate as? AppDelegate)?.waitingChanged()
        }
        notifyNewRemoteBlocked(next.waiting)
    }

    // MARK: Collecting inputs

    private func collectInputs() -> [AllTabsMerge.Input] {
        var inputs: [AllTabsMerge.Input] = []
        let myServiceID = Linked.shared.net?.id ?? WebAccess.shared.macID
        let app = NSApp.delegate as? AppDelegate

        // 1. Mac windows (visible and BackgroundWindows).
        if let app {
            for w in app.windowControllers {
                for s in w.sessionControllers where s.tmuxPaneOf == nil && s.editingFile == nil && !s.isClosed && (s.isRunning || s.away != nil || s.isTaken) {
                    inputs.append(input(for: s, inBackgroundWindow: false, origin: .macWindow, myServiceID: myServiceID))
                }
            }
        }
        for w in BackgroundWindows.shared.all {
            for s in w.sessionControllers where s.tmuxPaneOf == nil && s.editingFile == nil && !s.isClosed && (s.isRunning || s.away != nil || s.isTaken) {
                inputs.append(input(for: s, inBackgroundWindow: true, origin: .macWindow, myServiceID: myServiceID))
            }
        }

        // 2. DeviceTabs (opened on phones/browsers on this Mac).
        for s in DeviceTabs.shared.sessions where !s.isClosed && s.isRunning {
            inputs.append(input(for: s, inBackgroundWindow: false, origin: .deviceTab, myServiceID: myServiceID))
        }

        // 3. Live `watch` / `probe` terminals from joined and active services.
        for (target, found) in ServerPrograms.shared.found {
            let key = target.value
            let away = HubWatch.shared.away(key)
            let ready = AppContext.shared.registry.connection(for: target).state == .ready
            let reach: AllTabsMerge.Reach = away != nil ? .offline : ready ? .online : .unknown
            let serviceID = Linked.shared.id(of: key) ?? key
            let serviceName = Machines.name(key)
            for term in found.terminals where !term.ended {
                let hostKey = term.host ?? key
                let title = !term.title.isEmpty ? term.title : (!term.program.isEmpty ? term.program : Machines.name(hostKey))
                let state = term.state.flatMap(AllTabsMerge.TabState.init(rawValue:))
                let waitingSince = term.waitingSince.map(Date.init(timeIntervalSince1970:))
                let hangs = term.hangs.flatMap(LinkedNet.Hangs.init(rawValue:))
                inputs.append(AllTabsMerge.Input(
                    id: term.id,
                    title: title,
                    host: hostKey,
                    serviceKey: key,
                    serviceID: serviceID,
                    serviceName: serviceName,
                    reach: reach,
                    awaySince: away,
                    origin: .watched,
                    isUnjoined: false,
                    program: term.program,
                    directory: term.directory,
                    started: term.started > 0 ? Date(timeIntervalSince1970: term.started) : nil,
                    state: state,
                    words: Self.localizedWords(term.words),
                    detail: term.detail,
                    progress: term.progress,
                    waitingSince: waitingSince,
                    shown: term.shown,
                    named: term.named == true,
                    readOnly: term.readOnly == true,
                    hangs: hangs,
                    times: term.times ?? 0
                ))
            }
        }

        // 4. Mesh `known` snapshots: offline joined services and unjoined mesh services.
        if let net = Linked.shared.net, net.isMember {
            // Joined services (supplies offline snapshots when `watch` is not connected).
            for key in Hub.shared.machines {
                guard let id = Linked.shared.id(of: key), let k = net.known(id) else { continue }
                let away = HubWatch.shared.away(key)
                let target = Machines.target(key)
                let ready = target.map { AppContext.shared.registry.connection(for: $0).state == .ready } ?? false
                let reach: AllTabsMerge.Reach = away != nil ? .offline : ready ? .online : (k.here ? .unknown : .offline)
                let awaySince = away ?? (k.here ? nil : k.ago.map { Date().addingTimeInterval(-Double($0)) })
                for t in k.tabs {
                    let hostKey = t.host.map { h in target.map { HubLogins.shared.name(here: h, on: $0) } ?? h } ?? key
                    inputs.append(AllTabsMerge.Input(
                        id: t.id,
                        title: t.title.isEmpty ? Machines.name(hostKey) : t.title,
                        host: hostKey,
                        serviceKey: key,
                        serviceID: id,
                        serviceName: Machines.name(key),
                        reach: reach,
                        awaySince: awaySince,
                        origin: .known,
                        isUnjoined: false,
                        named: t.named == true,
                        readOnly: t.readOnly == true,
                        hangs: t.hangs,
                        times: t.times ?? 0,
                        entry: t.entry
                    ))
                }
            }

            // Unjoined mesh services (`Linked.shared.others`).
            for m in Linked.shared.others {
                guard let k = net.known(m.id) else { continue }
                let unusedMachine = Machines.keys.first { Linked.shared.unused(on: $0)?.id.caseInsensitiveCompare(m.id) == .orderedSame }
                let key = unusedMachine ?? Linked.key(other: m)
                let there = Linked.shared.isThere(m)
                let reach: AllTabsMerge.Reach = there == true ? .online : there == false ? .offline : .unknown
                let awaySince = Linked.shared.awaySince(m)
                let serviceName = unusedMachine.map(Machines.name) ?? m.name
                for t in k.tabs {
                    let hostKey = t.host ?? unusedMachine
                    inputs.append(AllTabsMerge.Input(
                        id: t.id,
                        title: t.title.isEmpty ? (hostKey.map(Machines.name) ?? serviceName) : t.title,
                        host: hostKey,
                        serviceKey: key,
                        serviceID: m.id,
                        serviceName: serviceName,
                        reach: reach,
                        awaySince: awaySince,
                        origin: .known,
                        isUnjoined: true,
                        named: t.named == true,
                        readOnly: t.readOnly == true,
                        hangs: t.hangs,
                        times: t.times ?? 0,
                        entry: t.entry
                    ))
                }
            }
        }

        return inputs
    }

    private func input(
        for s: SessionViewController,
        inBackgroundWindow: Bool,
        origin: AllTabsMerge.Origin,
        myServiceID: String
    ) -> AllTabsMerge.Input {
        let keeperKey = s.keptBy
        let serviceID = keeperKey == Machines.mac ? myServiceID : (Linked.shared.id(of: keeperKey) ?? keeperKey)
        let away = keeperKey == Machines.mac ? nil : HubWatch.shared.away(keeperKey)
        let reach: AllTabsMerge.Reach = away != nil ? .offline : .online
        let state: AllTabsMerge.TabState? = {
            switch s.programStatus?.state {
            case .blocked?: return .blocked
            case .error?: return .error
            case .done?: return .done
            case .working?: return .working
            default: return s.needsAttention ? .attention : nil
            }
        }()
        let progress: Int? = {
            switch s.progress {
            case .value(let n)?: return n
            case .indeterminate?: return -1
            case .error(let n)?, .paused(let n)?: return n
            default: return s.programStatus?.progress
            }
        }()
        let hostKey = s.target?.value
        let isRed = s.isRemoteReadOnly || (s.target.map { AgentService.shared.isProduction($0) } == true)
        return AllTabsMerge.Input(
            id: s.id.uuidString.lowercased(),
            title: s.plainTitle,
            host: hostKey,
            serviceKey: keeperKey,
            serviceID: serviceID,
            serviceName: Machines.name(keeperKey),
            reach: reach,
            awaySince: away,
            origin: origin,
            isUnjoined: false,
            program: s.liveSurface?.foregroundProcess?.name ?? "",
            directory: s.currentDirectory ?? "",
            started: s.runningSince,
            state: state,
            words: s.programStatus?.words ?? (s.needsAttention ? L("有铃声或通知") : nil),
            detail: s.programStatus?.message ?? s.programStatus?.title,
            progress: progress,
            waitingSince: s.waiting?.since,
            shown: origin == .macWindow && !s.isTaken,
            shownInMacWindow: origin == .macWindow,
            isInBackgroundWindow: inBackgroundWindow,
            isOnScreen: origin == .macWindow && !inBackgroundWindow && s.isOnScreen,
            isTakenStub: s.isTaken,
            named: s.givenName != nil,
            readOnly: isRed,
            hangs: s.hangs,
            times: s.handovers
        )
    }

    // MARK: Words localization

    static func localizedWords(_ key: String?) -> String? {
        switch key {
        case "blocked": L("在等你")
        case "permission": L("在等你许可")
        case "question": L("在等你回答")
        case "auth": L("在等你登录")
        case "error": L("出错了")
        case "done": L("已完成")
        case "working": L("正在运行")
        case let other? where !other.isEmpty: other
        default: nil
        }
    }

    // MARK: Remote waiting notifications (deduped by id + waitingSince, §25.5)

    private func notifyNewRemoteBlocked(_ waitingTabs: [AllTabsMerge.Tab]) {
        let activeIDs = Set(waitingTabs.map(\.id))
        notifiedBlocked = notifiedBlocked.filter { activeIDs.contains($0.key) }
        for tab in waitingTabs where !tab.shownInMacWindow && tab.origin == .watched {
            let since = tab.waitingSince ?? tab.started ?? Date.distantPast
            if let prev = notifiedBlocked[tab.id], abs(prev.timeIntervalSince(since)) < 2 { continue }
            notifiedBlocked[tab.id] = since
            let place = tab.host.map(Machines.name) ?? tab.serviceName
            let title = tab.title == place ? place : "\(place) · \(tab.title)"
            let head = tab.words ?? L("在等你")
            let body = tab.detail.flatMap { $0.isEmpty ? nil : L("\(head)：\($0)") } ?? head
            NotificationPresenter.shared.post(
                title: title,
                body: body,
                session: UUID(uuidString: tab.id),
                dedupKey: NotificationPresenter.dedupKey(id: tab.id, since: tab.waitingSince)
            )
        }
    }

    // MARK: Opening & interacting

    /// Locates an already-open Mac window session (visible or `BackgroundWindows`) for `id`.
    func findWindowSession(_ id: String) -> (MainWindowController, SessionViewController, Bool)? {
        let lower = id.lowercased()
        if let app = NSApp.delegate as? AppDelegate {
            for w in app.windowControllers {
                if let s = w.sessionControllers.first(where: { $0.id.uuidString.lowercased() == lower && !$0.isTaken }) {
                    return (w, s, false)
                }
            }
        }
        for w in BackgroundWindows.shared.all {
            if let s = w.sessionControllers.first(where: { $0.id.uuidString.lowercased() == lower && !$0.isTaken }) {
                return (w, s, true)
            }
        }
        return nil
    }

    /// Opens or focuses `tab` in `wc` (or the front window).
    /// Prompts before taking over a remote tab currently shown elsewhere (§25.1).
    func open(_ tab: AllTabsMerge.Tab, in wc: MainWindowController? = nil) {
        let targetWindow = wc ?? (NSApp.delegate as? AppDelegate)?.windowToOpenIn()
        if let (w, s, isBg) = findWindowSession(tab.id) {
            w.select(s)
            if let p = s.tmuxPanes.values.filter({ $0.waiting != nil }).min(by: { $0.waiting! < $1.waiting! }) { s.tmuxFocusPane(withID: p.id) }
            if isBg { BackgroundWindows.shared.bringBack(w) }
            else { w.window?.makeKeyAndOrderFront(nil); NSApp.activate() }
            return
        }
        if tab.origin == .deviceTab, let s = DeviceTabs.shared.sessions.first(where: { $0.id.uuidString.lowercased() == tab.id }), let targetWindow {
            DeviceTabs.shared.hand(s, to: targetWindow)
            targetWindow.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard tab.reach != .offline else {
            if let targetWindow { takeOverOffline(tab, in: targetWindow) }
            return
        }
        if tab.isUnjoined {
            if let targetWindow { joinAndOpen(tab, in: targetWindow) }
            return
        }
        guard let targetWindow else { return }
        if tab.shownElsewhere, let win = targetWindow.window {
            let alert = NSAlert()
            alert.messageText = L("“\(tab.title)”正在别处显示")
            alert.informativeText = L("接过来后，那边的画面会断开。")
            alert.addButton(withTitle: L("接过来"))
            alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: win) { resp in
                guard resp == .alertFirstButtonReturn else { return }
                MainActor.assumeIsolated { self.attachRemote(tab, in: targetWindow) }
            }
            return
        }
        attachRemote(tab, in: targetWindow)
    }

    func attachRemote(_ tab: AllTabsMerge.Tab, in wc: MainWindowController) {
        guard let id = UUID(uuidString: tab.id), let keeper = Machines.target(tab.serviceKey) else { return }
        let target = tab.host.flatMap(Machines.target) ?? keeper
        wc.open(target, onServer: id, keeper: keeper, namedTitle: tab.named ? tab.title : nil, remoteReadOnly: tab.readOnly)
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Takes over or reopens a tab from an offline service onto this Mac or another online service (§25.4).
    func takeOverOffline(_ tab: AllTabsMerge.Tab, in wc: MainWindowController) {
        guard let hangs = tab.hangs, hangs != .here, let hostName = tab.host, let machine = Machines.target(hostName),
              let id = UUID(uuidString: tab.id) else { return }
        let act: () -> Void = {
            let times = Linked.shared.net?.times(after: tab.id, mine: tab.times) ?? (tab.times + 1)
            let s = wc.take(machine, id: id, times: times)
            if tab.named { s.takeName(tab.title) }
            if tab.serviceKey != Machines.mac, Machines.target(tab.serviceKey) != nil {
                ServerPrograms.shared.end(id, on: tab.serviceKey)
            }
            Linked.shared.tellKeeps()
            wc.window?.makeKeyAndOrderFront(nil)
        }
        if hangs == .ssh, let win = wc.window {
            HubMove.ask(L("在 \(Machines.name(Machines.mac)) 上重新打开“\(tab.title)”？"),
                        [L("正在运行的程序不会跟过去。")], L("重新打开"), in: win) { act() }
        } else {
            act()
        }
    }

    /// Confirms and joins an unjoined mesh service, then opens `tab` (§25.3).
    /// Services with a URL reuse this Mac's cached member pass without 6-digit pairing.
    func joinAndOpen(_ tab: AllTabsMerge.Tab, in wc: MainWindowController) {
        guard let win = wc.window else { return }
        if let t = Machines.target(tab.serviceKey), Linked.shared.unused(on: tab.serviceKey) != nil {
            Task {
                await HubMove.begin(t, in: win)
                if Hub.shared.has(t) { self.attachRemote(tab, in: wc) }
            }
            return
        }
        guard let m = Linked.shared.other(key: tab.serviceKey) else { return }
        guard let url = m.url, !url.isEmpty, let page = ServicePage(url) else {
            HubMove.tell(
                L("无法直接连到 \(m.name)"),
                L("它没有开启网页访问，这台 Mac 上也没有它的 SSH 配置。请先在“机器”里添加它，或在那边开启网页访问。"),
                in: win
            )
            return
        }
        let alert = NSAlert()
        alert.messageText = L("接入 \(m.name) 上的后台并打开“\(tab.title)”？")
        alert.informativeText = L("它和这台 Mac 已在同一个网络中，无需再次配对。接入后可以直接打开它的标签页，两边的机器列表也会合成一份。")
        alert.addButton(withTitle: L("接入并打开"))
        alert.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: win) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                _ = Task {
                    let kept = AppContext.shared.keep(page, called: m.name, service: m.id, as: nil)
                    guard let target = AppContext.shared.target(for: kept.name) else { return }
                    guard await Hub.reach(target) else {
                        if kept.isNew { AppContext.shared.remove(kept.name) }
                        HubMove.tell(L("连不上 \(m.name)"), L("请确认它开着，且两边的 Tailscale 已连接。"), in: win)
                        return
                    }
                    Hub.shared.add(kept.name)
                    ServerPrograms.shared.connected(target)
                    var joinedTab = tab
                    joinedTab.serviceKey = kept.name
                    joinedTab.isUnjoined = false
                    if joinedTab.host == nil || joinedTab.host == m.name { joinedTab.host = kept.name }
                    self.open(joinedTab, in: wc)
                }
            }
        }
    }
}
