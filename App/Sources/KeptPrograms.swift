import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// Programs that go on without carTerm (technical-design.md §20): this run's folder and its
/// keeper, what earlier runs left, and handing everything over to the next one.
@MainActor
final class KeptPrograms {
    static let shared = KeptPrograms()

    private var folder: RunFolder?
    private var keeper: ProgramKeeper?
    private(set) var service: ProgramService?
    /// What earlier runs left: their windows and tabs.
    private(set) var left: RunState?
    /// Their programs, until a tab has taken them.
    private var held: [UUID: LeftProgram] = [:]
    /// With what they showed; not when that may be what ended carTerm.
    private(set) var isShowing = true
    /// Closed on a device while carTerm was.
    private var shutAway = Set<UUID>()
    /// Counts the runs that took programs over and did not last (§20.5).
    private var attempts = 0

    private static var base: String { RunFolder.base(home: DemoMode.home ?? NSHomeDirectory(), prefix: prefix) }
    /// Its socket.
    nonisolated static var servicePath: String { MainActor.assumeIsolated { base + "/" + prefix.replacingOccurrences(of: "run", with: "service").dropLast() } }
    nonisolated static var serviceProgram: String { Bundle.main.bundlePath + "/Contents/Helpers/carterm-service" }
    private static var prefix: String {
        #if DEBUG
        return "run-debug-"
        #else
        return "run-"
        #endif
    }

    // MARK: Launch

    /// First thing at launch: the routes of ssh connections are to be those of the run before.
    func begin() {
        #if DEBUG
        // Self-tests end in every way; only the one for this leaves programs behind, and
        // `perf` when it is to measure this too.
        if let t = UserDefaults.standard.string(forKey: "selfTest"), t != "keep", !UserDefaults.standard.bool(forKey: "selfTestKeeper") { return }
        #endif
        let base = Self.base
        let old = RunFolder.left(in: base, prefix: Self.prefix)
        do { folder = try RunFolder.make(in: base, prefix: Self.prefix) } catch {
            appLog.error("run folder: \(error.localizedDescription, privacy: .public); programs end with carTerm")
            return
        }
        let k = ProgramKeeper(program: Bundle.main.bundlePath + "/Contents/Helpers/carterm-keeper", path: folder!.socket)
        keeper = k
        TerminalEngine.shared.keeper = k
        service = ProgramService(program: Self.serviceProgram, path: Self.servicePath)
        service?.isOn = true
        TerminalEngine.shared.service = service
        // Lets `carterm-service at <url>` ask this Mac's service for a cached mesh member pass (§25.3).
        setenv("CARTERM_SERVICE_SOCKET", Self.servicePath, 1)
        watchForTermination()
        // Also when it is switched off by now: what it has comes back.
        let (there, away) = service?.left() ?? ([], AwayChanges())
        if !old.isEmpty || away.tabs.contains(where: \.new) { takeOver(old, k, there, away) }
        // What no run knows of (its folder is gone): nobody would ever see it again.
        let unknown = there.filter { held[$0] == nil }
        if !unknown.isEmpty, RunFolder.count(in: base, prefix: Self.prefix) == 1 {
            appLog.info("the service has \(unknown.count) programs of no run: they end")
            service?.end(unknown)
        }
    }

    /// There is a service that could have the programs (technical-design.md §23.8).
    var canStay: Bool { service != nil && folder != nil }
    /// It takes what is started from now on. No longer once it has failed twice.
    var stays: Bool {
        get { service?.isOn ?? false }
        set { service?.isOn = newValue }
    }

    /// `there`: what the service has; `away`: what devices did while carTerm was closed.
    private func takeOver(_ old: [RunFolder], _ k: ProgramKeeper, _ there: [UUID], _ away: AwayChanges) {
        let runs = old.map { (folder: $0, state: $0.state, taken: ProgramKeeper.take(from: $0.socket)) }
        for r in runs { for h in r.taken?.held ?? [] { held[h.id] = h } }
        var s = RunState.joined(runs.compactMap(\.state))
        shutAway = Set(away.shut)
        // Their ssh has ended; what the server kept has not (§23.7).
        for (id, host) in s.onServers where shutAway.contains(id) { ServerPrograms.shared.end(id, on: host) }
        for id in away.shut { held.removeValue(forKey: id)?.close() }
        for t in away.tabs {
            if t.new { s.deviceTabs = (s.deviceTabs ?? []) + [.init(t)] }
            s.changeTab(t.id) {
                if let n = t.name { $0.name = SavedTab.cleanedName(n) }
                if let f = t.status { $0.program?.exitStatusFile = f }
            }
            if let g = t.grid, g.count == 2, let i = s.deviceTabs?.firstIndex(where: { $0.tab.program?.id == t.id }) { (s.deviceTabs![i].columns, s.deviceTabs![i].rows) = (g[0], g[1]) }
        }
        for id in Set(there).intersection(s.programs.map(\.id)) {
            if held[id] == nil { held[id] = LeftProgram(inService: id) } else { held[id]?.setInService() }
        }
        let tries = s.attempts ?? 0
        appLog.info("left by \(runs.count) earlier runs: \(self.held.count) programs (\(there.count) in the service) in \(s.workspace.windows.count) windows (attempt \(tries + 1))")
        if !held.isEmpty, tries >= 2, !asksToTryAgain() {
            held.values.forEach { $0.close() }
            service?.end(Array(held.keys))
            held = [:]
        }
        isShowing = tries == 0
        attempts = held.isEmpty ? 0 : tries + 1
        s.attempts = attempts
        for h in held.values { k.keep(h) }
        k.flush()
        try? folder?.save(s)
        // Held here, and written down: the earlier runs' are no longer needed.
        for r in runs { r.taken?.isOver(); r.folder.remove() }
        left = s
        for r in s.routes ?? [] { if let t = AppContext.shared.target(for: r.host) { HostRoutes.set(r.route, for: t) } }
    }

