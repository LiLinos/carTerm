import AppKit
import SessionCore
import TerminalEngine

/// Flat, compact chrome derived from the terminal theme so panels, tab bar and terminal
/// read as one surface (author preference: dense dark layout, no vibrancy or rounded insets).
@MainActor
struct Palette {
    let isDark: Bool
    let terminalBackground: NSColor
    /// Side panels.
    let panel: NSColor
    /// Tab strip, panel headers, status line.
    let chrome: NSColor
    let separator: NSColor
    let text: NSColor
    let secondaryText: NSColor
    let selection: NSColor
    let hover: NSColor
    let accent: NSColor
    /// Second accent (magenta in carTerm's themes): attention dots.
    let accent2: NSColor
    /// How something went: done or connected, waiting or not connected, failed.
    let good: NSColor, warn: NSColor, bad: NSColor
    /// The theme's 16 ANSI colours, for colouring the interface the way the terminal does
    /// (file types, load levels; §4.4 主题).
    let ansi: [NSColor]

    static private(set) var current = Palette(theme: .carTermDark)
    static private(set) var currentTheme = TerminalTheme.carTermDark

    static let didChange = Notification.Name("CarTermPaletteDidChange")

    static func update(theme: TerminalTheme) {
        currentTheme = theme
        current = Palette(theme: theme)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    init(theme: TerminalTheme) {
        // libghostty's built-in default background when the theme does not set one.
        let bg = NSColor(hex: theme.background ?? "#282c34") ?? .black
        let fg = NSColor(hex: theme.foreground ?? "#ffffff") ?? .white
        isDark = theme.isDark
        terminalBackground = bg
        let system: [NSColor] = [.black, .systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPurple, .systemTeal, .white,
                                 .systemGray, .systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPurple, .systemTeal, .white]
        ansi = theme.palette.count == 16 ? theme.palette.enumerated().map { NSColor(hex: $1) ?? system[$0] } : system
        good = ansi[2]; bad = ansi[1]
        // The 16 colours have no orange, and their yellow is what marks the current thing.
        warn = ansi[1].blended(withFraction: 0.5, of: ansi[3]) ?? .systemOrange
        if let ui = theme.ui {
            // carTerm's own themes give their interface colours directly (§4.4 主题).
            func c(_ h: String) -> NSColor { NSColor(hex: h) ?? bg }
            panel = c(ui.panel); chrome = c(ui.chrome); separator = c(ui.separator)
            selection = c(ui.selection); hover = c(ui.hover)
            text = c(ui.text); secondaryText = c(ui.secondaryText)
            accent = c(ui.accent); accent2 = c(ui.accent2)
            return
        }
        accent2 = .systemOrange
        if isDark {
            panel = bg.blended(withFraction: 0.22, of: .black) ?? bg
            chrome = bg.blended(withFraction: 0.38, of: .black) ?? bg
            separator = bg.blended(withFraction: 0.55, of: .black) ?? bg
            selection = bg.blended(withFraction: 0.18, of: .white) ?? bg
            hover = bg.blended(withFraction: 0.08, of: .white) ?? bg
        } else {
            panel = bg.blended(withFraction: 0.03, of: .black) ?? bg
            chrome = bg.blended(withFraction: 0.08, of: .black) ?? bg
            separator = bg.blended(withFraction: 0.18, of: .black) ?? bg
            selection = bg.blended(withFraction: 0.14, of: .black) ?? bg
            hover = bg.blended(withFraction: 0.06, of: .black) ?? bg
        }
        text = fg.blended(withFraction: 0.12, of: bg) ?? fg
        secondaryText = fg.blended(withFraction: 0.45, of: bg) ?? fg
        accent = NSColor(hex: theme.palette.count > 4 ? theme.palette[4] : "#61afef") ?? .systemBlue
    }

    var appearance: NSAppearance? { NSAppearance(named: isDark ? .darkAqua : .aqua) }

    /// Text and icons of a side panel, a step back from the terminal's: what helps to find
    /// one's way does not compete with the work (§13 界面外观收拾, 第三批).
    func inPanel(_ c: NSColor) -> NSColor { c.blended(withFraction: isDark ? 0.17 : 0.12, of: panel) ?? c }

    /// Yellow marks the current thing of the window in front; the other windows' is grey.
    func accent(in w: NSWindow?) -> NSColor { Self.isInFront(w) ? accent : secondaryText.withAlphaComponent(0.55) }

    /// The window that is being worked in, a palette or sheet over it included.
    static func isInFront(_ w: NSWindow?) -> Bool { w.map { $0.isMainWindow || $0.isKeyWindow || $0 is NSPanel || $0.sheetParent != nil } ?? true }
}

@MainActor
enum Fonts {
    static let ui = NSFont.systemFont(ofSize: 12)
    static let uiSmall = NSFont.systemFont(ofSize: 11)
    /// Status bar (author 2026-11-25: 11 pt was hard to read there).
    static let status = NSFont.systemFont(ofSize: 12.5)
    static let statusDigits = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let header = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let monoDigits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
}

extension NSImage {
    static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }
}

