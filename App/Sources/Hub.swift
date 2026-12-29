import AppKit
import SessionCore
import SSHControl

/// The one machine that has the service and with it the sessions (technical-design.md §23.11):
/// this Mac, or a server that the user chose.
@MainActor
final class Hub {
    static let shared = Hub()
    static let didChange = Notification.Name("CarTermHubDidChange")
    private static let defaults: UserDefaults = {
        #if DEBUG
        // Not the author's own.
        if DemoMode.defaults == nil, UserDefaults.standard.string(forKey: "selfTest") != nil { return UserDefaults(suiteName: "dev.carterm.CarTerm.webtest") ?? .standard }
        #endif
        return DemoMode.defaults ?? .standard
    }()

    /// Its name in the list; nil: this Mac. Of this Mac and in no settings file: a file could
    /// otherwise put a program on a server.
    private(set) var host: String? = defaults.string(forKey: "serviceOn") {
        didSet {
            Self.defaults.set(host, forKey: "serviceOn")
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }
    func set(_ name: String?) { if host != name { host = name } }

    /// In the list: this Mac has one only if this carTerm was built with it.
    var key: String? { host ?? (KeptPrograms.shared.canStay ? Machines.mac : nil) }
    var target: SSHTarget? { host.flatMap { AppContext.shared.target(for: $0) } }
    func isOn(_ t: SSHTarget?) -> Bool { host != nil && t?.value == host }

    /// Since when it runs; nil: it does not, or nobody knows.
    var since: Date? {
        guard let host else {
            return (try? FileManager.default.attributesOfItem(atPath: KeptPrograms.servicePath))?[.creationDate] as? Date
        }
        return AppContext.shared.target(for: host).flatMap { ServerPrograms.shared.found[$0]?.since }
    }
}

/// "后台", on the machine that has it. `onClick` nil: only to be read.
@MainActor
final class HubChip: NSControl {
    var onClick: (() -> Void)? { didSet { toolTip = onClick == nil ? nil : L("看它保管着什么，换到别的机器") } }
    private let text: String
    private var isHovered = false { didSet { needsDisplay = true } }

    init(_ text: String = L("后台")) {
        self.text = text
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private var string: NSAttributedString { .init(string: text, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: Palette.current.accent]) }
    override var intrinsicContentSize: NSSize { let s = string.size(); return NSSize(width: ceil(s.width) + 10, height: 15) }

    override func draw(_ dirtyRect: NSRect) {
        let c = Palette.current.accent, r = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        c.withAlphaComponent(isHovered ? 0.3 : 0.14).setFill()
        r.fill()
        if onClick != nil { c.withAlphaComponent(0.7).setStroke(); r.stroke() }
        let s = string.size()
        string.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2))
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        if onClick != nil { addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)) }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { if let onClick { onClick() } else { super.mouseDown(with: event) } }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
}

/// What a click on the chip shows: what it has, and how to have it elsewhere.
@MainActor
final class HubPopover: NSViewController {
    private static var shown: NSPopover?

    static func show(from v: NSView) {
        shown?.close()
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = HubPopover()
        shown = p
        p.show(relativeTo: v.bounds, of: v, preferredEdge: .minX)
        if let t = Hub.shared.target { Task { await ServerPrograms.shared.refresh(t) } }
    }

    private let status = NSTextField(labelWithString: "")
    private var observer: NSObjectProtocol?

    override func loadView() {
        let hub = Hub.shared
        let title = NSTextField(labelWithString: hub.host.map { L("后台在 \($0)") } ?? L("后台在这台 Mac"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let what = NSTextField(labelWithString: L("会话都由它保管，它关机就全部断开。"))
        what.font = Fonts.ui
        status.font = Fonts.ui
        let move = NSButton(title: L("换到别的机器…"), target: self, action: #selector(choose(_:)))
        let stop = NSButton(title: L("停止…"), target: self, action: #selector(stop(_:)))
        // This Mac's ends with carTerm: ⌘Q asks.
        stop.isHidden = hub.host == nil
        let s = NSStackView(views: [title, what, status, NSStackView(views: [move, stop])])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 7
        s.setCustomSpacing(12, after: status)
        s.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        view = s
        update()
        observer = NotificationCenter.default.addObserver(forName: ServerPrograms.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }

    private func update() {
        let hub = Hub.shared, p = Palette.current
        let there = hub.target.map { AppContext.shared.registry.connection(for: $0).state == .ready } ?? true
        let n = Machines.keys.reduce(0) { $0 + Machines.kept($1) }
        let said = [there ? L("运行中") : L("现在没有连着它"), L("\(n) 个会话"), hub.since.map { L("开了 \(Machines.age($0))") }].compactMap(\.self).joined(separator: " · ")
        let t = NSMutableAttributedString(string: "●  ", attributes: [.foregroundColor: there ? p.good : p.warn, .font: NSFont.systemFont(ofSize: 9), .baselineOffset: 1])
        t.append(.init(string: said, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: Fonts.ui]))
        status.attributedStringValue = t
    }

    @objc private func choose(_ b: NSButton) {}
    @objc private func stop(_ b: NSButton) {}
}
