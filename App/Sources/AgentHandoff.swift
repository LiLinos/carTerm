import AppKit
import SessionCore
import TerminalEngine

/// ⌘L (technical-design.md §14.8): what is selected in a terminal, or the last command's
/// output, goes into the input of the agent used last, with where it comes from. Nothing is
/// sent: the user writes the question below it.
@MainActor
enum AgentHandoff {
    /// `what` nil: there is nothing to give. `source`: the tab it is from, if it is one.
    static func give(_ what: Handoff?, from source: SessionViewController?, in w: NSWindow?) {
        guard let app = NSApp.delegate as? AppDelegate, let here = w?.windowController as? MainWindowController ?? app.frontWindowController else { return }
        guard let what else {
            NSSound.beep()
            here.say(L("没有选中内容，也没有找到上一条命令的输出"), for: 3)
            return
        }
        Task {
            // With the panels hidden nobody keeps asking a server where the tab is.
            async let directory = source?.directoryNow()
            let to = await agent(besides: source, near: here)
            var what = what
            if let d = await directory { what.directory = d }
            guard let to else {
                QuickPick.copy(what.prompt)
                here.say(L("没有找到正在运行的 agent，内容已拷贝，可以自己粘贴"), for: 5)
                return
            }
            app.show(to)
            let there = to.view.window?.windowController as? MainWindowController ?? here
            // What is pasted now might be taken for the answer to its question.
            if to.programStatus?.state == .blocked {
                QuickPick.copy(what.prompt)
                there.say(L("它在等你回答。内容已拷贝，答完后按 ⌘V 粘贴"), for: 6)
                return
            }
            to.liveSurface?.paste(what.prompt)
            to.liveSurface?.focus()
            appLog.info("handed \(what.text.count) characters from \(what.place, privacy: .public) to \(to.tabTitle, privacy: .public)")
            guard to !== source else { return }
            there.say(ShortcutCenter.shared.display("menu.showPreviousTab:").map { L("已放进输入框，按 \($0) 回到刚才的标签页") } ?? L("已放进输入框"), for: 4)
        }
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
        if let sel = surface.selection, !sel.text.allSatisfy(\.isWhitespace) {
            h.text = sel.text
            if !surface.isAlternateScreen, let row = sel.row, let top = surface.position?.top, let c = commandLine(above: top + row) {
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

    @objc func handToAgent(_ sender: Any?) { AgentHandoff.give(handoff, from: self, in: view.window) }
}
