import AppKit
import SessionCore
import SSHControl
import TerminalEngine

/// One window = one native tab: host list sidebar + one terminal session.
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    private let split = NSSplitViewController()
    private let hostList = HostListViewController()
    private let content = SessionViewController()
    private let files = RemoteFilesViewController()
    private var filesItem: NSSplitViewItem!

    var sessionTarget: SSHTarget? { content.target }

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.tabbingIdentifier = "dev.carterm.terminal"
        window.title = "carTerm"
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("CarTermMainWindow")
        window.minSize = NSSize(width: 480, height: 300)
        super.init(window: window)

        let sidebar = NSSplitViewItem(sidebarWithViewController: hostList)
        sidebar.minimumThickness = 180
        sidebar.maximumThickness = 360
        sidebar.canCollapse = true
        sidebar.isCollapsed = UserDefaults.standard.bool(forKey: "sidebarCollapsed")
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        filesItem = NSSplitViewItem(inspectorWithViewController: files)
        filesItem.minimumThickness = 280
        filesItem.maximumThickness = 700
        filesItem.preferredThicknessFraction = 0.32
        filesItem.canCollapse = true
        filesItem.isCollapsed = UserDefaults.standard.object(forKey: "filesCollapsed") as? Bool ?? false
        split.addSplitViewItem(filesItem)
        split.splitView.autosaveName = "CarTermSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1280, height: 760))
        window.delegate = self

        hostList.onConnect = { [weak self] target, newTab in self?.open(target, inNewTab: newTab) }
        hostList.onEditSettings = { [weak self] alias in self?.editSettings(alias: alias) }
        content.onTitle = { [weak self] t in self?.window?.title = t }
        content.onSubtitle = { [weak self] s in self?.window?.subtitle = s }
        content.onCloseTab = { [weak self] in self?.window?.performClose(nil) }
        content.onNewTab = { [weak self] in (NSApp.delegate as? AppDelegate)?.newTab(from: self) }
        content.onNewWindow = { (NSApp.delegate as? AppDelegate)?.newWindow(nil) }
        content.onGotoTab = { [weak self] t in self?.gotoTab(t) }
        content.onSidebarFocus = { [weak self] in self?.focusHostList() }
        content.onTargetChanged = { [weak self] t in
            self?.files.bind(t.map { AppContext.shared.registry.sftp(for: $0) })
        }
        files.typeInTerminal = { [weak self] text in self?.content.typeInTerminal(text) }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func connect(to target: SSHTarget) {
        content.connect(to: target)
    }

    /// Sidebar choice: reuse this tab if it has no session, else open a tab.
    private func open(_ target: SSHTarget, inNewTab: Bool) {
        if !inNewTab && content.target == nil {
            content.connect(to: target)
        } else {
            (NSApp.delegate as? AppDelegate)?.newTab(from: self, target: target)
        }
    }

    private func focusHostList() {
        if let item = split.splitViewItems.first, item.isCollapsed { item.animator().isCollapsed = false }
        hostList.focusFilter()
    }

    private func gotoTab(_ t: TabTarget) {
        guard let window, let tabs = window.tabGroup?.windows, !tabs.isEmpty else { return }
        switch t {
        case .previous: window.selectPreviousTab(nil)
        case .next: window.selectNextTab(nil)
        case .last: tabs.last?.makeKeyAndOrderFront(nil)
        case .index(let i): if i >= 1 && i <= tabs.count { tabs[i - 1].makeKeyAndOrderFront(nil) }
        }
    }

    func closeSession() { content.closeSession() }

    // MARK: Actions

    @objc func reconnect(_ sender: Any?) { content.reconnect() }

    @objc func editSessionSettings(_ sender: Any?) {
        if let t = content.target { editSettings(alias: t.value) }
    }

    private func editSettings(alias: String) {
        guard let window else { return }
        SessionSettingsSheet.present(alias: alias, in: window) { [weak self] in
            self?.content.settingsChanged(alias: alias)
        }
    }

    @objc func toggleFileSidebar(_ sender: Any?) {
        let collapse = !filesItem.isCollapsed
        filesItem.animator().isCollapsed = collapse
        UserDefaults.standard.set(collapse, forKey: "filesCollapsed")
    }

    @objc func toggleSidebar(_ sender: Any?) {
        split.toggleSidebar(sender)
        UserDefaults.standard.set(split.splitViewItems.first?.isCollapsed ?? false, forKey: "sidebarCollapsed")
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reconnect(_:)): return content.target != nil
        case #selector(editSessionSettings(_:)): return content.target != nil
        default: return true
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        content.windowBecameKey()
    }

    func windowWillClose(_ notification: Notification) {
        content.closeSession()
        onClose?()
    }
}