    private func asksToTryAgain() -> Bool {
        let a = NSAlert()
        a.messageText = L("要再次接回 \(held.count) 个仍在运行的程序吗？")
        a.informativeText = L("carTerm 前两次接回它们之后都意外退出了。")
        a.addButton(withTitle: L("再试一次"))
        a.addButton(withTitle: L("结束这些程序")).hasDestructiveAction = true
        return a.runModal() == .alertFirstButtonReturn
    }

    /// The program that `p` says, if it still runs.
    func take(_ p: SavedProgram) -> LeftProgram? { held.removeValue(forKey: p.id) }

    /// No tab can show it: it ends.
    func end(_ h: LeftProgram) {
        appLog.info("no tab for a program that was left: it ends")
        keeper?.drop(h.id)
        service?.end([h.id])
        h.close()
    }

    /// The windows to open. Tabs whose programs are gone (the Mac was restarted) come back as
    /// after a normal quit, `all`, or not at all.
    func windows(all: Bool) -> [SavedWindow] {
        (left?.workspace.windows ?? []).compactMap { w in
            var goesOn = w.dock.map { held[$0.id] != nil } ?? false
            var kept = w.keeping { t in
                if let p = t.program, shutAway.contains(p.id) { return false }
                let there = t.program.map { held[$0.id] != nil } ?? false
                goesOn = goesOn || there
                return there || (all && t.program?.readOnly != true)
            }
            // Nothing was going on in it any more: a window like the others.
            if !goesOn { kept?.background = nil }
            return kept
        }
    }

    /// What devices did from when `begin` asked until this carTerm answered them.
    func adopt(_ away: AwayChanges) {
        let all = { (NSApp.delegate as? AppDelegate)?.everySession ?? [] }
        for t in away.tabs {
            if let s = all().first(where: { $0.id == t.id }) {
                if let n = t.name, SavedTab.cleanedName(n) != s.givenName { s.rename(SavedTab.cleanedName(n)) }
            } else if t.new {
                held[t.id] = LeftProgram(inService: t.id)
                DeviceTabs.shared.adopt(.init(t))
            }
        }
        for s in all() where away.shut.contains(s.id) {
            if s.isLoose { DeviceTabs.shared.close(s) }
            (NSApp.delegate as? AppDelegate)?.windowControllers.first { $0.sessionControllers.contains { $0 === s } }?.close(s)
        }
    }

