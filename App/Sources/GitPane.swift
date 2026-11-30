import AppKit
import SessionCore

/// Colours of the git pane and of the file tree's marks, from the theme (§19.3a, §19.4).
@MainActor
enum GitColors {
    private static func rgb(_ c: TriggerColor) -> NSColor {
        let v = c.foreground(dark: Palette.current.isDark)
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    static func mark(_ m: Git.Mark) -> NSColor {
        switch m {
        case .modified: rgb(.yellow)
        case .added, .untracked: rgb(.green)
        case .renamed: rgb(.blue)
        case .deleted, .conflicted: rgb(.red)
        }
    }

    /// A line's colour; colour 0, the branch checked out (§19.4), is the theme's accent.
    static func lane(_ index: Int) -> NSColor {
        if index == 0 { return Palette.current.accent }
        let cycle: [TriggerColor] = [.blue, .green, .magenta, .cyan, .orange, .yellow]
        return rgb(cycle[(index - 1) % cycle.count])
    }
}

/// The Git view of the files panel (technical-design.md §19.3): the branch, what changed, and
/// the history with its lanes. Shows what its `GitWatcher` knows; clicking opens a tab.
@MainActor
final class GitPaneView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private enum ChangeRow {
        case header(String)
        case change(Git.Change, staged: Bool)
        case more(Int)
    }

    static let changeLimit = 300
    static let rowHeight: CGFloat = 20
    static let laneWidth: CGFloat = 11

    let watcher: GitWatcher
    /// A file's changes (staged or not), or a commit, to show in a tab.
    var onShowDiff: ((_ root: String, _ change: Git.Change, _ staged: Bool) -> Void)?
    var onShowCommit: ((_ root: String, _ commit: Git.Commit) -> Void)?

    private let branch = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let remotes = PanelHeader.iconButton("cloud", "", target: nil, action: nil)
    private let refresh = PanelHeader.iconButton("arrow.clockwise", "", target: nil, action: nil)
    private let changesTable = HoverTableView()
    private let historyTable = HoverTableView()
    private let caption = NSTextField(labelWithString: "")
    private var popover: NSPopover?
    /// The history's width its row heights were worked out for.
    private var measuredWidth: CGFloat = 0
    private let changesScroll = NSScrollView()
    private let historyScroll = NSScrollView()
    private var changesHeight: NSLayoutConstraint!
    private var changeRows: [ChangeRow] = []
    private var paletteObserver: NSObjectProtocol?

    init(watcher: GitWatcher) {
        self.watcher = watcher
        super.init(frame: .zero)
        branch.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize + 1)
        branch.lineBreakMode = .byTruncatingMiddle
        branch.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        counts.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        counts.setContentCompressionResistancePriority(.required, for: .horizontal)
        message.font = Fonts.ui
        message.alignment = .center
        for (b, action, tip) in [(remotes, #selector(toggleRemotes), L("把远端分支也画出来")), (refresh, #selector(reload), L("刷新"))] {
            b.target = self
            b.action = action
            b.toolTip = tip
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [branch, counts, spacer, remotes, refresh])
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 6)