extension HostColor {
    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}

/// Short movements that show where something comes from (technical-design.md §13 动画). Only
/// the picture moves: what is behind it is in its final state at once, so keys and clicks
/// never wait. None of them when the system is set to reduce motion.
@MainActor
enum Motion {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let slide = 0.14, leave = 0.11, fade = 0.12
    /// Most of the way at once, then to rest.
    static let arriving = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
    static let fading = CAMediaTimingFunction(name: .easeOut)

    static func fadeIn(_ v: NSView) {
        v.wantsLayer = true
        guard !isReduced, let layer = v.layer else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        (a.fromValue, a.toValue, a.duration, a.timingFunction) = (0, 1, fade, fading)
        layer.add(a, forKey: "fadeIn")
    }
}

/// A layer-backed view with a solid palette colour.
@MainActor
class SolidView: NSView {
    var color: (Palette) -> NSColor = { $0.panel } { didSet { needsDisplay = true } }
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        observer = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paletteChanged() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color(Palette.current).cgColor }

    /// Subclasses refresh text colours here.
    func paletteChanged() { needsDisplay = true }
}

/// A filter field as flat as what it filters: a small glass, the text, an × when there is
/// some. The system's search field lays itself out, capsule or not, and cannot be made plain.
@MainActor
final class FlatSearchField: NSTextField {
    private let glass = NSImageView()
    private let clear = NSButton()
    override class var cellClass: AnyClass? { get { FlatSearchCell.self } set {} }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBezeled = false
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        setAccessibilitySubrole(.searchField)
        wantsLayer = true
        layer?.cornerRadius = 3
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10.5, weight: .regular))
        glass.contentTintColor = .secondaryLabelColor
        clear.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("清除"))?.withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
        clear.contentTintColor = .secondaryLabelColor
        clear.isBordered = false
        clear.refusesFirstResponder = true
        clear.target = self
        clear.action = #selector(clearText)
        clear.isHidden = true
        addSubview(glass)
        addSubview(clear)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 22) }
    override var stringValue: String { didSet { clear.isHidden = stringValue.isEmpty } }

    override func layout() {
        super.layout()
        glass.frame = NSRect(x: 5, y: 0, width: 14, height: bounds.height)
        clear.frame = NSRect(x: bounds.width - 20, y: 0, width: 18, height: bounds.height)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !clear.isHidden { addCursorRect(clear.frame, cursor: .arrow) }
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        layer?.backgroundColor = Palette.current.hover.cgColor
    }

    override func textDidChange(_ notification: Notification) {
        clear.isHidden = stringValue.isEmpty
        window?.invalidateCursorRects(for: self)
        super.textDidChange(notification)
    }

    /// Esc empties the field, unless its owner does something of its own.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if delegate?.control?(self, textView: textView, doCommandBy: selector) == true { return true }
        guard selector == #selector(NSResponder.cancelOperation(_:)), !stringValue.isEmpty else { return false }
        clearText()
        return true
    }

    @objc private func clearText() {
        stringValue = ""
        delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: self))
    }
}

