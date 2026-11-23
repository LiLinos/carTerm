import AppKit
import SSHControl
import TerminalEngine
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [TerminalWindowController] = []
    private var preferencesWindow: PreferencesWindowController?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        NSApp.mainMenu = MainMenu.build()
        AppContext.shared.start()
        TerminalEngine.shared.onAppAction = { [weak self] action in
            switch action {
            case .quit: NSApp.terminate(nil)
            case .newWindow: self?.newWindow(nil)
            }
        }
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        newWindow(nil)
        // `open -a CarTerm --args -connect <alias>` connects the first window right away.
        if let alias = UserDefaults.standard.string(forKey: "connect"), let t = try? SSHTarget(alias) {
            windows.last?.connect(to: t)
        }
        // Debug aid: `-snapshot <png> [-snapshotDelay s]` renders the window's content.
        if let path = UserDefaults.standard.string(forKey: "snapshot") {
            let delay = UserDefaults.standard.double(forKey: "snapshotDelay")
            DispatchQueue.main.asyncAfter(deadline: .now() + (delay > 0 ? delay : 2)) {
                MainActor.assumeIsolated { Self.snapshot(to: path) }
            }
        }
    }

    static func snapshot(to path: String) {
        guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow(nil) }
        return true
    }

    /// Close the masters we used (§5.3) before exiting; bounded so quit never hangs.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        isTerminating = true
        for w in windows { w.closeSession() }
        Task { @MainActor in
            let closing = Task { await AppContext.shared.registry.closeAllMasters() }
            let timeout = Task { try? await Task.sleep(for: .seconds(2)) }
            _ = await (closing.value, timeout.value)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: Windows and tabs

    @discardableResult
    func makeWindow() -> TerminalWindowController {
        let wc = TerminalWindowController()
        wc.onClose = { [weak self, weak wc] in
            self?.windows.removeAll { $0 === wc }
        }
        windows.append(wc)
        return wc
    }

    @objc func newWindow(_ sender: Any?) {
        let wc = makeWindow()
        wc.window?.tabbingMode = .disallowed
        wc.showWindow(nil)
        wc.window?.tabbingMode = .automatic
    }

    /// New tab next to `source` (or the key window); connects to `target` if given,
    /// otherwise to the source tab's host.
    func newTab(from source: TerminalWindowController?, target: SSHTarget? = nil) {
        let src = source ?? keyWindowController
        let wc = makeWindow()
        if let srcWindow = src?.window, let w = wc.window {
            srcWindow.addTabbedWindow(w, ordered: .above)
            w.makeKeyAndOrderFront(nil)
        } else {
            wc.showWindow(nil)
        }
        if let t = target ?? src?.sessionTarget {
            wc.connect(to: t)
        }
    }

    /// Native tab bar "+" button and Cmd+T.
    @objc func newWindowForTab(_ sender: Any?) {
        newTab(from: keyWindowController)
    }

    @objc func newTab(_ sender: Any?) {
        newTab(from: keyWindowController)
    }

    var keyWindowController: TerminalWindowController? {
        NSApp.keyWindow?.windowController as? TerminalWindowController
            ?? NSApp.mainWindow?.windowController as? TerminalWindowController
    }

    @objc func showPreferences(_ sender: Any?) {
        if preferencesWindow == nil { preferencesWindow = PreferencesWindowController() }
        preferencesWindow?.showWindow(nil)
        preferencesWindow?.window?.makeKeyAndOrderFront(nil)
    }
}
