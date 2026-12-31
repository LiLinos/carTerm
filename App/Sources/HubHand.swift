import AppKit
import SessionCore
import SSHControl

/// Where the tabs of one service go when it is taken out of the network, or before its machine
/// is shut down (technical-design.md §23.14 图 3): its own terminals stay with it; those on
/// other machines go to another service, or to this Mac.
@MainActor
final class HubHandSheet: NSWindowController {
    private static var current: HubHandSheet?

    /// A tab that the service keeps: one that carTerm shows, or one that it only knows of.
    struct Item {
        var id: String, title: String
        /// Its machine, by the key here; nil: the service's own.
        var machine: String?
        var hangs: LinkedNet.Hangs?
        var session: SessionViewController?
        var known: LinkedNet.Tab?
    }

    private let hub: String, isTaking: Bool
    private let own: [Item], goOn: [Item], again: [Item]
    private let devices: [LinkedNet.Member]
    private let goOnTo = NSPopUpButton(), againTo = NSPopUpButton()
    private let along = NSButton(checkboxWithTitle: L("一起拿走"), target: nil, action: nil)
    private let goOnNote = NSTextField(wrappingLabelWithString: ""), againNote = NSTextField(wrappingLabelWithString: "")
    private let problem = NSTextField(wrappingLabelWithString: "")
    private let cancel = NSButton(title: L("取消"), target: nil, action: nil), go = NSButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private static let stay = ""

    /// `taking`: it is taken out of the network as well; else its tabs only go elsewhere.
    static func show(_ hub: String, taking: Bool, in w: NSWindow) {
        let s = HubHandSheet(hub, taking: taking)
        current = s
        w.beginSheet(s.window!) { _ in current = nil }
    }

    /// All that it keeps, as far as this Mac knows: what carTerm shows, and what its own
    /// service has heard of besides.
    static func items(of hub: String) -> [Item] {
        let sessions = ((NSApp.delegate as? AppDelegate)?.everySession ?? []).filter { $0.keptBy == hub && $0.tmuxPaneOf == nil && ($0.isRunning || $0.away != nil) }
        var all = sessions.map { s in
            let k = Machines.key(s.target)
            return Item(id: s.id.uuidString.lowercased(), title: s.plainTitle, machine: k == hub ? nil : k, hangs: s.hangs, session: s)
        }
        let seen = Set(all.map(\.id))
        guard let t = Machines.target(hub), let id = Linked.shared.id(of: hub), let known = Linked.shared.net?.known[id] else { return all }
        for k in known.tabs where !seen.contains(k.id.lowercased()) {
            all.append(Item(id: k.id.lowercased(), title: k.title, machine: k.host.map { HubLogins.shared.name(here: $0, on: t) }, hangs: k.hangs, known: k))
        }
        return all
    }