/// The text in the middle, between the glass and the ×, drawn and edited alike.
private final class FlatSearchCell: NSTextFieldCell {
    private func text(_ r: NSRect) -> NSRect {
        let h = ceil(cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)).height)
        return NSRect(x: r.minX + 20, y: r.minY + ((r.height - h) / 2).rounded(), width: max(0, r.width - (stringValue.isEmpty ? 24 : 42)), height: h)
    }
    override func drawInterior(withFrame r: NSRect, in v: NSView) { super.drawInterior(withFrame: text(r), in: v) }
    override func edit(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: text(r), in: v, editor: editor, delegate: delegate, event: event)
    }
    override func select(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: text(r), in: v, editor: editor, delegate: delegate, start: start, length: length)
    }
}

/// One line of text in a list, in the middle of its row (a bare text field sits at the top).
final class TextCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    /// The reused or new cell of a list's column.
    static func reused(in table: NSTableView, _ id: String) -> TextCell {
        let id = NSUserInterfaceItemIdentifier(id)
        if let c = table.makeView(withIdentifier: id, owner: nil) as? TextCell { return c }
        let c = TextCell()
        c.identifier = id
        return c
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }
}

/// Flat selection/hover for table rows.
@MainActor
final class FlatRowView: NSTableRowView {
    var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    /// Space above the row's content that starts a new group: a faint line in its middle,
    /// outside the selection and hover highlight.
    var groupGap: CGFloat = 0 { didSet { if oldValue != groupGap { needsDisplay = true } } }
    /// Not where the group's name is written there.
    var gapLine = true { didSet { if oldValue != gapLine { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    /// The part of the row that belongs to its content (below the gap).
    private var contentRect: NSRect {
        var r = bounds
        r.size.height -= groupGap
        if isFlipped { r.origin.y += groupGap }
        return r
    }

    override func drawSelection(in dirtyRect: NSRect) {
        Palette.current.selection.setFill()
        contentRect.fill()
        // Yellow: the current one, as everywhere.
        Palette.current.accent(in: window).setFill()
        NSRect(x: contentRect.minX, y: contentRect.minY, width: 2, height: contentRect.height).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if groupGap > 0, gapLine {
            let p = Palette.current
            p.separator.setFill()
            let y = isFlipped ? floor(groupGap / 2) : bounds.maxY - floor(groupGap / 2) - 1
            NSRect(x: 10, y: y, width: bounds.width - 20, height: 1).fill()
        }
        if isHovered && !isSelected {
            Palette.current.hover.setFill()
            contentRect.fill()
        }
    }

    override var isEmphasized: Bool { get { false } set {} }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    // Scrolling moves rows under a still pointer without mouseExited, and row views are
    // reused for other rows, so hover is recomputed from the pointer position instead of
    // trusting enter/exit pairs (M4: rows stayed highlighted while scrolling).
    private var scrollObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let o = scrollObserver { NotificationCenter.default.removeObserver(o); scrollObserver = nil }
        if let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.refreshHover() } }
        }
        refreshHover()
    }

    override func removeFromSuperview() {
        if let o = scrollObserver { NotificationCenter.default.removeObserver(o); scrollObserver = nil }
        super.removeFromSuperview()
    }

    override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); refreshHover() }
    override func prepareForReuse() { super.prepareForReuse(); isHovered = false }

    func refreshHover() {
        guard let w = window, w.isKeyWindow, superview != nil, !isHidden else { isHovered = false; return }
        let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
        let visible = enclosingScrollView.map { convert($0.contentView.bounds, from: $0.contentView) } ?? bounds
        isHovered = bounds.contains(p) && visible.contains(p)
    }

    override func mouseEntered(with event: NSEvent) { refreshHover() }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}

