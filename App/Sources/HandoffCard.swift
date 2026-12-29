import AppKit
import SessionCore
import TerminalEngine

/// ⌘L's card (technical-design.md §14.8), next to what is selected: what is given, a word of
/// the user about it, and what was collected before. ↩ or ⌘L gives all of it to the agent,
/// ⇧↩ keeps it for later.
@MainActor
final class HandoffCard: SolidView, NSTextFieldDelegate {
    private let what: Handoff?
    private weak var source: SessionViewController?
    private weak var surface: TerminalSurface?
    private let directory: Task<String?, Never>

    private let head = NSTextField(labelWithString: "")
    private let field = NSTextField()
    private let list = NSStackView()
    private let keep = NSButton(title: L("先攒着 ⇧↩"), target: nil, action: nil)
    private let go = NSButton(title: "", target: nil, action: nil)
    private var closeButton = NSButton()
    private var fieldHeight: NSLayoutConstraint!
    private static let width: CGFloat = 440, inset: CGFloat = 10

    init(_ what: Handoff?, from source: SessionViewController?, surface: TerminalSurface) {
        self.what = what
        self.source = source
        self.surface = surface
        // With the panels hidden nobody keeps asking a server where the tab is.
        directory = Task { [weak source] in what == nil ? nil : await source?.directoryNow() }
        super.init(frame: .zero)
        color = { $0.chrome }
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 9
        layer?.shadowOffset = CGSize(width: 0, height: -3)

        head.font = Fonts.uiSmall
        head.lineBreakMode = .byTruncatingMiddle
        head.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        head.stringValue = what.map(Self.title) ?? L("攒着的")
        head.toolTip = what.map { String($0.text.prefix(600)) }
        closeButton = PanelHeader.iconButton("xmark", L("关闭（Esc）"), target: self, action: #selector(closeTapped), size: NSSize(width: 18, height: 16))
        let top = NSStackView(views: [head, NSView(), closeButton])

        field.placeholderString = L("对它说什么，可以不写")
        field.font = Fonts.ui
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.setAccessibilityLabel(L("意见"))
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fieldHeight = field.heightAnchor.constraint(equalToConstant: 17)
        let well = SolidView()
        well.color = { $0.terminalBackground }
        well.layer?.cornerRadius = 4
        field.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(field)
        well.isHidden = what == nil

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 1
        for (b, a) in [(keep, #selector(keepTapped)), (go, #selector(goTapped))] {
            (b.target, b.action, b.controlSize, b.bezelStyle) = (self, a, .small, .rounded)
        }
        keep.isHidden = what == nil
        let foot = NSStackView(views: [NSView(), keep, go])

        let all = NSStackView(views: [top, well, list, foot])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 7
        all.edgeInsets = NSEdgeInsets(top: 7, left: Self.inset, bottom: 9, right: Self.inset)
        all.translatesAutoresizingMaskIntoConstraints = false
        addSubview(all)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: topAnchor), all.bottomAnchor.constraint(equalTo: bottomAnchor),
            all.leadingAnchor.constraint(equalTo: leadingAnchor), all.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.topAnchor.constraint(equalTo: well.topAnchor, constant: 5), field.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -5),
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 5), field.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -5),
            fieldHeight,
        ] + [top, well, list, foot].map { $0.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -2 * Self.inset) })
        refresh()
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    var comment: String {
        get { field.currentEditor()?.string ?? field.stringValue }
        set { field.stringValue = newValue }
    }

    // MARK: Where it stands

    /// Below the rows that are selected, or above them; without any, below the cursor's.
    func place(in container: NSView, at selected: ClosedRange<Int>?) {
        guard let surface else { return }
        let view = surface.view, m = surface.rowMetrics
        /// The upper edge of a row, from the container's top.
        func y(_ row: Int) -> CGFloat {
            let p = view.convert(NSPoint(x: 0, y: view.isFlipped ? m.top + CGFloat(row) * m.cellHeight : view.bounds.height - m.top - CGFloat(row) * m.cellHeight), to: container)
            return container.isFlipped ? p.y : container.bounds.height - p.y
        }
        let left = view.convert(NSPoint(x: TerminalConfig.padding.left, y: 0), to: container).x
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self, positioned: .above, relativeTo: nil)
        let wide = widthAnchor.constraint(equalToConstant: Self.width)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([wide, leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: left),
                                     trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
                                     topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 4),
                                     bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -8)])
        container.layoutSubtreeIfNeeded()
        fitField()
        let h = fittingSize.height, below = y((selected?.upperBound ?? surface.cursorRow ?? m.rows - 1) + 1) + 1
        let at: NSLayoutConstraint
        if below + h > container.bounds.height - 8, let first = selected?.lowerBound, y(first) - 1 - h >= 4 {
            // It grows upwards there.
            at = bottomAnchor.constraint(equalTo: container.topAnchor, constant: y(first) - 1)
        } else {
            at = topAnchor.constraint(equalTo: container.topAnchor, constant: below)
        }
        at.priority = .defaultHigh
        at.isActive = true
        Motion.fadeIn(self)
        window?.makeFirstResponder(what == nil ? self : field)
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    override var acceptsFirstResponder: Bool { what == nil }

    func close(focusing: Bool = true) {
        removeFromSuperview()
        if focusing { surface?.focus() }
    }

    // MARK: What it says

    private static func title(_ h: Handoff) -> String {
        let n = h.lineCount, of = h.spot ?? h.command.map { DisplayText.oneLine($0, limit: 48) } ?? h.place
        return L("\(of)，\(n) 行")
    }

    private func refresh() {
        let pile = AgentHandoff.pile
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (id, h) in pile {
            let t = NSTextField(labelWithString: "")
            let p = Palette.current, of = h.file.map { ($0 as NSString).lastPathComponent + (h.line.map { ":\($0)" } ?? "") } ?? h.command.map { DisplayText.oneLine($0, limit: 28) } ?? h.place
            let said = h.comment.isEmpty ? h.text : h.comment
            let s = NSMutableAttributedString(string: of + "  ", attributes: [.font: Fonts.uiSmall, .foregroundColor: p.secondaryText])
            s.append(NSAttributedString(string: DisplayText.oneLine(said.trimmingCharacters(in: .whitespacesAndNewlines), limit: 120),
                                        attributes: [.font: Fonts.uiSmall, .foregroundColor: h.comment.isEmpty ? p.secondaryText : p.text]))
            s.keepOnOneLine(.byTruncatingTail)
            t.attributedStringValue = s
            t.toolTip = String((h.comment.isEmpty ? "" : h.comment + "\n\n") + h.text.prefix(600))
            t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let x = PanelHeader.iconButton("xmark", L("不要这一条"), target: self, action: #selector(dropTapped(_:)), size: NSSize(width: 18, height: 16))
            x.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
            let row = NSStackView(views: [t, NSView(), x])
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        list.isHidden = pile.isEmpty
        let n = pile.count + (what == nil ? 0 : 1)
        go.title = n > 1 ? L("交给 agent（\(n) 条）↩") : L("交给 agent ↩")
    }

    private func fitField() {
        // The cell's own size is of the text before this editing.
        let w = field.bounds.width > 40 ? field.bounds.width : Self.width - 2 * Self.inset - 10
        let h = NSAttributedString(string: comment.isEmpty ? "字" : comment + (comment.hasSuffix("\n") ? " " : ""), attributes: [.font: Fonts.ui])   // l10n: ignore
            .boundingRect(with: NSSize(width: w - 5, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        fieldHeight.constant = min(max(17, ceil(h) + 1), 17 * 6)
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = Palette.current.text.withAlphaComponent(0.16).cgColor
    }

    override func paletteChanged() {
        super.paletteChanged()
        let p = Palette.current
        appearance = p.appearance
        head.textColor = p.secondaryText
        field.textColor = p.text
        closeButton.contentTintColor = p.secondaryText
        refresh()
    }

    // MARK: Keys and buttons

    func controlTextDidChange(_ obj: Notification) { fitField() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { keepTapped() } else { goTapped() }
        case #selector(NSResponder.cancelOperation(_:)): closeTapped()
        default: return false
        }
        return true
    }

    /// Without a field: what was collected is all there is.
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func insertNewline(_ sender: Any?) { goTapped() }
    override func cancelOperation(_ sender: Any?) { closeTapped() }

    /// ⌘L once more.
    @objc func handToAgent(_ sender: Any?) { goTapped() }

    private var said: Handoff? {
        var h = what
        h?.comment = comment
        return h
    }

    @objc private func goTapped() {
        let w = window, h = said
        close()
        AgentHandoff.giveAll(and: h, directory: directory, from: source, in: w)
    }

    @objc private func keepTapped() {
        guard let h = said else { return }
        let w = window
        AgentHandoff.collect(h, directory: directory)
        close()
        let n = AgentHandoff.pile.count, key = ShortcutCenter.shared.display("menu.handToAgent:") ?? "⌘L"
        (w?.windowController as? MainWindowController)?.say(L("已攒 \(n) 条，按 \(key) 交给 agent"), for: 4)
    }

    @objc private func dropTapped(_ b: NSButton) {
        b.identifier.flatMap { UUID(uuidString: $0.rawValue) }.map(AgentHandoff.drop)
        if what == nil, AgentHandoff.pile.isEmpty { closeTapped() } else { refresh() }
    }

    @objc private func closeTapped() { close() }

    #if DEBUG
    var linesForTests: [String] {
        [head.stringValue] + list.arrangedSubviews.compactMap { ($0.subviews.first as? NSTextField)?.stringValue } + [go.title]
    }
    func typeForTests(_ s: String) { field.currentEditor()?.insertText(s) }
    func dropForTests(_ i: Int) { (list.arrangedSubviews[i].subviews.last as? NSButton)?.performClick(nil) }
    #endif
}
