import AppKit
import SessionCore
import SSHControl

/// Commands and file changes made through carTerm by programs (technical-design.md §14.3),
/// which the service knows of (§24.8), and some of carTerm's own. Shown as the host's "后台"
/// work, with no separate page. The list says which tab it comes from and stops what runs
/// (§14.8). Kept in memory only.
@MainActor
final class BackgroundCommands {
    static let shared = BackgroundCommands()
    static let didChange = Notification.Name("CarTermBackgroundCommandsDidChange")

    enum Kind: String {
        case command, edit, write

        var title: String {
            switch self {
            case .command: L("命令")
            case .edit: L("修改")
            case .write: L("写入")
            }
        }
    }

    struct Entry: Identifiable {
        var id = UUID()
        let host: String
        let kind: Kind
        /// The command line, or the file path.
        let text: String
        let cwd: String?
        var started = Date()
        var finished: Date?
        /// nil while running; 0 = success.
        var status: Int32?
        var timedOut = false
        /// Called off by the program that asked for it (§14.5a), or stopped by the user (§14.8).
        var cancelled = false
        var stopped = false
        var by: Source?
        /// Nobody waits for it any more, but it goes on on the host (a job, §14.9).
        var detached = false
        /// The user can stop it.
        var canStop = false
        /// Output (commands) or the changed lines (edits), capped.
        var detail = ""

        var running: Bool { finished == nil }
        var failed: Bool { !cancelled && ((status ?? 0) != 0 || timedOut) }
        var seconds: Double { (finished ?? Date()).timeIntervalSince(started) }
    }

    /// The terminal of the program that asked: a tab, called so then, or the panel's shell.
    struct Source { var tab: UUID?; var name: String }

    private(set) var entries: [Entry] = []
    private var stops: [UUID: () -> Void] = [:]
    private let limit = 200

    /// `stop`: what the list's stop button does; `finish` follows by itself.
    func begin(host: String, kind: Kind, text: String, cwd: String? = nil, by: Source? = nil, stop: (() -> Void)? = nil) -> UUID {
        var e = Entry(host: host, kind: kind, text: text, cwd: cwd)
        e.by = by
        e.canStop = stop != nil
        stops[e.id] = stop
        appLog.info("background \(kind.rawValue, privacy: .public) on \(host, privacy: .public): \(text, privacy: .public)")
        entries.append(e)
        // What still runs stays: it can take hours, and be stopped only from here.
        if entries.count > limit, let i = entries.firstIndex(where: { !$0.running }) { entries.remove(at: i) }
        notify()
        return e.id
    }