/// "文件" / "会话" header strip with trailing icon buttons. When the panel is too narrow
/// for all of them, the lowest-priority buttons are hidden so nothing overlaps the title
/// (technical-design.md §13 面板布局).
@MainActor
final class PanelHeader: SolidView {
    private let label = NSTextField(labelWithString: "")
    let buttons: NSStackView
    /// Higher stays longer; default 0.
    private var priority: [ObjectIdentifier: Int] = [:]
    /// Always in the "⋯" menu, however wide the bar.
    var folded: [NSButton] = [] { didSet { needsLayout = true } }
    /// Buttons their owner has hidden (e.g. upload on a local tab); never shown by overflow.
    private var unwanted = Set<ObjectIdentifier>()
    private let all: [NSButton]
    /// "⋯": the buttons that do not fit, as a menu (author, M5).
    private let overflow = PanelHeader.iconButton("ellipsis", L("更多"), target: nil, action: nil)

    init(title: String, buttons: [NSButton]) {
        self.buttons = NSStackView(views: buttons + [overflow])
        all = buttons
        super.init(frame: .zero)
        overflow.target = self
        overflow.action = #selector(showOverflow(_:))
        overflow.isHidden = true
        color = { $0.chrome }
        label.stringValue = title
        label.font = Fonts.header
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.buttons.spacing = 2
        self.buttons.detachesHiddenViews = true
        // Same height and bottom line as the tab strip, so the three top bars end on one
        // line (author, M5).
        let bottom = SeparatorLine(vertical: false)
        for v in [label, self.buttons, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),
            self.buttons.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),
            bottom.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        labelLeading?.isActive = true
        buttonsTrailing = self.buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        buttonsTrailing?.isActive = true
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Shared with TabBarView. The top row is the window's title bar (fullSizeContentView),
    /// so it matches the system title bar height; the traffic lights sit in it.
    static let height: CGFloat = 32

