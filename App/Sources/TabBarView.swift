import AppKit
import TerminalEngine

/// Compact in-window tab strip above the terminal. Click selects, middle-click or × closes,
/// drag reorders, "+" opens a tab for the current host (or the new-session page).
@MainActor
final class TabBarView: SolidView {
    struct Item: Equatable {
        var id: UUID
        var title: String
        var subtitle: String
        /// Connection indicator: nil = none, true = connected, false = disconnected.
        var connected: Bool?
        /// Host colour tag: top strip and a tint.
        var color: NSColor? = nil
        /// Background bell / notification (§5.9).
        var attention = false
        var progress: TerminalProgress? = nil
    }

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onNew: (() -> Void)?
    var onMove: ((UUID, Int) -> Void)?

    private(set) var items: [Item] = []
    /// Room for the traffic lights when the strip is leftmost in the title row.
    var leadingInset: CGFloat = 0 { didSet { needsLayout = true } }
    private(set) var selected: UUID?
    private var tabViews: [TabView] = []
    private let plus: NSButton

    override init(frame: NSRect) {
        plus = PanelHeader.iconButton("plus", "新建标签页（⌘T）", target: nil, action: nil)
        super.init(frame: frame)
        color = { $0.chrome }
        plus.target = self
        plus.action = #selector(newTab)
        // Tabs are laid out by frame in layout(): width constraints tied to the bar's width
        // pulled the whole centre column down to its minimum (and capped window zoom).
        plus.translatesAutoresizingMaskIntoConstraints = true
        addSubview(plus)
        let bottom = SeparatorLine(vertical: false)
        bottom.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottom)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: PanelHeader.height),
            bottom.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func update(items new: [Item], selected sel: UUID?) {
        selected = sel
        if new.map(\.id) != items.map(\.id) {
            tabViews.forEach { $0.removeFromSuperview() }
            tabViews = new.map { item in
                let v = TabView(id: item.id)
                v.onSelect = { [weak self] id in self?.onSelect?(id) }
                v.onClose = { [weak self] id in self?.onClose?(id) }
                v.onDragEnded = { [weak self] id, x in self?.dragEnded(id, atX: x) }
                addSubview(v)
                return v
            }
            needsLayout = true
        }
        items = new
        for (v, item) in zip(tabViews, new) { v.configure(item, selected: item.id == sel) }
    }

    /// Equal-width tabs (70…220 pt) like a browser strip, then the "+" button.
    override func layout() {
        super.layout()
        let plusWidth: CGFloat = 30
        let n = CGFloat(max(tabViews.count, 1))
        let w = floor(min(220, max(70, (bounds.width - leadingInset - plusWidth) / n)))
        var x: CGFloat = leadingInset
        let line = SeparatorLine.hairline(window)   // the bottom separator
        for v in tabViews {
            v.frame = NSRect(x: x, y: line, width: w, height: bounds.height - line)
            x += w
        }
        plus.frame = NSRect(x: min(x + 4, bounds.width - 26), y: (bounds.height - 20) / 2, width: 22, height: 20)
    }

    override func paletteChanged() {
        super.paletteChanged()
        plus.contentTintColor = Palette.current.secondaryText
        for (v, item) in zip(tabViews, items) { v.configure(item, selected: item.id == selected) }
    }

    @objc private func newTab() { onNew?() }

    /// The strip's empty area is title bar: drag the window, double-click to zoom.
    override func mouseDown(with event: NSEvent) { TitleBarBehavior.mouseDown(event, in: window) }

    private func dragEnded(_ id: UUID, atX x: CGFloat) {
        guard let from = items.firstIndex(where: { $0.id == id }) else { return }
        let local = convert(NSPoint(x: x, y: 0), from: nil).x
        var to = tabViews.firstIndex { local < $0.frame.midX } ?? (tabViews.count - 1)
        to = max(0, min(to, items.count - 1))
        if to != from { onMove?(id, to) }
    }
}

/// One tab: status dot, title, close button (shown on hover or when selected).
@MainActor
private final class TabView: NSView {
    let id: UUID
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onDragEnded: ((UUID, CGFloat) -> Void)?

    private let dot = NSView()
    private let badge = TabBadge()
    private let title = NSTextField(labelWithString: "")
    private let close: NSButton
    private let underline = NSView()
    private var isSelected = false
    private var isHovered = false
    private var tagColor: NSColor?
    private var tracking: NSTrackingArea?
    private var dragStart: NSPoint?

