#if DEBUG
import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// `-selfTest onServer -selfTestAgentSSHFile <config with there> -selfTestServerHome <a folder
/// there>` (technical-design.md §23.7): programs that a server keeps, on a real Linux server but
/// nowhere near its user's own home. `-selfTestPhase leave` puts the program there, loses the
/// connection and quits as a user does; `back` (with `-selfTestRestorePhase check`, which keeps
/// the windows that the first run saved) finds the tabs, closes them and takes all away.
extension DebugDesignTests {
    /// The numbers that a counting program has printed: which are missing, which are twice.
    static func counted(_ text: String) -> String {
        let n = text.split(whereSeparator: \.isNewline).compactMap { $0.hasPrefix("n") && $0.hasSuffix(".") ? Int($0.dropFirst().dropLast()) : nil }
        guard let a = n.first, let b = n.last else { return "none" }
        let gaps = zip(n, n.dropFirst()).filter { $1 != $0 + 1 }.map { "\($0)→\($1)" }
        return "\(a)…\(b), gaps \(gaps.count)\(gaps.isEmpty ? "" : " \(gaps.prefix(5))")"
    }
    static func onServer(_ c: MainWindowController) async {
        let center = c.centerForTests, w = place(c, NSSize(width: 1100, height: 640)), servers = ServerPrograms.shared
        guard let home = UserDefaults.standard.string(forKey: "selfTestServerHome"), let t = AppContext.shared.target(for: "there") else { return log("no server given") }
        func until(_ what: String, _ seconds: Double = 12, _ f: () -> Bool) async {
            let from = Date()
            while !f(), Date().timeIntervalSince(from) < seconds { await pause(0.1) }
            log("\(what): \(f()), after \(String(format: "%.1f", Date().timeIntervalSince(from))) s")
        }
        func open() async -> SessionViewController? {
            c.connect(to: t)
            let s = center.active
            await until("connected", 20) { s?.stateText == L("已连接") }
            return s
        }
        func text(_ s: SessionViewController?) -> String { s?.surfaceForTests?.text(history: true) ?? "" }
        func count(_ s: SessionViewController?) -> String { counted(text(s)) }
        func kept() async -> String {
            await servers.refresh(t)
            return "\((servers.found[t]?.terminals ?? []).map { "\($0.program)\($0.shown ? "" : " unseen")\($0.ended ? " ended" : "")" })"
        }

        if UserDefaults.standard.string(forKey: "selfTestPhase") == "leave" {
            // Nothing is there yet: the usual shell. The program is put there when the user says
            // so (§23.12), as the sheet does it.
            let plain = await open()
            Hub.shared.set(t.value)
            let why = await servers.setUp(t, in: w)
            if let why, !why.isEmpty { log("not put there: \(why)") }
            await until("put there", 30) { servers.found[t]?.build.isEmpty == false }
            log("first tab kept: \(plain?.isOnServer == true); \(servers.found[t]?.version ?? "") \(servers.found[t]?.machine ?? "") ends all: \(servers.found[t]?.endsAll == true)")
            let counting = await open()
            await until("second tab kept") { counting?.isOnServer == true }
            await until("welcome") { text(counting).contains("$") }
            counting?.typeInTerminal("clear; i=0; while :; do echo \"n$i.\"; i=$((i+1)); sleep 0.02; done", focus: false)
            let file = await open()
            await pause(0.6)
            file?.typeInTerminal("less /etc/services", focus: false); await pause(0.8)
            log("on the server: \(await kept())")
            await picture(w, "there")
            // The connection goes, for all tabs at once.
            if let x = SSHCommandLine.closeMaster(t, controlPath: AppContext.shared.controlPath) { _ = await ProcessSSHRunner().run(x) }
            await until("lost") { counting?.stateText != L("已连接") }
            await pause(1)
            log("while it is away: bar “\(counting?.barMessageForTests ?? "")”")
            if counting?.stateText != L("已连接") { counting?.reconnect() }
            await until("connected again", 25) { counting?.stateText == L("已连接") && text(counting).contains("n5.") }
            if file?.stateText != L("已连接") { file?.reconnect() }
            await until("the other one again", 25) { text(file).contains("tcpmux") || text(file).contains("services") }
            await pause(1)
            log("counted \(count(counting)); times \(counting?.gutterForTests ?? "")")
            log("on the server: \(await kept())")
            await picture(w, "again")
            log("quitting")
            NSApp.terminate(nil)
            return await pause(8)
        }

        await until("tabs", 20) { center.sessions.count { $0.stateText == L("已连接") } == 3 }
        await pause(2)
        log("tabs \(center.sessions.map { "\($0.tabTitle)\($0.isOnServer ? " kept" : "")" })")
        guard let counting = center.sessions.first(where: { text($0).contains("n5.") }) else { return log("not there") }
        center.select(counting.id)
        log("counted \(count(counting))")
        await pause(1)
        log("a second later \(count(counting))")
        await picture(w, "back")
        log("on the server: \(await kept())")
        // Another one takes it: this one says so, and closing it ends nothing.
        let id = counting.id.uuidString.lowercased()
        let other = Process()
        let x = SSHCommandLine.exec(t, controlPath: AppContext.shared.controlPath, command: ServerService.shell(id: id, again: true).line)
        other.executableURL = URL(fileURLWithPath: x.executable)
        other.arguments = ["-tt"] + x.arguments.filter { $0 != "-T" }
        other.standardOutput = FileHandle.nullDevice; other.standardError = FileHandle.nullDevice
        let hold = Pipe(); other.standardInput = hold
        try? other.run()
        await until("taken") { counting.barMessageForTests != nil }
        log("bar “\(counting.barMessageForTests ?? "")”")
        await picture(w, "taken")
        center.closeTab(counting.id); await pause(1)
        log("closed here: \(await kept())")
        other.terminate(); await pause(1)
        log("left there: \(servers.left(on: t).map(\.its.title)) of \(await kept())")
        c.centerForTests.openTab(t, onServer: counting.id, keeper: t)
        await until("taken up from the list") { text(center.active).contains("n5.") }
        log("counted \(count(center.active))")
        center.closeTab(); await pause(1.5)
        log("closed: \(await kept())")
        log("taken away: \(await servers.remove(from: t) ?? "yes")")
        let r = await ProcessSSHRunner().run(SSHCommandLine.exec(t, controlPath: AppContext.shared.controlPath, command: "ls -A \(home); ps -u $USER -o args= | grep -c '[c]arterm-service'"))
        log("what is left in that home: \(r.stdout.split(separator: "\n").joined(separator: ", "))")
        for s in center.sessions { center.closeTab(s.id) }
        Hub.shared.set(nil)
    }
}
#endif