    func finish(_ id: UUID, status: Int32, timedOut: Bool = false, cancelled: Bool = false, detail: String) {
        stops[id] = nil
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].finished = Date()
        entries[i].status = status
        entries[i].timedOut = timedOut
        entries[i].cancelled = cancelled
        entries[i].detached = false
        entries[i].canStop = false
        entries[i].detail = String(detail.prefix(16_384))
        appLog.info("background done on \(self.entries[i].host, privacy: .public): status \(status)\(timedOut ? " (timed out)" : "")")
        notify()
        // Let the status line fall back to idle a little later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { self.notify() } }
    }

    func stop(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].canStop, let stop = stops[id] else { return }
        appLog.info("background stopped by the user on \(self.entries[i].host, privacy: .public)")
        entries[i].stopped = true
        entries[i].canStop = false
        stop()
        notify()
    }

    // MARK: What programs do, as the service says

    private var works = Set<UUID>()

    /// All that there is of it now.
    func take(_ all: [ProgramWork]) {
        let gone = works.subtracting(all.map(\.id))
        entries.removeAll { gone.contains($0.id) }
        works = Set(all.map(\.id))
        for w in all { put(w) }
        entries.sort { $0.started < $1.started }
        notify()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { self.notify() } }
    }
    /// What one of them has printed by now.
    func goesOn(_ w: ProgramWork) {
        guard works.contains(w.id) else { return }
        put(w)
        notify()
    }
    private func put(_ w: ProgramWork) {
        let i = entries.firstIndex { $0.id == w.id }, was = i.map { entries[$0] }
        var e = Entry(host: w.machine, kind: w.kind, text: w.what, cwd: w.cwd)
        (e.id, e.started, e.status, e.detail) = (w.id, w.began, w.status, w.output)
        let tab = (NSApp.delegate as? AppDelegate)?.everySession.first { $0.id == w.tab }
        e.by = .init(tab: w.tab.flatMap { tab != nil || was?.by?.tab != nil ? $0 : nil }, name: tab?.plainTitle ?? was?.by?.name ?? w.by)
        e.detached = w.left && w.ended == nil
        // Of one that is left: since when, as far as it is known here.
        e.finished = w.ended ?? (e.detached ? was?.finished ?? Date() : nil)
        e.stopped = w.stopped
        e.cancelled = w.stopped && w.ended != nil
        e.canStop = w.ended == nil && !w.stopped
        if e.canStop { stops[w.id] = { AgentService.shared.stopWork(w.id) } } else { stops[w.id] = nil }
        if w.kind != .command, w.status == 0, was?.status == nil { RemoteFileChange.post(host: w.machine, path: w.what) }
        if let i { entries[i] = e } else { entries.append(e) }
    }

    func isRunning(host: String) -> Bool { entries.contains { $0.host == host && $0.running } }

    /// What the status line shows for `host`: the running entry, or one that ended in the last
    /// few seconds.
    func current(host: String) -> Entry? {
        if let r = entries.last(where: { $0.host == host && $0.running }) { return r }
        guard let last = entries.last(where: { $0.host == host }), let f = last.finished,
              Date().timeIntervalSince(f) < (last.failed ? 8 : 4) else { return nil }
        return last
    }

    private func notify() { NotificationCenter.default.post(name: Self.didChange, object: nil) }

    static func duration(_ s: Double) -> String {
        s < 1 ? String(format: "%.0f ms", s * 1000) : s < 60 ? String(format: L("%.1f 秒"), s) : String(format: L("%d 分 %02d 秒"), Int(s) / 60, Int(s) % 60)
    }
}

/// The popover behind the status line's "后台" segment: recent background work, newest
/// first, with the selected entry's output below.
@MainActor
final class BackgroundCommandsPopover: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let detail = NSTextView()
    private var rows: [BackgroundCommands.Entry] = []
    private var observer: NSObjectProtocol?
    private var clock: Timer?

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 420))
        for (id, title, w) in [("time", L("时间"), 60.0), ("host", L("机器"), 96), ("by", L("来自"), 130), ("what", L("内容"), 250), ("result", L("结果"), 148)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = w
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let top = NSScrollView()
        top.documentView = table
        top.hasVerticalScroller = true
        detail.isEditable = false
        detail.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        detail.textContainerInset = NSSize(width: 6, height: 6)
        let bottom = NSScrollView()
        bottom.documentView = detail
        bottom.hasVerticalScroller = true
        detail.autoresizingMask = [.width]
        for s in [top, bottom] { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: v.topAnchor),
            top.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: 200),
            bottom.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 1),
            bottom.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        view = v
        observer = NotificationCenter.default.addObserver(forName: BackgroundCommands.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
        if !rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    /// How long those running have run goes on while the list is open.
    override func viewWillAppear() {
        super.viewWillAppear()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        clock?.invalidate()
        clock = nil
    }

    private func tick() {
        for (i, e) in rows.enumerated() where e.running {
            (table.view(atColumn: table.numberOfColumns - 1, row: i, makeIfNecessary: false) as? ResultCell)?.show(e)
        }
    }

    private func reload() {
        let sel = table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow].id : nil
        rows = BackgroundCommands.shared.entries.reversed()
        table.reloadData()
        if let sel, let i = rows.firstIndex(where: { $0.id == sel }) { table.selectRowIndexes([i], byExtendingSelection: false) }
        showDetail()
    }

    private func showDetail() {
        let r = table.selectedRow
        guard r >= 0, r < rows.count else { detail.string = rows.isEmpty ? L("还没有后台操作。") : ""; return }
        let e = rows[r]
        var head = ([e.kind.title, e.host] + [e.by.map { Self.source($0).name }].compactMap { $0 }).joined(separator: " · ")
        if let cwd = e.cwd { head += " · \(cwd)" }
        detail.string = head + "\n" + e.text + "\n\n" + (e.running ? L("（执行中…）") : e.detail)
    }

    #if DEBUG
    static func textForTests(_ v: NSView?) -> String { (v as? MiddleCell)?.textForTests ?? "?" }
    #endif

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { showDetail() }

    /// The tab's name now, or the last known once it is closed.
    private static func source(_ s: BackgroundCommands.Source) -> (name: String, tab: SessionViewController?) {
        let tab = s.tab.flatMap { id in (NSApp.delegate as? AppDelegate)?.everySession.first { $0.id == id } }
        return (tab?.plainTitle ?? s.name, tab)
    }

    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = rows[row]
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        f.cell?.usesSingleLineMode = true
        f.font = .systemFont(ofSize: 11)
        switch tableColumn?.identifier.rawValue {
        case "time": f.stringValue = Self.time.string(from: e.started); f.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        case "host": f.stringValue = e.host
        case "by":
            guard let by = e.by else { break }
            let (name, tab) = Self.source(by)
            guard let tab else {
                f.stringValue = name
                f.textColor = by.tab == nil ? .labelColor : .tertiaryLabelColor
                f.toolTip = by.tab == nil ? nil : L("这个标签页已经关闭")
                break
            }
            return MiddleCell(TabLink(name) { [weak self] in
                self?.view.window?.close()
                (NSApp.delegate as? AppDelegate)?.show(tab)
            })
        case "what":
            // One line per row; the whole command is in the detail below (§14.3).
            f.stringValue = "\(e.kind.title)  \(e.kind == .command ? DisplayText.command(e.text) : DisplayText.oneLine(e.text))"
            f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            f.toolTip = e.text
        default: return ResultCell(e)
        }
        return MiddleCell(f)
    }
}