        for (table, scroll, id) in [(changesTable, changesScroll, "change"), (historyTable, historyScroll, "commit")] {
            let c = NSTableColumn(identifier: .init(id))
            c.resizingMask = .autoresizingMask
            table.addTableColumn(c)
            table.headerView = nil
            table.style = .plain
            table.backgroundColor = .clear
            table.rowHeight = Self.rowHeight
            table.intercellSpacing = .zero
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.action = #selector(rowClicked(_:))
            table.allowsEmptySelection = true
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
        }
        let line = SeparatorLine(vertical: false)
        caption.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize - 1)
        for v in [bar, changesScroll, line, caption, historyScroll, message] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        changesHeight = changesScroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor).yielding(),
            bar.heightAnchor.constraint(equalToConstant: 24),
            changesScroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            changesScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            changesScroll.trailingAnchor.constraint(equalTo: trailingAnchor).yielding(),
            changesHeight,
            line.topAnchor.constraint(equalTo: changesScroll.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor).yielding(),
            caption.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 6),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            historyScroll.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 4),
            historyScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            historyScroll.trailingAnchor.constraint(equalTo: trailingAnchor).yielding(),
            historyScroll.bottomAnchor.constraint(equalTo: bottomAnchor).yielding(),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16).yielding(),
        ])
        paletteObserver = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func layout() {
        super.layout()
        fitChanges()
        // A subject wraps differently at another width: the rows' heights follow.
        if abs(historyTable.bounds.width - measuredWidth) > 0.5, historyTable.numberOfRows > 0 {
            measuredWidth = historyTable.bounds.width
            historyTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<historyTable.numberOfRows))
        }
    }

    /// At most four tenths of the pane for what changed; the history gets the rest.
    private func fitChanges() {
        let want = CGFloat(changeRows.count) * Self.rowHeight
        let h = min(want, max(Self.rowHeight * 2, (bounds.height * 0.4 / Self.rowHeight).rounded(.down) * Self.rowHeight))
        if abs(changesHeight.constant - h) > 0.5 { changesHeight.constant = changeRows.isEmpty ? 0 : h }
    }

    /// Shows what the watcher knows now.
    func update() {
        let p = Palette.current
        let s = watcher.status
        branch.textColor = p.text
        counts.textColor = p.secondaryText
        message.textColor = p.secondaryText
        branch.stringValue = s.map { $0.branch ?? $0.head.map { String($0.prefix(7)) } ?? "" } ?? ""
        var c: [String] = []
        if let s {
            if s.ahead > 0 { c.append("↑\(s.ahead)") }
            if s.behind > 0 { c.append("↓\(s.behind)") }
        }
        counts.stringValue = c.joined(separator: " ")
        counts.toolTip = s?.upstream.map { L("相对 \($0)：领先 \(s?.ahead ?? 0)，落后 \(s?.behind ?? 0)") }
        remotes.contentTintColor = watcher.includeRemotes ? p.accent : p.secondaryText
        refresh.contentTintColor = p.secondaryText
        switch watcher.state {
        case .idle: message.stringValue = ""
        case .notARepository: message.stringValue = L("这里不是 git 仓库")
        case .noGit: message.stringValue = L("这台主机上没有 git")
        case .slow: message.stringValue = L("仓库较大，读取超时。点刷新重试。")
        case .ready: message.stringValue = s != nil && s?.head == nil && s?.changes.isEmpty == true ? L("还没有提交") : ""
        }
        let ready = watcher.state == .ready
        message.isHidden = message.stringValue.isEmpty
        remotes.isHidden = !ready
        for v in [changesScroll, historyScroll, caption] as [NSView] { v.isHidden = !ready }
        caption.stringValue = L("提交历史")
        caption.textColor = p.secondaryText

        var rows: [ChangeRow] = []
        if let s {
            let staged = s.changes.filter { $0.staged != nil }
            let unstaged = s.changes.filter { $0.unstaged != nil }
            var left = Self.changeLimit
            for (title, list, isStaged) in [(L("已暂存"), staged, true), (L("未暂存"), unstaged, false)] where !list.isEmpty {
                rows.append(.header("\(title)  \(list.count)"))
                let shown = list.prefix(max(0, left))
                rows += shown.map { .change($0, staged: isStaged) }
                left -= shown.count
                if shown.count < list.count { rows.append(.more(list.count - shown.count)) }
            }
        }
        changeRows = rows
        changesTable.reloadData()
        historyTable.reloadData()
        fitChanges()
    }

    @objc private func toggleRemotes() { watcher.includeRemotes.toggle(); update() }
    @objc private func reload() { watcher.reload() }

    @objc private func rowClicked(_ sender: NSTableView) {
        let row = sender.clickedRow
        guard row >= 0, let root = watcher.repo?.root else { return }
        if sender === changesTable {
            guard row < changeRows.count, case .change(let c, let staged) = changeRows[row] else { return }
            onShowDiff?(root, c, staged)
        } else if row < watcher.commits.count {
            showDetails(of: watcher.commits[row], row: row, root: root)
        } else {
            watcher.loadMore()
        }
    }

    /// The commit's details beside its row (§19.3 详情); the full diff is one button further.
    private func showDetails(of commit: Git.Commit, row: Int, root: String) {
        popover?.close()
        let content = GitCommitDetails(commit: commit) { [weak self] in
            self?.popover?.close()
            self?.onShowCommit?(root, commit)
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = content
        pop.show(relativeTo: historyTable.rect(ofRow: row), of: historyTable, preferredEdge: .maxX)
        popover = pop
        Task { [weak content, watcher] in
            let details = await watcher.details(of: commit.hash)
            content?.fill(details)
        }
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === changesTable ? changeRows.count : watcher.commits.count + (watcher.hasMore ? 1 : 0)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = HoverRowView()
        // Group titles are not something to click.
        if tableView === changesTable, row < changeRows.count, case .header = changeRows[row] { v.hoverable = false }
        return v
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard tableView === historyTable else { return Self.rowHeight }
        guard row < watcher.commits.count else { return 28 }
        let width = tableView.bounds.width - GitCommitCell.textLeading(lanes: Self.width(of: watcher.rows)) - 10
        return GitCommitCell.height(subject: watcher.commits[row].subject, width: width)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = Palette.current
        if tableView === changesTable {
            let id = NSUserInterfaceItemIdentifier("change")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? GitChangeCell ?? GitChangeCell(identifier: id)
            switch changeRows[row] {
            case .header(let t): cell.show(letter: "", color: p.secondaryText, text: t, textColor: p.secondaryText, bold: true, tip: nil)
            case .more(let n): cell.show(letter: "", color: p.secondaryText, text: L("还有 \(n) 个"), textColor: p.secondaryText, bold: false, tip: nil)
            case .change(let c, let staged):
                let m = (staged ? c.staged : c.unstaged) ?? c.mark
                let name = (c.path as NSString).lastPathComponent, dir = (c.path as NSString).deletingLastPathComponent
                cell.show(letter: m.letter, color: GitColors.mark(m), text: dir.isEmpty ? name : "\(name)  \(dir)", textColor: p.text, bold: false,
                          tip: c.from.map { "\($0) → \(c.path)" } ?? c.path, dimFrom: dir.isEmpty ? nil : name.count)
            }
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("commit")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? GitCommitCell ?? GitCommitCell(identifier: id)
        if row < watcher.commits.count, row < watcher.rows.count {
            cell.show(watcher.commits[row], watcher.rows[row], width: Self.width(of: watcher.rows))
        } else {
            cell.showMore(L("更早的提交…"))
        }
        return cell
    }

    /// The lanes the widest row takes, for one text edge down the whole list.
    private static func width(of rows: [Git.Row]) -> Int {
        var w = 1
        for r in rows {
            w = max(w, r.lane + 1, r.hidden > 0 ? Git.maxLanes + 1 : 0)
            for s in r.segments { w = max(w, (s.from ?? 0) + 1, (s.to ?? 0) + 1) }
        }
        return w
    }

    #if DEBUG
    var changeTextsForTests: [String] {
        changeRows.map {
            switch $0 {
            case .header(let t): "[\(t)]"
            case .more(let n): "+\(n)"
            case .change(let c, let staged): "\(((staged ? c.staged : c.unstaged) ?? c.mark).letter) \(c.path)"
            }
        }
    }
    var headerForTests: String { "\(branch.stringValue) \(counts.stringValue)".trimmingCharacters(in: .whitespaces) }
    var messageForTests: String { message.isHidden ? "" : message.stringValue }
    func clickForTests(change row: Int) {
        guard row < changeRows.count, case .change(let c, let staged) = changeRows[row], let root = watcher.repo?.root else { return }
        onShowDiff?(root, c, staged)
    }
    func clickForTests(commit row: Int) {
        guard row < watcher.commits.count, let root = watcher.repo?.root else { return }
        showDetails(of: watcher.commits[row], row: row, root: root)
    }
    var detailsForTests: GitCommitDetails? { popover?.isShown == true ? popover?.contentViewController as? GitCommitDetails : nil }
    var historyRowHeightsForTests: [Int] { (0..<min(historyTable.numberOfRows, 12)).map { Int(historyTable.rect(ofRow: $0).height) } }
    func hoverForTests(history row: Int?) { historyTable.setHoveredRowForTests(row) }
    var hoveredForTests: Int? { historyTable.hoveredRow }
    #endif
}

/// A changed file: its letter, name, and folder (dimmed).
@MainActor
private final class GitChangeCell: NSTableCellView {
    private let letter = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")

    init(identifier id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        letter.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        letter.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [letter, label] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            letter.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            letter.widthAnchor.constraint(equalToConstant: 14),
            letter.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: letter.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8).yielding(),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// `dimFrom`: where in `text` the folder part starts.
    func show(letter l: String, color: NSColor, text: String, textColor: NSColor, bold: Bool, tip: String?, dimFrom: Int? = nil) {
        letter.stringValue = l
        letter.textColor = color
        let font = bold ? NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize) : Fonts.ui
        let s = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        if let dimFrom, dimFrom < (text as NSString).length {
            s.addAttribute(.foregroundColor, value: Palette.current.secondaryText,
                           range: NSRange(location: dimFrom, length: (text as NSString).length - dimFrom))
        }
        label.attributedStringValue = s
        toolTip = tip
    }
}