    init(id: UUID) {
        self.id = id
        close = PanelHeader.iconButton("xmark", "关闭标签页（⌘W）", target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        close.target = self
        close.action = #selector(closeTapped)
        title.font = Fonts.ui
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        underline.wantsLayer = true
        for v in [dot, title, badge, close, underline] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            title.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -4),
            badge.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -2),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 10),
            badge.heightAnchor.constraint(equalToConstant: 10),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            underline.leadingAnchor.constraint(equalTo: leadingAnchor),
            underline.trailingAnchor.constraint(equalTo: trailingAnchor),
            underline.topAnchor.constraint(equalTo: topAnchor),
            underline.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func configure(_ item: TabBarView.Item, selected: Bool) {
        isSelected = selected
        tagColor = item.color
        badge.set(attention: item.attention, progress: item.progress)
        title.stringValue = item.title
        toolTip = item.subtitle.isEmpty ? item.title : "\(item.title)\n\(item.subtitle)"
        let p = Palette.current
        dot.layer?.backgroundColor = switch item.connected {
        case true?: NSColor.systemGreen.cgColor
        case false?: NSColor.systemOrange.cgColor
        case nil: p.secondaryText.cgColor
        }
        refresh()
    }

    private func refresh() {
        let p = Palette.current
        var bg = isSelected ? p.terminalBackground : isHovered ? p.hover : p.chrome
        if let tagColor { bg = bg.blended(withFraction: isSelected ? 0.16 : 0.10, of: tagColor) ?? bg }
        layer?.backgroundColor = (tagColor == nil && !isSelected && !isHovered ? .clear : bg).cgColor
        title.textColor = isSelected ? p.text : p.secondaryText
        let strip: NSColor = tagColor.map { isSelected ? $0 : $0.withAlphaComponent(0.6) } ?? (isSelected ? p.accent : .clear)
        underline.layer?.backgroundColor = strip.cgColor
        close.contentTintColor = p.secondaryText
        close.isHidden = !(isSelected || isHovered)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; refresh() }
    override func mouseExited(with event: NSEvent) { isHovered = false; refresh() }

    override func mouseDown(with event: NSEvent) {
        dragStart = event.locationInWindow
        onSelect?(id)
    }

    override func mouseUp(with event: NSEvent) {
        if let s = dragStart, abs(event.locationInWindow.x - s.x) > 12 {
            onDragEnded?(id, event.locationInWindow.x)
        }
        dragStart = nil
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { onClose?(id) }
    }

    @objc private func closeTapped() { onClose?(id) }
}

/// Activity badge on a tab (§5.9): an orange dot for a background bell or notification, a
/// progress ring for OSC 9;4 (a spinning arc when indeterminate, red on error).
@MainActor
private final class TabBadge: NSView {
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()
    private let dot = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [track, ring] {
            l.fillColor = nil
            l.lineWidth = 1.6
            l.lineCap = .round
            layer?.addSublayer(l)
        }
        dot.cornerRadius = 3.5
        layer?.addSublayer(dot)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(ellipseIn: r, transform: nil)
        // Start at 12 o'clock, clockwise.
        var t = CGAffineTransform(translationX: bounds.midX, y: bounds.midY).rotated(by: .pi / 2).scaledBy(x: 1, y: -1)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        let rotated = path.copy(using: &t) ?? path
        for l in [track, ring] { l.frame = bounds; l.path = rotated }
        dot.frame = NSRect(x: bounds.midX - 3.5, y: bounds.midY - 3.5, width: 7, height: 7)
    }

    func set(attention: Bool, progress: TerminalProgress?) {
        let p = Palette.current
        ring.removeAnimation(forKey: "spin")
        dot.isHidden = !(attention && progress == nil)
        dot.backgroundColor = p.accent2.cgColor
        track.strokeColor = p.secondaryText.withAlphaComponent(0.3).cgColor
        var fraction: CGFloat = 0
        var color = p.accent
        switch progress {
        case nil:
            track.isHidden = true; ring.isHidden = true
        case .value(let v)?:
            fraction = CGFloat(v) / 100
        case .paused(let v)?:
            fraction = CGFloat(v ?? 0) / 100; color = p.secondaryText
        case .error(let v)?:
            fraction = CGFloat(v ?? 100) / 100; color = .systemRed
        case .indeterminate?:
            fraction = 0.25
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0; spin.toValue = -2 * CGFloat.pi
            spin.duration = 1; spin.repeatCount = .infinity
            ring.add(spin, forKey: "spin")
        case .remove?:
            track.isHidden = true; ring.isHidden = true
        }
        if let progress, progress != .remove {
            track.isHidden = false; ring.isHidden = false
            ring.strokeColor = color.cgColor
            ring.strokeEnd = max(0.02, min(1, fraction))
        }
        ring.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        isHidden = !(attention || (progress != nil && progress != .remove))
        toolTip = progress != nil ? "程序报告了进度" : attention ? "后台有铃声或通知" : nil
    }
}

