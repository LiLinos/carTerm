import AppKit
import CoreImage.CIFilterBuiltins
import SessionCore
import WebRemote

/// 设置 ▸ 网页访问 (technical-design.md §21.5): the switch, the address as a QR code, pairing,
/// and the devices that may look.
@MainActor
final class WebAccessPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let on = NSButton(checkboxWithTitle: L("允许手机和浏览器连接"), target: nil, action: nil)
    private let awake = NSButton(checkboxWithTitle: L("插着电源时不让这台 Mac 自动睡眠"), target: nil, action: nil)
    private let alone = NSButton(checkboxWithTitle: L("carTerm 不开时也能连"), target: nil, action: nil)
    private let aloneNote = NSTextField(wrappingLabelWithString: "")
    private let address = NSTextField(labelWithString: "")
    private let act = NSButton(title: "", target: nil, action: nil)
    private let qr = NSImageView()
    private let steps = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private let noDevices = NSTextField(labelWithString: L("还没有配对过的设备"))
    private let pair = NSButton(title: L("配对新设备"), target: nil, action: nil)
    private let digits = NSTextField(labelWithString: "")
    private let left = NSTextField(labelWithString: "")
    private var devices: [WebDevice] = []
    private var action: (() -> Void)?
    private var observer: NSObjectProtocol?
    private var clock: Timer?
    private var web: WebAccess { .shared }

    override func loadView() {
        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        func small(_ s: String, _ t: NSTextField = NSTextField(wrappingLabelWithString: "")) -> NSTextField {
            t.stringValue = s
            t.font = .systemFont(ofSize: 11)
            t.textColor = .secondaryLabelColor
            t.isSelectable = false
            t.widthAnchor.constraint(equalToConstant: 440).isActive = true
            return t
        }
        on.target = self; on.action = #selector(toggle)
        awake.target = self; awake.action = #selector(toggleAwake)
        alone.target = self; alone.action = #selector(toggleAlone)
        act.target = self; act.action = #selector(doAct)
        pair.target = self; pair.action = #selector(startPairing)
        for b in [act, pair] { b.bezelStyle = .rounded; b.controlSize = .small }
        address.isSelectable = true
        address.lineBreakMode = .byTruncatingMiddle
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let addressRow = NSStackView(views: [address, act])
        addressRow.widthAnchor.constraint(lessThanOrEqualToConstant: 440).isActive = true

        qr.imageScaling = .scaleProportionallyUpOrDown
        qr.wantsLayer = true
        qr.layer?.cornerRadius = 8
        qr.setAccessibilityLabel(L("地址的二维码"))
        steps.stringValue = [L("1. 手机装 Tailscale，登录同一个账号"), L("2. 用相机扫左边的码"),
                             L("3. 点分享，选“添加到主屏幕”"), L("4. 从图标打开，输入“配对新设备”的数字")].joined(separator: "\n")
        steps.font = .systemFont(ofSize: 12)
        steps.isSelectable = false
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 6
        p.headIndent = 15
        steps.attributedStringValue = NSAttributedString(string: steps.stringValue, attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: p, .foregroundColor: NSColor.labelColor])
        steps.widthAnchor.constraint(equalToConstant: 290).isActive = true
        let codeRow = NSStackView(views: [qr, steps])
        codeRow.spacing = 18
        codeRow.alignment = .centerY

        let c = NSTableColumn(identifier: .init("device"))
        table.addTableColumn(c)
        table.headerView = nil
        table.rowHeight = 26
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        noDevices.textColor = .secondaryLabelColor
        noDevices.translatesAutoresizingMaskIntoConstraints = false
        // Beside the list, not in it: a scroll view places what is inside it itself.
        let list = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        list.addSubview(scroll)
        list.addSubview(noDevices)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 440), scroll.heightAnchor.constraint(equalToConstant: 26 * 3 + 2),
            scroll.leadingAnchor.constraint(equalTo: list.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: list.topAnchor), scroll.bottomAnchor.constraint(equalTo: list.bottomAnchor),
            noDevices.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), noDevices.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            qr.widthAnchor.constraint(equalToConstant: 132), qr.heightAnchor.constraint(equalToConstant: 132),
        ])
        digits.font = .monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
        digits.isSelectable = true
        left.font = .systemFont(ofSize: 11)
        left.textColor = .secondaryLabelColor
        let pairRow = NSStackView(views: [pair, digits, left])
        pairRow.spacing = 14
        pairRow.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let none = NSGridCell.emptyContentView
        let grid = NSGridView(views: [
            [label(L("手机网页：")), on],
            [none, small(L("只走你自己的 Tailscale，配对过的设备才能连。Mac 的名字会出现在公开的证书记录里。"))],
            [none, awake],
            [none, small(L("合上盖子仍会睡眠"))],
            [none, alone],
            [none, small(Self.about(nil), aloneNote)],
            [label(L("地址：")), addressRow],
            [none, codeRow],
            [label(L("设备：")), list],
            [none, pairRow],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        for i in [7, 8, 9] { grid.row(at: i).rowAlignment = .none }
        grid.cell(atColumnIndex: 0, rowIndex: 8).yPlacement = .top
        for i in [4, 5] { grid.row(at: i).isHidden = !KeptPrograms.shared.canStay }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 22),
            grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -24),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: v.bottomAnchor, constant: -22),
        ])
        view = v
        update()
        preferredContentSize = v.fittingSize
        observer = NotificationCenter.default.addObserver(forName: WebAccess.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        update()
        askHub()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ticks += 1
                if self.ticks % 3 == 0 { self.askHub() }
                self.update()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        clock = t
    }
    /// The digits are good only while they can be seen here.
    override func viewDidDisappear() {
        super.viewDidDisappear()
        clock?.invalidate()
        clock = nil
        web.hideCode()
        update()
    }

    private func update() {
        on.state = web.isOn ? .on : .off
        awake.state = web.staysAwake ? .on : .off
        awake.isEnabled = web.isOn
        alone.state = web.goesOnAlone ? .on : .off
        alone.isEnabled = web.isOn
        let note = Self.about(web.goesOn ? WebAtLogin.trouble : nil)
        if aloneNote.stringValue != note { aloneNote.stringValue = note }
        var url: URL?
        func say(_ s: String, _ title: String = "", _ go: (() -> Void)? = nil) {
            if address.stringValue != s { address.stringValue = s; address.toolTip = s }
            act.title = title
            act.isHidden = go == nil
            action = go
        }
        func open(_ s: String) -> () -> Void { { URL(string: s).map { _ = NSWorkspace.shared.open($0) } } }
        func copy(_ s: String) -> () -> Void { { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) } }
        let hub = Hub.shared.page, there = Hub.shared.pageTarget.map { AppContext.shared.registry.isReady($0) } ?? true
        switch web.pageAddress {
        // The page is on the machine with the service (§23.11), and what is wrong with it there.
        case .looking where hub != nil && web.isOn && !there: say(L("没有连着 \(hub!)"))
        case let a where hub != nil && web.isOn && a.isTrouble:
            guard let w = web.way, let no = ServerPrograms.trouble(w) else { break }
            if let l = no.line { say(L("在 \(hub!) 上运行一次：\(l)"), L("拷贝"), copy(l)); address.toolTip = no.why + "\n" + l } else if let u = no.url { say(no.why, no.go) { NSWorkspace.shared.open(u) } } else { say(no.why) }
        case _ where web.failure != nil: say(L("没能启动：\(web.failure!)"))
        case .off: say(web.isOn ? L("正在准备…") : L("打开后显示在这里"))
        case .looking: say(L("正在准备…"))
        case .ready(let u):
            url = u
            say(u.absoluteString, L("拷贝"), copy(u.absoluteString))
        case .missing: say(L("没有找到 Tailscale：Mac 和手机都要装上它"), L("去下载"), open("https://tailscale.com/download"))
        case .notConnected: say(L("Tailscale 没有连接，请在菜单栏里打开它"))
        case .noCertificates: say(L("要先在 Tailscale 的 DNS 页面打开 HTTPS Certificates"), L("去打开"), open("https://login.tailscale.com/admin/dns"))
        case .toAllow(let page): say(L("要先在 Tailscale 网页上允许一次 Serve"), L("去允许")) { NSWorkspace.shared.open(page) }
        case .taken: say(L("Tailscale 没能转发：\(L("443、8443、10443 都已经被别的服务占用"))"))
        case .failed(let why): say(L("Tailscale 没能转发：\(why.isEmpty ? L("Tailscale 没有说明原因") : why)"))
        }
        if shownURL != url || qr.image == nil { shownURL = url; qr.image = url.map { Self.code($0.absoluteString) } ?? Self.blank }
        steps.alphaValue = url == nil ? 0.5 : 1

        let list = web.pageDevices.sorted { $0.seen > $1.seen }
        if list != devices || table.numberOfRows != list.count || !connected.elementsEqual(list.map(web.isConnected)) {
            devices = list
            connected = list.map(web.isConnected)
            table.reloadData()
        }
        noDevices.isHidden = !list.isEmpty
        if case .ready = web.pageAddress { pair.isEnabled = hub == nil ? web.port != nil : there } else { pair.isEnabled = hub == nil && web.port != nil }
        if let c = web.code {
            digits.stringValue = c.digits.prefix(3) + " " + c.digits.suffix(3)
            let s = max(0, Int(c.expires.timeIntervalSinceNow.rounded()))
            left.stringValue = L("\(s / 60):\(String(format: "%02d", s % 60)) 后失效")
        } else {
            digits.stringValue = ""
            left.stringValue = ""
        }
    }
    private var ticks = 0, isAsking = false
    /// The page on another machine says how it stands only when it is asked.
    private func askHub() {
        guard Hub.shared.page != nil, web.isOn, !isAsking else { return }
        isAsking = true
        Task { await ServerPrograms.shared.page(ServerService.page); isAsking = false }
    }
    private var shownURL: URL?
    private var connected: [Bool] = []

    @objc private func toggle() { web.isOn = on.state == .on; update() }
    @objc private func toggleAwake() { web.staysAwake = awake.state == .on }
    @objc private func toggleAlone() { web.goesOnAlone = alone.state == .on; update() }
    private static func about(_ trouble: WebAtLogin.Trouble?) -> String {
        switch trouble {
        case nil: L("重启 Mac 后登录即可，不用先打开 carTerm")
        case .switchedOff: L("重启 Mac 后要先打开 carTerm：登录项里没有允许它")
        case .notWritten: L("重启 Mac 后要先打开 carTerm：没能写入启动文件")
        }
    }
    @objc private func doAct() { action?() }
    @objc private func startPairing() { _ = web.showCode(); update() }

    /// Dark on light in either appearance: cameras expect it so.
    private static func code(_ s: String) -> NSImage {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = "M"
        guard let o = f.outputImage else { return blank }
        let side = 132.0, room = 10.0
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            NSColor.white.setFill()
            r.fill()
            guard let cg = CIContext().createCGImage(o, from: o.extent), let g = NSGraphicsContext.current else { return true }
            g.imageInterpolation = .none
            g.cgContext.draw(cg, in: r.insetBy(dx: room, dy: room))
            return true
        }
    }
    private static let blank = NSImage(size: NSSize(width: 132, height: 132), flipped: false) { r in
        NSColor.quaternaryLabelColor.withAlphaComponent(0.08).setFill()
        r.fill()
        return true
    }

    // MARK: Devices

    func numberOfRows(in tableView: NSTableView) -> Int { devices.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let d = devices[row]
        let name = NSTextField(labelWithString: d.name), when = NSTextField(labelWithString: Self.when(d, isConnected: web.isConnected(d)))
        when.font = .systemFont(ofSize: 11)
        when.textColor = .secondaryLabelColor
        let remove = NSButton(title: L("移除"), target: self, action: #selector(removeDevice(_:)))
        remove.controlSize = .small
        remove.bezelStyle = .rounded
        remove.tag = row
        let space = NSView()
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let s = NSStackView(views: [name, when, space, remove])
        s.spacing = 10
        s.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        return s
    }

    private static func when(_ d: WebDevice, isConnected: Bool) -> String {
        if isConnected { return L("正在看") }
        let f = RelativeDateTimeFormatter()
        f.dateTimeStyle = .named
        return Date().timeIntervalSince(d.seen) < 60 ? L("刚刚用过") : L("最近使用：\(f.localizedString(for: d.seen, relativeTo: Date()))")
    }

    @objc private func removeDevice(_ b: NSButton) {
        guard devices.indices.contains(b.tag) else { return }
        web.remove(devices[b.tag])
        update()
    }
}