/// A table whose row under the pointer is lit, with a hand for a cursor: its rows are things
/// to click (§19.3 悬停).
@MainActor
final class HoverTableView: NSTableView {
    private(set) var hoveredRow: Int?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) { hover(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseEntered(with event: NSEvent) { hover(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { hover(-1) }
    /// The rows move under a pointer that stands still.
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if let w = window { hover(row(at: convert(w.mouseLocationOutsideOfEventStream, from: nil))) }
    }
    override func reloadData() {
        super.reloadData()
        hoveredRow = nil
    }

    private func hover(_ row: Int) {
        let new = row >= 0 && (rowView(atRow: row, makeIfNecessary: false) as? HoverRowView)?.hoverable != false ? row : nil
        guard new != hoveredRow else { return }
        if let old = hoveredRow { (rowView(atRow: old, makeIfNecessary: false) as? HoverRowView)?.hovered = false }
        hoveredRow = new
        if let new { (rowView(atRow: new, makeIfNecessary: false) as? HoverRowView)?.hovered = true }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        if let r = hoveredRow { addCursorRect(rect(ofRow: r), cursor: .pointingHand) }
    }

    #if DEBUG
    func setHoveredRowForTests(_ row: Int?) { hover(row ?? -1) }
    #endif
}

@MainActor
final class HoverRowView: NSTableRowView {
    var hoverable = true
    var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    override func drawBackground(in dirtyRect: NSRect) {
        guard hovered else { return }
        Palette.current.text.withAlphaComponent(Palette.current.isDark ? 0.08 : 0.06).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 1), xRadius: 4, yRadius: 4).fill()
    }
}

