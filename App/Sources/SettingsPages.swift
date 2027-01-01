import AppKit

/// The pages of the settings (technical-design.md §16.1), in their order; the web page has the
/// same ones, as far as they are its business.
enum SettingsPage: String, CaseIterable {
    case general, look, terminal, files, keys
    case machines, services, web
    case agent

    var title: String {
        switch self {
        case .general: L("通用")
        case .look: L("外观")
        case .terminal: L("终端")
        case .files: L("文件与 Git")
        case .keys: L("快捷键")
        case .machines: L("机器")
        case .services: L("后台")
        case .web: L("网页访问")
        case .agent: "Agent"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .look: "paintpalette"
        case .terminal: "terminal"
        case .files: "folder"
        case .keys: "keyboard"
        case .machines: "display"
        case .services: "server.rack"
        case .web: "iphone"
        case .agent: "sparkles"
        }
    }
    /// The first of a group, which stands a little apart from what is above it.
    var beginsGroup: Bool { self == .machines || self == .agent }
}

/// One thing that the search finds: what it is called, and how to get there. `words`: what else
/// it is found by.
@MainActor
struct SettingsEntry {
    var title: String
    var words = ""
    /// What lights up once its page is there.
    var go: () -> NSView?
}
/// A page that is more than a grid of settings says itself what there is to find in it.
@MainActor
protocol SettingsFindable { var entries: [SettingsEntry] { get } }
/// A page with something unsaved: it asks, then `go` happens, or not.
@MainActor
protocol SettingsLeaving { func leave(_ go: @escaping () -> Void) }

