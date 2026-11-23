import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// One window: files panel (left) | tab strip + terminal + status bar | sessions panel (right).
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    private let split = NSSplitViewController()
    private let files = RemoteFilesViewController()
    private let center = CenterViewController()
    private let sessions = SessionsPanelViewController()
    private var filesItem: NSSplitViewItem!
    private var sessionsItem: NSSplitViewItem!
    private var paletteObserver: NSObjectProtocol?

    var currentTarget: SSHTarget? { center.active?.target }
    private var initialWidths: [NSLayoutConstraint] = []

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        guard !initialWidths.isEmpty else { return }
        window?.layoutIfNeeded()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.initialWidths.forEach { $0.isActive = false }
                self?.initialWidths = []
            }
        }
    }


    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1360, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "carTerm"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.titlebarAppearsTransparent = true
        window.setFrameAutosaveName("CarTermMain")
        window.minSize = NSSize(width: 640, height: 360)
        super.init(window: window)

        split.splitView = ThinSplitView()
        split.splitView.isVertical = true
        filesItem = NSSplitViewItem(viewController: files)
        filesItem.canCollapse = true
        filesItem.minimumThickness = 220
        filesItem.maximumThickness = 640
        filesItem.holdingPriority = .init(260)
        let centerItem = NSSplitViewItem(viewController: center)
        centerItem.minimumThickness = 360
        sessionsItem = NSSplitViewItem(viewController: sessions)
        sessionsItem.canCollapse = true
        sessionsItem.minimumThickness = 170
        sessionsItem.maximumThickness = 420
        sessionsItem.holdingPriority = .init(260)
        split.addSplitViewItem(filesItem)
        split.addSplitViewItem(centerItem)
        split.addSplitViewItem(sessionsItem)
        // First run (no saved pane frames): side widths are enforced for the first layout,
        // then relaxed so dividers can be dragged and the terminal absorbs window resizes.
        if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames CarTermPanes") == nil {
            for (v, w) in [(files.view, CGFloat(270)), (sessions.view, CGFloat(240))] {
                let c = v.widthAnchor.constraint(equalToConstant: w)
                c.priority = .init(999)
                c.isActive = true
                initialWidths.append(c)
            }
        }
        split.splitView.autosaveName = "CarTermPanes"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1360, height: 820))
        filesItem.isCollapsed = UserDefaults.standard.bool(forKey: "filesPanelCollapsed")
        sessionsItem.isCollapsed = UserDefaults.standard.bool(forKey: "sessionsPanelCollapsed")
        window.delegate = self

        sessions.onConnect = { [weak self] t in self?.center.openTab(t) }
        sessions.onEditSettings = { [weak self] alias in self?.editSettings(alias: alias) }
        center.onActiveTargetChanged = { [weak self] t in
            self?.files.bind(t.map { AppContext.shared.registry.sftp(for: $0) })
        }
        center.onTitleChanged = { [weak self] t in self?.window?.title = t }
        center.onShowSessions = { [weak self] in self?.showSessions() }
        files.typeInTerminal = { [weak self] text in self?.center.active?.typeInTerminal(text) }
        files.onEditFile = { [weak self] path in self?.edit(path) }

        applyPalette()
        paletteObserver = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPalette() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func applyPalette() {
        let p = Palette.current
        window?.appearance = p.appearance
        window?.backgroundColor = p.chrome
        split.splitView.needsDisplay = true
    }

    // MARK: Sessions

    func connect(to target: SSHTarget) { center.openTab(target) }

    /// Debug aid (`-editFile <path>` with `-connect`): open a remote file in an editor tab.
    func debugEdit(_ path: String) { edit(path) }

    func newTabForCurrentHost() { center.newTabForCurrentHost() }

    /// Opens a remote file in the user's editor in a new tab on the same host.
    private func edit(_ path: String) {
        guard let t = center.active?.target else { return }
        center.openTab(t, remoteCommand: RemoteEditor.command(for: path), title: "✎ " + (path as NSString).lastPathComponent)
    }

    private func showSessions() {
        if sessionsItem.isCollapsed { setCollapsed(sessionsItem, false, key: "sessionsPanelCollapsed") }
        sessions.focus()
    }

    func closeAllSessions() { center.closeAll() }

    private func editSettings(alias: String) {
        guard let window else { return }
        SessionSettingsSheet.present(alias: alias, in: window) {}
    }

    private func setCollapsed(_ item: NSSplitViewItem, _ collapsed: Bool, key: String) {
        item.animator().isCollapsed = collapsed
        UserDefaults.standard.set(collapsed, forKey: key)
    }

    // MARK: Menu actions (responder chain)

    @objc func closeTab(_ sender: Any?) {
        if center.sessions.isEmpty { window?.performClose(nil) } else { center.closeTab() }
    }

    @objc func reconnect(_ sender: Any?) { center.active?.reconnect() }

    @objc func editSessionSettings(_ sender: Any?) {
        if let t = center.active?.target { editSettings(alias: t.value) }
    }

    @objc func selectNextTab(_ sender: Any?) { center.goto(.next) }
    @objc func selectPreviousTab(_ sender: Any?) { center.goto(.previous) }

    @objc func toggleFilesPanel(_ sender: Any?) {
        setCollapsed(filesItem, !filesItem.isCollapsed, key: "filesPanelCollapsed")
    }

    @objc func toggleSessionsPanel(_ sender: Any?) {
        setCollapsed(sessionsItem, !sessionsItem.isCollapsed, key: "sessionsPanelCollapsed")
    }

    @objc func focusSessions(_ sender: Any?) { showSessions() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reconnect(_:)), #selector(editSessionSettings(_:)): return center.active != nil
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return center.sessions.count > 1
        default: return true
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) { center.focusActive() }

    func windowWillClose(_ notification: Notification) {
        center.closeAll()
        onClose?()
    }
}

/// Split view with 1-pt dividers in the palette's separator colour.
final class ThinSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 1 }
    override var dividerColor: NSColor { MainActor.assumeIsolated { Palette.current.separator } }
}
