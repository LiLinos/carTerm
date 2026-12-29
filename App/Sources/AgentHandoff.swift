import AppKit
import SessionCore
import TerminalEngine

/// ⌘L (technical-design.md §14.8): what is selected in a terminal, or the last command's
/// output, goes into the input of the agent used last, with where it comes from and what the
/// user says to it. Several can be collected first. Nothing is sent: that is the user's Return.
@MainActor
enum AgentHandoff {
    /// Collected and not given yet, in this run of carTerm.
    private(set) static var pile: [(id: UUID, what: Handoff)] = []
    private(set) static weak var card: HandoffCard?

    /// ⌘L. `what` nil: there is nothing to give; `source`: the tab it is from, if it is one.
    /// `selected`: its rows on the screen.
    static func ask(_ what: Handoff?, selected: ClosedRange<Int>?, isSelection: Bool, from source: SessionViewController?, over surface: TerminalSurface, in container: NSView) {
        // What has been collected is what is meant now, unless something else is selected.
        let what = pile.contains { $0.what.text == what?.text } || !pile.isEmpty && !isSelection ? nil : what
        guard what != nil || !pile.isEmpty else {
            NSSound.beep()
            (container.window?.windowController as? MainWindowController)?.say(L("没有选中内容，也没有找到上一条命令的输出"), for: 3)
            return
        }
        // Selected anew with the card open: the words that are there already stay.
        let typed = card?.superview === container ? card?.comment : nil
        card?.close(focusing: false)
        let c = HandoffCard(what, from: source, surface: surface)
        c.comment = typed ?? ""
        c.place(in: container, at: selected)
        card = c
    }

    /// `directory`: where the tab is, once its server has said so.
    static func collect(_ what: Handoff, directory: Task<String?, Never>?) {
        let id = UUID()
        pile.append((id, what))
        Task {
            guard let d = await directory?.value, let i = pile.firstIndex(where: { $0.id == id }) else { return }
            pile[i].what.directory = d
        }
    }

    static func drop(_ id: UUID) { pile.removeAll { $0.id == id } }

    /// All that was collected, and `what` after it.
    static func giveAll(and what: Handoff?, directory: Task<String?, Never>?, from source: SessionViewController?, in w: NSWindow?) {
        var all = pile.map(\.what)
        pile = []
        Task {
            if var what {
                if let d = await directory?.value { what.directory = d }
                all.append(what)
            }
            // Collected things alone are for whatever agent is in front, this tab's too.
            await give(all, from: source, besides: what == nil ? nil : source, in: w)
        }
    }

    private static func give(_ all: [Handoff], from source: SessionViewController?, besides: SessionViewController?, in w: NSWindow?) async {
        guard !all.isEmpty, let app = NSApp.delegate as? AppDelegate, let here = w?.windowController as? MainWindowController ?? app.frontWindowController else { return }
        let prompt = Handoff.prompt(all), to = await agent(besides: besides, near: here)
        guard let to else {
            QuickPick.copy(prompt)
            here.say(L("没有找到正在运行的 agent，内容已拷贝，可以自己粘贴"), for: 5)
            return
        }
        app.show(to)
        let there = to.view.window?.windowController as? MainWindowController ?? here
        // What is pasted now might be taken for the answer to its question.
        if to.programStatus?.state == .blocked {
            QuickPick.copy(prompt)
            there.say(L("它在等你回答。内容已拷贝，答完后按 ⌘V 粘贴"), for: 6)
            return
        }
        to.liveSurface?.paste(prompt)
        to.liveSurface?.focus()
        appLog.info("handed \(prompt.count) characters in \(all.count) from \(all[0].place, privacy: .public) to \(to.tabTitle, privacy: .public)")
        guard to !== source else { return }
        there.say(ShortcutCenter.shared.display("menu.showPreviousTab:").map { L("已放进输入框，按 \($0) 回到刚才的标签页") } ?? L("已放进输入框"), for: 4)
    }

