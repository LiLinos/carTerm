#if DEBUG
import AppKit
import SessionCore
import TerminalEngine

/// The user's scripts in the window (technical-design.md §24.6).
extension DebugDesignTests {
    /// `-selfTest scripts`: a file that was put into the folder waits; allowed, its command is in
    /// the menu, in the palette and among the shortcuts, and a trigger runs it.
    static func scripts(_ c: MainWindowController) async {
        let window = place(c, NSSize(width: 1000, height: 640)), fm = FileManager.default
        await AgentService.shared.readyForTests()
        if c.activeSession == nil { c.centerForTests.openTab(nil); await pause(1) }
        let all = Scripts.shared, folder = all.folder
        guard folder.hasSuffix("scripts-debug") else { log("not the folder of a test: \(folder)"); return }
        try? fm.removeItem(atPath: folder)
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: folder) }
        let name = "开始处理线上告警"   // l10n: ignore
        let text = """
        local c = require "carterm"
        c.command("\(name)", function(tab, text)
          local t = c.open { name = "alerts", cwd = "/tmp", run = "echo is-$((40 + 2))" }
          t:wait { text = "is-42", timeout = 10 }
          c.log("ran in", tab and tab.title, text)
        end)
        c.command("fails", function() error("nothing there") end)
        """
        func write(_ name: String, _ s: String) { try? s.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8) }
        func until(_ what: String, _ yes: () -> Bool) async {
            let t = Date()
            for _ in 0..<160 where !yes() { await pause(0.1) }
            log("\(what): \(yes() ? String(format: "after %.1f s", Date().timeIntervalSince(t)) : "NOT SO")")
        }
        write("alerts.lua", text)
        write("nightly-backup-of-all-databases.lua", "local c = require 'carterm'\nc.command('备份全部数据库', function() end)\nc.every(3600, function() end)")   // l10n: ignore
        write("broken.lua", "local c = require 'carterm'\nc.command('x', function()\n  c.log('no end'\nend)")
        await until("three that wait") { all.all.filter { $0.state == .new }.count == 3 }
        let p = PreferencesWindowController(), settings = p.window!
        settings.orderFront(nil)
        p.select(.scripts)
        await pause(0.8)
        await picture(settings, "scripts-new")
        all.all.forEach(all.allow)
        await until("their commands") { all.commands.count == 3 }
        await until("what is wrong with one") { all.all.contains { $0.file == "broken.lua" && $0.error != nil } }
        await pause(0.4)
        await picture(settings, "scripts-on")
        settings.close()
        log("menu: \(all.menuItem.isHidden ? "hidden" : all.menuItem.submenu?.items.map(\.title).joined(separator: ", ") ?? "-")")
        log("shortcuts: \(ShortcutCenter.shared.scripts.map(\.title).joined(separator: ", "))")
        // By the palette, with the tab in front.
        window.makeKeyAndOrderFront(nil)
        c.showCommandPalette(nil)
        CommandPalette.shared.typeForTests("告警")   // l10n: ignore
        await pause(0.4)
        log("palette: \(CommandPalette.shared.shownForTests.prefix(3).map { "\($0.kind) \($0.title)" }.joined(separator: " | "))")
        
        let before = c.sessionControllers.count
        CommandPalette.shared.runSelectedForTests()
        await until("a tab that it has opened") { c.sessionControllers.count > before }
        func out() async -> String {
            var s: String?
            all.log { s = $0 }
            for _ in 0..<40 where s == nil { await pause(0.05) }
            return s ?? ""
        }
        var said = ""
        for _ in 0..<60 { said = await out(); if said.contains("ran in") { break }; await pause(0.2) }
        log("its output: \(said.split(separator: "\n").map(String.init).joined(separator: " / "))")
        // By a trigger, which gives it the line.
        let ctx = AppContext.shared, had = ctx.settings.triggers
        defer { if let had { ctx.updateTriggers(had) } else { ctx.settings.triggers = nil } }
        ctx.updateTriggers([Trigger(name: "t", pattern: "ALERT .*", run: "alerts.lua/" + name)])
        guard let s = c.sessionControllers.first else { return }
        c.select(s)
        await pause(0.5)
        s.liveSurface?.typeText("echo AL''ERT disk full; echo AL''ERT twice")
        TerminalKey("enter").map { s.liveSurface?.press($0) }
        for _ in 0..<60 { said = await out(); if said.contains("disk full") { break }; await pause(0.2) }
        log("its output: \(said.split(separator: "\n").last ?? "")")
        log("by a trigger: \(said.contains("ALERT disk full")), and not twice: \(!said.contains("ALERT twice"))")
        TriggersEditor.present(in: window)
        await pause(0.6)
        if let e = TriggersEditor.currentForTests { await picture(e.sheetForTests, "scripts-trigger"); e.closeForTests() }
        // A shortcut of its own.
        let e = ShortcutCenter.shared.scripts[0]
        var map = ctx.settings.shortcuts
        map.set(KeyCombo("7", command: true, control: true), for: e.id, default: nil)
        ctx.updateShortcuts(map)
        log("its key in the menu: \(all.menuItem.submenu?.items.first.map(CommandPalette.shortcut) ?? "-")")
        map.reset(e.id)
        ctx.updateShortcuts(map)
        // Switched off, and removed.
        all.set(all.all[0], on: false)
        await until("one that is off") { all.all.first?.state == .off && all.commands.count == 1 }
        all.all.forEach(all.remove)
        await until("none") { all.all.isEmpty && all.menuItem.isHidden }
    }
}
#endif
