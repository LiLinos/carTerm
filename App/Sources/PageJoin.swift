import AppKit
import SessionCore
import SSHControl
import WebRemote

/// A computer that has carTerm but no ssh is joined by the address of its page and the digits that
/// it shows (technical-design.md §23.13). After that the sheet for a machine with a service
/// (`HubJoin`) says what it brings.
@MainActor
final class PageJoin: NSWindowController, NSTextFieldDelegate {
    private static var current: PageJoin?
    static var isPossible: Bool { ServicePage.program != nil }

    /// The one that does not know this Mac any more; nil: another one.
    private let again: SSHTarget?
    private let address = NSTextField(), digits = NSTextField()
    private let found = NSTextField(labelWithString: ""), problem = NSTextField(wrappingLabelWithString: "")
    private let list = NSStackView()
    private var rows: [Row] = []
    private let cancel = NSButton(title: L("取消"), target: nil, action: nil), go = NSButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private var isBusy = false { didSet { isBusy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil); update() } }

    /// `address`: as it was typed elsewhere.
    static func show(in w: NSWindow, address: String = "") { open(PageJoin(again: nil, address), in: w) }
    static func again(_ t: SSHTarget, in w: NSWindow) { open(PageJoin(again: t, t.page?.address ?? ""), in: w) }
    private static func open(_ s: PageJoin, in w: NSWindow) {
        guard current == nil else { return }
        current = s
        w.beginSheet(s.window!) { _ in current = nil }
        if s.again == nil { s.look() }
    }

    private init(again: SSHTarget?, _ typed: String) {
        self.again = again
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: HubSheet.width + 40, height: 200), styleMask: [.titled], backing: .buffered, defer: false))
        address.stringValue = typed
        build()
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        let title = NSTextField(wrappingLabelWithString: again.map { L("和 \($0.value) 重新配对") } ?? L("用网址接上别的电脑"))
        title.font = .boldSystemFont(ofSize: 14)
        let what = NSTextField(wrappingLabelWithString: again == nil ? L("先在那台电脑上装好 carTerm，不用开 ssh。") : L("它不再认识这台 Mac。"))
        found.textColor = .secondaryLabelColor
        list.orientation = .vertical
        list.alignment = .leading
        for v in [found, list] as [NSView] { v.isHidden = true }

        address.placeholderString = "https://desk-pc.tail1234.ts.net"
        digits.placeholderString = "482 913"
        for f in [address, digits] {
            f.delegate = self
            f.usesSingleLineMode = true
            f.cell?.isScrollable = true
        }
        let hint = NSTextField(labelWithString: L("在那台电脑的 carTerm 里：设置 ▸ 配对新设备"))
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let second = NSStackView(views: [digits, hint])
        second.alignment = .firstBaseline
        digits.widthAnchor.constraint(equalToConstant: 90).isActive = true
        func label(_ s: String) -> NSTextField { let l = NSTextField(labelWithString: s); l.textColor = .secondaryLabelColor; return l }
        let form = NSGridView(views: [[label(L("网址")), address], [label(L("数字")), second]])
        form.rowAlignment = .firstBaseline
        form.rowSpacing = 10
        form.widthAnchor.constraint(equalToConstant: HubSheet.width).isActive = true

        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = HubSheet.width
        problem.isHidden = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        cancel.target = self; cancel.action = #selector(close(_:)); cancel.keyEquivalent = "\u{1b}"
        go.title = again == nil ? L("继续") : L("配对")
        go.target = self; go.action = #selector(next); go.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.setViews([spinner, cancel, go], in: .trailing)
        buttons.widthAnchor.constraint(equalToConstant: HubSheet.width).isActive = true

        let stack = NSStackView(views: [title, what, found, list, form, problem, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: title)
        for v in [what, list] as [NSView] { stack.setCustomSpacing(16, after: v) }
        for v in [form, problem] as [NSView] { stack.setCustomSpacing(18, after: v) }
        window?.contentView = HubSheet.sheet(stack)
        window?.initialFirstResponder = again == nil ? address : digits
        update()
        fit()
    }
    private func fit() { if let v = window?.contentView { window?.setContentSize(v.fittingSize) } }

    // MARK: Those of the tailnet

    /// One that has a page. A click fills in its address.
    private final class Row: NSView {
        let page: ServicePage
        let button: NSButton
        init(_ p: ServicePage, _ system: String, _ target: AnyObject, _ action: Selector) {
            page = p
            button = NSButton(radioButtonWithTitle: p.name, target: target, action: action)
            super.init(frame: .zero)
            button.lineBreakMode = .byTruncatingMiddle
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.toolTip = p.short
            let its = NSTextField(labelWithString: system)
            its.textColor = .secondaryLabelColor
            for v in [button, its] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: HubSheet.Row.height),
                button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), button.centerYAnchor.constraint(equalTo: centerYAnchor),
                its.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), its.centerYAnchor.constraint(equalTo: centerYAnchor),
                button.trailingAnchor.constraint(lessThanOrEqualTo: its.leadingAnchor, constant: -8),
            ])
        }
        required init?(coder: NSCoder) { fatalError("not supported") }
        override func mouseDown(with event: NSEvent) { button.performClick(nil) }
    }

    /// Which of the user's computers have a carTerm; those that are in the list already are left out.
    private func look() {
        guard let tailscale = WebAccess.shared.tailscale, let program = ServicePage.program else { return }
        found.stringValue = L("正在 Tailscale 里找…")
        found.isHidden = false
        fit()
        Task {
            // The app's own binary is the command as well, when told so.
            let r = await TimedProcess.run(tailscale, ["status", "--json"], timeout: 10,
                                           environment: ["TAILSCALE_BE_CLI": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()])
            let peers = TailnetPeer.all(r.stdout)
            let had = Set(AppContext.shared.settings.savedHosts.compactMap(\.service))
            var all: [(ServicePage, String)] = []
            if !peers.isEmpty {
                for l in await ProcessSSHRunner().run(Invocation(program, ["find"] + peers.map(\.name))).stdout.split(separator: "\n") {
                    guard let its = try? JSONDecoder().decode(Its.self, from: Data(l.utf8)), its.server != nil, let p = its.address.flatMap(ServicePage.init),
                          its.id.map({ !had.contains($0) }) ?? true, let peer = peers.first(where: { p.short == $0.name || p.short.hasPrefix($0.name + ":") }) else { continue }
                    all.append((p, peer.systemName))
                }
            }
            show(all.sorted { $0.0.name < $1.0.name })
        }
    }
    private func show(_ all: [(ServicePage, String)]) {
        found.stringValue = all.isEmpty ? L("在 Tailscale 里没有找到，填网址也一样。") : L("在 Tailscale 里找到的")
        if !all.isEmpty {
            rows = all.map { Row($0, $1, self, #selector(choose(_:))) }
            list.addArrangedSubview(HubSheet.list(rows, atMost: 5))
            list.isHidden = false
            // Nobody has to choose from one.
            if all.count == 1, address.stringValue.isEmpty { choose(rows[0].button) }
        }
        update()
        fit()
    }
    @objc private func choose(_ b: NSButton) {
        guard let r = rows.first(where: { $0.button === b }) else { return }
        address.stringValue = r.page.address
        problem.isHidden = true
        update()
        window?.makeFirstResponder(digits)
        fit()
    }

    // MARK: Joining

    /// What a service says to whoever asks (`carterm-service at … who`, `find`); without `server`
    /// it is a Mac, without `id` one of before 0.19.
    private struct Its: Decodable { var address: String?, server: String?, id: String? }

    private var page: ServicePage? { ServicePage(address.stringValue) }
    /// As the other one shows them, with a space in the middle.
    private var code: String { digits.stringValue.filter { $0.isASCII && $0.isNumber } }
    private func update() {
        for r in rows { r.button.state = r.page == page ? .on : .off; r.button.isEnabled = !isBusy }
        for f in [address, digits] { f.isEnabled = !isBusy }
        cancel.isEnabled = !isBusy
        go.isEnabled = !isBusy && page != nil && code.count == 6
    }
    func controlTextDidChange(_ obj: Notification) {
        if !problem.isHidden { problem.isHidden = true; fit() }
        update()
    }

    @objc private func close(_ sender: Any?) {
        guard let w = window, let parent = w.sheetParent else { return }
        parent.endSheet(w)
    }

    @objc private func next() {
        guard let page, let parent = window?.sheetParent else { return }
        isBusy = true
        Task {
            let r = await join(page)
            isBusy = false
            guard let t = r.joined else {
                (problem.stringValue, problem.isHidden) = (r.why, false)
                window?.makeFirstResponder(digits)
                return fit()
            }
            close(nil)
            guard again == nil else { return Self.back(t) }
            // Not wanted after all: as if nothing had been.
            await HubJoin.show(t, in: parent) { if r.isNew { AppContext.shared.remove(t.value) } }
        }
    }

    private func join(_ p: ServicePage) async -> (joined: SSHTarget?, isNew: Bool, why: String) {
        func no(_ why: String) -> (SSHTarget?, Bool, String) { (nil, false, why) }
        func run(_ words: String...) async -> SSHRunResult { await ProcessSSHRunner().run(p.at(words)) }
        let who = await run("who")
        guard who.status == 0, let its = try? JSONDecoder().decode(Its.self, from: Data(who.stdout.utf8)) else {
            appLog.info("\(p.address, privacy: .public): \(who.stderr, privacy: .public)")
            return no(who.status == 1 ? L("那个网址不是 carTerm 的。") : L("连不上它。它开着吗？两边的 Tailscale 都连着吗？"))
        }
        guard let name = its.server else { return no(L("那台是 Mac，用网址只能接上 Windows 和 Linux。")) }
        guard let id = its.id else { return no(L("那边的 carTerm 太旧，先在那台电脑上更新。")) }
        let paired = await run("pair", code, DemoMode.localName, WebAccess.shared.macID)
        guard paired.status == 0 else {
            switch paired.stdout.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "wrong": return no(L("数字不对。"))
            case "none": return no(L("那边没有在等：点一下“配对新设备”，用它显示的数字。"))
            default: return no(ServerPrograms.last(paired.stderr) ?? L("没有配上。"))
            }
        }
        let kept = AppContext.shared.keep(p, called: name, service: id, as: again?.value)
        guard let t = AppContext.shared.target(for: kept.name) else { return no(L("没有配上。")) }
        guard await Hub.reach(t) else { return no(L("连不上它。它开着吗？两边的 Tailscale 都连着吗？")) }
        if let why = await ServerPrograms.shared.canTake(t) { return no(why) }
        return (t, kept.isNew, "")
    }

    /// It knows this Mac again: tabs that waited for that go on.
    private static func back(_ t: SSHTarget) {
        for s in (NSApp.delegate as? AppDelegate)?.everySession ?? [] where s.isUnpaired && s.carrier == t { s.reconnect() }
        if Hub.shared.isOn(t) { Hub.shared.look() }
    }

    #if DEBUG
    static var currentForTests: PageJoin? { current }
    var saidForTests: String {
        func all(_ v: NSView) -> [String] {
            if v.isHidden { return [] }
            if let b = v as? NSButton { return [(b.state == .on ? "(•) " : "") + b.title + (b.isEnabled ? "" : " -")] }
            return (v as? NSTextField).map { $0.stringValue.isEmpty ? [] : [$0.stringValue] } ?? v.subviews.flatMap(all)
        }
        return all(window!.contentView!).joined(separator: " | ")
    }
    func typeForTests(_ d: String) { digits.stringValue = d; update() }
    func typeForTests(_ a: String, _ d: String) { address.stringValue = a; typeForTests(d) }
    func chooseForTests(_ name: String) { if let r = rows.first(where: { $0.page.name == name }) { choose(r.button) } }
    func goForTests() { if go.isEnabled { next() } }
    #endif
}