    private init(_ hub: String, taking: Bool) {
        (self.hub, isTaking) = (hub, taking)
        let all = Self.items(of: hub)
        own = all.filter { $0.machine == nil || $0.hangs == nil || $0.hangs == .here }
        goOn = all.filter { $0.machine != nil && $0.hangs?.goesOn == true }
        again = all.filter { $0.machine != nil && $0.hangs == .ssh }
        devices = Linked.shared.devices(by: hub)
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: HubSheet.width + 40, height: 300), styleMask: [.titled], backing: .buffered, defer: false))
        build()
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Who could have them instead, the one that is offered first: another service that is
    /// there, which is on when this Mac is not; else this Mac.
    private var takers: [String] { Machines.services.filter { k in k != hub && (k == Machines.mac || Machines.target(k).map { HubWatch.shared.away($0) == nil } == true) } }

    private func build() {
        let name = Machines.name(hub), n = own.count + goOn.count + again.count
        let title = NSTextField(wrappingLabelWithString: isTaking ? L("拿走 \(name)") : L("交出 \(name) 的标签页"))
        title.font = .boldSystemFont(ofSize: 14)
        let said = NSTextField(wrappingLabelWithString: isTaking
            ? (n == 0 ? L("它变回单机，不再和别的后台连在一起。") : L("它变回单机。它保管着 \(n) 个标签页，选它们去哪里："))
            : (n == 0 ? L("它现在没有保管标签页。") : L("交出去以后再关机。它保管着 \(n) 个标签页：")))
        said.preferredMaxLayoutWidth = HubSheet.width
        let stack = NSStackView(views: [title, said])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: title)

        func head(_ what: String, _ side: NSView) -> NSView {
            let l = NSTextField(labelWithString: what)
            l.textColor = .secondaryLabelColor
            let space = NSView()
            space.setContentHuggingPriority(.init(1), for: .horizontal)
            let h = NSStackView(views: [l, space, side])
            h.widthAnchor.constraint(equalToConstant: HubSheet.width).isActive = true
            return h
        }
        func fixed(_ s: String) -> NSView {
            let l = NSTextField(labelWithString: s)
            l.textColor = .secondaryLabelColor
            return l
        }
        func choice(_ p: NSPopUpButton) -> NSView {
            p.removeAllItems()
            p.autoenablesItems = false
            for k in takers {
                p.addItem(withTitle: Machines.name(k))
                p.lastItem?.attributedTitle = Machines.title(k)
                p.lastItem?.representedObject = k
            }
            p.menu?.addItem(.separator())
            p.addItem(withTitle: isTaking ? L("留在它上面") : L("不保留"))
            p.lastItem?.representedObject = Self.stay
            // Another service first: it is there when this Mac is not.
            p.selectItem(at: takers.firstIndex { $0 != Machines.mac } ?? 0)
            p.controlSize = .small
            p.target = self
            p.action = #selector(chosen)
            let l = NSTextField(labelWithString: L("交给"))
            l.textColor = .secondaryLabelColor
            let s = NSStackView(views: [l, p])
            s.spacing = 6
            return s
        }
        func rows(_ items: [Item]) -> NSView {
            HubSheet.list(items.map { i in HubSheet.Row(Machines.name(i.machine ?? hub), AppContext.shared.sign(i.machine ?? hub), detail: i.title) }, atMost: 4)
        }
        func group(_ what: String, _ side: NSView, _ items: [Item], _ note: NSTextField? = nil) {
            stack.setCustomSpacing(14, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(head(what, side))
            stack.addArrangedSubview(rows(items))
            if let note {
                note.textColor = .secondaryLabelColor
                note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                note.preferredMaxLayoutWidth = HubSheet.width
                stack.addArrangedSubview(note)
            }
        }
        if !own.isEmpty { group(L("它自己的终端"), fixed(isTaking ? L("留在它上面") : L("关机后结束")), own) }
        if !goOn.isEmpty { group(L("连着别的机器 · 程序接着跑"), choice(goOnTo), goOn, goOnNote) }
        if !again.isEmpty { group(L("连着别的机器 · 要重新登录"), choice(againTo), again, againNote) }
        if isTaking, !devices.isEmpty {
            along.state = .on
            stack.setCustomSpacing(14, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(head(L("经它加入的设备"), along))
            along.toolTip = L("不勾：这些设备留下，照旧能连别的后台。")
            stack.addArrangedSubview(HubSheet.list(devices.map { HubSheet.Row($0.name, HostMark.plain(tag: nil, palette: Palette.current), detail: "") }, atMost: 3))
        }
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = HubSheet.width
        problem.isHidden = true
        stack.addArrangedSubview(problem)
        let foot = NSTextField(wrappingLabelWithString: isTaking
            ? L("留在它上面的标签页照旧在它那里用，别的后台不再看到。")
            : L("没来得及交就关了机：这些标签页变灰，能接手的照样可以在别的后台上接手。"))
        foot.textColor = .tertiaryLabelColor
        foot.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        foot.preferredMaxLayoutWidth = HubSheet.width
        if n > 0 { stack.addArrangedSubview(foot) }

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        cancel.target = self; cancel.action = #selector(close(_:)); cancel.keyEquivalent = "\u{1b}"
        go.title = isTaking ? L("拿走") : L("交出去")
        go.target = self; go.action = #selector(goTapped); go.keyEquivalent = "\r"
        go.isEnabled = isTaking || !(goOn.isEmpty && again.isEmpty)
        let buttons = NSStackView()
        buttons.setViews([spinner, cancel, go], in: .trailing)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalToConstant: HubSheet.width).isActive = true
        chosen()
        let v = HubSheet.sheet(stack)
        window?.contentView = v
        window?.setContentSize(v.fittingSize)
        window?.initialFirstResponder = cancel
    }

    private func to(_ p: NSPopUpButton) -> String? { (p.selectedItem?.representedObject as? String).flatMap { $0 == Self.stay ? nil : $0 } }

    /// What goes with the choice: a new login where the program does not go on, and a password
    /// once where that service has no key for the machine yet.
    @objc private func chosen() {
        func passwords(_ items: [Item], _ k: String?) -> [String] {
            guard let k, k != Machines.mac else { return [] }
            let all = Set(items.compactMap(\.machine)).filter { !HubLogins.shared.isReady($0, on: k) }.sorted()
            return all.isEmpty ? [] : [L("\(Machines.name(k)) 还没登录过 \(all.joined(separator: L("、")))，要在终端里输一次密码。")]
        }
        let a = passwords(goOn, to(goOnTo)), b = (to(againTo) == nil ? [] : [L("正在运行的程序不会跟过去。")]) + passwords(again, to(againTo))
        (goOnNote.stringValue, goOnNote.isHidden) = (a.joined(), a.isEmpty)
        (againNote.stringValue, againNote.isHidden) = (b.joined(), b.isEmpty)
        if let v = window?.contentView, window?.isVisible == true { window?.setContentSize(v.fittingSize) }
    }

    @objc private func close(_ sender: Any?) { window?.sheetParent?.endSheet(window!) }

    @objc private func goTapped() {
        let plan = [(goOn, to(goOnTo)), (again, to(againTo))].flatMap { items, k in k.map { k in items.map { ($0, k) } } ?? [] }
        let keeping = along.state == .on ? [] : devices
        for c in [go, cancel, goOnTo, againTo, along] as [NSControl] { c.isEnabled = false }
        spinner.startAnimation(nil)
        problem.isHidden = true
        Task {
            var failed: [String] = []
            for (item, k) in plan {
                if let why = await Linked.shared.hand(item, from: hub, to: k) { failed.append(L("\(item.title)：\(why)")) }
            }
            if failed.isEmpty, isTaking {
                if let why = await Linked.shared.takeOut(hub, keeping: keeping) { failed.append(why) }
                // This Mac does without it from now on; what is still open there stays until it is closed.
                else if Hub.shared.isJoined(Machines.target(hub)) { Hub.shared.remove(hub) }
            }
            spinner.stopAnimation(nil)
            guard !failed.isEmpty else { return close(nil) }
            (problem.stringValue, problem.isHidden) = (failed.joined(separator: "\n"), false)
            cancel.isEnabled = true
            cancel.title = L("关闭")
            if let v = window?.contentView { window?.setContentSize(v.fittingSize) }
        }
    }

    #if DEBUG
    /// What it would do, for a test: the groups by their titles, and who is offered.
    var stateForTests: String {
        "own \(own.map(\.title)) goOn \(goOn.map(\.title)) -> \(to(goOnTo).map(Machines.name) ?? "stay") again \(again.map(\.title)) -> \(to(againTo).map(Machines.name) ?? "stay") devices \(devices.map(\.name)) notes [\(goOnNote.stringValue)] [\(againNote.stringValue)]"
    }
    static var currentForTests: HubHandSheet? { current }
    func chooseForTests(again k: String?) { againTo.selectItem(at: k.flatMap { k in againTo.itemArray.firstIndex { $0.representedObject as? String == k } } ?? againTo.numberOfItems - 1); chosen() }
    func goForTests() { goTapped() }
    #endif
}