    /// After the windows are there.
    func windowsRestored() {
        if let q = left?.quickTerminal, let h = take(q) { QuickTerminal.shared.adopt(q, h) }
        left?.deviceTabs?.forEach(DeviceTabs.shared.adopt)
        let ctx = AppContext.shared
        for (host, list) in left?.forwards ?? [:] { if let t = ctx.target(for: host) { ctx.registry.forwards(for: t).running = list } }
        ctx.takeOver(containers: left?.containers ?? [])
        EditSync.shared.restore(left?.edits ?? [])
        held.values.forEach(end)
        held = [:]
        left = nil
        changed()
        guard attempts > 0 else { return }
        var settled = 10.0
        #if DEBUG
        if UserDefaults.standard.object(forKey: "selfTestSettled") != nil { settled = UserDefaults.standard.double(forKey: "selfTestSettled") }
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + settled) {
            MainActor.assumeIsolated { self.attempts = 0; self.changed() }
        }
    }

    // MARK: While running

    private var timer: Timer?
    private var written: (shape: [UUID?], at: ContinuousClock.Instant)?

    /// Something of what the next run would need to know may have changed: written down a
    /// second later; mere titles and directories no more than every ten.
    func changed() { schedule(1) }

    private func schedule(_ seconds: Double) {
        guard folder != nil, timer == nil, !isLeaving else { return }
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.writeDown()
            }
        }
        t.tolerance = seconds / 4
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func writeDown() {
        // Not while windows are still being opened from it.
        guard left == nil, !isLeaving else { return }
        let s = state()
        let shape = s.workspace.windows.flatMap { w in w.spaces.flatMap { [nil, nil] + $0.groups.flatMap { [nil] + $0.tabs.map { $0.program?.id } } } + [w.dock?.id] } + [s.quickTerminal?.id] + (s.deviceTabs ?? []).map { $0.tab.program?.id }
        if let w = written, w.shape == shape {
            let wait = 10 - Double((ContinuousClock.now - w.at) / .seconds(1))
            if wait > 0.5 { schedule(wait); return }
        }
        write(s)
        written = (shape, .now)
        WebAccess.shared.tellAway()
    }

    private func write(_ s: RunState) {
        do { try folder?.save(s) } catch { appLog.error("run state: \(error.localizedDescription, privacy: .public)") }
    }

    private func state(times: Bool = false) -> RunState {
        let ctx = AppContext.shared
        var s = RunState(workspace: SavedWorkspace(windows: ((NSApp.delegate as? AppDelegate)?.windowsInOrder ?? []).compactMap { $0.savedRun(times: times) }))
        s.quickTerminal = QuickTerminal.shared.savedProgram(times: times)
        s.deviceTabs = DeviceTabs.shared.saved(times: times)
        // A host edited while it is connected is there twice, with the old parameters and the
        // new: the next run knows it by the new ones.
        func isCurrent(_ t: SSHTarget) -> Bool { ctx.target(for: t.value) == t }
        s.routes = HostRoutes.all.filter { isCurrent($0.key) }.map { .init(host: $0.key.value, $0.value) }.sorted { $0.host < $1.host }
        s.forwards = Dictionary(ctx.registry.existingForwards.filter { !$0.running.isEmpty && isCurrent($0.target) }.map { ($0.target.value, $0.running) },
                                uniquingKeysWith: { a, _ in a })
        s.containers = ctx.containersStarted
        s.edits = EditSync.shared.saved
        s.attempts = attempts
        return s
    }

    /// carTerm quits, and its programs with it.
    func end() {
        timer?.invalidate()
        service?.endAll()
        keeper?.end()
        folder?.remove()
        folder = nil
    }

    // MARK: Handing over

    /// Programs would go on: there is a keeper.
    var isActive: Bool { folder != nil }
    private(set) var isLeaving = false

    /// carTerm goes, and comes back (an update, another language, `make install`): programs go
    /// on, and what their terminals show is taken along. It ends right here once that is done:
    /// on the ordinary way out AppKit closes the windows, and their programs end with them.
    /// `soon`: false when the user quits, and programs are to go on until carTerm is opened
    /// again (§23.8).
    func leave(soon: Bool = true) {
        guard !isLeaving else { return }
        isLeaving = true
        Self.goneBy(5)
        Task {
            let start = ContinuousClock.now
            await handOver(soon: soon)
            let app = NSApp.delegate as? AppDelegate
            app?.saveWorkspace()
            AppContext.shared.stopContainerEvents()
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            appLog.info("handed over after \(String(describing: ContinuousClock.now - start), privacy: .public)")
            _exit(0)
        }
    }

    private func handOver(soon: Bool) async {
        // Settle tabs closed within the undo grace period so remote sessions do not leak (§25.1).
        CenterViewController.finishClosedTabs()
        // The phones come back to the next carTerm by themselves, or stay with the service.
        let web = WebAccess.shared.leave(tabs: true)
        TerminalEngine.shared.stopReading()
        let windows = (NSApp.delegate as? AppDelegate)?.windowControllers ?? []
        let sessions = windows.flatMap(\.sessionControllers) + DeviceTabs.shared.sessions + [QuickTerminal.shared.session].compactMap { $0 }
        let shells = windows.map(\.dockShell)
        await withTaskGroup(of: Void.self) { g in
            for s in sessions { g.addTask { await s.handOver(soon: soon) } }
            for s in shells { g.addTask { await s.handOver(soon: soon) } }
        }
        keeper?.flush()
        attempts = 0
        write(state(times: true))
        if !soon { TerminalEngine.shared.closeWhatIsNotHandedOver() }
        // Once it has all of them.
        web?.close()
    }

    /// Whatever hangs: what programs printed last is with the keeper all the time (§20.5).
    nonisolated private static func goneBy(_ seconds: Double) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) { _exit(1) }
    }

    // MARK: Told to go (make install, kill)

    private var termination: DispatchSourceSignal?

    private func watchForTermination() {
        // A handler of its own: ignoring the signal would be inherited by every program
        // started from here.
        signal(SIGTERM) { _ in }
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .userInitiated))
        s.setEventHandler { @Sendable in Self.told() }
        s.resume()
        termination = s
    }

    /// On a background thread: it goes even when the main one hangs.
    nonisolated private static func told() {
        goneBy(5)
        DispatchQueue.main.async { MainActor.assumeIsolated { shared.leave() } }
    }
}

private extension RunState.DeviceTab {
    init(_ t: AwayChanges.Tab) {
        var x = SavedTab(host: t.host)
        let name = t.name.flatMap(SavedTab.cleanedName)
        if t.once != true { x.name = name }
        x.program = SavedProgram(id: t.id, fixedTitle: t.once == true ? name : nil, readOnly: t.once, once: t.once, exitStatusFile: t.status)
        self.init(tab: x, columns: t.grid?.first ?? 80, rows: t.grid?.last ?? 24)
    }
}
