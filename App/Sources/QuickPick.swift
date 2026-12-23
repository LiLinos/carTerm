import AppKit
import SessionCore
import TerminalEngine

/// ⌘J (technical-design.md §13 快速选取): a letter on every URL, path, commit id and address
/// on the terminal's screen. The letter copies it, ⇧ and the letter opens it. Nothing moves
/// meanwhile: output waits. ↑ or ↓ turns to whole lines: the arrows move, with ⇧ they extend,
/// ↩ copies (§13 按键盘选整行).
@MainActor
final class QuickPick: NSView {
    private(set) static weak var current: QuickPick?
    /// The key press that ended the last one: the same shortcut again only puts it away.
    private static var endedBy: TimeInterval = 0
    /// Nobody chooses for that long: the program must not wait for good.
    private static let patience: TimeInterval = 30

    private let surface: TerminalSurface
    private var screen: ScreenText
    private let cursor: Int?
    private var lines: LineSelection? { didSet { needsDisplay = true } }
    /// The view is on its way to the next row; how far it has gone.
    private var scrolling = false, gone = 0
    private let palette: Palette
    /// Opens it (⇧); false when there is nothing to open, and it is copied.
    private let open: (ScreenPick) -> Bool
    /// Labels are shared by what is the same: the eye finds one where it looks.
    private let picks: [(pick: ScreenPick, label: String)]
    private var ended: () -> Void = {}
    private var typed = "" { didSet { needsDisplay = true } }
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// `cursor`: the prompt's row on the screen, if it is in view.
    static func start(on surface: TerminalSurface, cursor: Int?, palette: Palette, ended: @escaping () -> Void = {}, open: @escaping (ScreenPick) -> Bool) {
        if let c = current { c.end(); return }
        if let e = NSApp.currentEvent, e.type == .keyDown, e.timestamp == endedBy { return }
        guard let host = surface.view.superview, let screen = surface.holdScreen() else { NSSound.beep(); return }
        let found = ScreenPicks.find(rows: screen.rows, wraps: screen.wraps, columns: screen.columns)
        guard !found.isEmpty || screen.rows.contains(where: { !$0.isEmpty }) else {
            surface.resumeOutput()
            say(L("屏幕是空的，没有可以选取的"), in: host.window, for: 3)
            return
        }
        let p = QuickPick(surface, screen, cursor, found, palette, open)
        current = p
        p.ended = ended
        host.addSubview(p, positioned: .above, relativeTo: surface.view)
        p.frame = surface.view.frame
        p.begin()
    }

