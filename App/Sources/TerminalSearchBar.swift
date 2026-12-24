import AppKit
import TerminalEngine

/// One terminal's search (technical-design.md §4.6, after WindTerm: every terminal has its
/// own bar, query and match count). The owner adds `bar` over its terminal and forwards
/// the surface's search events; the bar stays as it was when the tab is switched away.
@MainActor
final class TerminalSearch {
    let bar = TerminalSearchBar()
    private weak var surface: TerminalSurface?
    private(set) var total: Int?
    private(set) var selected: Int?

    init() {
        bar.isHidden = true
        bar.onChange = { [weak self] in self?.queryChanged($0) }
        bar.onNext = { [weak self] in self?.next() }
        bar.onPrevious = { [weak self] in self?.previous() }
        bar.onClose = { [weak self] in self?.close() }
    }

    var isOpen: Bool { !bar.isHidden }
    var query: String { bar.query }

    /// Places the bar at the top-right corner of `container` (above the terminal view).
    func install(in container: NSView) {
        bar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bar, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
        ])
    }

    /// A new surface (first start, reconnect, restart): its scrollback is a different one.
    func attach(_ s: TerminalSurface?) {
        surface = s
        total = nil
        selected = nil
        bar.setCount(total: nil, selected: nil, hasQuery: !bar.query.isEmpty)
        if isOpen, let s, !bar.query.isEmpty { s.search(bar.query) }
    }

    /// Feeds a terminal event; returns true if it was a search event.
    @discardableResult
    func handle(_ e: TerminalEvent) -> Bool {
        switch e {
        case .searchStarted(let needle): open(needle: needle)
        case .searchEnded: hide()
        case .searchTotal(let t): total = t; refreshCount()
        case .searchSelected(let s): selected = s; refreshCount()
        default: return false
        }
        return true
    }

    // MARK: Commands (menu items reach these through the owner's responder methods)

    /// ⌘F: show this terminal's bar. libghostty answers `start_search` with
    /// `.searchStarted`; the bar is shown right away as well so ⌘F works without it.
    func find() {
        surface?.startSearch()
        open(needle: nil)
    }

    /// ⌘E: search for the selected text.
    func findSelection() { surface?.searchSelection() }

    func next() {
        guard !bar.query.isEmpty else { find(); return }
        if !isOpen { open(needle: nil) }
        surface?.searchNext()
    }

    func previous() {
        guard !bar.query.isEmpty else { find(); return }
        if !isOpen { open(needle: nil) }
        surface?.searchPrevious()
    }

    /// Esc or ×: end the search, keep the query for the next ⌘F, focus the terminal.
    func close() {
        surface?.endSearch()
        hide()
        surface?.focus()
    }

    #if DEBUG
    /// Types `q` into the field as the user would.
    func setQueryForTests(_ q: String) {
        bar.query = q
        queryChanged(q)
    }
    var countTextForTests: String { bar.countText }
    #endif

    // MARK: Private

    private func open(needle: String?) {
        let wasOpen = isOpen
        bar.isHidden = false
        if !wasOpen { Motion.fadeIn(bar) }
        if let needle, needle != bar.query {
            bar.query = needle
            queryChanged(needle)
        } else if !wasOpen, !bar.query.isEmpty {
            // Reopened: run the remembered query again.
            surface?.search(bar.query)
        }
        bar.focusField()
    }

    private func hide() {
        bar.isHidden = true
        total = nil
        selected = nil
        refreshCount()
    }

    private func queryChanged(_ q: String) {
        total = nil
        selected = nil
        refreshCount()
        surface?.search(q)
    }

    private func refreshCount() {
        bar.setCount(total: total, selected: selected, hasQuery: !bar.query.isEmpty)
    }
}

/// Floating bar: field, "3/17", previous, next, close.
@MainActor
final class TerminalSearchBar: SolidView, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onClose: (() -> Void)?

    private let field = SearchField()
    private let count = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []

    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.chrome }
        layer?.cornerRadius = 5
        layer?.borderWidth = 1
        field.placeholderString = L("查找")
        field.font = Fonts.ui
        field.controlSize = .small
        field.focusRingType = .none
        field.delegate = self
        field.onEscape = { [weak self] in self?.onClose?() }
        count.font = Fonts.monoDigits
        count.alignment = .right
        let prev = PanelHeader.iconButton("chevron.up", L("上一个（⇧⌘G / ⇧↩）"), target: self, action: #selector(prevTapped))
        let next = PanelHeader.iconButton("chevron.down", L("下一个（⌘G / ↩）"), target: self, action: #selector(nextTapped))
        let close = PanelHeader.iconButton("xmark", L("关闭（Esc）"), target: self, action: #selector(closeTapped))
        buttons = [prev, next, close]
        let stack = NSStackView(views: [field, count] + buttons)
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            field.widthAnchor.constraint(equalToConstant: 180),
            count.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func updateLayer() {
        super.updateLayer()
        // Dark on dark: an edge of light, where the dividers' dark one would not show.
        layer?.borderColor = Palette.current.text.withAlphaComponent(0.16).cgColor
    }

    override func paletteChanged() {
        super.paletteChanged()
        count.textColor = Palette.current.secondaryText
        field.textColor = Palette.current.text
        for b in buttons { b.contentTintColor = Palette.current.secondaryText }
        appearance = Palette.current.appearance
    }

    func focusField() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    var countText: String { count.stringValue }

    func setCount(total: Int?, selected: Int?, hasQuery: Bool) {
        count.stringValue = switch (total, selected) {
        case (nil, _): ""
        case (0?, _): hasQuery ? L("无匹配") : ""
        case (let t?, let s?): "\(s + 1)/\(t)"
        case (let t?, nil): L("共 \(t)")
        }
    }

    func controlTextDidChange(_ obj: Notification) { onChange?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { onPrevious?() } else { onNext?() }
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            onPrevious?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }

    @objc private func prevTapped() { onPrevious?() }
    @objc private func nextTapped() { onNext?() }
    @objc private func closeTapped() { onClose?() }
}

/// Text field whose Esc closes the bar even when the field editor does not see it.
@MainActor
private final class SearchField: NSTextField {
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}
