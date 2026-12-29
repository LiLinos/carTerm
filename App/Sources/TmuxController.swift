import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// One run of tmux control mode, carried from the gateway tab's reader thread to the main
/// thread (technical-design.md §15.2). Pane output never leaves the reader thread: the router
/// writes it straight into the panes' terminals.
final class TmuxLink: @unchecked Sendable {
    let channel: TmuxChannel
    let router = TmuxPaneRouter()
    /// Main thread only.
    nonisolated(unsafe) var onEvent: (@MainActor (TmuxEvent) -> Void)?

    init(channel: TmuxChannel) {
        self.channel = channel
        channel.onOutput = { [router] pane, data in router.output(pane: pane, data) }
        channel.onEvent = { [weak self] e in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onEvent?(e) } }
        }
    }
}

/// Where a pane's terminal sends what the user types: libghostty calls it on its IO thread,
/// while the pane shown and the channel change on the main thread.
final class TmuxInput: @unchecked Sendable {
    private let lock = NSLock()
    private var channel: TmuxChannel?
    private var pane: Int?

    func set(channel: TmuxChannel?, pane: Int?) {
        lock.withLock { self.channel = channel; self.pane = pane }
    }

    func send(_ data: Data) {
        let (c, p) = lock.withLock { (channel, pane) }
        guard let c, let p else { return }
        for command in TmuxCommand.sendKeys(pane: p, data) { c.send(command) }
    }
}

/// An attached tmux session (§15): its windows are tabs. The tab whose terminal runs
/// `tmux -CC` — the gateway — is taken off the tab strip while they are shown; it owns the
/// connection, so reconnecting it brings the session back.
@MainActor
final class TmuxSessionController {
    enum State { case attaching, attached, lost, over }

    let gateway: SessionViewController
    weak var center: CenterViewController?
    private(set) var state = State.attaching
    private var link: TmuxLink
    private(set) var sessionName = "tmux"
    private var policy = TmuxQueryFilter.Policy.everything
    private var version: TmuxVersion?
    /// After 3.3 [measured on 3.8, §15.12]: a size for each window, and the pane's colours
    /// told to tmux. 3.3a accepts the first without effect and does not know the second.
    private var isNewer: Bool { version.map { $0 > TmuxVersion(major: 3, minor: 3) } ?? false }
    /// The per-window sizes tmux has been given.
    private var windowSizes: [Int: (cols: Int, rows: Int)] = [:]
    private var paletteObserver: NSObjectProtocol?
    /// Window id → its tab.
    private var tabs: [Int: SessionViewController] = [:]
    private var windows: [Int: TmuxWindowInfo] = [:]
    /// Grids the visible tabs could hold; the client's size is the smallest (§15.4).
    private var wanted: [Int: (cols: Int, rows: Int)] = [:]
    private var clientSize: (cols: Int, rows: Int)?
    private var sizeScheduled = false
    private var listing = false, listAgain = false
    /// After a reconnect: every tab gets a stream on the new channel.
    private var rebind = false
    private var selectNew = false
    private var shownOnce = false
    /// How the gateway tab stood when the session took its place.
    private var gatewayWasShown = true
    private var gatewayHadKeyboard = true
    private(set) var isBuried = false
    private var anchor: (group: UUID, index: Int)?
    private var failure: String?
    /// Windows whose tab the user closed: still running in the session, not shown here.
    private var hidden: Set<Int> = []
    var hiddenCount: Int { hidden.count }
    /// A window's new active pane, reported before the pane itself was known here.
    private var awaitingActive: [Int: Int] = [:]
    /// Panes this client asked tmux to make active, and when: tmux reports each back.
    private var recentSelects: [Int: Date] = [:]
    /// Panes bound to a tab whose terminal does not have the pane's grid yet: rebuilt when it does.
    private var awaitingGrid: Set<Int> = []

    /// Lines of history fetched when a pane is rebuilt [S4: 50,000 lines take 450 ms].
    static let historyLines = 10_000
    static let subscription = "carterm"

    var windowCount: Int { tabs.count }
    var allTabs: [SessionViewController] { tabs.sorted { $0.key < $1.key }.map(\.value) }

