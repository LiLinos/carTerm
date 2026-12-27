import AppKit
import Carbon.HIToolbox
import SessionCore
import TerminalEngine

/// 窗口 ▸ 快速终端 (technical-design.md §13 快速终端): a local terminal that slides down from
/// the top of the screen under the mouse, and back up. The menu item's shortcut, when the
/// user gives it one, is also a global hot key (Carbon; no Accessibility permission).
@MainActor
final class QuickTerminal: NSObject, NSWindowDelegate {
    static let shared = QuickTerminal()
    static let menuID = "menu." + NSStringFromSelector(#selector(AppDelegate.toggleQuickTerminal(_:)))
    private static let heightKey = "quickTerminal.height"

    private var panel: QuickPanel?
    private(set) var session: SessionViewController?
    /// The app in front when the hot key brought the terminal down: back to it on the way up.
    private var previousApp: NSRunningApplication?
    private var animating = false
    private var hotKey: EventHotKeyRef?
    private var registered: KeyCombo?

    var isShown: Bool { panel?.isVisible == true && !animating }

    #if DEBUG
    /// Self-tests leave the author's front app alone.
    static var activateForTests = true
    var panelForTests: NSPanel? { panel }
    var sessionForTests: SessionViewController? { session }
    var hotKeyForTests: KeyCombo? { registered }
    #endif

    func toggle() {
        if let p = panel, p.isVisible, !animating, p.isKeyWindow || !NSApp.isActive || !Self.shouldActivate {
            hide(returnToPrevious: true)
        } else {
            show()
        }
    }

    private static var shouldActivate: Bool {
        #if DEBUG
        return activateForTests
        #else
        return true
        #endif
    }

    // MARK: Showing

    private func screenUnderMouse() -> NSScreen? {
        let m = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main
    }

    private func frame(on screen: NSScreen) -> NSRect {
        let v = screen.visibleFrame
        let stored = UserDefaults.standard.double(forKey: Self.heightKey)
        let fraction = stored >= 0.15 && stored <= 0.95 ? stored : 0.4
        let h = (v.height * fraction).rounded()
        return NSRect(x: v.minX, y: v.maxY - h, width: v.width, height: h)
    }

    func show() {
        guard let screen = screenUnderMouse() else { return }
        let p = panel ?? makePanel()
        if session == nil || session?.isClosed == true { startSession(in: p) }
        let front = NSWorkspace.shared.frontmostApplication
        if !NSApp.isActive, let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        let target = frame(on: screen)
        // Slides out from under the menu bar: the same size, moved, never squeezed.
        var start = target
        start.origin.y = screen.visibleFrame.maxY
        let wasVisible = p.isVisible && p.screen == screen
        if !wasVisible { p.setFrame(start, display: false) }
        // Key and main before the app comes forward, so only this window does (activation
        // brings the main and key windows forward).
        p.makeKeyAndOrderFront(nil)
        if Self.shouldActivate { NSApp.activate() }
        session?.focus()
        guard !wasVisible else { p.setFrame(target, display: true); return }
        animate(p, to: target) { [weak self] in self?.session?.focus() }
    }

    func hide(returnToPrevious: Bool) {
        guard let p = panel, p.isVisible, !animating else { return }
        var end = p.frame
        end.origin.y = (p.screen ?? screenUnderMouse())?.visibleFrame.maxY ?? end.maxY
        let back = returnToPrevious ? previousApp : nil
        previousApp = nil
        animate(p, to: end) {
            p.orderOut(nil)
            back?.activate()
        }
    }

    private func animate(_ p: NSPanel, to f: NSRect, then done: @escaping @MainActor () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            p.setFrame(f, display: true)
            done()
            return
        }
        animating = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(f, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.animating = false
                done()
            }
        })
    }

    private func makePanel() -> QuickPanel {
        let p = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 300),
                           styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isExcludedFromWindowsMenu = true
        p.delegate = self
        p.minSize = NSSize(width: 300, height: 120)
        panel = p
        return p
    }

    /// For the next run (technical-design.md §20), and what one left: there when it is next shown.
    func savedProgram(times: Bool) -> SavedProgram? { session?.savedRun(times: times)?.program }
    func adopt(_ p: SavedProgram, _ held: ProgramKeeper.Held) {
        guard session == nil, let screen = screenUnderMouse() else { KeptPrograms.shared.end(held); return }
        let panel = panel ?? makePanel()
        panel.setFrame(frame(on: screen), display: false)
        var tab = SavedTab(host: nil)
        tab.program = p
        startSession(in: panel, kept: (tab, held))
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    #if DEBUG
    /// Its session, without the panel on screen.
    func startForTests() {
        guard session == nil, let screen = screenUnderMouse() else { return }
        let p = panel ?? makePanel()
        p.setFrame(frame(on: screen), display: false)
        startSession(in: p)
    }
    #endif

    private func startSession(in p: NSPanel, kept: (tab: SavedTab, held: ProgramKeeper.Held)? = nil) {
        session?.closeSession()
        let s = SessionViewController(target: nil, kept: kept)
        session = s
        s.onCloseTab = { [weak self, weak s] in
            guard let self, let s, self.session === s else { return }
            self.hide(returnToPrevious: true)
            s.closeSession()
            self.session = nil
        }
        s.onNewWindow = { (NSApp.delegate as? AppDelegate)?.newWindow(nil) }
        // It has no tabs and no files panel: the window in front has.
        s.onNewTab = { (NSApp.delegate as? AppDelegate)?.windowInFront { $0.openLocal() } }
        s.onOpenPath = { path, dir, binary, line in
            (NSApp.delegate as? AppDelegate)?.windowInFront { $0.openOnThisMac(ClickedPath(path: path, isDirectory: dir, isBinary: binary, line: line)) }
        }
        let v = s.view
        v.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            v.topAnchor.constraint(equalTo: content.topAnchor),
            v.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        p.contentView = content
        s.start()
        KeptPrograms.shared.changed()
    }

    // MARK: NSWindowDelegate

    /// Clicked elsewhere: up it goes, and the app clicked stays in front.
    func windowDidResignKey(_ notification: Notification) {
        guard let p = panel, p.isVisible, !animating, p.attachedSheet == nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let p = self.panel, !p.isKeyWindow, p.attachedSheet == nil else { return }
                self.hide(returnToPrevious: false)
            }
        }
    }

    /// Only the user dragging an edge: the slide is not a resize to remember.
    private var userResizing = false
    func windowWillStartLiveResize(_ notification: Notification) { userResizing = !animating }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard userResizing, !animating, let p = panel, let screen = p.screen else { return }
        userResizing = false
        let fraction = p.frame.height / screen.visibleFrame.height
        UserDefaults.standard.set(Double(min(max(fraction, 0.15), 0.95)), forKey: Self.heightKey)
        // Pinned to the top, full width.
        p.setFrame(frame(on: screen), display: true)
    }

    // MARK: Global hot key

    /// The menu item's shortcut, as a hot key for the whole system; none when it has none.
    func updateHotKey() {
        let combo = ShortcutCenter.shared.entries.first { $0.id == Self.menuID }.flatMap { ShortcutCenter.shared.combo(for: $0) }
        guard combo != registered else { return }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        registered = nil
        guard let combo, !combo.isNone, let code = Self.keyCode(combo.key) else { return }
        Self.installHandler()
        var mods: UInt32 = 0
        if combo.command { mods |= UInt32(cmdKey) }
        if combo.control { mods |= UInt32(controlKey) }
        if combo.option { mods |= UInt32(optionKey) }
        if combo.shift { mods |= UInt32(shiftKey) }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(code, mods, EventHotKeyID(signature: 0x6354_524D /* cTRM */, id: 1),
                                         GetApplicationEventTarget(), 0, &ref)
        appLog.info("quick terminal hot key \(combo.display, privacy: .public) (key code \(code)): status \(status)")
        if status == noErr { hotKey = ref; registered = combo }
    }

    private static var handlerInstalled = false
    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { QuickTerminal.shared.toggle() } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// The virtual key code for a combo's key: named keys from the table, characters from the
    /// current keyboard layout (the recorder stores what the key types without modifiers).
    static func keyCode(_ key: String) -> UInt32? {
        if let named = ShortcutCenter.keyCodes.first(where: { $0.value == key })?.key { return UInt32(named) }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buf -> UInt32? in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let s = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                       OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                if s == noErr, length > 0, String(utf16CodeUnits: chars, count: length).lowercased() == key { return UInt32(code) }
            }
            return nil
        }
    }
}

/// Borderless, yet takes the keyboard.
final class QuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    /// Left where it is put: starting above the visible area is how it slides in.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