/// A commit: the lanes crossing its row with its dot; its subject, on up to two lines; under
/// it, small, its branch and tag names, its author and how long ago (§19.3, §19.4).
@MainActor
private final class GitCommitCell: NSTableCellView {
    private let subject = NSTextField(wrappingLabelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private var row: Git.Row?
    private var leading: NSLayoutConstraint!

    static let subjectFont = Fonts.ui
    static let metaFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - 1)
    /// From the row's top to the middle of the subject's first line: where the dot sits.
    static let dotOffset: CGFloat = 14

    static func textLeading(lanes: Int) -> CGFloat { 8 + CGFloat(lanes) * GitPaneView.laneWidth + 6 }

    /// A row's height for a subject at this width: one or two lines of it, the small line, and
    /// air above and below.
    static func height(subject: String, width: CGFloat) -> CGFloat {
        let line = ceil(subjectFont.ascender - subjectFont.descender + subjectFont.leading)
        let needed = (subject as NSString).boundingRect(with: NSSize(width: max(60, width), height: 1000),
                                                         options: [.usesLineFragmentOrigin], attributes: [.font: subjectFont]).height
        let lines: CGFloat = needed > line * 1.4 ? 2 : 1
        return 7 + lines * line + 2 + ceil(metaFont.ascender - metaFont.descender) + 8
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    init(identifier id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        subject.maximumNumberOfLines = 2
        subject.lineBreakMode = .byTruncatingTail
        subject.cell?.wraps = true
        subject.cell?.truncatesLastVisibleLine = true
        subject.font = Self.subjectFont
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        meta.lineBreakMode = .byTruncatingTail
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [subject, meta] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        leading = subject.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20)
        NSLayoutConstraint.activate([
            leading,
            subject.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            subject.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding(),
            meta.leadingAnchor.constraint(equalTo: subject.leadingAnchor),
            meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).yielding(),
            meta.topAnchor.constraint(equalTo: subject.bottomAnchor, constant: 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(_ c: Git.Commit, _ r: Git.Row, width: Int) {
        row = r
        let p = Palette.current
        leading.constant = Self.textLeading(lanes: width)
        subject.stringValue = c.subject
        subject.textColor = p.text
        let s = NSMutableAttributedString()
        for ref in c.refs {
            // "HEAD -> main" is the branch checked out; "tag: v1" a tag.
            let current = ref.hasPrefix("HEAD -> ")
            let name = current ? String(ref.dropFirst(8)) : ref.hasPrefix("tag: ") ? String(ref.dropFirst(5)) : ref
            // A branch's name in the colour of the line it is on.
            let color = ref.hasPrefix("tag: ") ? p.secondaryText : GitColors.lane(r.colour)
            s.append(NSAttributedString(string: (ref.hasPrefix("tag: ") ? "◇ " : "") + name, attributes: [
                .font: NSFont.systemFont(ofSize: Self.metaFont.pointSize, weight: current ? .bold : .semibold), .foregroundColor: color,
            ]))
            s.append(NSAttributedString(string: "   ", attributes: [.font: Self.metaFont]))
        }
        s.append(NSAttributedString(string: "\(c.author) · \(Self.relative.localizedString(for: c.date, relativeTo: Date()))",
                                    attributes: [.font: Self.metaFont, .foregroundColor: p.secondaryText]))
        meta.attributedStringValue = s
        toolTip = nil
        needsDisplay = true
    }

    func showMore(_ text: String) {
        row = nil
        leading.constant = 10
        subject.stringValue = text
        subject.textColor = Palette.current.accent
        meta.stringValue = ""
        toolTip = nil
        needsDisplay = true
    }

    /// A lane's middle, on a pixel boundary that keeps a 1.5 pt line sharp at 2x.
    static func laneX(_ lane: Int) -> CGFloat { 8 + CGFloat(lane) * GitPaneView.laneWidth + 5.25 }

    /// The lines of the row and its dot (§19.4 画法).
    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let x = Self.laneX
        // The view is not flipped: the row's top is at maxY. The dot is level with the subject's
        // first line, whatever the row's height.
        let top = bounds.maxY, mid = bounds.maxY - Self.dotOffset, bottom = bounds.minY
        let radius: CGFloat = 6, gap: CGFloat = 3
        func stroke(_ path: NSBezierPath, _ colour: Int) {
            path.lineWidth = 1.5
            path.lineJoinStyle = .round
            GitColors.lane(colour).setStroke()
            path.stroke()
        }
        func line(_ lane: Int, _ from: CGFloat, _ to: CGFloat, _ colour: Int) {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x(lane), y: from))
            path.line(to: NSPoint(x: x(lane), y: to))
            stroke(path, colour)
        }
        // Straight lines first. One that a sideways line crosses is broken there: the sideways
        // line passes over it instead of seeming to meet it.
        let crossed = Set(row.crossed)
        var sideways: [Git.Row.Segment] = []
        for s in row.segments {
            switch (s.from, s.to) {
            case let (from?, to?) where from == to:
                if crossed.contains(from) {
                    line(from, top, mid + gap, s.colour)
                    line(from, mid - gap, bottom, s.colour)
                } else {
                    line(from, top, bottom, s.colour)
                }
            case let (from?, to?):
                // The layout keeps a line on its lane; should one ever move, an S.
                let path = NSBezierPath()
                path.move(to: NSPoint(x: x(from), y: top))
                path.curve(to: NSPoint(x: x(to), y: bottom), controlPoint1: NSPoint(x: x(from), y: (top + bottom) / 2), controlPoint2: NSPoint(x: x(to), y: (top + bottom) / 2))
                stroke(path, s.colour)
            case let (from?, nil) where from == row.lane: line(from, top, mid, s.colour)
            case let (nil, to?) where to == row.lane: line(to, mid, bottom, s.colour)
            case (nil, nil): break
            default: sideways.append(s)
            }
        }
        if row.hidden > 0 {
            // The lanes that are not drawn: one grey line in the place after the last.
            let path = NSBezierPath()
            path.lineWidth = 1.5
            path.setLineDash([2, 2], count: 2, phase: 0)
            path.move(to: NSPoint(x: x(Git.maxLanes), y: top))
            path.line(to: NSPoint(x: x(Git.maxLanes), y: bottom))
            Palette.current.secondaryText.withAlphaComponent(0.6).setStroke()
            path.stroke()
        }
        // Lines that reach or leave the dot from another lane: level with the dot, and a rounded
        // corner onto the lane. The same shape upwards and downwards, however far the lane. The
        // farthest first: where several share the stretch next to the dot, the nearest shows.
        func reach(_ s: Git.Row.Segment) -> Int { abs((s.from ?? s.to ?? row.lane) - row.lane) }
        for s in sideways.sorted(by: { reach($0) > reach($1) }) {
            guard let lane = s.from ?? s.to else { continue }
            let towards: CGFloat = lane > row.lane ? 1 : -1
            let path = NSBezierPath()
            if s.from != nil {
                // From above: down its lane, round the corner, into the dot.
                path.move(to: NSPoint(x: x(lane), y: top))
                path.line(to: NSPoint(x: x(lane), y: mid + radius))
                path.appendArc(from: NSPoint(x: x(lane), y: mid), to: NSPoint(x: x(lane) - towards * radius, y: mid), radius: radius)
                path.line(to: NSPoint(x: x(row.lane), y: mid))
            } else {
                // Out of the dot, round the corner, down the lane.
                path.move(to: NSPoint(x: x(row.lane), y: mid))
                path.line(to: NSPoint(x: x(lane) - towards * radius, y: mid))
                path.appendArc(from: NSPoint(x: x(lane), y: mid), to: NSPoint(x: x(lane), y: mid - radius), radius: radius)
                path.line(to: NSPoint(x: x(lane), y: bottom))
            }
            stroke(path, s.colour)
        }
        // The commit's dot, in its line's colour, ringed with the panel's background.
        let dot = NSRect(x: x(row.lane) - 4, y: mid - 4, width: 8, height: 8)
        Palette.current.panel.setFill()
        NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
        (row.lane >= Git.maxLanes ? Palette.current.secondaryText : GitColors.lane(row.colour)).setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
}

/// A commit's popover (§19.3 详情): its whole message, who and when, its hash to copy, the
/// files it changed, and the way to its full diff.
@MainActor
final class GitCommitDetails: NSViewController {
    static let fileLimit = 12