    /// Room for the traffic lights when this header is leftmost in the title row.
    var leadingInset: CGFloat = 0 {
        didSet {
            labelLeading?.constant = 10 + leadingInset
            leadingViewLeading?.constant = 4 + leadingInset
            needsLayout = true
        }
    }
    private var labelLeading: NSLayoutConstraint?
    private var leadingViewLeading: NSLayoutConstraint?
    /// Optional replacement for the title label (e.g. right-panel "标签页 | 机器" switcher, §25.4).
    var leadingView: NSView? {
        didSet {
            if let oldValue, oldValue.superview === self { oldValue.removeFromSuperview() }
            leadingViewLeading = nil
            if let v = leadingView {
                v.translatesAutoresizingMaskIntoConstraints = false
                addSubview(v)
                let lead = v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4 + leadingInset)
                leadingViewLeading = lead
                NSLayoutConstraint.activate([lead, v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)])
            }
            syncLeadingVisibility()
        }
    }
    /// Shows `leadingView` instead of `title` when `showsLeadingView` is true.
    var showsLeadingView = false { didSet { syncLeadingVisibility() } }
    private func syncLeadingVisibility() {
        let show = showsLeadingView && leadingView != nil
        leadingView?.isHidden = !show
        label.isHidden = show
        needsLayout = true
    }
    /// Room for the panels' buttons when this header is in the window's upper right corner.
    var trailingInset: CGFloat = 0 { didSet { if trailingInset != oldValue { needsLayout = true } } }
    private var buttonsTrailing: NSLayoutConstraint?
    /// The status line, while this panel fills the window (§13 窗口顶上一行).
    var status: StatusBarView? {
        didSet {
            guard status !== oldValue else { return }
            if let oldValue, oldValue.superview === self { oldValue.removeFromSuperview() }
            if let status {
                status.translatesAutoresizingMaskIntoConstraints = true
                addSubview(status)
                status.onContentChange = { [weak self] in self?.needsLayout = true }
            }
            needsLayout = true
        }
    }

    // Empty header space behaves like a title bar: drag moves the window, double-click
    // zooms or minimises per the system setting.
    override func mouseDown(with event: NSEvent) { TitleBarBehavior.mouseDown(event, in: window) }

    /// Empty: the panel speaks for itself.
    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue; needsLayout = true }
    }

    func setPriority(_ p: Int, for b: NSButton) { priority[ObjectIdentifier(b)] = p; needsLayout = true }

    /// The owner's own visibility for a button (overflow may still hide a wanted one).
    func setWanted(_ b: NSButton, _ wanted: Bool) {
        if wanted { unwanted.remove(ObjectIdentifier(b)) } else { unwanted.insert(ObjectIdentifier(b)) }
        needsLayout = true
    }

    /// Shows as many wanted buttons as fit beside the title, highest priority first; the
    /// rest go into the "⋯" menu, which takes the last slot only when something overflows.
    override func layout() {
        let said = status?.fit(bounds.width / 2, tight: bounds.width / 2) ?? 0, line = SeparatorLine.hairline(window)
        status?.frame = NSRect(x: bounds.width - trailingInset - said, y: line, width: said, height: bounds.height - line)
        let end = 6 + trailingInset + said
        if buttonsTrailing?.constant != -end { buttonsTrailing?.constant = -end }
        let away = folded.contains { !unwanted.contains(ObjectIdentifier($0)) }
        let wanted = all.filter { !unwanted.contains(ObjectIdentifier($0)) && !folded.contains($0) }
            .sorted { (priority[ObjectIdentifier($0)] ?? 0) > (priority[ObjectIdentifier($1)] ?? 0) }
        let leadingWidth: CGFloat = (showsLeadingView && leadingView != nil)
            ? (4 + (leadingView?.fittingSize.width ?? 0) + 8)
            : (title.isEmpty ? 0 : 10 + label.intrinsicContentSize.width + 8)
        let avail = bounds.width - leadingInset - end - leadingWidth
        let step: CGFloat = 22 + buttons.spacing
        func fitting(_ room: CGFloat) -> Int { max(0, min(wanted.count, Int((room + buttons.spacing) / step))) }
        var n = fitting(avail)
        let overflowing = away || n < wanted.count
        if overflowing { n = fitting(avail - step) }
        let show = Set(wanted.prefix(n).map(ObjectIdentifier.init))
        for b in all {
            let hide = !show.contains(ObjectIdentifier(b))
            if b.isHidden != hide { b.isHidden = hide }
        }
        if overflow.isHidden == overflowing { overflow.isHidden = !overflowing }
        super.layout()
    }

    /// Wanted buttons that did not fit, in their bar order.
    private var overflowed: [NSButton] {
        all.filter { $0.isHidden && !unwanted.contains(ObjectIdentifier($0)) }
    }

    @objc private func showOverflow(_ sender: NSButton) {
        let menu = NSMenu()
        for b in overflowed {
            let item = NSMenuItem(title: Self.menuTitle(b.toolTip ?? ""), action: #selector(runOverflowItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = b
            item.image = b.image
            item.isEnabled = b.isEnabled
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// The hidden button's own action, sent from "⋯" (so a menu it opens appears there).
    @objc private func runOverflowItem(_ item: NSMenuItem) {
        guard let b = item.representedObject as? NSButton, let action = b.action else { return }
        NSApp.sendAction(action, to: b.target, from: overflow)
    }

    /// "隐藏文件：显示（⇧⌘.）" stays as it is; tooltips are already short labels.
    static func menuTitle(_ tip: String) -> String { tip.isEmpty ? L("（未命名）") : tip }

    #if DEBUG
    var overflowItemsForTests: [String] { overflowed.map { $0.toolTip ?? "?" } }
    var overflowShownForTests: Bool { !overflow.isHidden }
    func runOverflowForTests(_ tipPrefix: String) {
        guard let b = overflowed.first(where: { ($0.toolTip ?? "").hasPrefix(tipPrefix) }) else { return }
        let item = NSMenuItem()
        item.representedObject = b
        runOverflowItem(item)
    }
    var visibleButtonsForTests: [String] {
        all.filter { !$0.isHidden }.map { $0.toolTip ?? "?" }
    }
    var overlapsForTests: Bool {
        let shown = all.filter { !$0.isHidden }
        guard let first = shown.first else { return false }
        return convert(first.frame, from: buttons).minX < label.frame.maxX
    }
    #endif

    override func paletteChanged() {
        super.paletteChanged()
        overflow.contentTintColor = Palette.current.secondaryText
        label.textColor = Palette.current.secondaryText
        for case let b as NSButton in buttons.views { b.contentTintColor = Palette.current.secondaryText }
    }

    /// `size`: the button's size; one place sets it (a second, different constraint on the
    /// same button is a conflict AppKit resolves by dropping one of the two).
    static func iconButton(_ symbol: String, _ tip: String, target: AnyObject?, action: Selector?,
                           size: NSSize = NSSize(width: 22, height: 20)) -> NSButton {
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(config) ?? NSImage()
        let b = NSButton(image: image, target: target, action: action)
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.imagePosition = .imageOnly
        b.toolTip = tip
        b.contentTintColor = Palette.current.secondaryText
        // Sized by these, not by the frame the button was born with (which would be turned
        // into constraints saying otherwise).
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: size.width).isActive = true
        b.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        return b
    }
}

extension NSMutableAttributedString {
    /// For coloured text on a one-line label. An attributed string that names no paragraph
    /// style is laid out as running text, whatever the label's own line break mode says: too
    /// long, it wraps, and the label shows a line cut in half or the wrong one. This keeps it
    /// on one line, cut short with an ellipsis.
    func keepOnOneLine(_ mode: NSLineBreakMode) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = mode
        addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: length))
    }
}