/// A view in the middle of its row, as wide as the column.
@MainActor
private class MiddleCell: NSView {
    init(_ v: NSView, end: NSView? = nil) {
        super.init(frame: .zero)
        for s in [v, end].compactMap({ $0 }) { s.translatesAutoresizingMaskIntoConstraints = false; addSubview(s) }
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: leadingAnchor),
            v.trailingAnchor.constraint(lessThanOrEqualTo: end?.leadingAnchor ?? trailingAnchor).yielding(),
            v.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        if let end {
            NSLayoutConstraint.activate([end.trailingAnchor.constraint(equalTo: trailingAnchor).yielding(), end.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }
    #if DEBUG
    var textForTests: String { (subviews.first as? NSTextField)?.stringValue ?? (subviews.first as? NSButton)?.title ?? "?" }
    #endif
}

/// How it ended, or how long it has run and a button that stops it.
@MainActor
private final class ResultCell: MiddleCell {
    private let label = NSTextField(labelWithString: "")
    private let stop = PanelHeader.iconButton("stop.circle", L("停止这条命令"), target: nil, action: nil, size: NSSize(width: 20, height: 20))
    private var id: UUID?

    init(_ e: BackgroundCommands.Entry) {
        super.init(label, end: stop)
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        stop.target = self
        stop.action = #selector(press)
        show(e)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func show(_ e: BackgroundCommands.Entry) {
        id = e.id
        stop.isHidden = !e.canStop
        let took = BackgroundCommands.duration(e.seconds)
        let (text, color): (String, NSColor) = e.stopped && (e.running || e.detached) ? (L("正在停止…"), .labelColor)
            : e.running ? (L("执行中 · \(took)"), .labelColor) : e.detached ? (L("不再等待 · \(took)"), .secondaryLabelColor)
            : e.stopped ? (L("已停止 · \(took)"), .secondaryLabelColor) : e.cancelled ? (L("已取消 · \(took)"), .secondaryLabelColor)
            : e.timedOut ? (L("超时"), Palette.current.bad) : e.failed ? (L("退出 \(e.status ?? -1) · \(took)"), Palette.current.bad)
            : (L("完成 · \(took)"), .secondaryLabelColor)
        label.stringValue = text
        label.textColor = color
    }

    @objc private func press() { if let id { BackgroundCommands.shared.stop(id) } }
    #if DEBUG
    override var textForTests: String { label.stringValue + (stop.isHidden ? "" : " [■]") }
    #endif
}

/// A tab's name that goes there.
@MainActor
private final class TabLink: NSButton {
    private let go: () -> Void

    init(_ name: String, _ go: @escaping () -> Void) {
        self.go = go
        super.init(frame: .zero)
        isBordered = false
        alignment = .left
        cell?.lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.linkColor])
        toolTip = L("\(name)\n点一下跳到这个标签页")
        target = self
        action = #selector(press)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    @objc private func press() { go() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
