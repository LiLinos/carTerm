import AppKit
import SessionCore
import SSHControl

/// A machine that has the service already: this Mac joins those that use it, and both lists of
/// machines become one (technical-design.md §23.12). Says first what that brings.
@MainActor
final class HubJoin: NSWindowController {
    private static var current: HubJoin?

    private let hub: SSHTarget, its: HubLogins.Meeting
    private let problem = NSTextField(wrappingLabelWithString: "")
    private let cancel = NSButton(title: L("取消"), target: nil, action: nil), go = NSButton(title: L("接上去"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()

    /// `givenUp`: they do not want it after all.
    static func show(_ hub: SSHTarget, in w: NSWindow, givenUp: () -> Void = {}) async {
        let s = HubJoin(hub, await HubLogins.shared.meeting(hub))
        current = s
        await w.beginSheet(s.window!)
        current = nil
        if !Hub.shared.isJoined(hub) { givenUp() }
    }

    private init(_ hub: SSHTarget, _ its: HubLogins.Meeting) {
        (self.hub, self.its) = (hub, its)
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: HubSheet.width + 40, height: 300), styleMask: [.titled], backing: .buffered, defer: false))
        build()
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        let title = NSTextField(wrappingLabelWithString: L("接到 \(hub.value) 上的后台？"))
        title.font = .boldSystemFont(ofSize: 14)
        let stack = NSStackView(views: [title])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: title)
        let found = ServerPrograms.shared.found[hub], n = found?.terminals.count { !$0.ended } ?? 0
        let runs = found?.since == nil ? L("它上面已经装好，现在没有运行") : its.others > 0 ? L("它已经在运行：\(n) 个会话，另有 \(its.others) 台 Mac 在用") : n > 0 ? L("它已经在运行：\(n) 个会话") : L("它已经在运行")
        for s in [runs, L("它和它能登录的机器上的标签页由它保管，Mac 关机也不断"), L("已经开着的标签页不动"),
                  L("两边的机器合成一份列表，在哪边改都一样"), WebAccess.shared.isOn && Hub.shared.page == nil ? L("手机和网页改由它提供，要重新配对一次") : nil].compactMap(\.self) { stack.addArrangedSubview(HubSheet.point(s)) }
        for (what, all) in [(L("从那边加进来"), its.come), (L("从这台 Mac 交过去"), its.go)] where !all.isEmpty {
            stack.setCustomSpacing(14, after: stack.arrangedSubviews.last!)
            let l = NSTextField(labelWithString: what)
            l.textColor = .secondaryLabelColor
            stack.addArrangedSubview(l)
            // Both lists fit on the screen of a laptop.
            stack.addArrangedSubview(HubSheet.list(all.map(Self.row), atMost: 5))
        }
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = HubSheet.width
        problem.isHidden = true
        stack.setCustomSpacing(16, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(problem)
        let keys = NSButton(title: L("私钥和密码留在这台 Mac"), target: self, action: #selector(about))
        keys.isBordered = false
        keys.contentTintColor = .linkColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        cancel.target = self; cancel.action = #selector(close(_:)); cancel.keyEquivalent = "\u{1b}"
        go.target = self; go.action = #selector(join); go.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.setViews([keys], in: .leading)
        buttons.setViews([spinner, cancel, go], in: .trailing)
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalToConstant: HubSheet.width).isActive = true
        let v = HubSheet.sheet(stack)
        window?.contentView = v
        window?.setContentSize(v.fittingSize)
        window?.initialFirstResponder = go
    }

    private static func row(_ name: String, _ its: JSON.Object) -> NSView {
        func text(_ k: String) -> String? { if case .string(let s)? = its[k] { s } else { nil } }
        var where_ = [text("user"), text("hostName")].compactMap(\.self).joined(separator: "@")
        if case .number(let p)? = its["port"], p != 22 { where_ += ":\(Int(p))" }
        return HubSheet.Row(name, HostMark(name, tag: text("color").flatMap(HostColor.init), palette: Palette.current), detail: where_)
    }

    @objc private func about() {
        guard let w = window else { return }
        HubMove.tell(L("私钥和密码留在这台 Mac"), [
            L("交过去的是名字、地址、用户、端口、跳板机、颜色和配色。"),
            L("它用自己的密钥能登录的机器，会话由它保管；其余的照旧由这台 Mac 连，要交给它，在“能登录的机器…”里勾。"),
        ].joined(separator: "\n\n"), in: w)
    }

    @objc private func close(_ sender: Any?) {
        guard let w = window, let parent = w.sheetParent else { return }
        parent.endSheet(w)
    }

    @objc private func join() {
        (go.isEnabled, cancel.isEnabled, problem.isHidden) = (false, false, true)
        spinner.startAnimation(nil)
        Task {
            // Ours, if it is an older one; that one goes on when ours cannot be had.
            _ = await ServerPrograms.shared.setUp(hub, in: window)
            let r = await HubLogins.shared.tell(hub)
            spinner.stopAnimation(nil)
            guard r.key != nil else {
                (problem.stringValue, problem.isHidden) = (r.why ?? L("没有连着这台服务器。"), false)
                (go.isEnabled, cancel.isEnabled) = (true, true)
                if let v = window?.contentView { window?.setContentSize(v.fittingSize) }
                return
            }
            Hub.shared.add(hub.value)
            close(nil)
            await HubLogins.shared.tell(hub)
            await HubLogins.shared.look(hub)
            if Hub.shared.isPage(hub) { await ServerPrograms.shared.page(on: hub) }
        }
    }

    #if DEBUG
    static var currentForTests: HubJoin? { current }
    var saidForTests: String {
        func all(_ v: NSView) -> [String] { (v as? NSTextField).map { $0.isHidden || $0.stringValue.isEmpty ? [] : [$0.stringValue] } ?? v.subviews.flatMap(all) }
        return all(window!.contentView!).joined(separator: " | ")
    }
    func joinForTests() { join() }
    #endif
}