extension AppContext {
    /// A machine that this Mac has just been paired with, in the list. The same service again,
    /// perhaps with another address, is the same machine; `name`: one that is there already.
    fileprivate func keep(_ p: ServicePage, called its: String, service id: String, as name: String?) -> (name: String, isNew: Bool) {
        let all = settings.savedHosts
        if var h = all.first(where: { $0.name == name }) ?? all.first(where: { $0.service == id }) ?? all.first(where: { $0.page == p }) {
            if let old = h.page, old != p { forget(old) }
            (h.hostName, h.service) = (p.address, id)
            settings.saveHost(h)
            return (h.name, false)
        }
        // By what it calls itself, as far as that can be a name in the list.
        var base = its.map { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) ? $0 : "-" }.reduce(into: "") { if $1 != "-" || !$0.isEmpty && $0.last != "-" { $0.append($1) } }
        while base.hasSuffix("-") { base.removeLast() }
        if base.isEmpty { base = p.name }
        let taken = Set(hostAliases())
        let new = taken.contains(base) ? (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) }! : base
        settings.saveHost(SavedHost(name: new, hostName: p.address, service: id))
        return (new, true)
    }
    /// This Mac's key for that one, there and here.
    private func forget(_ p: ServicePage) { Task { _ = await ProcessSSHRunner().run(p.at(["forget"])) } }

    /// Out of the list, with all that is kept for it. The one that has the service: this Mac has
    /// it again.
    func remove(_ name: String) {
        let t = target(for: name)
        if Hub.shared.host == name { Hub.shared.set(nil) }
        if let t, let p = t.page {
            registry.connection(for: t).stopPolling()
            ServerPrograms.shared.forget(t)
            forget(p)
        }
        settings.removeHost(named: name)
        passwords.remove(name)
    }
}
