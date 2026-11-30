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

    /// A lane's colour; the first lane (the branch checked out, when HEAD is on top) is the
    /// theme's accent.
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
    private let changesTable = NSTableView()
    private let historyTable = NSTableView()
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
        for v in [bar, changesScroll, line, historyScroll, message] as [NSView] {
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
            historyScroll.topAnchor.constraint(equalTo: line.bottomAnchor),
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
        for v in [changesScroll, historyScroll] { v.isHidden = !ready }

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
            onShowCommit?(root, watcher.commits[row])
        } else {
            watcher.loadMore()
        }
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === changesTable ? changeRows.count : watcher.commits.count + (watcher.hasMore ? 1 : 0)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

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
            w = max(w, r.lane + 1 + (r.hidden > 0 ? 1 : 0))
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
        onShowCommit?(root, watcher.commits[row])
    }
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

/// A commit: the lanes crossing its row with its dot, its branch and tag names, its subject
/// and how long ago (§19.4).
@MainActor
private final class GitCommitCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: "")
    private var row: Git.Row?
    private var leading: NSLayoutConstraint!

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()
    private static let full: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    init(identifier id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        time.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        time.alignment = .right
        for v in [label, time] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20)
        NSLayoutConstraint.activate([
            leading,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            time.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8).yielding(),
            time.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(_ c: Git.Commit, _ r: Git.Row, width: Int) {
        row = r
        let p = Palette.current
        leading.constant = 8 + CGFloat(width) * GitPaneView.laneWidth + 4
        let s = NSMutableAttributedString()
        for ref in c.refs {
            // "HEAD -> main" is the branch checked out; "tag: v1" a tag.
            let current = ref.hasPrefix("HEAD -> ")
            let name = current ? String(ref.dropFirst(8)) : ref.hasPrefix("tag: ") ? String(ref.dropFirst(5)) : ref
            let color = ref.hasPrefix("tag: ") ? p.secondaryText : ref.contains("/") ? GitColors.lane(1) : p.accent
            s.append(NSAttributedString(string: name, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: current ? .bold : .medium), .foregroundColor: color,
            ]))
            s.append(NSAttributedString(string: "  ", attributes: [.font: Fonts.ui]))
        }
        s.append(NSAttributedString(string: c.subject, attributes: [.font: Fonts.ui, .foregroundColor: p.text]))
        label.attributedStringValue = s
        time.stringValue = Self.relative.localizedString(for: c.date, relativeTo: Date())
        time.textColor = p.secondaryText
        toolTip = "\(c.hash)\n\(c.author)  \(Self.full.string(from: c.date))\n\(c.subject)"
        needsDisplay = true
    }

    func showMore(_ text: String) {
        row = nil
        leading.constant = 8
        label.attributedStringValue = NSAttributedString(string: text, attributes: [.font: Fonts.ui, .foregroundColor: Palette.current.accent])
        time.stringValue = ""
        toolTip = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let w = GitPaneView.laneWidth, h = bounds.height
        func x(_ lane: Int) -> CGFloat { 8 + CGFloat(lane) * w + w / 2 }
        // The view is not flipped: the row's top is at maxY.
        let top = bounds.maxY, mid = bounds.midY, bottom = bounds.minY
        for s in row.segments {
            let path = NSBezierPath()
            path.lineWidth = 1.5
            switch (s.from, s.to) {
            case let (from?, to?):
                path.move(to: NSPoint(x: x(from), y: top))
                path.line(to: NSPoint(x: x(to), y: bottom))
            case let (from?, nil):
                path.move(to: NSPoint(x: x(from), y: top))
                if from == row.lane { path.line(to: NSPoint(x: x(row.lane), y: mid)) }
                else { path.curve(to: NSPoint(x: x(row.lane), y: mid), controlPoint1: NSPoint(x: x(from), y: mid + h * 0.1), controlPoint2: NSPoint(x: x(from), y: mid)) }
            case let (nil, to?):
                path.move(to: NSPoint(x: x(row.lane), y: mid))
                if to == row.lane { path.line(to: NSPoint(x: x(to), y: bottom)) }
                else { path.curve(to: NSPoint(x: x(to), y: bottom), controlPoint1: NSPoint(x: x(to), y: mid), controlPoint2: NSPoint(x: x(to), y: mid - h * 0.1)) }
            default: continue
            }
            GitColors.lane(s.colour).setStroke()
            path.stroke()
        }
        if row.hidden > 0 {
            // Lanes that are not drawn: one grey line where the next would be.
            let lx = x(row.segments.compactMap { max($0.from ?? 0, $0.to ?? 0) }.max().map { $0 + 1 } ?? row.lane + 1)
            let path = NSBezierPath()
            path.lineWidth = 1.5
            path.setLineDash([2, 2], count: 2, phase: 0)
            path.move(to: NSPoint(x: lx, y: top))
            path.line(to: NSPoint(x: lx, y: bottom))
            Palette.current.secondaryText.withAlphaComponent(0.6).setStroke()
            path.stroke()
        }
        // The commit's dot, in its line's colour, on the panel's background.
        let colour = row.segments.first { $0.from == nil || $0.to == nil }.map { GitColors.lane($0.colour) } ?? Palette.current.accent
        let dot = NSRect(x: x(row.lane) - 3.5, y: mid - 3.5, width: 7, height: 7)
        Palette.current.panel.setFill()
        NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
        colour.setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
}
