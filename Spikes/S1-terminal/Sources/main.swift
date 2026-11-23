import AppKit

/// S1 spike: one window, one libghostty surface running `ssh <host>` through the exec backend.
///
/// Launch arguments (NSArgumentDomain):
///   -host <alias>        ssh alias (default: debian_NAS)
///   -remote "<command>"  optional remote command, e.g. "tmux new -A -s s1"
///   -input "<text>"      typed into the terminal after start ("\n" = Enter)
///   -log <path>          event log file
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var surfaceView: TerminalSurfaceView?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        GhosttyRuntime.shared.start()
        guard let app = GhosttyRuntime.shared.app else { return }

        let host = UserDefaults.standard.string(forKey: "host") ?? "debian_NAS"
        let remote = UserDefaults.standard.string(forKey: "remote")
        // -cmd overrides the whole command line (debugging the exec backend).
        let command = UserDefaults.standard.string(forKey: "cmd")
            ?? SSHCommand.terminal(host: host, remoteCommand: remote)

        // -input "<text>": typed into the pty after start (S3 automation); "\n" = Enter.
        let input = UserDefaults.standard.string(forKey: "input")?
            .replacingOccurrences(of: "\\n", with: "\n")
        let view = TerminalSurfaceView(app: app, command: command, initialInput: input)
        view.autoresizingMask = [.width, .height]
        surfaceView = view

        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        w.title = "carTerm S1 — \(host)"
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.center()
        w.contentView = view
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(view)
        window = w

        view.onTitle = { [weak w] t in w?.title = t }
        view.onPwd = { [weak w] p in w?.subtitle = "PWD: \(p)" }

        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowWillClose(_ notification: Notification) {
        surfaceView?.free()
        surfaceView = nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        surfaceView?.free()
        EventLog.log("app", "terminate")
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit carTerm S1", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy", action: #selector(TerminalSurfaceView.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(TerminalSurfaceView.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
