import AppKit
import SessionCore

/// Bottom of the file sidebar: one row per transfer with progress, speed and cancel
/// (technical-design.md §6.3 队列 UI). Collapses to a header line when idle.
@MainActor
final class TransferPanelView: SolidView {
    var onCancel: ((TransferJob) -> Void)?
    var onClear: (() -> Void)?
    var onReveal: ((URL) -> Void)?

    private let header = NSTextField(labelWithString: "传输")
    private let clearButton = NSButton(title: "清除已完成", target: nil, action: nil)
    private let rowsStack = NSStackView()
    private var rows: [UUID: TransferRowView] = [:]
    private var heightConstraint: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.chrome }

        let separator = SeparatorLine(vertical: false)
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

        for v in [separator, top, scroll, rowsStack, doc] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(separator); addSubview(top); addSubview(scroll)
        heightConstraint = heightAnchor.constraint(equalToConstant: 26)
        NSLayoutConstraint.activate([
            heightConstraint,
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            top.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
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
                r.onReveal = { [weak self] u in self?.onReveal?(u) }
                rowsStack.addArrangedSubview(r)
                r.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
                rows[job.id] = r
                return r
            }()
            row.refresh()
        }
        let active = jobs.filter { !$0.state.isFinished }.count
        header.stringValue = jobs.isEmpty ? "传输：无" : active > 0 ? "传输：\(active) 个进行中" : "传输：已全部完成"
        clearButton.isHidden = jobs.allSatisfy { !$0.state.isFinished }
        let visibleRows = min(jobs.count, 4)
        heightConstraint.constant = jobs.isEmpty ? 26 : CGFloat(32 + visibleRows * 44)
    }

    @objc private func clear() { onClear?() }
}

/// One transfer: name, bar, "12 MB / 100 MB · 35 MB/s · 3/40 个文件", cancel/reveal.
@MainActor
final class TransferRowView: NSView {
    var onCancel: (() -> Void)?
    var onReveal: ((URL) -> Void)?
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
        title.stringValue = "\(arrow) \(job.title)"
        bar.doubleValue = job.fractionDone
        bar.isIndeterminate = job.state == .planning || job.state == .queued
        if bar.isIndeterminate { bar.startAnimation(nil) } else { bar.stopAnimation(nil) }

        let done = Self.bytes.string(fromByteCount: Int64(job.bytesDone))
        let total = Self.bytes.string(fromByteCount: Int64(job.totalBytes))
        let files = job.totalFiles > 1 ? " · \(job.filesDone)/\(job.totalFiles) 个文件" : ""
        switch job.state {
        case .queued: detail.stringValue = "等待中"
        case .planning: detail.stringValue = "正在统计…"
        case .running:
            let speed = Self.bytes.string(fromByteCount: Int64(job.bytesPerSecond)) + "/s"
            detail.stringValue = "\(done) / \(total) · \(speed)\(files)"
        case .done:
            let speed = Self.bytes.string(fromByteCount: Int64(job.bytesPerSecond)) + "/s"
            let skipped = job.skipped.isEmpty ? "" : " · 跳过 \(job.skipped.count) 项"
            detail.stringValue = "完成 · \(total) · 平均 \(speed)\(files)\(skipped)"
        case .failed(let why): detail.stringValue = "失败：\(why)"
        case .cancelled: detail.stringValue = "已取消"
        }
        title.textColor = Palette.current.text
        detail.textColor = if case .failed = job.state { .systemRed } else { Palette.current.secondaryText }
        action.contentTintColor = Palette.current.secondaryText
        detail.toolTip = detail.stringValue

        let finished = job.state.isFinished
        let canReveal = job.state == .done && job.direction == .download && job.resultURL != nil
        action.image = NSImage(systemSymbolName: finished ? (canReveal ? "magnifyingglass.circle" : "checkmark.circle") : "xmark.circle.fill",
                               accessibilityDescription: nil)
        action.toolTip = finished ? (canReveal ? "在访达中显示" : nil) : "取消"
        action.isEnabled = !finished || canReveal
    }

    @objc private func tapped() {
        if job.state.isFinished {
            if let u = job.resultURL { onReveal?(u) }
        } else {
            onCancel?()
        }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
