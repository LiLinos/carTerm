import AppKit
import SessionCore

/// One of a window's arrangements of split regions and tabs, shown one at a time
/// (technical-design.md §13 工作区).
@MainActor
final class Workspace {
    /// What the user called it; without a name it goes by its number.
    var name: String?
    var number: Int
    let tree: GroupTree
    var focusedGroupID: UUID
    /// Gateway tabs of tmux sessions (§15): alive, off the tab strip while the session's
    /// windows take their place.
    var buried: [SessionViewController] = []

    init(_ first: TabGroup, name: String? = nil, number: Int) {
        tree = GroupTree(first)
        focusedGroupID = first.id
        self.name = name
        self.number = number
    }

    var title: String { name ?? Self.defaultName(number) }
    static func defaultName(_ n: Int) -> String { n == 1 ? standardName : L("工作区 \(n)") }
    static let standardName = "default"
    /// The one every window starts with, where programs open their tabs (§14).
    var isStandard: Bool { name == nil && number == 1 }

    var groups: [TabGroup] { tree.ordered }
    var focusedGroup: TabGroup? { groups.first { $0.id == focusedGroupID } ?? groups.first }
    var sessions: [SessionViewController] { groups.flatMap(\.sessions) }

    /// The tab that most needs the user, if any (§13 跳到在等你的标签).
    var waiting: SessionViewController? {
        sessions.filter { $0.waiting != nil }.min { ($0.waiting!.rank, $0.waiting!.since) < ($1.waiting!.rank, $1.waiting!.since) }
    }
}

extension SessionViewController {
    /// The dot of a tab that waits for the user, and why it does.
    var waitingColor: NSColor? { waiting == nil ? nil : programStatus?.color ?? Palette.current.accent2 }
    var waitingWords: String? { waiting == nil ? nil : programStatus?.words ?? L("有铃声或通知") }
}

/// The name of the workspace in front, at the left end of the tab strip in the window's upper
/// left corner while there are several; a click lists them.
@MainActor
final class WorkspaceButton: NSControl {
    var menuToShow: (() -> NSMenu)?
    /// Its width changed: the strip lays itself out again.
    var onWidthChange: (() -> Void)?
    private var title = ""
    private var dot: NSColor?
    private var hovered = false, open = false
    private var tracking: NSTrackingArea?
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let longest: CGFloat = 140, pad: CGFloat = 7, chevron: CGFloat = 17, dotRoom: CGFloat = 14
    static let height: CGFloat = 21

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var textWidth: CGFloat { min(Self.longest, ceil((title as NSString).size(withAttributes: [.font: Self.font]).width)) }
    var wantedWidth: CGFloat { Self.pad + textWidth + Self.chevron + (dot == nil ? 0 : Self.dotRoom) + 2 }

    func set(title t: String, dot d: NSColor?, tip: String) {
        toolTip = tip
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(L("工作区：\(t)"))
        guard t != title || d != dot else { return }
        let before = wantedWidth
        title = t
        dot = d
        needsDisplay = true
        if wantedWidth != before { onWidthChange?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = Palette.current
        if hovered || open {
            p.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        // In a narrow strip the name gives way, not the arrow.
        let w = max(0, bounds.width - (wantedWidth - textWidth)), h = ceil(Self.font.ascender - Self.font.descender + Self.font.leading)
        (title as NSString).draw(with: NSRect(x: Self.pad, y: (bounds.height - h) / 2, width: w, height: h),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: [.font: Self.font, .foregroundColor: p.text, .paragraphStyle: para])
        var x = Self.pad + w
        let shape = NSBezierPath()
        shape.move(to: NSPoint(x: x + 5, y: bounds.midY + 1.5))
        shape.line(to: NSPoint(x: x + 8.5, y: bounds.midY - 2))
        shape.line(to: NSPoint(x: x + 12, y: bounds.midY + 1.5))
        shape.lineWidth = 1.2
        shape.lineCapStyle = .round
        shape.lineJoinStyle = .round
        p.secondaryText.setStroke()
        shape.stroke()
        x += Self.chevron
        guard let dot else { return }
        dot.setFill()
        NSBezierPath(ovalIn: NSRect(x: x + 2, y: bounds.midY - 4, width: 8, height: 8)).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let menu = menuToShow?() else { return }
        open = true
        needsDisplay = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
        open = false
        needsDisplay = true
    }

    override func accessibilityPerformPress() -> Bool {
        guard let menu = menuToShow?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
        return true
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    #if DEBUG
    var shownForTests: String { title + (dot == nil ? "" : " ●") }
    #endif
}

extension CenterViewController {
    /// What a click on the name lists: the workspaces, then what can be done with them.
    func workspaceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let font = NSFont.menuFont(ofSize: 0), small = NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)
        let rows = workspaces.map { w -> (Workspace, NSAttributedString, NSAttributedString) in
            let t = w.waiting, n = w.sessions.count
            // A menu does not shorten a line, and a name past its column would push the other one away.
            var title = w.title
            func fits(_ s: String) -> Bool { (s as NSString).size(withAttributes: [.font: font]).width <= 220 }
            if !fits(title) { while !title.isEmpty, !fits(title + "…") { title.removeLast() }; title += "…" }
            let name = NSAttributedString(string: title, attributes: [.font: font])
            return (w, name, NSAttributedString(string: t?.waitingWords ?? (n == 1 ? L("1 个标签页") : L("\(n) 个标签页")),
                                                attributes: [.font: small, .foregroundColor: t?.waitingColor ?? .secondaryLabelColor]))
        }
        // The second column ends at the same place in every line.
        let column = (rows.map { ceil($0.1.size().width) }.max() ?? 0) + 36 + (rows.map { ceil($0.2.size().width) }.max() ?? 0)
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: column)]
        for (w, name, detail) in rows {
            let i = BlockMenuItem(title: w.title) { [weak self, weak w] in if let w { self?.go(to: w) } }
            let line = NSMutableAttributedString(attributedString: name)
            line.append(NSAttributedString(string: "\t", attributes: [.font: font]))
            line.append(detail)
            line.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: line.length))
            i.attributedTitle = line
            i.state = w === workspace ? .on : .off
            menu.addItem(i)
        }
        // As in the menu 窗口, with its shortcuts.
        func command(_ title: String, _ action: Selector) {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            i.target = view.window?.windowController
            if let e = ShortcutCenter.shared.entries.first(where: { $0.item?.action == action })?.item {
                i.keyEquivalent = e.keyEquivalent
                i.keyEquivalentModifierMask = e.keyEquivalentModifierMask
            }
        }
        menu.addItem(.separator())
        command(L("新建工作区…"), #selector(MainWindowController.newWorkspace(_:)))
        command(L("重命名…"), #selector(MainWindowController.renameWorkspace(_:)))
        command(L("关闭工作区"), #selector(MainWindowController.closeWorkspace(_:)))
        menu.addItem(.separator())
        command(L("上一个工作区"), #selector(MainWindowController.previousWorkspace(_:)))
        command(L("下一个工作区"), #selector(MainWindowController.nextWorkspace(_:)))
        return menu
    }

    /// Asks for a workspace's name; empty is the default one (nil).
    func askWorkspaceName(_ title: String, detail: String, name: String?, standard: String, ok: String, then: @escaping (String?) -> Void) {
        guard let window = view.window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        field.stringValue = name ?? ""
        field.placeholderString = standard
        a.accessoryView = field
        a.addButton(withTitle: ok)
        a.addButton(withTitle: L("取消"))
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            let n = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            then(n.isEmpty ? nil : n)
        }
    }
}
