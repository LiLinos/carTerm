import AppKit
import SessionCore
import SSHControl

/// A machine that has the service already: this Mac joins those that use it, and both lists of
/// machines become one (technical-design.md §23.12, §23.14).
@MainActor
final class HubJoin: NSWindowController {
    private static var current: HubJoin?

    private let hub: SSHTarget, others: Int
    private let problem = NSTextField(wrappingLabelWithString: "")
    private let cancel = NSButton(title: L("取消"), target: nil, action: nil), go = NSButton(title: L("接入后台"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()

    /// `givenUp`: they do not want it after all.
    static func show(_ hub: SSHTarget, in w: NSWindow, givenUp: () -> Void = {}) async {
        let s = HubJoin(hub, await HubLogins.shared.others(on: hub))
        current = s
        await w.beginSheet(s.window!)
        current = nil
        if !Hub.shared.isJoined(hub) { givenUp() }
    }

    private init(_ hub: SSHTarget, _ others: Int) {
        (self.hub, self.others) = (hub, others)
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: HubSheet.width + 40, height: 300), styleMask: [.titled], backing: .buffered, defer: false))
        build()
    }
    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        let title = NSTextField(wrappingLabelWithString: L("接入 \(hub.value) 上的后台？"))
        title.font = .boldSystemFont(ofSize: 14)
        let stack = NSStackView(views: [title])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: title)
        let found = ServerPrograms.shared.found[hub], n = found?.terminals.count { !$0.ended } ?? 0
        let runs = found?.since == nil ? L("它上面已经装好，现在没有运行") : others > 0 ? L("它已经在运行：\(n) 个会话，另有 \(others) 台 Mac 在用") : n > 0 ? L("它已经在运行：\(n) 个会话") : L("它已经在运行")
        stack.addArrangedSubview(HubSheet.point(runs))
        // What goes elsewhere by this.
        stack.addArrangedSubview(HubSheet.point(L("两边的机器列表合成一份；私钥和密码留在这台 Mac")))
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problem.preferredMaxLayoutWidth = HubSheet.width
        problem.isHidden = true
        stack.setCustomSpacing(16, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(problem)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        cancel.target = self; cancel.action = #selector(close(_:)); cancel.keyEquivalent = "\u{1b}"
        go.target = self; go.action = #selector(join); go.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.setViews([spinner, cancel, go], in: .trailing)
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalToConstant: HubSheet.width).isActive = true
        let v = HubSheet.sheet(stack)
        window?.contentView = v
        window?.setContentSize(v.fittingSize)
        window?.initialFirstResponder = go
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
            await ServerPrograms.shared.page(on: hub)
            // One network, and one list of machines: then which of them it gets to by itself.
            await Linked.shared.link(hub, again: true)
            await HubLogins.shared.look(hub)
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