    /// The tab whose agent it goes to: in the workspace in front before the others, the one
    /// used last before that; the source itself only when there is no other.
    private static func agent(besides source: SessionViewController?, near: MainWindowController) async -> SessionViewController? {
        guard let app = NSApp.delegate as? AppDelegate else { return nil }
        let here = Set(near.sessionsInFront.map(\.id)), window = Set(near.sessionControllers.map(\.id))
        func rank(_ s: SessionViewController) -> (Int, Int) {
            (s === source ? 3 : here.contains(s.id) ? 0 : window.contains(s.id) ? 1 : 2, app.recency(of: s.id))
        }
        for s in app.allSessions.filter(\.seemsToRunAgent).sorted(by: { rank($0) < rank($1) }) {
            // Asked again: it may have ended since, and then a shell would get the text. A
            // server that does not answer in time leaves the program's own word for it.
            let p = await s.foregroundProgram()
            if p.map({ AgentPrograms.isOne($0.name, args: $0.args) }) == true || p?.atPrompt != true && s.reportsAgent { return s }
        }
        return nil
    }
}

extension SessionViewController {
    /// An agent runs here by its own word (§5.9); `done` and `error` stay when it has ended.
    var reportsAgent: Bool {
        guard let r = (tmuxActive ?? self).programStatus, r.app.map({ AgentPrograms.isOne($0) }) == true else { return false }
        return [.idle, .working, .blocked].contains(r.state)
    }

    /// By what is known without asking a server.
    var seemsToRunAgent: Bool {
        let s = tmuxActive ?? self
        guard s.isRunning, s.editingFile == nil else { return false }
        // A command the tab was opened with runs within its shell: then the program's own word.
        if s.isLocal, !s.isTmux { return s.liveSurface?.foregroundProcess.map { AgentPrograms.isOne($0.name, args: $0.args) } == true || !s.isAtPrompt && s.reportsAgent }
        return s.lastSeenAgent || s.programStatus?.app.map { AgentPrograms.isOne($0) } == true
    }

    /// Where a server's tab is, unless its shell or tmux says so by itself; nil: not known
    /// better than `currentDirectory` does.
    func directoryNow() async -> String? {
        let s = tmuxActive ?? self
        guard !s.isLocal, !s.isTmux, !s.reportsDirectory else { return nil }
        return await s.foregroundProgram()?.directory
    }

    /// What ⌘L gives: the selection, or else the last command's output.
    var handoff: Handoff? {
        if let p = tmuxActive { return p.handoff }
        guard let surface = liveSurface else { return nil }
        var h = Handoff(place: displayName, directory: currentDirectory.map { isLocal ? Self.shortPath($0) : $0 }, text: "",
                        tab: String((tmuxHost ?? self).id.uuidString.prefix(8)))
        h.file = diff?.file
        h.directory = h.directory ?? diff?.root
        if let sel = surface.selectedPiece {
            h.text = sel.text
            if let d = sel.diff {
                h.file = d.file ?? h.file
                h.line = h.file == nil ? nil : d.line
            }
            if !surface.isAlternateScreen, let row = sel.rows?.lowerBound, let top = surface.position?.top, let c = commandLine(above: top + row) {
                (h.command, h.code, h.seconds) = (c.command, c.code, c.seconds)
            }
            return h
        }
        guard !surface.isAlternateScreen, let f = surface.lastOutput() else { return nil }
        h.text = f.text
        if let c = commandLine(on: f.command) { (h.command, h.code, h.seconds) = (c.command, c.code, c.seconds) }
        else { h.command = f.command.isEmpty ? nil : Handoff.withoutPrompt(f.command) }
        return h
    }

    @objc func handToAgent(_ sender: Any?) {
        let s = tmuxActive ?? self
        guard let surface = s.liveSurface else { return }
        let sel = surface.selectedPiece
        AgentHandoff.ask(handoff, selected: sel?.rows, isSelection: sel != nil, from: self, over: surface, in: s.view)
    }
}

extension TerminalSurface {
    /// What is selected, the rows of the screen it is on, and where it is in the diff it is of.
    var selectedPiece: (text: String, rows: ClosedRange<Int>?, diff: (file: String?, line: Int)?)? {
        guard let s = selection, !s.text.allSatisfy(\.isWhitespace) else { return nil }
        guard let row = s.row, let last = s.last, last >= row else { return (s.text, nil, nil) }
        let seen = (0..<rowMetrics.rows).map(visibleRow), goesOn = visibleWraps(seen)
        var lines: [String] = []
        for i in 0...min(row, seen.count - 1) {
            if i > 0, goesOn[i - 1] { lines[lines.count - 1] += seen[i] } else { lines.append(seen[i]) }
        }
        return (s.text, row...last, DiffPlace.find(lines))
    }
}