extension NSLayoutConstraint {
    /// For the far edge of content inside a view that carTerm places by frames (a panel, a
    /// tab, a list cell). Such a view is at times narrower or lower than its content's fixed
    /// sizes — collapsed to nothing, or not placed yet — and a required pin to its far edge
    /// then cannot hold: AppKit logs a conflict and drops some constraint of its choosing.
    /// Just short of required, this one gives way instead, and the content runs past the edge
    /// of a view that is hidden or about to be sized.
    func yielding() -> NSLayoutConstraint {
        priority = NSLayoutConstraint.Priority(999)
        return self
    }
}

/// Hairline in the separator colour: one device pixel (0.5 pt on Retina; author, M5).
@MainActor
final class SeparatorLine: SolidView {
    private var thickness: NSLayoutConstraint!

    init(vertical: Bool) {
        super.init(frame: .zero)
        color = { $0.separator }
        translatesAutoresizingMaskIntoConstraints = false
        thickness = (vertical ? widthAnchor : heightAnchor).constraint(equalToConstant: Self.hairline(nil))
        thickness.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    static func hairline(_ window: NSWindow?) -> CGFloat {
        1 / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        thickness.constant = Self.hairline(window)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        thickness.constant = Self.hairline(window)
    }
}

/// Title-bar behaviour for our own top-row views (the window has no separate title bar).
@MainActor
enum TitleBarBehavior {
    static func mouseDown(_ event: NSEvent, in window: NSWindow?) {
        guard let window else { return }
        if event.clickCount == 2 {
            // System Settings › Desktop & Dock › "Double-click a window's title bar to".
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
        } else {
            window.performDrag(with: event)
        }
    }
}

