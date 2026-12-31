import AppKit
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine

/// ⌘-click on a link in a terminal (technical-design.md §13 终端里的链接). Any program, also one
/// on a server, can print a link that says one thing and leads to another, or one that has
/// another app do something: those are asked about first.
@MainActor
enum Links {
    /// `click`: the text it was on. `web`: opens a web page (a server's own address goes
    /// through a forward, §5.7).
    static func open(_ s: String, on click: CommandClick? = nil, in window: NSWindow?, web: @escaping (URL) -> Void) {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased() else { return }
        switch scheme {
        case "http", "https":
            guard let c = click, let shown = TerminalLink.disguise(of: s, on: c.rows, index: c.index, column: c.column, columns: c.columns) else { return web(u) }
            ask(L("这个链接和显示的地址不是同一个网站"), L("显示的是：\(shorten(shown))\n实际打开：\(shorten(s))"), L("仍然打开"), in: window) { web(u) }
        case "mailto":
            hand(over: u)
        case "ssh":
            connect(s, in: window)
        default:
            guard let app = NSWorkspace.shared.urlForApplication(toOpen: u) else {
                return tell(L("没有应用能打开这个链接"), shorten(s), in: window)
            }
            if AppContext.shared.settings.preferences.openedSchemes.contains(scheme) { return hand(over: u) }
            let name = app.deletingPathExtension().lastPathComponent
            ask(L("用“\(name)”打开这个链接？"), shorten(s), L("打开"), always: L("以后直接打开 \(scheme): 链接"), in: window) { always in
                if always {
                    var p = AppContext.shared.settings.preferences
                    p.openedSchemes.append(scheme)
                    AppContext.shared.updatePreferences(p)
                }
                hand(over: u)
            }
        }
    }

    /// An `ssh://` link, from a terminal or another app (§13 与系统配合): a tab on that host,
    /// never without asking.
    static func connect(_ s: String, in window: NSWindow?) {
        let ctx = AppContext.shared
        guard let h = SSHLink.parse(s) else { return tell(L("无法识别这个 ssh:// 链接"), shorten(s), in: window) }
        // One of the user's own, if it is: with its settings and its key.
        let name = SSHLink.known(h, saved: ctx.settings.savedHosts, aliases: ctx.configAliases()) ?? h.name
        ask(L("连接到 \(name)？"), L("这个地址来自一个链接，确认是你要连的服务器再继续。"), L("连接"), in: window) {
            if name == h.name, ctx.savedHost(named: name) == nil, !ctx.configAliases().contains(name) { ctx.rememberTransient(h) }
            guard let t = ctx.target(for: name) else { return }
            (NSApp.delegate as? AppDelegate)?.windowInFront { $0.connect(to: t) }
        }
    }

    // MARK: Asking

    #if DEBUG
    /// What was asked, and the answers a self-test gives (true: go ahead).
    static var askedForTests: [String] = []
    static var answerForTests: Bool?
    static var openedForTests: [URL] = []
    #endif

    private static func ask(_ title: String, _ detail: String, _ go: String, in window: NSWindow?, _ then: @escaping () -> Void) {
        ask(title, detail, go, always: nil, in: window) { _ in then() }
    }

    private static func ask(_ title: String, _ detail: String, _ go: String, always: String?, in window: NSWindow?, _ then: @escaping (Bool) -> Void) {
        #if DEBUG
        if let answerForTests {
            askedForTests.append(title + " | " + detail)
            if answerForTests { then(false) }
            return
        }
        #endif
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.addButton(withTitle: go)
        a.addButton(withTitle: L("取消"))
        if let always {
            a.showsSuppressionButton = true
            a.suppressionButton?.title = always
        }
        show(a, in: window) { if $0 == .alertFirstButtonReturn { then(a.suppressionButton?.state == .on) } }
    }

    private static func tell(_ title: String, _ detail: String, in window: NSWindow?) {
        #if DEBUG
        if answerForTests != nil { askedForTests.append(title + " | " + detail); return }
        #endif
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        show(a, in: window) { _ in }
    }

    private static func show(_ a: NSAlert, in window: NSWindow?, _ then: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window { a.beginSheetModal(for: window, completionHandler: then) } else { then(a.runModal()) }
    }

    /// A link has no say in how much of the screen it takes.
    private static func shorten(_ s: String) -> String {
        let s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        return s.count > 300 ? s.prefix(200) + " … " + s.suffix(80) : s
    }

    static func hand(over u: URL) {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTest") != nil {
            openedForTests.append(u)
            appLog.info("SELFTEST open url (not opened): \(u.absoluteString, privacy: .public)")
            return
        }
        #endif
        NSWorkspace.shared.open(u)
    }
}

/// Where a link leads that does not say so itself, at the foot of the terminal while ⌘ is
/// held over it, as browsers show it.
final class LinkHint: SolidView {
    private let label = NSTextField(labelWithString: "")