    private let commit: Git.Commit
    private let openDiff: () -> Void
    private let body = NSTextField(wrappingLabelWithString: "")
    private let who = NSTextField(labelWithString: "")
    private let files = NSStackView()
    private let filesTitle = NSTextField(labelWithString: "")
    private(set) var filled = false

    init(commit: Git.Commit, openDiff: @escaping () -> Void) {
        self.commit = commit
        self.openDiff = openDiff
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private static let full: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    override func loadView() {
        let p = Palette.current
        let width: CGFloat = 380
        let subject = NSTextField(wrappingLabelWithString: commit.subject)
        subject.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        subject.isSelectable = true
        body.font = Fonts.ui
        body.isSelectable = true
        body.maximumNumberOfLines = 14
        body.isHidden = true
        who.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        who.textColor = p.secondaryText
        who.lineBreakMode = .byTruncatingMiddle
        who.stringValue = "\(commit.author) · \(Self.full.string(from: commit.date))"
        let hash = NSTextField(labelWithString: commit.hash)
        hash.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
        hash.textColor = p.secondaryText
        hash.isSelectable = true
        hash.lineBreakMode = .byTruncatingMiddle
        hash.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let copy = NSButton(title: L("拷贝"), target: self, action: #selector(copyHash))
        copy.controlSize = .small
        copy.bezelStyle = .rounded
        let hashRow = NSStackView(views: [hash, copy])
        hashRow.spacing = 6
        let refs = NSTextField(labelWithString: commit.refs.map { $0.replacingOccurrences(of: "HEAD -> ", with: "").replacingOccurrences(of: "tag: ", with: "◇ ") }.joined(separator: "   "))
        refs.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        refs.textColor = p.accent
        refs.lineBreakMode = .byTruncatingTail
        refs.isHidden = commit.refs.isEmpty
        filesTitle.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize - 1)
        filesTitle.textColor = p.secondaryText
        filesTitle.stringValue = L("正在读取…")
        files.orientation = .vertical
        files.alignment = .leading
        files.spacing = 2
        let open = NSButton(title: L("在标签里查看完整差异"), target: self, action: #selector(open))
        open.bezelStyle = .rounded
        open.keyEquivalent = "\r"
        let stack = NSStackView(views: [subject, body, who, hashRow, refs, filesTitle, files, open])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.setCustomSpacing(10, after: refs)
        stack.setCustomSpacing(12, after: files)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            v.widthAnchor.constraint(equalToConstant: width),
            subject.widthAnchor.constraint(equalToConstant: width - 32),
            body.widthAnchor.constraint(equalToConstant: width - 32),
            hashRow.widthAnchor.constraint(lessThanOrEqualToConstant: width - 32),
            who.widthAnchor.constraint(lessThanOrEqualToConstant: width - 32),
            refs.widthAnchor.constraint(lessThanOrEqualToConstant: width - 32),
        ])
        view = v
    }