/// The names of the pages on the left under a search, the page on the right. Every page has the
/// same size, so nothing moves but what is on it.
@MainActor
final class SettingsPages: NSSplitViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    static let size = NSSize(width: 820, height: 540)
    private static let sideWidth: CGFloat = 176

    private let pages: [(page: SettingsPage, controller: NSViewController)]
    private let search = NSSearchField(), list = NSTableView()
    private let side = NSViewController(), main = NSViewController()
    private(set) var selected: SettingsPage = .general
    /// What the search finds; nil: nothing is searched, the pages are listed.
    private var found: [(page: SettingsPage, entry: SettingsEntry)]?
    var onSelect: (SettingsPage) -> Void = { _ in }

    init(_ pages: [(SettingsPage, NSViewController)]) {
        self.pages = pages.map { ($0, $1) }
        super.init(nibName: nil, bundle: nil)
        side.view = NSView()
        main.view = NSView()
        let left = NSSplitViewItem(sidebarWithViewController: side), right = NSSplitViewItem(viewController: main)
        left.canCollapse = false
        (left.minimumThickness, left.maximumThickness) = (Self.sideWidth, Self.sideWidth)
        addSplitViewItem(left)
        addSplitViewItem(right)
        buildSide()
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private func buildSide() {
        search.placeholderString = L("搜索")
        search.delegate = self
        search.target = self
        search.action = #selector(searched)
        search.sendsSearchStringImmediately = true
        list.addTableColumn(NSTableColumn(identifier: .init("page")))
        list.headerView = nil
        list.style = .sourceList
        list.rowSizeStyle = .custom
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.action = #selector(clicked)
        list.allowsEmptySelection = true
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        for v in [search, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; side.view.addSubview(v) }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: side.view.safeAreaLayoutGuide.topAnchor, constant: 2),
            search.leadingAnchor.constraint(equalTo: side.view.leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: side.view.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: side.view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: side.view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: side.view.bottomAnchor),
        ])
    }

    // MARK: Pages

    private func controller(_ p: SettingsPage) -> NSViewController? { pages.first { $0.page == p }?.controller }

    /// Shows it, unless the page that is there has something to ask first. `then`: once it is there.
    func select(_ p: SettingsPage, then: @escaping () -> Void = {}) {
        guard let c = controller(p) else { return }
        guard p != selected || main.children.isEmpty else { mark(); return then() }
        let go = { [weak self] in
            guard let self else { return }
            for old in main.children { old.view.removeFromSuperview(); old.removeFromParent() }
            selected = p
            main.addChild(c)
            c.view.translatesAutoresizingMaskIntoConstraints = false
            main.view.addSubview(c.view)
            NSLayoutConstraint.activate([
                c.view.topAnchor.constraint(equalTo: main.view.safeAreaLayoutGuide.topAnchor),
                c.view.leadingAnchor.constraint(equalTo: main.view.leadingAnchor), c.view.trailingAnchor.constraint(equalTo: main.view.trailingAnchor),
                c.view.bottomAnchor.constraint(equalTo: main.view.bottomAnchor),
            ])
            mark()
            onSelect(p)
            then()
        }
        mark()
        leave(go)
    }
    /// What the page that is there has unsaved is settled, then `go` happens.
    func leave(_ go: @escaping () -> Void) {
        if let l = main.children.first as? SettingsLeaving { l.leave(go) } else { go() }
    }

    /// The row of the page that is there.
    private func mark() {
        guard found == nil, let i = pages.firstIndex(where: { $0.page == selected }) else { return }
        list.selectRowIndexes([i], byExtendingSelection: false)
    }

    // MARK: Search

    /// As the pages are now: machines come and go.
    private var all: [(page: SettingsPage, entry: SettingsEntry)] {
        pages.flatMap { p in
            [(p.page, SettingsEntry(title: p.page.title) { nil })] + ((p.controller as? SettingsFindable)?.entries ?? []).map { (p.page, $0) }
        }
    }
    @objc private func searched() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            found = nil
            list.reloadData()
            return mark()
        }
        let words = q.split(separator: " ")
        func has(_ s: String) -> Bool { words.allSatisfy { s.localizedStandardContains($0) } }
        let hits = all.filter { has($0.entry.title) || has($0.entry.title + " " + $0.entry.words) }
        // Those that are called so first, then those that only mention it.
        found = hits.filter { has($0.entry.title) } + hits.filter { !has($0.entry.title) }
        list.reloadData()
        if !hits.isEmpty { list.scrollRowToVisible(0) }
    }
    func controlTextDidChange(_ obj: Notification) { searched() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let f = found?.first { open(f) }
            return true
        case #selector(NSResponder.moveDown(_:)):
            guard found?.isEmpty == false else { return false }
            list.selectRowIndexes([0], byExtendingSelection: false)
            view.window?.makeFirstResponder(list)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            guard !search.stringValue.isEmpty else { return false }
            search.stringValue = ""
            searched()
            return true
        default: return false
        }
    }
    private func open(_ f: (page: SettingsPage, entry: SettingsEntry)) {
        select(f.page) { [weak self] in
            self?.view.layoutSubtreeIfNeeded()
            if let v = f.entry.go() { Self.light(v) }
        }
    }
    /// It lights up for a moment, so that it is seen where it stands.
    static func light(_ v: NSView) {
        guard let parent = v.superview else { return }
        v.scrollToVisible(v.bounds)
        let l = Glow(frame: v.frame.insetBy(dx: -8, dy: -5))
        parent.addSubview(l, positioned: .below, relativeTo: v)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1.6 : 1.8
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.7, 0, 0.9, 0.5)
            l.animator().alphaValue = 0
        } completionHandler: { MainActor.assumeIsolated { l.removeFromSuperview() } }
    }
    private final class Glow: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
    }

    // MARK: The list

    func numberOfRows(in tableView: NSTableView) -> Int { found?.count ?? pages.count }
    private static let gap: CGFloat = 12
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        found != nil ? 40 : 28 + (pages[row].page.beginsGroup ? Self.gap : 0)
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView(), name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingTail
        name.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(name)
        if let found {
            let (page, e) = found[row], place = NSTextField(labelWithString: page.title)
            name.attributedStringValue = bold(e.title)
            cell.toolTip = e.title
            place.font = .systemFont(ofSize: 11)
            place.textColor = .secondaryLabelColor
            place.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(place)
            NSLayoutConstraint.activate([
                name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), name.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                name.bottomAnchor.constraint(equalTo: cell.centerYAnchor, constant: 1), place.topAnchor.constraint(equalTo: cell.centerYAnchor, constant: 2),
                place.leadingAnchor.constraint(equalTo: name.leadingAnchor), place.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            ])
            return cell
        }
        let p = pages[row].page, icon = NSImageView(image: NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil) ?? NSImage())
        name.stringValue = p.title
        cell.textField = name
        icon.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(icon)
        cell.imageView = icon
        let y = p.beginsGroup ? Self.gap / 2 : 0
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor), icon.widthAnchor.constraint(equalToConstant: 22),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: y),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5), name.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: y),
            name.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
        ])
        return cell
    }
    /// The row above a group is as high as any: what is higher is drawn as the others are.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = Row()
        v.top = found == nil && pages[row].page.beginsGroup ? Self.gap : 0
        return v
    }
    private final class Row: NSTableRowView {
        var top: CGFloat = 0
        override func drawSelection(in dirtyRect: NSRect) {
            guard top > 0 else { return super.drawSelection(in: dirtyRect) }
            let r = NSRect(x: bounds.minX + 10, y: bounds.minY + top, width: bounds.width - 20, height: bounds.height - top)
            (isEmphasized ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor).setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        }
    }
    private func bold(_ s: String) -> NSAttributedString {
        let size = NSFont.systemFontSize, t = NSMutableAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size)])
        for w in search.stringValue.split(separator: " ") {
            if let r = s.localizedStandardRange(of: w) { t.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: size), range: NSRange(r, in: s)) }
        }
        return t
    }
    @objc private func clicked() {
        let row = list.clickedRow
        guard row >= 0 else { return mark() }
        if let found { open(found[row]) } else { select(pages[row].page) }
    }
    /// With the arrow keys.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard found == nil, list.selectedRow >= 0, pages[list.selectedRow].page != selected, NSApp.currentEvent?.type == .keyDown else { return }
        select(pages[list.selectedRow].page)
    }
    override func keyDown(with event: NSEvent) {
        // Return on a result.
        if let found, view.window?.firstResponder === list, event.keyCode == 36, found.indices.contains(list.selectedRow) { return open(found[list.selectedRow]) }
        super.keyDown(with: event)
    }

    #if DEBUG
    func searchForTests(_ q: String) { search.stringValue = q; searched() }
    var foundForTests: [String] { found?.map { "\($0.page.title): \($0.entry.title)" } ?? [] }
    func entriesForTests(_ p: SettingsPage) -> [String] { all.filter { $0.page == p }.map(\.entry.title) }
    func openFoundForTests(_ i: Int) { if let found, found.indices.contains(i) { open(found[i]) } }
    #endif
}

