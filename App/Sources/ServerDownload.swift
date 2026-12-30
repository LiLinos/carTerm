import AppKit
import SessionCore

/// Getting the program for a server from GitHub while the user waits (technical-design.md
/// §23.7): how far it is, and when it does not come, another try or a file of their own.
@MainActor
final class ServerDownload: NSWindowController {
    private static var current: ServerDownload?
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("dev.carterm.CarTerm/servers", isDirectory: true)

    /// The file; nil: the user has given it up. Nothing is shown of a quick one.
    static func get(_ f: ServerFiles.File, for host: String, in w: NSWindow) async -> URL? {
        if let u = f.kept(in: folder) { return u }
        let s = ServerDownload(f, host)
        current = s
        defer { current = nil }
        s.start()
        try? await Task.sleep(for: .milliseconds(400))
        guard !s.isOver else { return s.file }
        await w.beginSheet(s.window!)
        return s.file
    }

    private let its: ServerFiles.File
    private var file: URL?, work: Task<Void, Never>?
    private var isOver = false { didSet { if isOver, let w = window, let p = w.sheetParent { p.endSheet(w) } } }
    private let bar = NSProgressIndicator(), said = NSTextField(wrappingLabelWithString: ""), links = NSStackView()
    private let cancel = NSButton(title: L("取消"), target: nil, action: nil), again = NSButton(title: L("再试一次"), target: nil, action: nil)
    private static let width: CGFloat = 360

    private init(_ f: ServerFiles.File, _ host: String) {
        its = f
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width + 40, height: 130), styleMask: [.titled], backing: .buffered, defer: false))
        let title = NSTextField(wrappingLabelWithString: L("从 GitHub 下载给 \(host) 用的程序"))
        title.font = .boldSystemFont(ofSize: 13)
        title.isSelectable = false
        bar.isIndeterminate = false
        bar.maxValue = Double(f.size)
        said.isSelectable = false
        for t in [title, said] { t.preferredMaxLayoutWidth = Self.width }
        let page = NSButton(title: L("用浏览器下载"), target: self, action: #selector(browse)), own = NSButton(title: L("选择下载好的文件…"), target: self, action: #selector(choose))
        for b in [page, own] { b.isBordered = false; b.contentTintColor = .linkColor }
        links.setViews([page, own], in: .leading)
        links.spacing = 14
        cancel.target = self; cancel.action = #selector(giveUp); cancel.keyEquivalent = "\u{1b}"
        again.target = self; again.action = #selector(retry); again.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.setViews([cancel, again], in: .trailing)
        let s = NSStackView(views: [title, bar, said, links, buttons])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 8
        s.setCustomSpacing(14, after: said)
        s.setCustomSpacing(14, after: links)
        s.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: v.topAnchor, constant: 18), s.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
            s.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20), s.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            s.widthAnchor.constraint(equalToConstant: Self.width), bar.widthAnchor.constraint(equalToConstant: Self.width), buttons.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        window?.contentView = v
        show(nil)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// `why`: it has stopped; nil: it goes on.
    private func show(_ why: String?) {
        bar.isHidden = why != nil
        links.isHidden = why == nil
        again.isHidden = why == nil
        said.stringValue = why ?? size(0)
        said.textColor = why == nil ? .secondaryLabelColor : .systemRed
        if let v = window?.contentView { v.layoutSubtreeIfNeeded(); window?.setContentSize(v.fittingSize) }
    }
    private func size(_ n: Int) -> String {
        func mb(_ n: Int) -> String { String(format: "%.1f", Double(n) / 1_000_000) }
        return L("\(mb(n)) / \(mb(its.size)) MB")
    }

    private func start() {
        show(nil)
        work = Task {
            do throws(ServerFiles.File.Trouble) {
                file = try await its.get(into: Self.folder) { n in
                    Task { @MainActor in
                        guard let s = Self.current, s.work != nil, !s.bar.isHidden else { return }
                        if let n { s.bar.doubleValue = Double(n) }
                        s.said.stringValue = n.map(s.size) ?? L("断了，正在重试…")
                    }
                }
                isOver = true
            } catch {
                guard error != .cancelled else { return }
                appLog.error("\(self.its.name, privacy: .public): \(error.text, privacy: .public)")
                show(error.text)
            }
        }
    }

    @objc private func giveUp() { work?.cancel(); isOver = true }
    @objc private func retry() { start() }
    @objc private func browse() { if let u = its.url { NSWorkspace.shared.open(u) } }
    @objc private func choose() {
        guard let w = window else { return }
        let p = NSOpenPanel()
        p.message = L("选择 \(its.name)")
        p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        p.beginSheetModal(for: w) { [self] in
            guard $0 == .OK, let u = p.url else { return }
            take(u)
        }
    }
    private func take(_ u: URL) {
        do { file = try its.take(u, into: Self.folder); isOver = true } catch { show(error.text) }
    }

    #if DEBUG
    static var currentForTests: ServerDownload? { current }
    var saidForTests: String { said.stringValue }
    var hasStoppedForTests: Bool { !again.isHidden }
    func pressForTests(_ what: String) { switch what { case "again": again.performClick(nil); case "cancel": cancel.performClick(nil); default: take(URL(fileURLWithPath: what)) } }
    #endif
}