    /// What was read of the commit (nil: it could not be).
    func fill(_ d: Git.Details?) {
        guard isViewLoaded else { return }
        filled = true
        let p = Palette.current
        guard let d else { filesTitle.stringValue = L("读不到这次提交的详情"); return }
        if !d.body.isEmpty { body.stringValue = d.body; body.isHidden = false }
        who.stringValue = "\(d.author) <\(d.email)> · \(Self.full.string(from: d.date))"
        filesTitle.stringValue = d.files.isEmpty ? L("没有文件改动") : L("改动了 \(d.files.count) 个文件")
        for f in d.files.prefix(Self.fileLimit) {
            let m = f.staged ?? f.mark
            let s = NSMutableAttributedString(string: m.letter + "  ", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), .foregroundColor: GitColors.mark(m),
            ])
            s.append(NSAttributedString(string: f.from.map { "\($0) → \(f.path)" } ?? f.path, attributes: [.font: Fonts.ui, .foregroundColor: p.text]))
            let l = NSTextField(labelWithAttributedString: s)
            l.lineBreakMode = .byTruncatingMiddle
            l.widthAnchor.constraint(lessThanOrEqualToConstant: 348).isActive = true
            files.addArrangedSubview(l)
        }
        if d.files.count > Self.fileLimit {
            let more = NSTextField(labelWithString: L("还有 \(d.files.count - Self.fileLimit) 个"))
            more.font = Fonts.ui
            more.textColor = p.secondaryText
            files.addArrangedSubview(more)
        }
    }

    @objc private func copyHash() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commit.hash, forType: .string)
    }

    @objc private func open() { openDiff() }

    #if DEBUG
    var textsForTests: [String] {
        var out: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField, !t.isHidden, !t.stringValue.isEmpty { out.append(t.stringValue) }
            if !v.isHidden { v.subviews.forEach(walk) }
        }
        walk(view)
        return out
    }
    func openForTests() { open() }
    #endif
}
