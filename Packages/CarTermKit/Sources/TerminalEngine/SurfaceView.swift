// Adapted from Ghostty (macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift,
// Ghostty.Input.swift, NSEvent+Extension.swift, Helpers/KeyboardLayout.swift) at
// ghostty-org/ghostty 5ebe501a. Splits, inspector, search, Quick Look, accessibility,
// services and drag-and-drop are not ported.
//
// Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors. MIT License.

import AppKit
import Carbon
import GhosttyKit

/// The NSView libghostty renders into. Internal: hosts only see `TerminalSurface.view`.
@MainActor
final class SurfaceView: NSView, @preconcurrency NSTextInputClient {
    private(set) var surface: ghostty_surface_t?

    private var focused = false
    private var markedText = NSMutableAttributedString()
    /// Non-nil only while inside keyDown; collects text committed by the IME.
    private var keyTextAccumulator: [String]?
    private var leadSurrogate: UTF16Char?
    private var cellSize = NSSize(width: 0, height: 0)
    private var contentSize = NSSize(width: 800, height: 600)
    /// Pixels to a point: the window's, or what libghostty was last told.
    private var scale: CGFloat { window?.backingScaleFactor ?? toldScale }
    private var toldScale = NSScreen.main?.backingScaleFactor ?? 2
    private var lastPerformKeyEvent: TimeInterval?
    private var prevPressureStage = 0
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// Set by `TerminalSurface`; receives events copied out of action callbacks.
    var emit: ((TerminalEvent) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    /// Host-managed IO (technical-design.md §4.7): the pseudo-terminal is carTerm's.
    let hostIO: HostIOBridge

    init(app: ghostty_app_t, hostIO: HostIOBridge) {
        self.hostIO = hostIO
        // Non-zero initial frame so the layer has bounds before the first layout.
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        registerForDraggedTypes(DroppedPaths.acceptedTypes)

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown {
                self.takeFocusOnActivatingClick(event)
                return event
            }
            // Command+key never delivers keyUp to the responder chain. Every window has a
            // first-responder terminal of its own: only the key window's gets the release.
            if event.modifierFlags.contains(.command), self.focused, event.window === self.window {
                self.keyUp(with: event)
                return nil
            }
            return event
        }

        var cfg = ghostty_surface_config_new()
        let me = Unmanaged.passUnretained(self).toOpaque()
        cfg.userdata = me
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: me))
        cfg.backend = GHOSTTY_SURFACE_IO_BACKEND_HOST_MANAGED
        cfg.receive_userdata = Unmanaged.passUnretained(hostIO).toOpaque()
        cfg.receive_buffer = { userdata, ptr, len in
            guard let userdata else { return }
            Unmanaged<HostIOBridge>.fromOpaque(userdata).takeUnretainedValue()
                .received(UnsafeRawBufferPointer(start: ptr, count: len))
        }
        cfg.receive_resize = { userdata, cols, rows, w, h in
            guard let userdata else { return }
            Unmanaged<HostIOBridge>.fromOpaque(userdata).takeUnretainedValue()
                .resized(cols: cols, rows: rows, pxWidth: w, pxHeight: h)
        }
        cfg.scale_factor = Double(scale)
        cfg.font_size = 0
        cfg.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
        // CELL_SIZE / INITIAL_SIZE fire synchronously inside ghostty_surface_new; userdata
        // already points at self, which is fully initialised at this point.
        // No command or environment: libghostty starts no process in this mode.
        surface = ghostty_surface_new(app, &cfg)
        if surface == nil { engineLog.error("ghostty_surface_new failed") }
        // libghostty takes a new surface as focused; this one is not until it has the
        // keyboard (a pane made in the background showed a solid, blinking cursor for good).
        if let surface { ghostty_surface_set_focus(surface, false) }
        updateTrackingAreas()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func free() {
        onFrame = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        // No more output into the surface; hang up on the child (§4.7).
        hostIO.detach()?.terminate()
        if let surface { ghostty_surface_free(surface) }
        surface = nil
    }

    // MARK: Events from the runtime

    func cellSizeChanged(width: UInt32, height: UInt32) {
        let backing = NSSize(width: Double(width), height: Double(height))
        cellSize = convertFromBacking(backing)
        if fixedGrid != nil { applySize() }
    }

    /// The pointer this terminal asks for. `NSCursor.set()` is for the whole app, so it is
    /// applied only while the pointer is over this view: a program in a tab in the
    /// background must not change the pointer over another pane or the file list.
    private var pointer = NSCursor.iBeam

    func setCursorShape(_ shape: ghostty_action_mouse_shape_e) {
        saidShape = true
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: pointer = .arrow
        case GHOSTTY_MOUSE_SHAPE_TEXT: pointer = .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: pointer = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: pointer = .crosshair
        case GHOSTTY_MOUSE_SHAPE_GRAB: pointer = .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: pointer = .closedHand
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: pointer = .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_COL_RESIZE: pointer = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: pointer = .resizeUpDown
        default: return
        }
        if pointerIsOver { pointer.set() }
    }

    private var pointerIsOver: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// A click that brings the window (or the app) to the front lands on this terminal: it
    /// takes the keyboard, as it would have had the window been in front already. The click
    /// itself is not passed on (no `acceptsFirstMouse`), so it selects nothing and reaches no
    /// program. After Ghostty's `localEventLeftMouseDown` (macos/Sources/Ghostty/Surface
    /// View/SurfaceView_AppKit.swift, MIT, Copyright (c) 2024 Mitchell Hashimoto, Ghostty
    /// contributors).
    private func takeFocusOnActivatingClick(_ event: NSEvent) {
        guard let window, event.window === window, !NSApp.isActive || !window.isKeyWindow,
              window.firstResponder !== self, !isHiddenOrHasHiddenAncestor,
              window.contentView?.hitTest(event.locationInWindow) === self else { return }
        window.makeFirstResponder(self)
    }

    // MARK: Size, scale, screen, focus

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        sizeDidChange(newSize)
    }

    private func sizeDidChange(_ size: NSSize) {
        contentSize = size
        applySize()
    }

    /// So many cells, whatever the view's size: another device shows this terminal, and no
    /// window here (technical-design.md §22.5).
    var fixedGrid: TerminalGrid? { didSet { if fixedGrid != oldValue { applySize() } } }

    private func applySize() {
        guard let surface else { return }
        if let g = fixedGrid {
            let m = ghostty_surface_size(surface), pad = Self.padding(at: scale)
            guard m.cell_width_px > 0, m.cell_height_px > 0 else { return }
            ghostty_surface_set_size(surface, UInt32(g.columns) * m.cell_width_px + UInt32(pad.x) + 1, UInt32(g.rows) * m.cell_height_px + UInt32(pad.y) + 1)
        } else {
            let px = convertToBacking(contentSize)
            ghostty_surface_set_size(surface, UInt32(px.width), UInt32(px.height))
        }
    }

    /// Where the middle of a cell is, for libghostty: in points, from the top.
    private func middle(_ column: Int, _ row: Int) -> CGPoint? {
        guard let surface else { return nil }
        let m = ghostty_surface_size(surface)
        guard 0..<Int(m.columns) ~= column, 0..<Int(m.rows) ~= row else { return nil }
        return CGPoint(x: Self.padding.left + (CGFloat(column) + 0.5) * CGFloat(m.cell_width_px) / scale, y: Self.padding.top + (CGFloat(row) + 0.5) * CGFloat(m.cell_height_px) / scale)
    }

    /// A click on a cell, for a program that uses the mouse; from another device.
    func click(column: Int, row: Int) {
        guard let surface, isMouseCaptured, let p = middle(column, row) else { return }
        ghostty_surface_mouse_pos(surface, p.x, p.y, GHOSTTY_MODS_NONE)
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE)
    }

    /// Turns the wheel over a cell by so many lines, up when positive, for a full-screen
    /// program; from another device.
    func wheel(lines: Int, column: Int, row: Int) {
        guard let surface, let p = middle(column, row) else { return }
        ghostty_surface_mouse_pos(surface, p.x, p.y, GHOSTTY_MODS_NONE)
        ghostty_surface_mouse_scroll(surface, 0, Double(lines) * Double(ghostty_surface_size(surface).cell_height_px), 1)
        ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        guard let window else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowDidChangeScreen() }
        })
        observers.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateOcclusion() }
        })
        // The keyboard is here only while the window is the key one.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportFocus() }
            })
        }
        reportFocus()
        windowDidChangeScreen()
    }

    /// Hidden by the host (an inactive tab): stop rendering even if the window is visible.
    var hiddenByHost = false { didSet { updateOcclusion() } }

    func updateOcclusion() {
        guard let surface else { return }
        let windowVisible = Self.coveredWindowsDrawForTests || window?.occlusionState.contains(.visible) ?? false
        // Hidden through something above it too (the tabs while the bottom panel is
        // zoomed over them): a program printing there was still drawn, frame after frame.
        rendering = windowVisible && !hiddenByHost && !isHiddenOrHasHiddenAncestor
        ghostty_surface_set_occlusion(surface, rendering)
    }
    /// Called on the main thread as each frame of the terminal becomes its layer's picture:
    /// what is moved now is on the screen together with that frame.
    var onFrame: (() -> Void)? {
        didSet {
            guard onFrame != nil else { frames = nil; return }
            frames = frames ?? layer?.observe(\.contents, options: []) { [weak self] _, _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.onFrame?() }
            }
        }
    }
    private var frames: NSKeyValueObservation?

    /// What libghostty was last told: whether this terminal is on screen.
    private(set) var rendering = false

    override func viewDidHide() {
        super.viewDidHide()
        updateOcclusion()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateOcclusion()
    }

    private func windowDidChangeScreen() {
        guard let surface, let screen = window?.screen else { return }
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0
        ghostty_surface_set_display_id(surface, id)
        DispatchQueue.main.async { [weak self] in self?.viewDidChangeBackingProperties() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = window.backingScaleFactor
            toldScale = window.backingScaleFactor
            CATransaction.commit()
        }
        // Of no window: nothing has changed for it.
        guard let surface, frame.width > 0, frame.height > 0, window != nil || fixedGrid == nil else { return }
        let fb = convertToBacking(frame)
        ghostty_surface_set_content_scale(surface, fb.width / frame.width, fb.height / frame.height)
        applySize()
    }

    private func focusDidChange(_ f: Bool) {
        guard focused != f, surface != nil else { return }
        focused = f
        reportFocus()
        emit?(.focusChanged(f))
    }

    /// What libghostty was last told: the cursor is solid and blinks, and programs that asked
    /// get focus reports, only for the first responder of the key window.
    private var reportedFocus = false
    /// Self-tests run without bringing the app forward: their window is never the key one.
    nonisolated(unsafe) static var keyWindowNotRequiredForTests = false
    /// Self-tests keep their window behind the others and picture it there.
    nonisolated(unsafe) static var coveredWindowsDrawForTests = false

    private func reportFocus() {
        guard let surface else { return }
        let f = focused && (window?.isKeyWindow == true || Self.keyWindowNotRequiredForTests)
        guard f != reportedFocus else { return }
        reportedFocus = f
        ghostty_surface_set_focus(surface, f)
    }

    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder()
        if r { focusDidChange(true); focusedAt = NSApp.currentEvent?.timestamp ?? 0 }
        return r
    }
    /// The event that gave this terminal the keyboard.
    private var focusedAt: TimeInterval = 0

    override func resignFirstResponder() -> Bool {
        let r = super.resignFirstResponder()
        if r { focusDidChange(false) }
        return r
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: frame,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    /// The program asked for mouse events (mouse reporting on).
    var isMouseCaptured: Bool { surface.map { ghostty_surface_mouse_captured($0) } ?? false }

    /// ⌘ held when the left button went down: where and when (technical-design.md §13 ⌘ 点击路径).
    private var commandDown: (point: NSPoint, time: TimeInterval)?
    /// When libghostty last opened a link here (its own ⌘-click handling).
    private var linkOpenedAt: TimeInterval = 0
    /// What it opened with the click going on.
    private var openedLink: String?

    func linkOpened(_ s: String) {
        linkOpenedAt = ProcessInfo.processInfo.systemUptime
        // A path is read again with the rows around it, once this click is over. So is the
        // text of a link: libghostty holds the terminal's lock while it calls this.
        if deferLinkToClick(s) { return }
        if commandDown == nil { emit?(.openLink(s, on: nil)) } else { openedLink = s }
    }

    override func mouseDown(with event: NSEvent) {
        commandDown = event.modifierFlags.contains(.command) && event.clickCount == 1
            ? (convert(event.locationInWindow, from: nil), event.timestamp) : nil
        reportedPath = nil
        guard let surface else { return }
        // Neither the click that chooses this pane, nor one that takes a selection away.
        plainDown = event.clickCount == 1 && event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control])
            && focusedAt != event.timestamp && !ghostty_surface_has_selection(surface) ? convert(event.locationInWindow, from: nil) : nil
        // ⌘ may have gone down with the pointer at rest: libghostty looks for a link now.
        if commandDown != nil { sendMousePos(event) }
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mouseMods(event.modifierFlags))
    }

    /// The path libghostty found under the ⌘-click going on.
    private var reportedPath: String?

    /// Modifiers for a mouse event. With ⌘ held the mouse is carTerm's even when the program
    /// asked for it: ⇧ is libghostty's way to say so, and makes it underline and open links
    /// (technical-design.md §13 ⌘ 点击路径). To the end of the click, should ⌘ go up first.
    private func mouseMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        guard isMouseCaptured, flags.contains(.command) || commandDown != nil else { return Self.mods(flags) }
        return Self.mods(flags.union([.command, .shift]))
    }

    /// During a ⌘-click: keeps a path (not a URL) for `commandClicked`.
    private func deferLinkToClick(_ s: String) -> Bool {
        guard commandDown != nil, !s.contains("://"),
              s.hasPrefix("/") || s.hasPrefix("~") || s.hasPrefix(".") || s.prefix(while: { $0 != ":" }).contains("/")
        else { return false }
        reportedPath = s
        return true
    }

    override func mouseUp(with event: NSEvent) {
        prevPressureStage = 0
        guard let surface else { return }
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mouseMods(event.modifierFlags))
        ghostty_surface_mouse_pressure(surface, 0, 0)
        if let s = openedLink {
            openedLink = nil
            emit?(.openLink(s, on: commandDown.flatMap { click(at: $0.point) }))
        }
        // A ⌘-click (not a drag): after libghostty had its chance to open a URL, look at the
        // text under it.
        if let down = commandDown, event.modifierFlags.contains(.command) {
            let p = convert(event.locationInWindow, from: nil)
            if hypot(p.x - down.point.x, p.y - down.point.y) < 4 {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.commandClicked(at: p, since: down.time) }
                }
            }
        }
        commandDown = nil
        if let down = plainDown {
            let p = convert(event.locationInWindow, from: nil)
            if hypot(p.x - down.x, p.y - down.y) < 4, !ghostty_surface_has_selection(surface) { moveShellCursor(to: p) }
        }
        plainDown = nil
    }

    // MARK: A click moves the shell's cursor (technical-design.md §13 点击移动光标)

    private var plainDown: NSPoint?
    /// A full-screen program is showing (set by the engine).
    var isFullScreen: () -> Bool = { false }

    /// Characters are counted here, not cells as libghostty does: a Chinese one is two cells
    /// and one press of an arrow key.
    private func moveShellCursor(to p: NSPoint) {
        let marks = commandMarks()
        guard marks.known, !marks.running, let way = marks.click, let surface, !isFullScreen(), !isMouseCaptured,
              let view = position, view.top + Int(ghostty_surface_size(surface).rows) >= view.total,
              let click = cell(at: p), let cursor = cursorCell() else { return }
        let here = click.row * cursor.columns + click.column, there = cursor.row * cursor.columns + cursor.column
        guard here != there else { return }
        func text(_ from: Int, _ to: Int) -> String {
            read(Self.point(GHOSTTY_POINT_ACTIVE, x: from % cursor.columns, y: from / cursor.columns),
                 Self.point(GHOSTTY_POINT_ACTIVE, x: (to - 1) % cursor.columns, y: (to - 1) / cursor.columns)) ?? ""
        }
        let right = here > there, between = right ? text(there, here) : text(here, there)
        switch way {
        case .click:
            hostIO.send(Data("\u{1B}[7502;\(right ? 1 : 0);\(between.count);\(between.count(where: \.isNewline))~".utf8), wait: false)
        case .keys:
            // Only the line the cursor is on, and there not into the prompt.
            var n = between.prefix { !$0.isNewline }.count
            if !right {
                guard n == between.count, let line = cursorLine()?.text, line.hasPrefix(marks.prompt) else { return }
                n = min(n, line.count - marks.prompt.count)
            }
            guard n > 0, let key = TerminalKey(right ? "right" : "left") else { return }
            for _ in 0..<n { press(key) }
        }
    }

    func commandClicked(at p: NSPoint, since time: TimeInterval) {
        guard linkOpenedAt < time || reportedPath != nil, let click = click(at: p) else { return }
        emit?(.commandClicked(click))
        reportedPath = nil
    }

    private func click(at p: NSPoint) -> CommandClick? {
        guard let surface, let (row, column) = cell(at: p) else { return nil }
        let size = ghostty_surface_size(surface)
        let first = max(0, row - 3), last = min(Int(size.rows) - 1, row + 3)
        return CommandClick(rows: (first...last).map { viewportRow($0) ?? "" }, index: row - first, screenRow: row,
                            column: column, columns: Int(size.columns), reported: reportedPath)
    }

    /// Row and column (cells, 0-based) under a point in this view; libghostty's default
    /// padding is 2 pt on the left and top.
    func cell(at p: NSPoint) -> (row: Int, column: Int)? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface)
        let cw = CGFloat(size.cell_width_px) / scale, ch = CGFloat(size.cell_height_px) / scale
        guard cw > 0, ch > 0 else { return nil }
        let x = p.x - Self.padding.left, y = frame.height - p.y - Self.padding.top
        guard x >= 0, y >= 0 else { return nil }
        let column = Int(x / cw), row = Int(y / ch)
        guard column < Int(size.columns), row < Int(size.rows) else { return nil }
        return (row, column)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let surface,
              ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, Self.mods(event.modifierFlags))
        else { return super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let surface,
              ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, Self.mods(event.modifierFlags))
        else { return super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, Self.button(event.buttonNumber), Self.mods(event.modifierFlags))
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, Self.button(event.buttonNumber), Self.mods(event.modifierFlags))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isCovered(event) else { return }
        pointer.set()
        sendMousePos(event)
    }

    override func mouseExited(with event: NSEvent) {
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, Self.mods(event.modifierFlags))
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isCovered(event) else { return }
        sendMousePos(event)
    }

    /// Something lies over the terminal under the mouse (a panel in focus mode): a tracking
    /// area reports the mouse all the same. The program sees it leave.
    private var wasCovered = false
    private func isCovered(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView, let root = content.superview else { return false }
        let hit = content.hitTest(root.convert(event.locationInWindow, from: nil))
        let covered = hit.map { $0 !== self && !$0.isDescendant(of: self) } ?? true
        if covered, !wasCovered, let surface, NSEvent.pressedMouseButtons == 0 {
            ghostty_surface_mouse_pos(surface, -1, -1, Self.mods(event.modifierFlags))
            NSCursor.arrow.set()
        } else if wasCovered, !covered {
            pointer.set()
        }
        wasCovered = covered
        return covered
    }
    override func mouseDragged(with event: NSEvent) { sendMousePos(event) }
    override func rightMouseDragged(with event: NSEvent) { sendMousePos(event) }
    override func otherMouseDragged(with event: NSEvent) { sendMousePos(event) }

    private func sendMousePos(_ event: NSEvent) {
        guard let surface else { return }
        let pos = convert(event.locationInWindow, from: nil)
        saidLink = false
        saidShape = false
        ghostty_surface_mouse_pos(surface, pos.x, frame.height - pos.y, mouseMods(event.modifierFlags))
        // Straight from a link it announces onto one it does not, only the pointer's shape
        // tells that the first is left.
        if saidShape, !saidLink { linkHovered(nil) }
    }

    /// The link under the mouse whose address its text does not say (⌘ held), nil: none.
    func linkHovered(_ url: String?) {
        saidLink = true
        guard url != hoveredLink else { return }
        hoveredLink = url
        emit?(.linkHovered(url))
    }
    private var hoveredLink: String?, saidLink = false, saidShape = false

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precision = event.hasPreciseScrollingDeltas
        if precision { x *= 2; y *= 2 }
        var mods: Int32 = precision ? 1 : 0
        mods |= Int32(Self.momentum(event.momentumPhase)) << 1
        ghostty_surface_mouse_scroll(surface, x, y, mods)
    }

    override func pressureChange(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
        prevPressureStage = event.stage
    }

    // MARK: Keyboard (technical-design.md §4.3)

    override func keyDown(with event: NSEvent) {
        guard let surface else {
            interpretKeyEvents([event])
            return
        }

        // Translate mods for option-as-alt etc. Must reuse the original event object when
        // nothing changed, otherwise Korean input breaks (upstream note).
        let translationModsGhostty = Self.flags(ghostty_surface_key_translation_mods(surface, Self.mods(event.modifierFlags)))
        var translationMods = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if translationModsGhostty.contains(flag) { translationMods.insert(flag) } else { translationMods.remove(flag) }
        }
        let translationEvent: NSEvent
        if translationMods == event.modifierFlags {
            translationEvent = event
        } else {
            translationEvent = NSEvent.keyEvent(
                with: event.type, location: event.locationInWindow, modifierFlags: translationMods,
                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                characters: event.characters(byApplyingModifiers: translationMods) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        let markedTextBefore = markedText.length > 0
        let keyboardIdBefore: String? = markedTextBefore ? nil : Self.keyboardLayoutID

        lastPerformKeyEvent = nil
        interpretKeyEvents([translationEvent])

        // Input source switched by this key (e.g. Ctrl+Space): the IME consumed it.
        if !markedTextBefore && keyboardIdBefore != Self.keyboardLayoutID { return }

        syncPreedit(clearIfNeeded: markedTextBefore)

        // Composing if preedit exists now, or existed before this key (the key ended or
        // cancelled composition and must not be encoded — e.g. Esc, Backspace, Enter).
        let composing = markedText.length > 0 || markedTextBefore

        if markedTextBefore, let list = keyTextAccumulator, !list.isEmpty {
            for text in list where !Self.suppressComposingControl(text, composing: composing) {
                _ = committedTextAction(action, text: text)
            }
            if shouldReplayCommittedPreeditKey(translationEvent) {
                _ = keyAction(action, event: event, translationEvent: translationEvent, composing: false)
            }
            return
        }

        if let list = keyTextAccumulator, !list.isEmpty {
            for text in list where !Self.suppressComposingControl(text, composing: composing) {
                _ = keyAction(action, event: event, translationEvent: translationEvent, text: text)
            }
        } else {
            if Self.suppressComposingControl(event.characters, composing: composing) { return }
            _ = keyAction(action, event: event, translationEvent: translationEvent,
                          text: Self.ghosttyCharacters(translationEvent), composing: composing)
        }
    }

    override func keyUp(with event: NSEvent) {
        _ = keyAction(GHOSTTY_ACTION_RELEASE, event: event)
    }

    #if DEBUG
    /// Whether libghostty has a binding for this key press (self-tests of §16.2).
    func isBinding(_ event: NSEvent) -> Bool {
        guard let surface else { return false }
        var kev = Self.keyEvent(event, GHOSTTY_ACTION_PRESS)
        var flags = ghostty_binding_flags_e(0)
        return (event.characters ?? "").withCString { ptr in
            kev.text = ptr
            return ghostty_surface_key_is_binding(surface, kev, &flags)
        }
    }
    #endif

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, focused, let surface else { return false }

        // Ghostty bindings (Cmd+C/V/Q/W, Cmd +/- ...) are handled by libghostty itself.
        var kev = Self.keyEvent(event, GHOSTTY_ACTION_PRESS)
        var flags = ghostty_binding_flags_e(0)
        let isBinding = (event.characters ?? "").withCString { ptr in
            kev.text = ptr
            return ghostty_surface_key_is_binding(surface, kev, &flags)
        }
        if isBinding {
            keyDown(with: event)
            return true
        }

        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            if !event.modifierFlags.contains(.control) { return false }
            equivalent = "\r"
        case "/":
            if !event.modifierFlags.contains(.control) ||
                !event.modifierFlags.isDisjoint(with: [.shift, .command, .option]) { return false }
            equivalent = "_"
        default:
            if event.timestamp == 0 { return false }
            if !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control) {
                lastPerformKeyEvent = nil
                return false
            }
            if let last = lastPerformKeyEvent {
                lastPerformKeyEvent = nil
                if last == event.timestamp {
                    equivalent = event.characters ?? ""
                    break
                }
            }
            lastPerformKeyEvent = event.timestamp
            return false
        }

        guard let finalEvent = NSEvent.keyEvent(
            with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: equivalent, charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
        keyDown(with: finalEvent)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        let mod: UInt32
        switch event.keyCode {
        case 0x39: mod = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: mod = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: mod = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: mod = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        // Shift toggles Chinese/English in pinyin IMEs; never forward mods mid-composition.
        if hasMarkedText() { return }

        let mods = Self.mods(event.modifierFlags)
        var action = GHOSTTY_ACTION_RELEASE
        if mods.rawValue & mod != 0 {
            let raw = event.modifierFlags.rawValue
            let sidePressed: Bool
            switch event.keyCode {
            case 0x3C: sidePressed = raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3E: sidePressed = raw & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3D: sidePressed = raw & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x36: sidePressed = raw & UInt(NX_DEVICERCMDKEYMASK) != 0
            default: sidePressed = true
            }
            if sidePressed { action = GHOSTTY_ACTION_PRESS }
        }
        _ = keyAction(action, event: event)
        // ⌘ went down over a program that has the mouse: underline the link under the pointer.
        if mod == GHOSTTY_MODS_SUPER.rawValue, event.modifierFlags.contains(.command), isMouseCaptured, pointerIsOver { sendMousePos(event) }
    }

    private func keyAction(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) -> Bool {
        guard let surface else { return false }
        if action == GHOSTTY_ACTION_PRESS, !composing, event.keyCode == 0x24 || event.keyCode == 0x4C, !event.modifierFlags.contains(.command) { noteCommandLine() }
        var kev = Self.keyEvent(event, action, translationMods: translationEvent?.modifierFlags)
        kev.composing = composing
        func send() -> Bool {
            if action != GHOSTTY_ACTION_RELEASE {
                var flags = ghostty_binding_flags_e(0)
                hostIO.keyPressed(isBinding: ghostty_surface_key_is_binding(surface, kev, &flags))
            }
            return userAction { ghostty_surface_key(surface, kev) }
        }
        if let text = Self.keyEventText(text) {
            return text.withCString { ptr in
                kev.text = ptr
                return send()
            }
        }
        return send()
    }

    private func shouldReplayCommittedPreeditKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 0x7D, 0x7C, 0x7E: return true // down, right, up
        case 0x7B: return !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command]) // left
        default: return false
        }
    }

    /// Text committed by the IME, sent as a key event with no physical key.
    private func committedTextAction(_ action: ghostty_input_action_e, text: String) -> Bool {
        guard let surface else { return false }
        var kev = ghostty_input_key_s()
        kev.action = action
        kev.keycode = 0
        kev.composing = false
        kev.mods = GHOSTTY_MODS_NONE
        kev.consumed_mods = GHOSTTY_MODS_NONE
        kev.unshifted_codepoint = 0
        return text.withCString { ptr in
            kev.text = ptr
            return ghostty_surface_key(surface, kev)
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let str = markedText.string
            let len = str.utf8CString.count
            if len > 0 {
                str.withCString { ghostty_surface_preedit(surface, $0, UInt(len - 1)) }
            }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    // MARK: NSTextInputClient

    func hasMarkedText() -> Bool { markedText.length > 0 }

    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange()
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let v as NSAttributedString: markedText = NSMutableAttributedString(attributedString: v)
        case let v as String: markedText = NSMutableAttributedString(string: v)
        default: return
        }
        // Outside keyDown (e.g. layout switch mid-composition) update immediately.
        if keyTextAccumulator == nil { syncPreedit() }
    }

    func unmarkText() {
        if markedText.length > 0 {
            markedText.mutableString.setString("")
            syncPreedit()
        }
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return NSRect(origin: frame.origin, size: .zero) }
        var x: Double = 0, y: Double = 0
        var width: Double = cellSize.width, height: Double = cellSize.height
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        if range.length == 0, width > 0 {
            width = 0
            x += cellSize.width * Double(range.location + range.length)
        }
        // Ghostty's origin is top-left; AppKit's is bottom-left.
        let viewRect = NSRect(x: x, y: frame.size.height - y, width: width, height: max(height, cellSize.height))
        let winRect = convert(viewRect, to: nil)
        guard let window else { return winRect }
        return window.convertToScreen(winRect)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil else { return }
        var chars = ""
        switch string {
        case let v as NSAttributedString:
            chars = v.string
        case let v as NSString:
            if v.length == 1, UTF16.isLeadSurrogate(v.character(at: 0)) {
                leadSurrogate = v.character(at: 0)
                chars = ""
            } else if v.length == 1, UTF16.isTrailSurrogate(v.character(at: 0)) {
                if let lead = leadSurrogate { chars = String(decoding: [lead, v.character(at: 0)], as: UTF16.self) }
                leadSurrogate = nil
            } else {
                chars = v as String
                leadSurrogate = nil
            }
        default:
            return
        }

        unmarkText()

        if var acc = keyTextAccumulator {
            acc.append(chars)
            keyTextAccumulator = acc
            return
        }
        // Outside keyDown (candidate clicked with the mouse, emoji picker): typed input,
        // never a paste.
        if !chars.isEmpty { _ = committedTextAction(GHOSTTY_ACTION_PRESS, text: chars) }
    }

    /// Swallow unhandled commands (no NSBeep); re-dispatch Cmd/Ctrl keys we deferred.
    override func doCommand(by selector: Selector) {
        if let last = lastPerformKeyEvent, let current = NSApp.currentEvent, last == current.timestamp {
            NSApp.sendEvent(current)
        }
    }

    // MARK: Menu actions

    @objc func copy(_ sender: Any?) { bindingAction("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) { userAction { bindingAction("paste_from_clipboard") } }
    @objc override func selectAll(_ sender: Any?) { bindingAction("select_all") }

    /// Text between two cells, both included; soft-wrapped rows are one line unless
    /// `rectangle`. nil when there is no such place.
    func read(_ tl: ghostty_point_s, _ br: ghostty_point_s, rectangle: Bool = false) -> String? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, ghostty_selection_s(top_left: tl, bottom_right: br, rectangle: rectangle), &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let p = text.text else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(text.text_len)), as: UTF8.self)
    }

    static func point(_ tag: ghostty_point_tag_e, x: Int, y: Int) -> ghostty_point_s {
        ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_EXACT, x: UInt32(max(0, x)), y: UInt32(max(0, y)))
    }

    /// Selects the whole output that row `y` of the view is in, as ⌘ and three clicks on it do.
    /// false: that row was not printed by a command. Links are left alone: ⌘ is down for the
    /// last press only, and never when the button is let go.
    func selectOutput(at y: Int) -> Bool {
        guard let surface, !isMouseCaptured else { return false }
        let m = rowMetrics
        func click(_ x: CGFloat, _ mods: ghostty_input_mods_e) {
            ghostty_surface_mouse_pos(surface, x, m.top + (CGFloat(y) + 0.5) * m.cellHeight, GHOSTTY_MODS_NONE)
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mods)
            ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_NONE)
        }
        // Elsewhere first: a click of a moment ago does not count along.
        click(frame.width - Self.padding.right - 1, GHOSTTY_MODS_NONE)
        let x = Self.padding.left + 1
        click(x, GHOSTTY_MODS_NONE)
        click(x, GHOSTTY_MODS_NONE)
        click(x, GHOSTTY_MODS_SUPER)
        return ghostty_surface_has_selection(surface)
    }

    /// One visible row as text (a rectangle selection: soft-wrapped rows stay apart).
    func viewportRow(_ y: Int) -> String? {
        guard let surface, y < Int(ghostty_surface_size(surface).rows) else { return nil }
        return row(GHOSTTY_POINT_VIEWPORT, y)
    }
    /// The same of any row, counted from the beginning of the history.
    func screenRow(_ y: Int) -> String? { row(GHOSTTY_POINT_SCREEN, y) }

    private func row(_ tag: ghostty_point_tag_e, _ y: Int) -> String? {
        guard let surface, y >= 0 else { return nil }
        let columns = Int(ghostty_surface_size(surface).columns)
        guard columns > 0, let text = read(Self.point(tag, x: 0, y: y), Self.point(tag, x: columns - 1, y: y), rectangle: true) else { return nil }
        // Trailing blanks off (every visible row is read ten times a second for the
        // timestamp column: no regular expression here).
        var s = Substring(text)
        while let last = s.last, last.isWhitespace { s.removeLast() }
        return String(s)
    }

    // MARK: Finding things in the text (technical-design.md §13 快速选取, 拷贝上一条命令的输出)

    /// The lines commands were typed on, up to the cursor, the newest last.
    private(set) var typedLines: [LastOutput.Typed] = []
    /// Return at the prompt of a shell that marks its commands: the line, and the row of the
    /// live screen it starts in.
    var onCommandTyped: ((String, Int, CommandMarks) -> Void)?
    /// What the output stream says of the shell's commands (set by the engine).
    var commandMarks: () -> CommandMarks = { CommandMarks() }

    /// Return is about to go to the program.
    private func noteCommandLine() {
        guard let (l, first, _) = cursorLine() else { return }
        var s = Substring(l)
        while let last = s.last, last.isWhitespace { s.removeLast() }
        guard !s.isEmpty else { return }
        let marks = commandMarks()
        typedLines.append(.init(String(s), before: LastOutput.unfinished(in: l, marks)))
        if marks.known, !marks.running { onCommandTyped?(String(s), first, marks) }
        if typedLines.count > 50 { typedLines.removeFirst() }
    }

    /// Whether the line in row `y` goes on in the next row: the terminal cut it there.
    private func wraps(_ tag: ghostty_point_tag_e, _ y: Int, _ columns: Int) -> Bool {
        guard let s = read(Self.point(tag, x: columns - 1, y: y), Self.point(tag, x: 0, y: y + 1)) else { return false }
        return !s.isEmpty && !s.contains(where: \.isNewline)
    }

    /// The cursor's line up to the cursor, and the rows it covers (of the live screen,
    /// wherever the view is scrolled to).
    func cursorLine() -> (text: String, first: Int, last: Int)? {
        guard let (row, column, columns) = cursorCell() else { return nil }
        var first = row
        while first > 0, wraps(GHOSTTY_POINT_ACTIVE, first - 1, columns) { first -= 1 }
        guard column > 0 || first < row else { return ("", row, row) }
        let end = column > 0 ? Self.point(GHOSTTY_POINT_ACTIVE, x: min(column, columns) - 1, y: row) : Self.point(GHOSTTY_POINT_ACTIVE, x: columns - 1, y: row - 1)
        return (read(Self.point(GHOSTTY_POINT_ACTIVE, x: 0, y: first), end) ?? "", first, row)
    }

    /// The cursor's place on the live screen, and how many columns that has.
    private func cursorCell() -> (row: Int, column: Int, columns: Int)? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface), columns = Int(size.columns)
        let cw = CGFloat(size.cell_width_px) / scale, ch = CGFloat(size.cell_height_px) / scale
        guard columns > 0, cw > 0, ch > 0 else { return nil }
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)      // the middle of its cell's lower edge
        return (min(max(0, Int(((y - Self.padding.top) / ch).rounded()) - 1), Int(size.rows) - 1), max(0, Int((x - Self.padding.left) / cw)), columns)
    }

    // MARK: For the next run (technical-design.md §20.4)

    /// What an earlier run showed is being put back: nothing in it is news.
    var isReplaying = false
    func resume(typed: [LastOutput.Typed]) { typedLines = typed }

    /// All the terminal shows. Its reader stands between two reads; the terminal is left on
    /// its main screen, for a carTerm that is about to go. nil: it does not answer (a file is
    /// being sent through it).
    func screen(palette: [UInt32: Int]) async -> TerminalScreen? {
        guard !hostIO.isTakenOver, let first = await ask(), let shown = export() else { return nil }
        let size = hostIO.size
        var side = first.side
        side.text = TerminalScreen.following(shown, palette: palette)
        var s = TerminalScreen(columns: Int(size.cols), rows: Int(size.rows), main: side)
        s.modes = first.modes
        if let r = first.region, r != "1;\(size.rows)" { s.region = r }
        s.marks = commandMarks()
        s.typed = typedLines
        if let how = first.full {
            s.full = side
            // As the program does when it ends: the cursor and colours it found come back.
            feed(Data("\u{1B}[?\(how)l".utf8))
            guard let second = await ask(), let below = export() else { return nil }
            s.main = second.side
            s.main.text = TerminalScreen.following(below, palette: palette)
        }
        return s
    }

    /// What it shows, for a phone (technical-design.md §21.3): the terminal stays as it is, so
    /// under a full-screen program the main screen is left out. While the output is held.
    /// `more`: there is history above these lines.
    func picture(lines: Int, palette: [UInt32: Int]) async -> (screen: TerminalScreen, more: Bool)? {
        guard let a = await ask(), let shown = export() else { return nil }
        let size = hostIO.size, rows = Int(size.rows)
        let tail = TerminalScreen.tail(shown, lines: max(lines, rows))
        var s = TerminalScreen(columns: Int(size.cols), rows: rows, main: a.side)
        s.main.text = TerminalScreen.following(tail.text, palette: palette)
        s.modes = a.modes
        if let r = a.region, r != "1;\(rows)" { s.region = r }
        if a.full != nil { s.full = s.main; s.main = .init() }
        return (s, tail.more)
    }

    /// libghostty writes a file of its own and copies its path: neither stays, and the
    /// clipboard is not touched.
    private func export() -> Data? {
        guard let surface else { return nil }
        let action = "write_screen_file:copy,vt"
        var path: String?
        TerminalEngine.copied = { path = $0 }
        defer { TerminalEngine.copied = nil }
        _ = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
        guard let path else { return nil }
        let file = URL(fileURLWithPath: path)
        defer { try? FileManager.default.removeItem(at: file); rmdir(file.deletingLastPathComponent().path) }
        return try? Data(contentsOf: file)
    }

    private func feed(_ d: Data) {
        guard let surface else { return }
        d.withUnsafeBytes { TerminalEngine.write(surface, $0) }
    }

    /// What the export leaves out. The program does not see the answers, and gets what is not
    /// one of them.
    private func ask() async -> TerminalScreen.Answers? {
        let q = TerminalQuestion()
        guard surface != nil, hostIO.ask(q) else { return nil }
        feed(TerminalScreen.questions)
        for _ in 0..<250 where !q.isComplete { try? await Task.sleep(for: .milliseconds(2)) }
        return q.isComplete ? TerminalScreen.answers(q.answers, fresh: Self.fresh) : nil
    }
    /// Modes that are on in a new terminal: these need no mention, nor do the others when off.
    private static let fresh = TerminalModes(on: TerminalModes.onAtFirst, off: TerminalModes.known.filter { !TerminalModes.onAtFirst.contains($0) })

    /// All text down to the cursor, line by line, the cursor's own last.
    func linesToCursor() -> [String] {
        guard let surface, let c = cursorLine() else { return [] }
        let columns = Int(ghostty_surface_size(surface).columns)
        let top = ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        // The row above the cursor's line; at the top of the screen there is only history.
        let above = c.first > 0 ? read(top, Self.point(GHOSTTY_POINT_ACTIVE, x: columns - 1, y: c.first - 1)) : nil
        return (above.map { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) } ?? []) + [c.text]
    }

    /// What the view shows now, row by row.
    func screenText() -> ScreenText? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface), rows = Int(size.rows), columns = Int(size.columns)
        guard rows > 0, columns > 0, size.cell_width_px > 0 else { return nil }
        return ScreenText(rows: (0..<rows).map { viewportRow($0) ?? "" },
                          wraps: (0..<rows).map { $0 + 1 < rows && wraps(GHOSTTY_POINT_VIEWPORT, $0, columns) },
                          columns: columns, cell: CGSize(width: CGFloat(size.cell_width_px) / scale, height: CGFloat(size.cell_height_px) / scale),
                          origin: CGPoint(x: Self.padding.left, y: Self.padding.top))
    }

    /// The row at the top of the view and how many there are, history included, now: the
    /// scrollbar's report comes with the next frame, after what was printed.
    var position: (top: Int, total: Int)? {
        guard let surface else { return nil }
        var s = ghostty_surface_smooth_scroll_s()
        ghostty_surface_smooth_scroll(surface, &s)
        return (Int(clamping: s.row), Int(clamping: s.max_row) + Int(ghostty_surface_size(surface).rows))
    }

    /// Whether each of these visible rows goes on in the next. Only a row full to the edge
    /// can: the others are not asked about (this runs ten times a second).
    func viewportWraps(_ rows: [String]) -> [Bool] {
        guard let surface else { return [] }
        let columns = Int(ghostty_surface_size(surface).columns)
        return rows.indices.map { i in
            // A wide character that did not fit leaves the last cell empty.
            i + 1 < rows.count && rows[i].utf8.count >= columns - 1 && !rows[i + 1].isEmpty && wraps(GHOSTTY_POINT_VIEWPORT, i, columns)
        }
    }

    /// The live screen, wherever the view is scrolled to, and the history above it, as text:
    /// soft-wrapped rows are one line.
    func text(history: Bool) -> String? {
        guard let surface else { return nil }
        let tl = ghostty_point_s(tag: history ? GHOSTTY_POINT_SCREEN : GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        let br = ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, ghostty_selection_s(top_left: tl, bottom_right: br, rectangle: false), &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let p = text.text else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(text.text_len)), as: UTF8.self)
    }

    /// Rows, row height (points) and the first row's top (the padding above it).
    var rowMetrics: (rows: Int, columns: Int, cellHeight: CGFloat, top: CGFloat) {
        guard let surface else { return (0, 0, 0, 0) }
        let size = ghostty_surface_size(surface)
        return (Int(size.rows), Int(size.columns), CGFloat(size.cell_height_px) / scale, Self.padding.top)
    }

    private static let padding = TerminalConfig.padding
    /// Both sides together, in pixels, each rounded as libghostty does.
    private static func padding(at scale: CGFloat) -> (x: CGFloat, y: CGFloat) {
        func px(_ v: Double) -> CGFloat { (v * scale).rounded(.down) }
        return (px(padding.left) + px(padding.right), px(padding.top) + px(padding.bottom))
    }

    /// The grid a view of `size` points would have: what fits between the paddings.
    func grid(for size: NSSize) -> (cols: Int, rows: Int)? {
        guard let surface else { return nil }
        let m = ghostty_surface_size(surface)
        guard m.cell_width_px > 0, m.cell_height_px > 0 else { return nil }
        let pad = Self.padding(at: scale)
        let w = (size.width * scale).rounded(.down) - pad.x, h = (size.height * scale).rounded(.down) - pad.y
        return (max(1, Int(w / CGFloat(m.cell_width_px))), max(1, Int(h / CGFloat(m.cell_height_px))))
    }

    /// The view size whose grid is exactly `cols` x `rows` (one pixel to spare each way).
    func viewSize(cols: Int, rows: Int) -> NSSize? {
        guard let surface else { return nil }
        let m = ghostty_surface_size(surface)
        guard m.cell_width_px > 0, m.cell_height_px > 0 else { return nil }
        let pad = Self.padding(at: scale)
        return NSSize(width: (CGFloat(cols) * CGFloat(m.cell_width_px) + pad.x + 1) / scale,
                      height: (CGFloat(rows) * CGFloat(m.cell_height_px) + pad.y + 1) / scale)
    }

    var cellWidthPixels: CGFloat { surface.map { CGFloat(ghostty_surface_size($0).cell_width_px) } ?? 0 }

    /// What is selected, and the row of the view it begins on (nil: it begins elsewhere).
    var selection: (text: String, row: Int?, last: Int?)? {
        var text = ghostty_text_s()
        guard let surface, ghostty_surface_has_selection(surface), ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let p = text.text, text.text_len > 0 else { return nil }
        let columns = Int(ghostty_surface_size(surface).columns)
        let seen = text.tl_px_x >= 0 && columns > 0, from = Int(text.offset_start)
        return (String(decoding: UnsafeRawBufferPointer(start: p, count: Int(text.text_len)), as: UTF8.self),
                seen ? from / columns : nil, seen ? (from + max(1, Int(text.offset_len)) - 1) / columns : nil)
    }

    #if DEBUG
    var selectedText: String? { selection?.text }

    /// The visible screen as text (self-tests only).
    func visibleText() -> String? {
        guard let surface else { return nil }
        let tl = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        let br = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, ghostty_selection_s(top_left: tl, bottom_right: br, rectangle: false), &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let p = text.text else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(text.text_len)), as: UTF8.self)
    }
    #endif

    /// Asked as for a new window: for a tab libghostty would also hand over a directory that
    /// nobody frees.
    var fontSize: Double { surface.map { Double(ghostty_surface_inherited_config($0, GHOSTTY_SURFACE_CONTEXT_WINDOW).font_size) } ?? 0 }

    @discardableResult
    func bindingAction(_ name: String) -> Bool {
        guard let surface else { return false }
        hostIO.keyPressed(isBinding: true)
        return name.withCString { ghostty_surface_binding_action(surface, $0, UInt(name.utf8.count)) }
    }

    /// Types `text` as key input (like an IME commit), then optionally presses Return.
    // MARK: Drops (carTerm addition): files panel rows or Finder files -> quoted paths.
    // NSView has no implementation of these, so nothing is forwarded to super.

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropOperation(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropOperation(sender)
    }

    private func dropOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        guard !DroppedPaths.paths(on: pb).isEmpty || (onUpload != nil && TerminalUpload.isOffered(on: pb)) else { return [] }
        return sender.draggingSourceOperationMask.contains(.copy) ? .copy : .generic
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        // A server's terminal: Finder files and images go up first (§6.4).
        if let onUpload, let u = TerminalUpload.from(pb), onUpload(u) {
            window?.makeFirstResponder(self)
            return true
        }
        let text = DroppedPaths.text(for: DroppedPaths.paths(on: pb))
        guard !text.isEmpty else { return false }
        window?.makeFirstResponder(self)
        typeText(text, pressReturn: false)
        return true
    }

    /// Set for a server's terminal: takes files and images dropped or pasted (§6.4).
    var onUpload: ((TerminalUpload) -> Bool)?
    /// Inside the user's own key press or menu command: a clipboard read then is a paste,
    /// not a program asking through OSC 52.
    private(set) var inUserAction = 0

    func userAction<T>(_ body: () -> T) -> T {
        inUserAction += 1
        defer { inUserAction -= 1 }
        return body()
    }

    /// Presses a key for a program (§14.7), encoded as the terminal's program asked for.
    func press(_ key: TerminalKey) {
        guard let surface else { return }
        if let c = key.meta { _ = bindingAction("esc:\(c)"); return }
        if key.code == 0x24 { noteCommandLine() }
        hostIO.keyPressed(isBinding: false)
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            var k = ghostty_input_key_s()
            k.action = action
            k.keycode = key.code
            var m = GHOSTTY_MODS_NONE.rawValue
            if key.control { m |= GHOSTTY_MODS_CTRL.rawValue }
            if key.shift { m |= GHOSTTY_MODS_SHIFT.rawValue }
            if key.option { m |= GHOSTTY_MODS_ALT.rawValue }
            k.mods = ghostty_input_mods_e(m)
            k.consumed_mods = GHOSTTY_MODS_NONE
            k.composing = false
            k.unshifted_codepoint = key.character?.unicodeScalars.first?.value ?? 0
            if action == GHOSTTY_ACTION_PRESS, let c = key.character {
                String(c).withCString { k.text = $0; _ = ghostty_surface_key(surface, k) }
            } else {
                k.text = nil
                _ = ghostty_surface_key(surface, k)
            }
        }
    }

    func typeText(_ text: String, pressReturn: Bool) {
        if !text.isEmpty { _ = committedTextAction(GHOSTTY_ACTION_PRESS, text: text) }
        guard pressReturn, let surface else { return }
        noteCommandLine()
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            var k = ghostty_input_key_s()
            k.action = action
            k.keycode = 0x24 // kVK_Return; libghostty encodes Enter from the physical key
            k.mods = GHOSTTY_MODS_NONE
            k.consumed_mods = GHOSTTY_MODS_NONE
            k.text = nil
            k.composing = false
            k.unshifted_codepoint = 0x0D
            _ = ghostty_surface_key(surface, k)
        }
    }

    /// Bracketed paste via libghostty (`ghostty_surface_text` is treated as a paste).
    func pasteText(_ text: String) {
        guard let surface else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    /// Foreground process of the terminal (local surfaces), or nil.
    var foregroundPID: pid_t? { hostIO.foregroundPID }

    func updateConfig(_ cfg: ghostty_config_t) {
        guard let surface else { return }
        ghostty_surface_update_config(surface, cfg)
    }

    /// carTerm is about to give the terminal a config whose colours are `dark` (or light): the
    /// light/dark reports say so, and those the update causes are not for a shell at its
    /// prompt (§4.10).
    func schemeChanging(dark: Bool) { hostIO.schemeChanging(dark: dark) }
    func setScheme(dark: Bool) { hostIO.setScheme(dark: dark) }

    // MARK: Helpers (ported)

    static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var m: UInt32 = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { m |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { m |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { m |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { m |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(m)
    }

    static func flags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var f = NSEvent.ModifierFlags(rawValue: 0)
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { f.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { f.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { f.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { f.insert(.command) }
        return f
    }

    static func keyEvent(
        _ event: NSEvent, _ action: ghostty_input_action_e, translationMods: NSEvent.ModifierFlags? = nil
    ) -> ghostty_input_key_s {
        var k = ghostty_input_key_s()
        k.action = action
        k.keycode = UInt32(event.keyCode)
        k.text = nil
        k.composing = false
        k.mods = mods(event.modifierFlags)
        // Heuristic from upstream: control and command never contribute to text translation.
        k.consumed_mods = mods((translationMods ?? event.modifierFlags).subtracting([.control, .command]))
        k.unshifted_codepoint = 0
        if event.type == .keyDown || event.type == .keyUp,
           let chars = event.characters(byApplyingModifiers: []),
           let cp = chars.unicodeScalars.first {
            k.unshifted_codepoint = cp.value
        }
        return k
    }

    static func ghosttyCharacters(_ event: NSEvent) -> String? {
        guard let characters = event.characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return nil }
        }
        return characters
    }

    /// nil for empty text or text starting with an ASCII control character; Ghostty encodes
    /// those itself from the physical key.
    static func keyEventText(_ s: String?) -> String? {
        guard let s, let first = s.unicodeScalars.first else { return nil }
        if first.value < 0x20 || first.value == 0x7F { return nil }
        return s
    }

    static func suppressComposingControl(_ text: String?, composing: Bool) -> Bool {
        guard composing, let text else { return false }
        let scalars = text.unicodeScalars
        guard let scalar = scalars.first, scalars.index(after: scalars.startIndex) == scalars.endIndex else { return false }
        return scalar.value < 0x20
    }

    static var keyboardLayoutID: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    static func button(_ n: Int) -> ghostty_input_mouse_button_e {
        switch n {
        case 0: return GHOSTTY_MOUSE_LEFT
        case 1: return GHOSTTY_MOUSE_RIGHT
        case 2: return GHOSTTY_MOUSE_MIDDLE
        case 3: return GHOSTTY_MOUSE_EIGHT
        case 4: return GHOSTTY_MOUSE_NINE
        case 5: return GHOSTTY_MOUSE_SIX
        case 6: return GHOSTTY_MOUSE_SEVEN
        case 7: return GHOSTTY_MOUSE_FOUR
        case 8: return GHOSTTY_MOUSE_FIVE
        case 9: return GHOSTTY_MOUSE_TEN
        case 10: return GHOSTTY_MOUSE_ELEVEN
        default: return GHOSTTY_MOUSE_UNKNOWN
        }
    }

    static func momentum(_ phase: NSEvent.Phase) -> UInt8 {
        switch phase {
        case .began: return 1
        case .stationary: return 2
        case .changed: return 3
        case .ended: return 4
        case .cancelled: return 5
        case .mayBegin: return 6
        default: return 0
        }
    }
}
