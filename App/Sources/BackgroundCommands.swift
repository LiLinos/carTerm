import AppKit
import SessionCore
import SSHControl

/// Commands and file changes made through carTerm by programs in its local terminals
/// (technical-design.md §14.3). Shown as the host's "后台" work: no separate page, no label
/// naming who did it. Kept in memory only.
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
        let id = UUID()
        let host: String
        let kind: Kind
        /// The command line, or the file path.
        let text: String
        let cwd: String?
        let started = Date()
        var finished: Date?
        /// nil while running; 0 = success.
        var status: Int32?
        var timedOut = false
        /// Called off by the program that asked for it (§14.5a).
        var cancelled = false
        /// Output (commands) or the changed lines (edits), capped.
        var detail = ""

        var running: Bool { finished == nil }
        var failed: Bool { !cancelled && ((status ?? 0) != 0 || timedOut) }
        var seconds: Double { (finished ?? Date()).timeIntervalSince(started) }
    }

    private(set) var entries: [Entry] = []
    private let limit = 200

    func begin(host: String, kind: Kind, text: String, cwd: String? = nil) -> UUID {
        let e = Entry(host: host, kind: kind, text: text, cwd: cwd)
        appLog.info("background \(kind.rawValue, privacy: .public) on \(host, privacy: .public): \(text, privacy: .public)")
        entries.append(e)
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        notify()
        return e.id
    }

    func finish(_ id: UUID, status: Int32, timedOut: Bool = false, cancelled: Bool = false, detail: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].finished = Date()
        entries[i].status = status
        entries[i].timedOut = timedOut
        entries[i].cancelled = cancelled
        entries[i].detail = String(detail.prefix(16_384))
        appLog.info("background done on \(self.entries[i].host, privacy: .public): status \(status)\(timedOut ? " (timed out)" : "")")
        notify()
        // Let the status line fall back to idle a little later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { self.notify() } }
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

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 420))
        for (id, title, w) in [("time", L("时间"), 64.0), ("host", L("主机"), 110), ("what", L("内容"), 300), ("result", L("结果"), 120)] {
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
        var head = "\(e.kind.title) · \(e.host)"
        if let cwd = e.cwd { head += " · \(cwd)" }
        detail.string = head + "\n" + e.text + "\n\n" + (e.running ? L("（执行中…）") : e.detail)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { showDetail() }

    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = rows[row]
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        f.cell?.usesSingleLineMode = true
        f.font = .systemFont(ofSize: 11)
        switch tableColumn?.identifier.rawValue {
        case "time": f.stringValue = Self.clock.string(from: e.started); f.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        case "host": f.stringValue = e.host
        case "what":
            // One line per row; the whole command is in the detail below (§14.3).
            f.stringValue = "\(e.kind.title)  \(e.kind == .command ? DisplayText.command(e.text) : DisplayText.oneLine(e.text))"
            f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            f.toolTip = e.text
        default:
            if e.running { f.stringValue = L("执行中 · \(BackgroundCommands.duration(e.seconds))") }
            else if e.cancelled { f.stringValue = L("已取消 · \(BackgroundCommands.duration(e.seconds))"); f.textColor = .secondaryLabelColor }
            else if e.timedOut { f.stringValue = L("超时"); f.textColor = Palette.current.bad }
            else if e.failed { f.stringValue = L("退出 \(e.status ?? -1) · \(BackgroundCommands.duration(e.seconds))"); f.textColor = Palette.current.bad }
            else { f.stringValue = L("完成 · \(BackgroundCommands.duration(e.seconds))"); f.textColor = .secondaryLabelColor }
        }
        return f
    }
}
