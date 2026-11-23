import AppKit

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
    }

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onNew: (() -> Void)?
    var onMove: ((UUID, Int) -> Void)?

    private(set) var items: [Item] = []
    private(set) var selected: UUID?
    private var tabViews: [TabView] = []
    private let stack = NSStackView()
    private let plus: NSButton

    override init(frame: NSRect) {
        plus = PanelHeader.iconButton("plus", "新建标签页（⌘T）", target: nil, action: nil)
        super.init(frame: frame)
        color = { $0.chrome }
        plus.target = self
        plus.action = #selector(newTab)
        stack.spacing = 0
        stack.distribution = .fillProportionally
        let bottom = SeparatorLine(vertical: false)
        for v in [stack, plus, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            plus.leadingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 4),
            plus.centerYAnchor.constraint(equalTo: centerYAnchor),
            plus.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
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
                stack.addArrangedSubview(v)
                return v
            }
            // Equal widths, capped like a browser tab strip.
            for v in tabViews {
                let w = v.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 1 / CGFloat(max(new.count, 1)), constant: -32 / CGFloat(max(new.count, 1)))
                w.priority = .defaultHigh
                w.isActive = true
                v.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
                v.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
            }
        }
        items = new
        for (v, item) in zip(tabViews, new) { v.configure(item, selected: item.id == sel) }
    }

    override func paletteChanged() {
        super.paletteChanged()
        plus.contentTintColor = Palette.current.secondaryText
        for (v, item) in zip(tabViews, items) { v.configure(item, selected: item.id == selected) }
    }

    @objc private func newTab() { onNew?() }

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
    private let title = NSTextField(labelWithString: "")
    private let close: NSButton
    private let underline = NSView()
    private var isSelected = false
    private var isHovered = false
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
        for v in [dot, title, close, underline] as [NSView] {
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
            title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -2),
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
        layer?.backgroundColor = (isSelected ? p.terminalBackground : isHovered ? p.hover : .clear).cgColor
        title.textColor = isSelected ? p.text : p.secondaryText
        underline.layer?.backgroundColor = (isSelected ? p.accent : .clear).cgColor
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