    private init(_ surface: TerminalSurface, _ screen: ScreenText, _ cursor: Int?, _ found: [ScreenPick], _ palette: Palette, _ open: @escaping (ScreenPick) -> Bool) {
        self.surface = surface
        self.screen = screen
        self.cursor = cursor
        self.palette = palette
        self.open = open
        // From the prompt up: the last output is what one wants most, under the best keys.
        func same(_ p: ScreenPick) -> String { "\(p.text)\n\(p.line ?? 0)" }
        var names: [String] = []
        for p in found.reversed() where !names.contains(same(p)) { names.append(same(p)) }
        let labels = Dictionary(uniqueKeysWithValues: zip(names, ScreenPicks.labels(names.count)))
        picks = found.compactMap { p in labels[same(p)].map { (p, $0) } }
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func begin() {
        if picks.isEmpty { selectLines() } else { Self.say(L("快速选取：按字母拷贝，⇧ 加字母打开，↑ 选整行，esc 取消"), in: window) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] e in
            let keep = MainActor.assumeIsolated { () -> Bool in
                guard let self, e.window === self.window else { return true }
                if e.type == .keyDown { return !self.key(e) }
                self.end()
                return true
            }
            return keep ? e : nil
        }
        let c = NotificationCenter.default
        func ends(_ n: Notification.Name, _ object: AnyObject?) {
            observers.append(c.addObserver(forName: n, object: object, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.end() } })
        }
        surface.view.postsFrameChangedNotifications = true
        ends(NSView.frameDidChangeNotification, surface.view)
        ends(NSWindow.didResignKeyNotification, window)
        waitForKeys()
    }

    private var keys = 0
    private func waitForKeys() {
        keys += 1
        let n = keys
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in
            MainActor.assumeIsolated { if let self, self.keys == n { self.end() } }
        }
    }

    private func end() {
        guard monitor != nil else { return }
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if gone != 0 { surface.runBindingAction("scroll_page_lines:\(-gone)") }
        surface.resumeOutput()
        Self.current = nil
        Self.say(nil, in: window)
        removeFromSuperview()
        ended()
    }

    // Another tab, or this one closed.
    override func viewDidHide() { super.viewDidHide(); end() }
    override func viewWillMove(toWindow w: NSWindow?) { super.viewWillMove(toWindow: w); if w == nil { end() } }

    // MARK: Keys

    /// Whether the key was for the letters (else it goes on to where it was meant).
    private func key(_ e: NSEvent) -> Bool {
        waitForKeys()
        let up = e.keyCode == 126, down = e.keyCode == 125
        if e.modifierFlags.isDisjoint(with: [.command, .control, .option]) || (e.keyCode == 8 && lines != nil && !e.modifierFlags.contains(.control)) {
            if lines != nil { return lineKey(e) }
            if up || down { selectLines(); return true }
        }
        guard e.modifierFlags.isDisjoint(with: [.command, .control, .option]) else {
            Self.endedBy = e.timestamp
            end()
            return false
        }
        if e.isARepeat { return true }
        if e.keyCode == 51, !typed.isEmpty { typed.removeLast(); return true }
        guard let c = Self.letter(e), choose(c, opening: e.modifierFlags.contains(.shift)) else { end(); return true }
        return true
    }

    // MARK: Whole lines

    private func selectLines() {
        lines = LineSelection(rows: screen.rows, wraps: screen.wraps, columns: screen.columns, above: cursor)
        sayLines()
    }

    private func sayLines() {
        guard let n = lines?.lines.count else { return }
        Self.say(L("已选 \(n) 行：↑↓ 移动，⇧↑↓ 扩选，↩ 拷贝，esc 取消"), in: window)
    }

    private func lineKey(_ e: NSEvent) -> Bool {
        let c = e.modifierFlags.contains(.command) ? nil : Self.letter(e)
        switch (e.keyCode, c) {
        case (126, _), (_, "k"?): move(-1, extending: e.modifierFlags.contains(.shift))
        case (125, _), (_, "j"?): move(1, extending: e.modifierFlags.contains(.shift))
        case (36, _), (76, _), (8, nil): copyLines()
        default: end()
        }
        return true
    }

    private func move(_ step: Int, extending: Bool) {
        guard !scrolling else { return }
        if lines?.move(step, extending: extending) == true { sayLines(); return }
        // Beyond the edge: the view goes along. It has moved a moment later.
        scrolling = true
        surface.runBindingAction("scroll_page_lines:\(step)")
        look(step, extending, tries: 5)
    }

    private func look(_ step: Int, _ extending: Bool, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.monitor != nil else { return }
                if let s = self.surface.heldScreen(), self.lines?.scrolled(step, rows: s.rows, wraps: s.wraps) == true {
                    self.screen = s
                    self.gone += step
                    self.scrolling = false
                    if self.lines?.move(step, extending: extending) == true { self.sayLines() }
                } else if tries > 1 {
                    self.look(step, extending, tries: tries - 1)
                } else {
                    self.scrolling = false
                }
            }
        }
    }

    private func copyLines() {
        guard let l = lines else { return }
        let w = window, r = lineRect(l)
        let moved = gone != 0
        end()
        Self.copy(l.lines.joined(separator: "\n"))
        if !moved { Self.flash([r], on: surface, palette) }
        Self.say(L("已拷贝 \(l.lines.count) 行"), in: w, for: 3)
    }

    /// The part of the selection in view.
    private func lineRect(_ l: LineSelection) -> NSRect {
        let a = max(0, l.rows.lowerBound - l.top), b = min(screen.rows.count - 1, l.rows.upperBound - l.top)
        guard a <= b else { return .zero }
        return NSRect(x: 0, y: screen.origin.y + CGFloat(a) * screen.cell.height, width: bounds.width, height: CGFloat(b - a + 1) * screen.cell.height)
    }

    /// A letter was typed; false when no label has it there.
    func choose(_ c: Character, opening: Bool) -> Bool {
        let next = typed + String(c)
        if let p = picks.last(where: { $0.label == next })?.pick {
            take(p, opening: opening)
            return true
        }
        guard picks.contains(where: { $0.label.hasPrefix(next) }) else { return false }
        typed = next
        return true
    }

    private func take(_ p: ScreenPick, opening: Bool) {
        let (w, rects) = (window, p.spans.map(rect))
        end()
        if opening, open(p) { return }
        Self.copy(p.text)
        Self.flash(rects, on: surface, palette)
        Self.say(L("已拷贝 \(p.text)"), in: w, for: 3)
    }

    /// The letter on the key, whatever the input method and the layout make of it.
    private static func letter(_ e: NSEvent) -> Character? {
        if let c = e.charactersIgnoringModifiers?.lowercased().first, ("a"..."z").contains(c) { return c }
        return ansi[e.keyCode]
    }
    private static let ansi: [UInt16: Character] = [
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j", 40: "k", 37: "l", 46: "m",
        45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
    ]

    // MARK: Drawing

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func rect(_ s: ScreenPick.Span) -> NSRect {
        NSRect(x: screen.origin.x + CGFloat(s.column) * screen.cell.width, y: screen.origin.y + CGFloat(s.row) * screen.cell.height,
               width: CGFloat(s.length) * screen.cell.width, height: screen.cell.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let l = lines {
            let r = lineRect(l), veil = NSBezierPath(rect: bounds)
            veil.windingRule = .evenOdd
            veil.appendRect(r)
            palette.terminalBackground.withAlphaComponent(palette.isDark ? 0.62 : 0.7).setFill()
            veil.fill()
            palette.accent.withAlphaComponent(0.1).setFill()
            r.fill(using: .sourceOver)
            palette.accent.setFill()
            NSRect(x: 0, y: r.minY, width: 2, height: r.height).fill()
            return
        }
        let live = picks.filter { $0.label.hasPrefix(typed) }
        // Everything else steps back; what can be picked keeps its colours.
        let veil = NSBezierPath(rect: bounds)
        veil.windingRule = .evenOdd
        for p in live { for s in p.pick.spans { veil.appendRect(rect(s)) } }
        palette.terminalBackground.withAlphaComponent(palette.isDark ? 0.62 : 0.7).setFill()
        veil.fill()
        let font = NSFont.monospacedSystemFont(ofSize: (screen.cell.height * 0.66).rounded(), weight: .bold)
        let ink = palette.accent.isLight ? NSColor.black : NSColor.white
        for p in live {
            guard let first = p.pick.spans.first else { continue }
            // Never half a Chinese character.
            var end = 0
            for c in screen.rows[first.row] where end < first.column + p.label.count { end += TerminalLink.cellWidth(c) }
            var chip = rect(.init(row: first.row, column: first.column, length: max(p.label.count, end - first.column)))
            chip = chip.insetBy(dx: -0.5, dy: 0.5)
            palette.accent.setFill()
            NSBezierPath(roundedRect: chip, xRadius: 2.5, yRadius: 2.5).fill()
            for (i, c) in p.label.uppercased().enumerated() {
                let s = NSAttributedString(string: String(c), attributes: [.font: font, .foregroundColor: ink.withAlphaComponent(i < typed.count ? 0.4 : 1)])
                let z = s.size()
                s.draw(at: NSPoint(x: chip.midX + (CGFloat(i) + 0.5 - CGFloat(p.label.count) / 2) * screen.cell.width - z.width / 2, y: chip.midY - z.height / 2))
            }
        }
    }

    // MARK: The last command's output (§13 拷贝上一条命令的输出)

    static func copyLastOutput(of surface: TerminalSurface, _ palette: Palette) {
        let w = surface.view.window
        guard let f = surface.lastOutput() else {
            NSSound.beep()
            say(L("没有找到上一条命令的输出"), in: w, for: 3)
            return
        }
        copy(f.text)
        let lines = f.text.components(separatedBy: "\n")
        say(f.isCut ? L("已拷贝上一条命令的输出，只有最后 \(lines.count) 行：前面的已超出终端保留的历史") : L("已拷贝上一条命令的输出（\(lines.count) 行）"),
            in: w, for: f.isCut ? 6 : 3)
        // Where it is on the screen lights up, when the view is at the end.
        guard let cursor = surface.cursorRow, let s = surface.holdScreen() else { return }
        surface.resumeOutput()
        let end = cursor - f.rowsBelow
        guard end > 0, end <= s.rows.count, let last = lines.last, s.rows[..<end].last(where: { !$0.isEmpty }).map({ last.hasSuffix($0) || $0.hasSuffix(last) }) == true else { return }
        let rows = lines.reduce(0) { $0 + max(1, (TerminalLink.width(of: $1) + s.columns - 1) / s.columns) }
        let top = max(0, end - rows)
        flash([NSRect(x: s.origin.x, y: s.origin.y + CGFloat(top) * s.cell.height, width: CGFloat(s.columns) * s.cell.width, height: CGFloat(end - top) * s.cell.height)],
              on: surface, palette)
    }

    // MARK: What was copied

    static func flash(_ rects: [NSRect], on surface: TerminalSurface, _ palette: Palette) {
        guard let host = surface.view.superview else { return }
        let f = CopyFlash(rects, palette.accent)
        f.frame = surface.view.frame
        host.addSubview(f, positioned: .above, relativeTo: surface.view)
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.45
            c.timingFunction = CAMediaTimingFunction(name: .easeIn)
            f.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { f.removeFromSuperview() } })
    }

    private static func copy(_ s: String) {
        board.clearContents()
        board.setString(s, forType: .string)
    }
    /// Self-tests have one of their own: the author's clipboard is in use.
    static var board = NSPasteboard.general

    private static func say(_ text: String?, in w: NSWindow?, for seconds: TimeInterval? = nil) {
        (w?.windowController as? MainWindowController)?.say(text, for: seconds)
    }

    #if DEBUG
    var labelsForTests: [(label: String, text: String)] { picks.map { ($0.label, $0.pick.text) } }
    var linesForTests: [String]? { lines?.lines }
    func keyForTests(_ e: NSEvent) -> Bool { key(e) }
    #endif
}

@MainActor
private final class CopyFlash: NSView {
    private let rects: [NSRect], tint: NSColor
    init(_ rects: [NSRect], _ tint: NSColor) {
        (self.rects, self.tint) = (rects, tint)
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("not supported") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        tint.withAlphaComponent(0.45).setFill()
        for r in rects { NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5).fill() }
    }
}

extension NSColor {
    /// Dark text reads better on it.
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return true }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.5
    }
}
