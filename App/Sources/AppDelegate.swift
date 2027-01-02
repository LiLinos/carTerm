import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [MainWindowController] = []
    private var preferencesWindow: PreferencesWindowController?
    var preferences: PreferencesWindowController? { preferencesWindow }
    /// What other apps asked for before this launch had a window (FromOutside.swift).
    var fromOutside: [URL] = []
    private(set) var hasStarted = false
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Tabs live inside the window (custom tab strip), not in macOS window tabs.
        NSWindow.allowsAutomaticWindowTabbing = false
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "selfTestNoActivate") { TerminalEngine.keyWindowNotRequiredForTests = true }
        #endif
        AutoReconnect.shared.start()
        Hub.shared.start()
        AllTabs.shared.start()
        let menu = MainMenu.build()
        NSApp.mainMenu = menu
        // The menu as built holds the default shortcuts (§16.2); the terminal's configuration,
        // written in start(), needs to know which of them were changed.
        ShortcutCenter.shared.install(menu: menu)
        AppContext.shared.start()
        ShortcutCenter.shared.applyToMenu()
        Scripts.shared.fitMenu()
        TerminalEngine.shared.onAppAction = { [weak self] action in
            switch action {
            case .quit: NSApp.terminate(nil)
            case .newWindow: self?.newWindow(nil)
            }
        }
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        var updates = !DemoMode.isOn
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTestPhase") == "update" { updates = true }
        ServerService.homeForTests = UserDefaults.standard.string(forKey: "selfTestServerHome")
        #endif
        if updates, let u = AppContext.shared.updater {
            u.onWaiting = { MainMenu.showUpdate($0) }
            u.start()
        }
        let connectArg = UserDefaults.standard.string(forKey: "connect")
        if !restoreWorkspace(connecting: connectArg != nil) {
            openWindow(withLocalTab: connectArg == nil && fromOutside.isEmpty)
            // Nothing to restore: the shared panel settings, and maximised if it quit that way.
            windows.last?.applyLaunchZoom()
        }
        // The tabs are there: a phone that looks at one of them finds it again (§21).
        WebAccess.shared.startIfOn()
        // `open -a CarTerm --args -connect <alias>` connects the first window right away.
        if let alias = connectArg, let t = AppContext.shared.target(for: alias) {
            windows.last?.connect(to: t)

            #if DEBUG
            if UserDefaults.standard.string(forKey: "selfTest") == "termDrop" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTerminalDrop() } }
                }
            }
            if UserDefaults.standard.string(forKey: "selfTest") == "editor" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { Task { await self.windows.last?.selfTestEditor() } }
                }
            }
            if UserDefaults.standard.string(forKey: "selfTest") == "load" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { Task { await self.windows.last?.selfTestLoad() } }
                }
            }
            if UserDefaults.standard.string(forKey: "selfTest") == "forwards" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { Task { await self.windows.last?.selfTestForwards() } }
                }
            }
            if UserDefaults.standard.string(forKey: "selfTest") == "files" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFiles(root: "/tmp/carterm-filestest") } }
                }
            }
            if UserDefaults.standard.string(forKey: "selfTest") == "dragMove" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    MainActor.assumeIsolated { Task { await self.windows.last?.selfTestDragMove() } }
                }
            }
            #endif
            if let path = UserDefaults.standard.string(forKey: "editFile") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { self.windows.last?.debugEdit(path) }
                }
            }
        }
        NSApp.servicesProvider = self
        hasStarted = true
        take(fromOutside)
        fromOutside = []
        if UserDefaults.standard.bool(forKey: "diag") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { self.diagnoseLayout() }
            }
        }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTest") == "quit" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                MainActor.assumeIsolated {
                    appLog.info("SELFTEST quit requested")
                    NSApp.terminate(nil)
                }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "files", connectArg == nil,
           let dir = UserDefaults.standard.string(forKey: "selfTestDir") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFiles(root: dir) } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "layout", let dir = UserDefaults.standard.string(forKey: "selfTestDir") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestLayout(dir: dir) } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "containerMount" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestContainerMount() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "containerEvents" {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestContainerEvents() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "containerFiles" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestContainerFiles() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "container" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestContainer() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "tmux" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTmux() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "hscroll" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestHorizontalScroll() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "panelState" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPanelState() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "agentTabs" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestAgentTabs() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "macServer" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestMacServer() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "mcpFixes" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestMCPFixes() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "hostSheet" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestHostSheet() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "altAddress" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestAltAddress() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "treeColumns" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTreeColumns() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "agentConnect" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestAgentConnect() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "schemeReports" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSchemeReports() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "perf" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPerf() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "probeCost" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestProbeCost() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "terminalTransfer" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTerminalTransfer() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "sudoEdit" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSudoEdit() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "programStatus" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestProgramStatus() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "tabCommands" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTabCommands() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "backgroundLine" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestBackgroundLine() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "sftpInstall" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSFTPInstall() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "git" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestGit() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "layout" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestLayout() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "profiles" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestProfiles() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "triggers" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTriggers() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "configEdit" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestConfigEdit() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "menuKeys" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestMenuKeys() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "settingsTabs" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSettingsTabs() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "sessionGear" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSessionGear() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "palette" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPalette() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "restore" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.selfTestRestore() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "clickrules" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestClickRules() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "cmdclick" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestCommandClick() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "longcmd" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestLongCommand() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "swipe" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSwipe() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "places" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPlaces() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "dialogs" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestDialogs() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "language" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestLanguage() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "connectionProxy" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestConnectionProxy() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "appearance" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestAppearance() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "settingsPictures" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSettingsPictures() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "screenshots" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestScreenshots() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "plusButton" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPlusButton() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "whereAmI" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestWhereAmI() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "filesBatchD" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFilesBatchD() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "filesBatchC" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFilesBatchC() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "filesBatchB" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFilesBatchB() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "keyboardStays" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestKeyboardStays() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "paneFocus" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPaneFocus() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "memoryCase" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestMemoryCase() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "quickTerminal" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestQuickTerminal() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "keyLogin" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestKeyLogin() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "terminalUpload" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTerminalUpload() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "autoReconnect" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestAutoReconnect() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "loopbackLink" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestLoopbackLink() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "reopenTab" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestReopenTab() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "pathPaste" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPathPaste() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "filesBatchA" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFilesBatchA() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "openRules" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestOpenRules() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "tabState" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTabState() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "resizeStress" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestResizeStress() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "filesUX" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFilesUX() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "gutterShowcase" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestGutterShowcase() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "colourShowcase" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestColourShowcase() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "keyHarness" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestKeyHarness() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "hostIO" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestHostIO() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "dragHarness" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestDragHarness() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "zoomLayout" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestZoomLayout() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "shot",
           let shot = UserDefaults.standard.string(forKey: "selfTestShot") {
            // Snapshot of the main window's layout, then quit on its own (a second copy of
            // the app must not linger next to the author's).
            let delay = UserDefaults.standard.double(forKey: "selfTestDelay")
            DispatchQueue.main.asyncAfter(deadline: .now() + (delay > 0 ? delay : 4)) {
                MainActor.assumeIsolated {
                    if let w = self.windows.last?.window, let v = w.contentView?.superview,
                       let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot))
                        appLog.info("SELFTEST shot written: \(NSStringFromRect(w.frame), privacy: .public)")
                    }
                    NSApp.terminate(nil)
                }
            }
        }
        if let name = UserDefaults.standard.string(forKey: "selfTest"), let run = DebugDesignTests.all[name] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { if let w = self.windows.last { Task { await run(w); NSApp.terminate(nil) } } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "agentSetup" {
            // Opens settings and the agent setup window and logs their frames (for
            // screencapture -R). Read-only: runs `claude mcp get` at most.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    self.showPreferences(nil)
                    AgentSetupWindowController.show()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        MainActor.assumeIsolated {
                            for w in NSApp.windows where w.isVisible {
                                appLog.info("SELFTEST window \(w.title, privacy: .public) frame \(NSStringFromRect(w.frame), privacy: .public)")
                            }
                            // Layout check only: cacheDisplay can hide stale layers.
                            if let shot = UserDefaults.standard.string(forKey: "selfTestShot"),
                               let view = NSApp.windows.first(where: { $0.title == L("接入 agent") })?.contentView?.superview {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                                    view.cacheDisplay(in: view.bounds, to: rep)
                                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot))
                                    appLog.info("SELFTEST agentSetup shot written")
                                }
                            }
                        }
                    }
                }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "collapse" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestCollapse() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "dividers" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestDividers() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "titlebar" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTitlebar() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "follow" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestFollow() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "headers" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestHeaders() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "badges" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestBadges() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "prompt" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPrompt() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "treeKeep",
           let dir = UserDefaults.standard.string(forKey: "selfTestDir") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestTreeKeep(in: dir) } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "search" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestSearch() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "paste" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPaste() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "color" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestColor() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "quick" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestQuick() } }
            }
        }
        if UserDefaults.standard.string(forKey: "selfTest") == "panel" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { Task { await self.windows.last?.selfTestPanel() } }
            }
        }
        #endif
        // Debug aid: `-sendText <text>` sends through the sender to the current tab.
        if let text = UserDefaults.standard.string(forKey: "sendText") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    let n = self.windows.last?.debugSend(text) ?? 0
                    appLog.info("DIAG sendText delivered to \(n) session(s)")
                }
            }
        }
        // Debug aid: `-snapshot <png> [-snapshotDelay s]` renders the window's content.
        if let path = UserDefaults.standard.string(forKey: "snapshot") {
            let delay = UserDefaults.standard.double(forKey: "snapshotDelay")
            DispatchQueue.main.asyncAfter(deadline: .now() + (delay > 0 ? delay : 2)) {
                MainActor.assumeIsolated { Self.snapshot(to: path) }
            }
        }
    }

    /// Debug aid (`-diag`): zoom the window and log what limits its size.
    func diagnoseLayout() {
        guard let w = windows.last?.window, let screen = w.screen else { return }
        func dump(_ tag: String) {
            let split = w.contentView?.subviews.first as? NSSplitView
            let widths = split?.subviews.map { Int($0.frame.width) } ?? []
            appLog.info("DIAG \(tag, privacy: .public): frame=\(NSStringFromRect(w.frame), privacy: .public) visible=\(NSStringFromRect(screen.visibleFrame), privacy: .public) contentMax=\(NSStringFromSize(w.contentMaxSize), privacy: .public) maxSize=\(NSStringFromSize(w.maxSize), privacy: .public) panes=\(widths, privacy: .public)")
        }
        dump("before")
        w.zoom(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                dump("zoomed")
                if let cv = w.contentView {
                    let fit = cv.fittingSize
                    appLog.info("DIAG fitting=\(NSStringFromSize(fit), privacy: .public)")
                }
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
        if !flag { if let w = BackgroundWindows.shared.all.first { BackgroundWindows.shared.bringBack(w) } else { newWindow(nil) } }
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { BackgroundWindows.shared.dockMenu }

    /// Close the masters we used (§5.3) before exiting; bounded so quit never hangs.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        // Coming back in a moment, as a new version or in another language: programs go on
        // (§20). Not from here, though: what a terminal shows is asked of it, and that takes
        // the main run loop, which `terminateLater` does not give (see closeAllMastersForQuit).
        if comesBack, KeptPrograms.shared.isActive {
            if !KeptPrograms.shared.isLeaving, mayInterruptTransfers() {
                AppLanguage.spawnRelauncherIfAsked()
                KeptPrograms.shared.leave()
            }
            return .terminateCancel
        }
        // What runs may go on without carTerm, if the user wants that (§23.8).
        let mayStay = KeptPrograms.shared.stays && KeptPrograms.shared.isActive && !isSystemGoing
        // Then all tabs stay, with nothing running as well: they can be looked at from a phone.
        let forPhones = mayStay && WebAccess.shared.goesOn
        // What servers keep (§23.7) goes on whatever is answered here.
        let ending = everySession.filter { !$0.isOnServer }
        var running = windows.reduce(0) { $0 + $1.runningCount } + DeviceTabs.shared.runningCount - everySession.count { $0.isOnServer && $0.isRunning && !$0.isAtPrompt }
        if mayStay { running += windows.count(where: \.dockShell.isBusy) }
        var confirm = AppContext.shared.settings.preferences.confirmCloseRunning
        #if DEBUG
        // Self-tests end with tabs open and nobody to answer (a window never activated).
        if UserDefaults.standard.string(forKey: "selfTest") != nil { confirm = false }
        #endif
        if running > 0, mayStay {
            switch confirm ? CloseConfirmation.askWhatStays(running, transfers: transfersUnderWay, of: ending) : .stay {
            case .cancel: return .terminateCancel
            case .stay:
                KeptPrograms.shared.leave(soon: false)
                return .terminateCancel
            case .end: break
            }
        } else if running > 0 && confirm {
            // No window: the alert runs modally and answers synchronously.
            var ok = false
            CloseConfirmation.ask(L("退出 carTerm？"), L("退出"), detail: CloseConfirmation.detail(L("有 \(running) 个会话仍在运行，退出后都会断开。"), of: ending), in: nil) { ok = $0 }
            if !ok { return .terminateCancel }
        }
        if forPhones, running == 0 {
            KeptPrograms.shared.leave(soon: false)
            return .terminateCancel
        }
        isTerminating = true
        CenterViewController.finishClosedTabs()
        ServerPrograms.shared.isQuitting = true
        saveWorkspace()
        let quitStart = ContinuousClock.now
        for w in windows { w.closeAllSessions() }
        DeviceTabs.shared.closeAll()
        appLog.info("quit: sessions closed after \(String(describing: ContinuousClock.now - quitStart), privacy: .public)")
        AgentService.shared.stop()
        WebAccess.shared.leave(tabs: false)?.close()
        AppContext.shared.stopContainerEvents()
        let r = AppContext.shared.registry.closeAllMastersForQuit()
        appLog.info("quit: \(r.finished)/\(r.total) masters closed, terminating after \(String(describing: ContinuousClock.now - quitStart), privacy: .public)")
        KeptPrograms.shared.end()
        AppLanguage.spawnRelauncherIfAsked()
        return .terminateNow
    }

    /// The quit now under way is a restart of carTerm. Logging out or shutting down is not,
    /// whatever was asked for before.
    private var comesBack: Bool {
        guard AppLanguage.relaunchOnQuit || AppContext.shared.updater?.isRelaunching == true else { return false }
        return !isSystemGoing
    }
    private var isSystemGoing: Bool {
        let why = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown].contains { $0 == why }
    }

    /// Transfers are carTerm's own work and end with it.
    private var transfersUnderWay: Int {
        AppContext.shared.registry.allSFTPServices.reduce(0) { $0 + $1.queue.jobs.filter { !$0.state.isFinished }.count }
            + allSessions.filter(\.isTransferring).count
    }
    private func mayInterruptTransfers() -> Bool {
        let n = transfersUnderWay
        guard n > 0 else { return true }
        var ok = false
        CloseConfirmation.ask(L("现在重启 carTerm？"), L("重启"), detail: L("标签页里的程序继续运行，正在进行的 \(n) 个传输会中断。"), in: nil) { ok = $0 }
        return ok
    }

    // MARK: Restore (§13 恢复窗口和标签)

    /// The windows and tabs now, for the next launch (front window first, so it opens last
    /// and ends up in front again).
    func saveWorkspace() {
        #if DEBUG
        // Other self-tests leave the saved windows alone; the restore test saves only in its first run.
        if UserDefaults.standard.string(forKey: "selfTest").map({ !["restore", "panelState", "onServer", "byAddressUse"].contains($0) }) ?? false { return }
        if UserDefaults.standard.string(forKey: "selfTestRestorePhase") == "check" { return }
        #endif
        let store = AppContext.shared.settings
        let inOrder = windowsInOrder
        // For a launch with no window to restore (§13 退出时的面板布局): whether the front
        // window was maximised. The panels' own settings are written as they are toggled.
        // Several windows may differ: the front one's panels are what a new window starts with.
        if let front = inOrder.first?.savedPanels {
            let d = UserDefaults.standard
            d.set(front.zoom ?? "", forKey: "panelZoom")
            d.set(front.filesHidden, forKey: "filesPanelCollapsed")
            d.set(front.sessionsHidden, forKey: "sessionsPanelCollapsed")
            d.set(front.dockHidden, forKey: "bottomDockHidden")
        }
        guard store.preferences.restoreWorkspace else { store.savedWorkspace = nil; return }
        let saved = inOrder.compactMap(\.savedWindow)
        store.savedWorkspace = saved.isEmpty ? nil : SavedWorkspace(windows: saved)
        appLog.info("workspace saved: \(saved.count) windows, \(saved.reduce(0) { $0 + $1.tabs.count }) tabs")
    }

    /// The front one first.
    var windowsInOrder: [MainWindowController] {
        let ordered = NSApp.orderedWindows.compactMap { w in windows.first { $0.window === w } }
        return ordered + windows.filter { wc in !ordered.contains { $0 === wc } }
    }

    /// Opens the saved windows; false when there was nothing to open. `connecting`: launched
    /// for one host, so only what still runs comes back.
    private func restoreWorkspace(connecting: Bool) -> Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTest").map({ !["restore", "panelState", "keep", "onServer", "byAddressUse"].contains($0) }) ?? false, !UserDefaults.standard.bool(forKey: "selfTestKeeper") { return false }
        if UserDefaults.standard.string(forKey: "selfTestRestorePhase") == "save" { return false }
        #endif
        let store = AppContext.shared.settings
        appLog.info("workspace at launch: restore=\(store.preferences.restoreWorkspace) saved=\(store.savedWorkspace?.windows.count ?? -1)")
        // Programs that went on without carTerm come back whatever the setting says (§20).
        defer { KeptPrograms.shared.windowsRestored() }
        let all = store.preferences.restoreWorkspace && !connecting
        let left = KeptPrograms.shared.windows(all: all)
        let list = !left.isEmpty ? left : all ? store.savedWorkspace?.windows ?? [] : []
        guard !list.isEmpty else { return false }
        var opened = 0
        for saved in list.reversed() {
            let wc = makeWindow()
            if saved.background != true { wc.showWindow(nil) }
            if wc.restore(saved) { opened += 1 } else { wc.window?.close(); continue }
            if saved.background == true { wc.inBackground = true }
        }
        appLog.info("workspace restored: \(opened) of \(list.count) windows")
        return opened > 0
    }

    // MARK: Windows and tabs

    @discardableResult
    func makeWindow() -> MainWindowController {
        let wc = MainWindowController()
        wc.onClose = { [weak self, weak wc] in
            self?.windows.removeAll { $0 === wc }
        }
        windows.append(wc)
        return wc
    }

    /// 窗口 ▸ 快速终端 (§13): also the global hot key, when the item has a shortcut.
    @objc func toggleQuickTerminal(_ sender: Any?) { QuickTerminal.shared.toggle() }

    @objc func newWindow(_ sender: Any?) {
        openWindow(withLocalTab: true)
    }

    /// New window; starts with a local shell tab when the preference says so.
    private func openWindow(withLocalTab: Bool) {
        let wc = makeWindow()
        wc.showWindow(nil)
        if withLocalTab && AppContext.shared.settings.preferences.openLocalOnLaunch { wc.openLocal() }
    }

    /// Cmd+T from a panel (the terminal handles its own Cmd+T through libghostty).
    @objc func newTab(_ sender: Any?) {
        if let wc = keyWindowController { wc.newTabForCurrentHost() } else { newWindow(nil) }
    }

    var windowControllers: [MainWindowController] { windows }

    func windowToOpenIn() -> MainWindowController {
        frontWindowController ?? { let w = makeWindow(); w.showWindow(nil); return w }()
    }

    /// Does something in the window in front, or a new one, and shows that window.
    func windowInFront(_ act: (MainWindowController) -> Void) {
        let w = windowToOpenIn()
        act(w)
        #if DEBUG
        // Self-tests stay behind the author's windows.
        if UserDefaults.standard.string(forKey: "selfTest") != nil { return }
        #endif
        w.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// A notification was clicked: that tab, in front.
    func showSession(_ id: UUID, activate: Bool = true) {
        if let w = windows.first(where: { $0.showsInDock(id) }) {
            w.showLocalShell(nil)
            w.window?.makeKeyAndOrderFront(nil)
            if activate { NSApp.activate() }
            return
        }
        if let s = DeviceTabs.shared.sessions.first(where: { $0.id == id }) {
            let w = windowToOpenIn()
            DeviceTabs.shared.hand(s, to: w)
            w.window?.makeKeyAndOrderFront(nil)
            if activate { NSApp.activate() }
            return
        }
        guard let w = windows.first(where: { $0.tab(showing: id) != nil }) else { return }
        w.reveal(id, bringForward: activate)
        if activate { NSApp.activate() }
    }
    /// The window to act in when none is key (agent requests while carTerm is in the background).
    var frontWindowController: MainWindowController? {
        keyWindowController ?? windows.first { $0.window?.isVisible == true } ?? BackgroundWindows.shared.all.first ?? windows.last
    }

    // MARK: Between tabs of all windows (§13 跳到在等你的标签)

    private var waitingRound = WaitingRound<String>()
    /// The tabs as they were in front, the latest first.
    private var recentTabs: [UUID] = []

    /// `w`'s tab in front is another one, or `w` came to the front with it.
    func tabCameToFront(_ id: UUID, in w: NSWindow?) {
        guard let w, w === windowsInOrder.first?.window else { return }
        recentTabs.removeAll { $0 == id }
        recentTabs.insert(id, at: 0)
        if recentTabs.count > 50 { recentTabs.removeLast() }
    }

    /// What the ends of the tab strips say of tabs that wait for the user out of sight (§14.8, §25.4):
    /// after the views have settled, once for many changes.
    func waitingChanged() {
        guard !waitingPending else { return }
        waitingPending = true
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                waitingPending = false
                AllTabs.shared.refresh()
                let waiting = AllTabs.shared.waitingOffScreen
                for w in windows { w.showWaiting(waiting); w.countSessions() }
            }
        }
    }
    private var waitingPending = false

    /// How long ago a tab was in front, against the others.
    func recency(of id: UUID) -> Int { recentTabs.firstIndex(of: id) ?? .max }

    private var tabInFront: SessionViewController? { windowsInOrder.first?.activeSession }

    func show(_ s: SessionViewController) {
        if s.isLoose, let w = frontWindowController { DeviceTabs.shared.hand(s, to: w); return }
        windows.first { $0.sessionControllers.contains { $0 === s } }?.select(s)
        // In a tmux window, the pane it is about.
        if let p = s.tmuxPanes.values.filter({ $0.waiting != nil }).min(by: { $0.waiting! < $1.waiting! }) { s.tmuxFocusPane(withID: p.id) }
    }

    /// ⌘U: the tab that most needs the user across this Mac and all online services; again, the next (§25.4).
    @objc func showWaitingTab(_ sender: Any?) {
        AllTabs.shared.refresh()
        let front = tabInFront
        let frontID = front?.id.uuidString.lowercased()
        let candidates = AllTabs.shared.waitingForJump.filter { $0.id != frontID }
        let items = candidates.map { t in
            WaitingRound.Tab(id: t.id, rank: t.state?.urgency ?? 3, since: t.waitingSince ?? t.started ?? .distantPast)
        }
        guard let id = waitingRound.next(items), let tab = candidates.first(where: { $0.id == id }) else {
            frontWindowController?.say(front?.waiting == nil ? L("没有标签页在等你") : L("没有别的标签页在等你"), for: 2)
            return
        }
        AllTabs.shared.open(tab, in: frontWindowController)
    }

    /// ⇧⌘U: the tab that was in front before this one; again, back here.
    @objc func showPreviousTab(_ sender: Any?) {
        let front = tabInFront, all = allSessions
        guard let s = recentTabs.lazy.compactMap({ id in all.first { $0.id == id } }).first(where: { $0 !== front }) else { NSSound.beep(); return }
        windows.first { $0.sessionControllers.contains { $0 === s } }?.select(s)
    }

    /// Every tab in every window (sender "所有窗口").
    var allSessions: [SessionViewController] { windows.flatMap(\.sessionControllers) }
    /// Those opened on other devices as well (§22.5).
    var everySession: [SessionViewController] { allSessions + DeviceTabs.shared.sessions }

    var keyWindowController: MainWindowController? {
        NSApp.keyWindow?.windowController as? MainWindowController
            ?? NSApp.mainWindow?.windowController as? MainWindowController
    }

    /// Standard About panel plus what it cannot show by itself: the terminal engine and
    /// links to the bundled license texts.
    @objc func showAbout(_ sender: Any?) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para,
        ]
        let credits = NSMutableAttributedString(string: L("macOS 原生的 SSH + SFTP 终端\n作者：Africar Li <lafricar@gmail.com>\n终端引擎：libghostty \(TerminalEngine.shared.version)\n\n"), attributes: base)
        func link(_ title: String, _ resource: String) {
            guard let url = Bundle.main.url(forResource: resource, withExtension: nil) else { return }
            var a = base
            a[.link] = url
            credits.append(NSAttributedString(string: title, attributes: a))
        }
        link(L("许可证（GPL-3.0）"), "LICENSE")
        credits.append(NSAttributedString(string: "  ·  ", attributes: base))
        link("NOTICE", "NOTICE")
        credits.append(NSAttributedString(string: "  ·  ", attributes: base))
        link(L("第三方声明"), "THIRD_PARTY_NOTICES.md")
        // The build number is the version again (§9.9): shown once.
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .version: ""])
        NSApp.activate()
    }

    /// "重启并更新到 …" while one is downloaded (§9.9).
    @objc func checkForUpdates(_ sender: Any?) {
        guard let u = AppContext.shared.updater else { return }
        if u.waiting != nil { u.installNow() } else { u.check() }
    }

    #if DEBUG
    /// The settings window, once shown (its title is the selected page's).
    var preferencesForTests: PreferencesWindowController? { preferencesWindow }
    #endif

    @objc func showPreferences(_ sender: Any?) {
        if preferencesWindow == nil { preferencesWindow = PreferencesWindowController() }
        preferencesWindow?.showWindow(nil)
        preferencesWindow?.window?.makeKeyAndOrderFront(nil)
    }
    func showSettings(_ page: SettingsPage) -> PreferencesWindowController? {
        showPreferences(nil)
        preferencesWindow?.select(page)
        return preferencesWindow
    }
}