/// A page that is a grid: labels at the right of the first column, controls in the second. What
/// there is to find is read from it.
@MainActor
final class SettingsGrid: NSViewController, SettingsFindable {
    let grid: NSGridView
    /// Under the grid, as wide as the page.
    private let below: NSView?

    init(_ rows: [[NSView]], below: NSView? = nil) {
        grid = NSGridView(views: rows)
        self.below = below
        super.init(nibName: nil, bundle: nil)
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private final class Page: NSView { override var isFlipped: Bool { true } }
    override func loadView() {
        // A page may come to be higher than the window, in another language or with rows that
        // are there only at times.
        let scroll = NSScrollView(), page = Page()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = page
        page.translatesAutoresizingMaskIntoConstraints = false
        grid.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(grid)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            grid.topAnchor.constraint(equalTo: page.topAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor, constant: -24),
        ])
        if let below {
            below.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(below)
            NSLayoutConstraint.activate([
                below.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 18),
                below.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 24), below.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -24),
                below.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -18),
            ])
        } else { grid.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -18).isActive = true }
        view = scroll
    }

    // MARK: What there is to find

    var entries: [SettingsEntry] {
        _ = view
        var label = ""
        return (0..<grid.numberOfRows).compactMap { i in
            let row = grid.row(at: i), head = row.cell(at: 0).contentView.map(Self.text) ?? ""
            if !head.isEmpty { label = head }
            guard !row.isHidden, let content = row.cell(at: 1).contentView else { return nil }
            // A switch says itself what it is; what a menu or a field is for, the label says.
            let own = Self.title(content), name = own ?? (head.isEmpty ? nil : head)
            guard let name else { return nil }
            return SettingsEntry(title: name, words: [label, Self.words(content)].joined(separator: " ")) { content }
        } + ((below as? SettingsFindable)?.entries ?? [])
    }
    private static func text(_ v: NSView) -> String {
        (v as? NSTextField)?.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "：: ")) ?? ""      // l10n: ignore
    }
    private static func title(_ v: NSView) -> String? {
        switch v {
        case let b as NSPopUpButton: _ = b; return nil
        case let b as NSButton: return b.title.isEmpty || b.title == L("编辑…") ? nil : b.title
        case let s as NSStackView:
            guard let first = s.arrangedSubviews.first, title(first) != nil || first is NSTextField && !(first as! NSTextField).isEditable else { return nil }
            // "命令运行超过 30 秒 后结束时通知" is one sentence.
            let parts = s.arrangedSubviews.prefix { !($0 is NSButton) || $0 is NSPopUpButton || $0 === first }.map { v -> String in
                (v as? NSPopUpButton)?.titleOfSelectedItem ?? (v as? NSButton)?.title ?? (v as? NSTextField)?.stringValue ?? ""
            }
            return parts.joined(separator: " ")
        default: return nil
        }
    }
    /// Everything that is written on it, and what it says when the pointer rests there.
    private static func words(_ v: NSView) -> String {
        let own = [(v as? NSPopUpButton)?.itemTitles.joined(separator: " "), (v as? NSButton)?.title, (v as? NSTextField)?.stringValue, v.toolTip].compactMap(\.self)
        return (own + ((v as? NSStackView)?.arrangedSubviews.map(words) ?? [])).joined(separator: " ")
    }
}