    /// nil: the mouse has left the link.
    static func show(_ link: String?, over view: NSView) {
        let old = view.subviews.compactMap { $0 as? LinkHint }.first
        guard let link else { old?.removeFromSuperview(); return }
        let h = old ?? LinkHint(frame: .zero)
        h.label.stringValue = String(String.UnicodeScalarView(link.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        view.addSubview(h, positioned: .above, relativeTo: nil)
        let size = h.label.intrinsicContentSize, w = min(view.bounds.width * 0.7, size.width.rounded(.up) + 20)
        h.frame = NSRect(x: 0, y: 0, width: w, height: size.height.rounded(.up) + 6)
        h.autoresizingMask = [.maxXMargin, .maxYMargin]
        // Not under the pointer.
        if let p = view.window.map({ view.convert($0.mouseLocationOutsideOfEventStream, from: nil) }), h.frame.insetBy(dx: -30, dy: -20).contains(p) {
            h.frame.origin.x = view.bounds.width - w
            h.autoresizingMask = [.minXMargin, .maxYMargin]
        }
        if view.isFlipped { h.frame.origin.y = view.bounds.height - h.frame.height }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.chrome }
        label.font = Fonts.uiSmall
        label.lineBreakMode = .byTruncatingMiddle
        label.autoresizingMask = [.width]
        addSubview(label)
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func layout() {
        super.layout()
        label.frame = bounds.insetBy(dx: 8, dy: 3)
    }

    override func paletteChanged() {
        super.paletteChanged()
        label.textColor = Palette.current.text
    }

    /// Clicks go to the terminal.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var textForTests: String { label.stringValue }
}

/// A path clicked in a terminal: which of its readings is a file (technical-design.md §13 ⌘
/// 点击路径).
@MainActor
struct ClickedPath {
    var path: String
    var isDirectory: Bool
    var isBinary: Bool
    var size: UInt64?
    var line: Int?

    var opens: ClickOpens {
        .of((path as NSString).lastPathComponent, isDirectory: isDirectory, isBinary: isBinary, rules: AppContext.shared.settings.preferences.openRules)
    }

    /// The first that exists; relative ones from each of `bases`.
    static func find(_ links: [TerminalLink], in backend: FileBackend, from bases: [String?]) async -> ClickedPath? {
        guard let (p, a, line) = await find(links, home: backend.home, from: bases, { try await backend.stat($0) }) else { return nil }
        var binary = false
        if !a.isDirectory, line == nil, let head = try? await backend.readPrefix(p, length: FileSniff.prefixLength) { binary = FileSniff.isBinary(head) }
        return ClickedPath(path: p, isDirectory: a.isDirectory, isBinary: binary, size: a.size, line: line)
    }

    /// The same, wherever they are.
    static func find(_ links: [TerminalLink], home: String?, from bases: [String?], _ stat: (String) async throws -> SFTPAttributes) async -> (path: String, attributes: SFTPAttributes, line: Int?)? {
        var tried: Set<String> = []
        for (c, line) in candidates(links) {
            for base in bases {
                if let p = TerminalLink.resolve(c, base: base, home: home), tried.insert(p).inserted, let a = try? await stat(p) { return (p, a, line) }
            }
        }
        return nil
    }

    static func candidates(_ links: [TerminalLink]) -> [(path: String, line: Int?)] {
        links.flatMap { l -> [(path: String, line: Int?)] in
            guard case .path(let candidates, let line, _) = l else { return [] }
            return candidates.map { ($0, line) }
        }
    }

    static func isRelative(_ links: [TerminalLink]) -> Bool {
        candidates(links).contains { !$0.path.hasPrefix("/") && !$0.path.hasPrefix("~") }
    }

    /// What to say is not there: a word like any other was not meant as a path.
    static func missing(_ links: [TerminalLink]) -> String? {
        candidates(links).first { $0.path.contains("/") || $0.path.contains("\\") || $0.line != nil || $0.path.range(of: #"\w\.[A-Za-z]\w{0,7}$"#, options: .regularExpression) != nil }?.path
    }

    /// Where relative paths in a terminal of this Mac start: in tmux, at the pane clicked.
    static func localBases(_ client: @autoclosure () -> TerminalSurface.TmuxClient?, _ directory: String?, _ links: [TerminalLink], at cell: (row: Int, column: Int)?) async -> [String?] {
        guard isRelative(links), let cell, let client = client() else { return [directory] }
        let r = await TimedProcess.run(client.executable, TmuxClientPanes.arguments(client: client.args), timeout: 2)
        guard let d = TmuxClientPanes.directory(in: r.stdout, client: client.pid, row: cell.row, column: cell.column) else { return [directory] }
        return [d, directory]
    }
}

/// The bell.
@MainActor
enum Bell {
    static func ring() {
        if AppContext.shared.settings.preferences.bellSound { NSSound.beep() }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }
}