    init(gateway: SessionViewController, link: TmuxLink) {
        self.gateway = gateway
        self.link = link
        link.onEvent = { [weak self] e in self?.handle(e, from: link) }
        // The theme changed (or the system went dark): tmux answers colour queries with what
        // it was last told.
        paletteObserver = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportColors() }
        }
    }

    private func log(_ s: String) { appLog.info("tmux \(self.gateway.displayName, privacy: .public)/\(self.sessionName, privacy: .public): \(s, privacy: .public)") }

    // MARK: Events

    private func handle(_ e: TmuxEvent, from l: TmuxLink) {
        guard l === link else { return }
        switch e {
        case .block(let ok, false, let lines):
            // The greeting: empty when attached, the reason when not [S4].
            if ok { attached() } else {
                failure = lines.joined(separator: " ")
                gateway.tmuxFailure = failure
                log("not attached: \(failure ?? "")")
            }
        case .windowsChanged:
            listWindows()
        case .layoutChanged(let w, let layout, let visible):
            windows[w]?.layout = layout
            windows[w]?.visible = visible
            applyLayout(w, listed: false)
        case .windowRenamed(let w, let name):
            windows[w]?.name = name
            tabs[w]?.tmuxWindowName = name
            // A window with a name of its own is not named by tmux: someone renamed it there.
            if let tab = tabs[w], let given = tab.givenName, let new = SavedTab.cleanedName(name), new != given {
                tab.takeName(new)
                link.channel.send(TmuxWindowInfo.keep(w, new))
                tab.onChange?()
            }
        case .activePaneChanged(let w, let p):
            windows[w]?.pane = p
            // The echo of a pane selected here a moment ago: the tab is there already, or has
            // moved on to a pane clicked since — it must not be pulled back.
            if let t = recentSelects.removeValue(forKey: p), Date().timeIntervalSince(t) < 1.5 { return }
            // A new pane is announced as active before the layout that contains it [S4: a
            // split sends %window-pane-changed, then %layout-change]: it waits for its layout.
            if let tab = tabs[w], tab.tmuxPanes[p] == nil { awaitingActive[w] = p } else { tabs[w]?.tmuxSetActive(p) }
        case .paused(let p):
            // What was written while paused is not sent later [S4]: continue, then rebuild.
            link.channel.send("refresh-client -A '%\(p):continue'")
            restore(p)
        case .subscription(Self.subscription, let pane?, let value):
            guard let tab = paneSession(pane) else { return }
            let parts = value.split(separator: "\t", omittingEmptySubsequences: false)
            if parts.count > 2, let pid = Int32(parts[2]) { tab.tmuxPID = pid }
            tab.tmuxReport(path: String(parts.first ?? ""), command: parts.count > 1 ? String(parts[1]) : nil)
        case .sessionChanged(_, let name), .sessionRenamed(let name):
            sessionName = name
            for t in tabs.values { t.tmuxChanged() }
        case .exit(let reason):
            log("exit \(reason ?? "")")
        case .block, .output, .activeWindowChanged, .subscription, .other:
            break
        }
    }

    private func ask(_ commands: [String], _ then: @escaping @MainActor ([TmuxReply]) -> Void) {
        link.channel.send(list: commands) { replies in
            DispatchQueue.main.async { MainActor.assumeIsolated { then(replies) } }
        }
    }

    private func attached() {
        state = .attached
        failure = nil
        clientSize = nil
        windowSizes = [:]
        let l = link
        ask(["display-message -p " + TmuxCommand.quote("#{version}\t#{session_name}")]) { [weak self] r in
            guard let self, l === self.link, let line = r.first?.lines.first else { return }
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let version = String(parts.first ?? "")
            self.policy = .forVersion(version)
            self.version = TmuxVersion(version)
            if parts.count > 1, !parts[1].isEmpty { self.sessionName = String(parts[1]) }
            self.log("attached, tmux \(version)")
        }
        // Fall behind and tmux pauses the pane instead of buffering without end (§15.5).
        link.channel.send("refresh-client -f pause-after=5")
        // Directory and foreground program of every pane, pushed when they change (§15.7).
        link.channel.send("refresh-client -B " + TmuxCommand.quote("\(Self.subscription):%*:#{pane_current_path}\t#{pane_current_command}\t#{pane_pid}"))
        listWindows()
        scheduleSize()
    }

    private func listWindows() {
        guard state == .attached else { return }
        guard !listing else { listAgain = true; return }
        listing = true
        let l = link
        ask(["list-windows -F " + TmuxCommand.quote(TmuxWindowInfo.format)]) { [weak self] r in
            guard let self, l === self.link else { return }
            self.listing = false
            if let first = r.first, first.ok { self.reconcile(first.lines.compactMap(TmuxWindowInfo.parse)) }
            if self.listAgain { self.listAgain = false; self.listWindows() }
        }
    }

    // MARK: Windows ↔ tabs

    private func reconcile(_ list: [TmuxWindowInfo]) {
        guard state == .attached, let center else { return }
        let ids = Set(list.map(\.id))
        for (id, tab) in tabs where !ids.contains(id) {
            forgetPanes(of: tab)
            tabs[id] = nil
            windows[id] = nil
            wanted[id] = nil
            center.closeTab(tab.id, quietly: true)
        }
        hidden.formIntersection(ids)
        // The last window shown here ended while others were put away: show those.
        if tabs.isEmpty { hidden = [] }
        // The session's tabs take the gateway's place: in front if it was, with the keyboard
        // if it had it — and neither if the gateway was a tab in the background (several
        // sessions reopened at launch must not each pull the view to themselves).
        if !isBuried, !shownOnce {
            gatewayWasShown = center.isShown(gateway)
            gatewayHadKeyboard = center.active === gateway
        }
        var created: [SessionViewController] = []
        for w in list where !hidden.contains(w.id) {
            windows[w.id] = w
            if let tab = tabs[w.id] {
                tab.tmuxWindowName = w.name
                if rebind {
                    for c in tab.tmuxPanes.values { bind(c) }
                    tab.tmuxResumed()
                }
            } else {
                // Where it goes: after the session's last tab, or where the gateway was.
                var place: (group: UUID?, index: Int?) = (anchor?.group, anchor.map { $0.index + created.count })
                if !isBuried, let g = center.group(containing: gateway.id) {
                    anchor = center.bury(gateway)
                    isBuried = true
                    place = (g.id, anchor.map { $0.index + created.count })
                } else if let last = allTabs.last, let g = center.group(containing: last.id),
                          let i = g.sessions.firstIndex(where: { $0 === last }) {
                    place = (g.id, i + 1)
                }
                let tab = center.addTmuxTab(self, window: w.id, name: w.name, group: place.group, index: place.index)
                tab.takeName(w.given)
                tabs[w.id] = tab
                created.append(tab)
            }
            applyLayout(w.id, listed: true)
        }
        if rebind, let a = center.active, a.tmuxWindow?.controller === self {
            // Reconnected: the tab in front is the current window again.
            currentWindow = nil
            tabSelected(a)
        }
        rebind = false
        if !shownOnce, let first = list.first(where: \.active) ?? list.first, let tab = tabs[first.id] {
            shownOnce = true
            currentWindow = first.id
            if gatewayHadKeyboard { center.select(tab.id) } else if gatewayWasShown { center.show(tab.id) } else { center.tabsChanged() }
        } else if selectNew, let tab = created.last {
            center.select(tab.id)
        } else if !created.isEmpty {
            center.tabsChanged()
        }
        if !created.isEmpty { selectNew = false }
        log("windows: \(list.map { "@\($0.id) %\($0.pane) \($0.name)" }.joined(separator: ", "))")
    }

    /// The session of a pane shown in one of the tabs.
    private func paneSession(_ pane: Int) -> SessionViewController? {
        for t in tabs.values { if let c = t.tmuxPanes[pane] { return c } }
        return nil
    }

    private func forgetPanes(of tab: SessionViewController) {
        for p in tab.tmuxPanes.keys {
            link.router.set(nil, for: p)
            awaitingGrid.remove(p)
        }
    }

    /// Connects a pane's session to the current channel: a stream, shut until the pane has
    /// been rebuilt from tmux's copy.
    private func bind(_ c: SessionViewController) {
        guard let pane = c.tmuxPaneOf?.pane, let feed = c.tmuxFeed else { return }
        #if DEBUG
        let trace = UserDefaults.standard.bool(forKey: "selfTestTmuxTrace")
        link.router.set(TmuxPaneStream(policy: policy) { d in
            if trace { appLog.info("tmux trace write %\(pane): \(String(decoding: d.prefix(200), as: UTF8.self).debugDescription, privacy: .public)") }
            feed.write(d)
        }, for: pane)
        #else
        link.router.set(TmuxPaneStream(policy: policy) { feed.write($0) }, for: pane)
        #endif
        c.tmuxInput.set(channel: link.channel, pane: pane)
        reportColors(pane: pane)
        // The rebuilt screen is as tall as the pane: fed to a terminal with fewer rows, its
        // top would scroll away. A new pane's terminal has not been laid out yet.
        if c.tmuxGridMatches { restore(pane); return }
        awaitingGrid.insert(pane)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.awaitingGrid.remove(pane) != nil else { return }
            self.restore(pane)
        }
    }

    /// `tab`'s terminal now has exactly its pane's grid.
    func tabGridSettled(_ pane: SessionViewController) {
        guard let p = pane.tmuxPaneOf?.pane, awaitingGrid.remove(p) != nil else { return }
        restore(p)
    }

    private func restore(_ pane: Int) {
        guard let stream = link.router.stream(for: pane) else { return }
        stream.gate()
        link.channel.send(list: TmuxRestore.commands(pane: pane, history: Self.historyLines)) { r in
            // Reader thread, in stream order: output before this is in the capture, output
            // after it is not (§15.6).
            guard r.count >= 3, r[0].ok, r[1].ok, r[2].ok, let state = r[0].lines.first.flatMap(TmuxPaneState.parse) else {
                if !r.isEmpty { stream.restore(Data("\u{1B}c".utf8)) }
                return
            }
            let saved = r.count > 3 && r[3].ok ? r[3].lines : []
            let bytes = TmuxRestore.bytes(state: state, history: r[1].lines, screen: r[2].lines, saved: saved,
                                           program: r.count > 4 && r[4].ok ? r[4].lines.first ?? "" : "")
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "selfTestTmuxTrace") {
                appLog.info("tmux trace restore %\(pane): state \(r[0].lines.first ?? "", privacy: .public) | \(String(decoding: bytes.suffix(400), as: UTF8.self).debugDescription, privacy: .public)")
            }
            #endif
            stream.restore(bytes)
        }
    }

    /// Gives the window's tab tmux's layout: panes come and go with it.
    /// `listed`: from a listing, which also says which pane is active now.
    private func applyLayout(_ window: Int, listed: Bool) {
        guard let w = windows[window], let tab = tabs[window], let layout = TmuxLayout.parse(w.layout) else { return }
        var active = listed ? w.pane : nil
        if let p = awaitingActive[window], layout.panes.contains(where: { $0.id == p }) {
            active = p
            awaitingActive[window] = nil
        }
        // tmux names the zoomed pane by what shows of the window: that pane alone.
        let visible = w.visible == w.layout ? nil : TmuxLayout.parse(w.visible)
        let change = tab.tmuxSetLayout(layout, visible: visible, active: active)
        for p in change.removed {
            link.router.set(nil, for: p)
            awaitingGrid.remove(p)
        }
        for c in change.added { bind(c) }
    }

    // MARK: Size (§15.4)

    /// The window `tab` could hold now, split as it is, or nil while it is not on screen.
    func tabGrid(_ tab: SessionViewController, _ grid: (cols: Int, rows: Int)?) {
        guard let (id, _) = tabs.first(where: { $0.value === tab }) else { return }
        if let grid { wanted[id] = grid } else { wanted[id] = nil }
        scheduleSize()
    }

    private func scheduleSize() {
        guard !sizeScheduled else { return }
        sizeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.sizeScheduled = false
            guard self.state == .attached, let c = self.wanted.values.map(\.cols).min(), let r = self.wanted.values.map(\.rows).min(),
                  c >= 2, r >= 2 else { return }
            // Each window its own size where tmux can (§15.4): a tab in a larger or smaller
            // split area is not held to the smallest.
            if self.isNewer {
                for (w, want) in self.wanted {
                    if let had = self.windowSizes[w], had == want { continue }
                    self.windowSizes[w] = want
                    self.link.channel.send("refresh-client -C @\(w):\(want.cols)x\(want.rows)")
                }
            }
            if let s = self.clientSize, s == (c, r) { return }
            self.clientSize = (c, r)
            self.link.channel.send("refresh-client -C \(c)x\(r)")
        }
    }

    // MARK: Colours (§15.12)

    /// Tells tmux the terminal's default colours for one pane, or for all of them.
    private func reportColors(pane: Int? = nil) {
        guard state == .attached, isNewer else { return }
        let p = Palette.current
        guard let fg = p.text.usingColorSpace(.sRGB), let bg = p.terminalBackground.usingColorSpace(.sRGB) else { return }
        let panes = pane.map { [$0] } ?? tabs.values.flatMap { $0.tmuxPanes.keys }
        for id in panes {
            link.channel.send(TmuxCommand.reportColor(pane: id, osc: 10, red: fg.redComponent, green: fg.greenComponent, blue: fg.blueComponent))
            link.channel.send(TmuxCommand.reportColor(pane: id, osc: 11, red: bg.redComponent, green: bg.greenComponent, blue: bg.blueComponent))
        }
    }

    // MARK: Commands from the user

    /// ⌘T in one of the session's tabs: a new tmux window after that tab's.
    func newWindow(after tab: SessionViewController?) {
        guard state == .attached else { NSSound.beep(); return }
        selectNew = true
        if let w = tab?.tmuxWindow?.window { link.channel.send("new-window -a -t @\(w)") } else { link.channel.send("new-window") }
    }

    /// The user closed one of the session's tabs. Nothing on the server ends: the window is
    /// put away (it keeps running, and comes back with 显示收起的 tmux 窗口 or the next
    /// attach); closing the last tab shown detaches from the session.
    func close(_ tab: SessionViewController) {
        guard let (id, _) = tabs.first(where: { $0.value === tab }) else { return }
        guard tabs.count > 1 else {
            if state == .attached || state == .attaching { detach() } else { closeEverything() }
            return
        }
        log("window @\(id) put away")
        forgetPanes(of: tab)
        tabs[id] = nil
        wanted[id] = nil
        hidden.insert(id)
        center?.closeTab(tab.id)
        scheduleSize()
    }

    /// Brings back the windows whose tabs were closed.
    func showHidden() {
        guard state == .attached, !hidden.isEmpty else { NSSound.beep(); return }
        hidden = []
        selectNew = true
        listWindows()
    }

    func detach() {
        guard state == .attached || state == .attaching else { closeEverything(); return }
        log("detach")
        link.channel.send("detach-client")
    }

    /// Ends the window for good, with what runs in it.
    func requestKillWindow(of tab: SessionViewController, in window: NSWindow?) {
        guard state == .attached, let w = tab.tmuxWindow?.window else { NSSound.beep(); return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = L("结束 tmux 窗口“\(tab.tabTitle)”？")
        a.informativeText = L("窗口里运行的程序会被终止，无法恢复。")
        a.addButton(withTitle: L("结束窗口")).hasDestructiveAction = true
        a.addButton(withTitle: L("取消"))
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .alertFirstButtonReturn { self?.link.channel.send("kill-window -t @\(w)") }
        }
        if let window { a.beginSheetModal(for: window, completionHandler: done) } else { done(a.runModal()) }
    }

    // MARK: Panes (§15.10)

    /// Whether tmux still has to be told that `pane` is its window's active pane: by what it
    /// last reported, not by what the tab shows, so the two cannot stay apart.
    func isActiveInTmux(_ pane: Int, window: Int) -> Bool {
        if windows[window]?.pane == pane { return true }
        if let t = recentSelects[pane], Date().timeIntervalSince(t) < 1.5 { return true }
        return false
    }

    func selectPane(_ pane: Int) {
        guard state == .attached else { return }
        recentSelects[pane] = Date()
        link.channel.send("select-pane -t %\(pane)")
    }

    /// ⌘D / ⇧⌘D: a new pane beside `pane` (default: the tab's active one).
    func splitPane(_ pane: Int?, _ d: SplitDirection) {
        guard state == .attached, let pane else { NSSound.beep(); return }
        let how: String
        switch d {
        case .right: how = "-h"
        case .down: how = "-v"
        case .left: how = "-h -b"
        case .up: how = "-v -b"
        }
        link.channel.send("split-window \(how) -t %\(pane)")
    }

    /// Moves `pane`'s border by `cells` in a direction (negative: the other way).
    func resizePane(_ pane: Int, _ d: SplitDirection, _ cells: Int) {
        guard state == .attached, cells != 0 else { return }
        let flag: String
        switch d {
        case .right: flag = cells > 0 ? "-R" : "-L"
        case .left: flag = cells > 0 ? "-L" : "-R"
        case .down: flag = cells > 0 ? "-D" : "-U"
        case .up: flag = cells > 0 ? "-U" : "-D"
        }
        link.channel.send("resize-pane -t %\(pane) \(flag) \(abs(cells))")
    }

    /// The pane alone over its window, or all of them again (tmux's own zoom).
    func zoomPane(_ pane: Int) {
        guard state == .attached else { return }
        link.channel.send("resize-pane -Z -t %\(pane)")
    }

    func rename(_ window: Int, _ name: String?) {
        guard state == .attached else { return }
        for c in TmuxWindowInfo.rename(window, name) { link.channel.send(c) }
    }

    /// Spreads the window's panes evenly.
    func equalize(window: Int) {
        guard state == .attached else { return }
        link.channel.send("select-layout -E -t @\(window)")
    }

    /// Ends the tab's active pane for good, with what runs in it.
    func requestKillPane(of tab: SessionViewController, in window: NSWindow?) {
        guard state == .attached, let p = tab.tmuxPane else { NSSound.beep(); return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = L("结束这个 tmux 窗格？")
        a.informativeText = L("窗格里运行的程序会被终止，无法恢复。")
        a.addButton(withTitle: L("结束窗格")).hasDestructiveAction = true
        a.addButton(withTitle: L("取消"))
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .alertFirstButtonReturn { self?.link.channel.send("kill-pane -t %\(p)") }
        }
        if let window { a.beginSheetModal(for: window, completionHandler: done) } else { done(a.runModal()) }
    }

    var isLost: Bool { state == .lost }

    func reconnect() {
        guard state == .lost else { return }
        log("reconnect")
        for t in tabs.values { t.tmuxLost(message: L("正在重新连接…"), canReconnect: false) }
        gateway.reconnect()
    }

    // MARK: The gateway's life

    /// The gateway entered control mode again (after a reconnect).
    func reattach(_ l: TmuxLink) {
        link = l
        state = .attaching
        rebind = true
        l.onEvent = { [weak self] e in self?.handle(e, from: l) }
    }

    /// The control stream ended: detached, the session is gone, or the gateway's terminal closed.
    func ended(_ channel: TmuxChannel) {
        guard channel === link.channel else { return }
        switch state {
        case .attaching:
            // Never (re)attached. With tabs waiting, they stay disconnected.
            if isBuried { markLost(failure.map { L("tmux：\($0)") } ?? L("连接已断开")) } else { finish() }
        case .attached:
            log("control mode ended")
            state = .over
            // A gateway whose command was tmux alone (someone's own host command; carTerm's
            // goes on to a shell) exits in a moment and, with "close the tab when its shell
            // ends" on, never shows again: its tabs just go.
            let command = gateway.launchCommand
            if TmuxLaunch.entersControlMode(command), !TmuxLaunch.returnsToShell(command),
               AppContext.shared.settings.preferences.closeTabOnCleanExit {
                closeTabs()
                // Should it not exit after all, it comes back.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, self.isBuried else { return }
                    self.unburyGateway()
                }
                return
            }
            // Otherwise it is back at a shell (tmux typed by hand, or carTerm's command, which
            // ends in one): it takes the place of the session's tabs before they go, so no
            // other tab shows in between — with the keyboard only if one of them had it.
            if let first = allTabs.first, let center, let g = center.group(containing: first.id),
               let i = g.sessions.firstIndex(where: { $0 === first }) {
                anchor = (g.id, i)
            }
            let tabsToClose = tabs
            let hadKeyboard = tabsToClose.values.contains { $0 === center?.active }
            let wasShown = tabsToClose.values.contains { center?.isShown($0) == true }
            tabs = [:]
            windows = [:]
            wanted = [:]
            link.router.removeAll()
            isBuried = false
            center?.unbury(gateway, at: anchor, front: hadKeyboard, shown: wasShown)
            for t in tabsToClose.values { center?.closeTab(t.id, quietly: true) }
            finish()
        case .lost, .over:
            break
        }
    }

    /// The gateway's process exited while this session had taken its place on the tab strip.
    func gatewayExited(_ end: SessionEnd) {
        log("gateway exited: \(end)")
        if end == .clean {
            closeTabs()
            state = .over
            if AppContext.shared.settings.preferences.closeTabOnCleanExit { disposeGateway() } else { unburyGateway() }
        } else if state != .over, !tabs.isEmpty, TmuxLaunch.entersControlMode(gateway.launchCommand) {
            // Running the gateway's command again attaches again: keep the tabs for it.
            markLost(L("连接已断开"))
        } else {
            closeTabs()
            state = .over
            unburyGateway()
        }
    }

    private func markLost(_ message: String) {
        state = .lost
        link.router.removeAll()
        awaitingGrid = []
        for t in tabs.values {
            for c in t.tmuxPanes.values { c.tmuxInput.set(channel: nil, pane: nil) }
            t.tmuxLost(message: message, canReconnect: true)
        }
    }

    private func closeTabs() {
        link.router.removeAll()
        let all = tabs.values
        tabs = [:]
        windows = [:]
        wanted = [:]
        for t in all { center?.closeTab(t.id, quietly: true) }
    }

    /// The user closed a tab of a session that is not connected: nothing to detach from.
    func closeEverything() {
        closeTabs()
        state = .over
        if isBuried { disposeGateway() } else { finish() }
    }

    private func unburyGateway() {
        guard isBuried else { finish(); return }
        isBuried = false
        center?.unbury(gateway, at: anchor)
        finish()
    }

    private func disposeGateway() {
        guard isBuried else { finish(); return }
        isBuried = false
        center?.disposeBuried(gateway)
        finish()
    }

    private func finish() {
        if let o = paletteObserver { NotificationCenter.default.removeObserver(o) }
        paletteObserver = nil
        gateway.tmuxSession = nil
        center?.forget(self)
    }

    #if DEBUG
    var clientSizeForTests: String { clientSize.map { "\($0.cols)x\($0.rows)" } ?? "-" }
    var policyForTests: TmuxQueryFilter.Policy { policy }
    var windowSizesForTests: String { windowSizes.sorted { $0.key < $1.key }.map { "@\($0.key) \($0.value.cols)x\($0.value.rows)" }.joined(separator: ", ") }
    #endif

    /// What reopens this session next launch: the gateway's tab (a host set to connect through
    /// tmux attaches again by itself), counted once.
    func savedTab(for tab: SessionViewController) -> SavedTab? {
        guard tab === allTabs.first else { return nil }
        // By name (§15.11): attaching again brings every window back from this place.
        guard TmuxCommand.isValidSessionName(sessionName) else { return gateway.savedTab }
        return SavedTab(host: gateway.target?.value, tmux: sessionName)
    }

    /// The command of a tab that attaches to `session` on `target` (nil: this Mac, through the
    /// login shell, which knows where tmux is installed).
    static func launchCommand(session: String, target: SSHTarget?) -> String {
        let command = TmuxLaunch.command(session: session, socket: MainWindowController.tmuxSocket, binary: MainWindowController.tmuxBinary)
        guard target == nil else { return command }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return "\(shell) -l -c \(SSHCommandLine.shellQuote(command))"
    }

    // MARK: tmux's current window (§15.11)

    /// What this client last made the session's current window.
    private var currentWindow: Int?

    /// One of the session's tabs came to the front: tmux's current window follows it, so the
    /// next attach starts on the tab last looked at. Only this way round — a window chosen in
    /// another client does not move the tabs here.
    func tabSelected(_ tab: SessionViewController) {
        guard state == .attached, let w = tab.tmuxWindow?.window, w != currentWindow else { return }
        currentWindow = w
        link.channel.send("select-window -t @\(w)")
    }
}
