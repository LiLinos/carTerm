import AppKit
import SessionCore

/// Transfer list (technical-design.md §6.3 队列 UI): one row per job with progress, speed,
/// cancel and reveal. Lives in the bottom dock's "传输" tab and fills it.
@MainActor
final class TransferPanelView: SolidView {
    var onCancel: ((TransferJob) -> Void)?
    /// A failed job, to queue again where it stopped (§6.3 断点续传).
    var onRetry: ((TransferJob) -> Void)?
    var onClear: (() -> Void)?
    var onReveal: ((URL) -> Void)?

    private let header = NSTextField(labelWithString: L("传输"))
    private let clearButton = NSButton(title: L("清除已完成"), target: nil, action: nil)
    private let rowsStack = NSStackView()
    private var rows: [UUID: TransferRowView] = [:]
    /// Host shown in front of each row title.
    var hostLabel: ((TransferJob) -> String?)?

    /// Nothing in it takes keys; it can hold the keyboard for Esc.
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.panel }

        header.font = Fonts.header
        clearButton.controlSize = .small
        clearButton.bezelStyle = .inline
        clearButton.target = self
        clearButton.action = #selector(clear)
        let top = NSStackView(views: [header, NSView(), clearButton])
        top.views[1].setContentHuggingPriority(.defaultLow, for: .horizontal)

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 6
        let scroll = NSScrollView()
        let doc = FlippedView()
        doc.addSubview(rowsStack)
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        for v in [top, scroll, rowsStack, doc] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(top); addSubview(scroll)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            rowsStack.topAnchor.constraint(equalTo: doc.topAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 10),
            rowsStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -10),
            rowsStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -6),
        ])
        update(jobs: [])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        header.textColor = Palette.current.secondaryText
        rows.values.forEach { $0.refresh() }
    }

    func update(jobs: [TransferJob]) {
        let ids = Set(jobs.map(\.id))
        for (id, row) in rows where !ids.contains(id) {
            row.removeFromSuperview()
            rows[id] = nil
        }
        for job in jobs {
            let row = rows[job.id] ?? {
                let r = TransferRowView(job: job)
                r.onCancel = { [weak self] in self?.onCancel?(job) }
                r.onRetry = { [weak self] in self?.onRetry?(job) }
                r.onReveal = { [weak self] u in self?.onReveal?(u) }
                rowsStack.addArrangedSubview(r)
                r.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
                rows[job.id] = r
                return r
            }()
            row.host = hostLabel?(job)
            row.refresh()
        }
        let active = jobs.filter { !$0.state.isFinished }.count
        header.stringValue = jobs.isEmpty ? L("没有传输任务。在左侧文件面板上传、下载，或与访达互相拖拽。")
            : active > 0 ? L("\(active) 个进行中，共 \(jobs.count) 个") : L("全部完成，共 \(jobs.count) 个")
        clearButton.isHidden = jobs.allSatisfy { !$0.state.isFinished }
    }

    @objc private func clear() { onClear?() }
}

/// One transfer: name, bar, "12 MB / 100 MB · 35 MB/s · 3/40 个文件", cancel/reveal.
@MainActor
final class TransferRowView: NSView {
    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?
    var onReveal: ((URL) -> Void)?
    var host: String?
    private let job: TransferJob
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let action = NSButton()

    private static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter(); f.countStyle = .file; return f
    }()

    init(job: TransferJob) {
        self.job = job
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingMiddle
        title.font = Fonts.uiSmall
        detail.font = Fonts.monoDigits
        detail.lineBreakMode = .byTruncatingTail
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0; bar.maxValue = 1
        action.bezelStyle = .inline
        action.isBordered = false
        action.target = self
        action.action = #selector(tapped)
        for v in [title, detail, bar, action] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            title.topAnchor.constraint(equalTo: topAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -6),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -6),
            detail.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 1),
            detail.leadingAnchor.constraint(equalTo: leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -6),
            action.trailingAnchor.constraint(equalTo: trailingAnchor),
            action.centerYAnchor.constraint(equalTo: centerYAnchor),
            action.widthAnchor.constraint(equalToConstant: 18),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func refresh() {
        let arrow = job.direction == .upload ? "↑" : "↓"
        title.stringValue = "\(arrow) \(job.title)" + (host.map { "  ·  \($0)" } ?? "")
        bar.doubleValue = job.fractionDone
        bar.isIndeterminate = job.state == .planning || job.state == .queued
        if bar.isIndeterminate { bar.startAnimation(nil) } else { bar.stopAnimation(nil) }

        let done = Self.bytes.string(fromByteCount: Int64(job.bytesDone))
        let total = Self.bytes.string(fromByteCount: Int64(job.totalBytes))
        let files = job.totalFiles > 1 ? L(" · \(job.filesDone)/\(job.totalFiles) 个文件") : ""
        switch job.state {
        case .queued: detail.stringValue = L("等待中")
        case .planning: detail.stringValue = L("正在统计…")
        case .running:
            let speed = Self.bytes.string(fromByteCount: Int64(job.bytesPerSecond)) + "/s"
            detail.stringValue = "\(done) / \(total) · \(speed)\(files)"
        case .done:
            let speed = Self.bytes.string(fromByteCount: Int64(job.bytesPerSecond)) + "/s"
            let skipped = job.skipped.isEmpty ? "" : L(" · 跳过 \(job.skipped.count) 项")
            detail.stringValue = L("完成 · \(total) · 平均 \(speed)\(files)\(skipped)")
        case .failed(let why): detail.stringValue = L("失败：\(why)")
        case .cancelled: detail.stringValue = L("已取消")
        }
        title.textColor = Palette.current.text
        detail.textColor = if case .failed = job.state { Palette.current.bad } else { Palette.current.secondaryText }
        action.contentTintColor = Palette.current.secondaryText
        detail.toolTip = detail.stringValue

        let finished = job.state.isFinished
        let canReveal = job.state == .done && job.direction == .download && job.resultURL != nil
        let canRetry: Bool = if case .failed = job.state { true } else { false }
        action.image = NSImage(systemSymbolName: canRetry ? "arrow.clockwise.circle"
                               : finished ? (canReveal ? "magnifyingglass.circle" : "checkmark.circle") : "xmark.circle.fill",
                               accessibilityDescription: nil)
        action.toolTip = canRetry ? L("重试（从中断处接着传）") : finished ? (canReveal ? L("在访达中显示") : nil) : L("取消")
        action.isEnabled = !finished || canReveal || canRetry
    }

    @objc private func tapped() {
        if case .failed = job.state {
            onRetry?()
        } else if job.state.isFinished {
            if let u = job.resultURL { onReveal?(u) }
        } else {
            onCancel?()
        }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
