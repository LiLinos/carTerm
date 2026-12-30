import AppKit
import SessionCore
import SSHControl

/// 会话 ▸ 以后免密登录… (technical-design.md §5.4): this Mac's public key into the server's
/// `authorized_keys` over the connection already up, then a key-only login to check it.
@MainActor
enum KeyLoginFlow {
    private static let offKey = "keyLoginHintOff"
    private static var hintedThisRun: Set<String> = []

    static func shouldHint(_ t: SSHTarget) -> Bool {
        !t.isContainer && !hintedThisRun.contains(t.value)
            && !(UserDefaults.standard.stringArray(forKey: offKey) ?? []).contains(t.value)
    }
    private static var done: Set<String> = []
    /// Not refused for good, nor done already.
    static func mayOffer(_ t: SSHTarget) -> Bool { !done.contains(t.value) && !(UserDefaults.standard.stringArray(forKey: offKey) ?? []).contains(t.value) }
    static func hinted(_ t: SSHTarget) { hintedThisRun.insert(t.value) }
    static func neverHint(_ t: SSHTarget) {
        var off = UserDefaults.standard.stringArray(forKey: offKey) ?? []
        if !off.contains(t.value) { off.append(t.value) }
        UserDefaults.standard.set(off, forKey: offKey)
    }

    #if DEBUG
    /// Self-tests answer the dialogs: given the alert, the button index to press.
    static var answerForTests: ((NSAlert) -> Int)?
    /// Self-tests look for default keys in an empty folder, not the author's ~/.ssh.
    static var homeForTests: String?
    #endif

    private static var home: String {
        #if DEBUG
        if let homeForTests { return homeForTests }
        #endif
        return NSHomeDirectory()
    }

    private static func ask(_ a: NSAlert, in window: NSWindow) async -> Int {
        #if DEBUG
        if let answer = answerForTests { return answer(a) }
        #endif
        let r = await a.beginSheetModal(for: window)
        return r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    private static func tell(_ title: String, _ text: String, style: NSAlert.Style = .informational, in window: NSWindow) async {
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = title
        a.informativeText = text
        _ = await ask(a, in: window)
    }

    static func run(for t: SSHTarget, in window: NSWindow, generateKey: @escaping () -> Void) async {
        let host = t.value
        guard let config = await AppContext.shared.registry.effectiveConfig(for: t) else {
            await tell(L("无法读取 \(host) 的 SSH 配置"), L("ssh -G 没有成功。"), style: .warning, in: window)
            return
        }
        let key = KeyLogin.publicKey(identityFiles: config.identityFiles, home: home) {
            try? String(contentsOfFile: $0, encoding: .utf8)
        }
        func short(_ p: String) -> String { p.replacingOccurrences(of: home, with: "~", options: .anchored) }
        guard let key else {
            // The host's config names its own key (IdentityFile): making id_ed25519 would not help.
            let named = config.identityFiles.filter { !$0.hasPrefix("~/.ssh/id_") }
            if !named.isEmpty {
                await tell(L("找不到 \(host) 要用的密钥"),
                           L("这台主机的 SSH 配置指定的密钥没有对应的公钥文件：") + "\n"
                           + named.map { short(KeyLogin.expand($0, home: home)) + ".pub" }.joined(separator: "\n"),
                           style: .warning, in: window)
                return
            }
            let a = NSAlert()
            a.messageText = L("这台 Mac 还没有 SSH 密钥")
            a.informativeText = L("先生成一把：在新的本机标签里运行 ssh-keygen -t ed25519，按提示回车即可（口令可以留空）。生成后再选一次“以后免密登录…”。")
            a.addButton(withTitle: L("生成密钥…"))
            a.addButton(withTitle: L("取消"))
            if await ask(a, in: window) == 0 { generateKey() }
            return
        }
        let shown = short(key.path)
        let identity = short(String(key.path.dropLast(4)))
        let a = NSAlert()
        a.messageText = L("以后免密登录 \(host)")
        a.informativeText = L("把这台 Mac 的公钥加到 \(host) 上，以后连接用密钥登录，不再问密码。")
            + "\n\n" + (key.comment.isEmpty ? L("公钥：\(shown)") : L("公钥：\(shown)（\(key.comment)）"))
            + "\n\n" + L("服务器上：在 ~/.ssh/authorized_keys 末尾加一行，已有这把钥匙时不加；~/.ssh 不存在时创建（权限 700），新建的文件权限为 600，已有文件的权限不变。")
        a.addButton(withTitle: L("添加"))
        a.addButton(withTitle: L("取消"))
        guard await ask(a, in: window) == 0 else { return }

        let put = await put(key, on: t)
        if let why = put.why {
            await tell(L("没能把公钥加到 \(host)"), why, style: .warning, in: window)
            return
        }
        let v = put.login
        if v.status == 0 {
            await tell(L("完成"), (put.said == "present" ? L("这把钥匙原来就在 \(host) 上。") + "\n" : "")
                       + L("以后连接 \(host) 用 \(identity) 登录，不再问密码。"), in: window)
        } else {
            await tell(L("公钥已经加到 \(host)，但用它登录没有成功"),
                       (Self.lastLine(v.stderr).map { "ssh: \($0)\n\n" } ?? "")
                       + L("常见原因：服务器不允许公钥登录、AuthorizedKeysFile 设在别处、~/.ssh 的权限过宽、钥匙有口令而没有存进钥匙串，或者经跳板机而跳板机还要密码。"),
                       style: .warning, in: window)
        }
    }

    /// Over the connection that there is; `login`: the first by that key.
    private static func put(_ key: KeyLogin.PublicKey, on t: SSHTarget) async -> (said: String, why: String?, login: SSHRunResult) {
        let host = t.value, r = await ProcessSSHRunner().run(SSHCommandLine.exec(t, controlPath: AppContext.shared.controlPath, command: KeyLogin.installCommand(key)))
        let said = KeyLogin.installAnswer(r.stdout)
        appLog.info("key login \(host, privacy: .public): install status \(r.status) “\(said, privacy: .public)” \(r.stderr.suffix(200), privacy: .public)")
        guard r.status == 0, said == "added" || said == "present" else {
            return (said, r.status == 255 ? L("没有连接到 \(host)。先连上这台主机再试。") : Self.lastLine(r.stderr) ?? L("退出状态 \(r.status)"), r)
        }
        let v = await ProcessSSHRunner().run(Invocation(SSHCommandLine.sshPath, KeyLogin.verifyArguments(t)))
        appLog.info("key login \(host, privacy: .public): verify status \(v.status) \(v.stderr.suffix(200), privacy: .public)")
        if v.status == 0 { done.insert(host) }
        return (said, nil, v)
    }

    /// For a page, where it was asked for already; says why not.
    static func put(on t: SSHTarget) async -> String? {
        guard let c = await AppContext.shared.registry.effectiveConfig(for: t) else { return L("无法读取 \(t.value) 的 SSH 配置") }
        guard let key = KeyLogin.publicKey(identityFiles: c.identityFiles, home: home, read: { try? String(contentsOfFile: $0, encoding: .utf8) }) else { return L("这台 Mac 还没有 SSH 密钥") }
        let p = await put(key, on: t)
        return p.why ?? (p.login.status == 0 ? nil : L("公钥已经加到 \(t.value)，但用它登录没有成功"))
    }

    private static func lastLine(_ s: String) -> String? {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
    }
}

/// A line under a tab's terminal offering one thing to do: after a login that asked for a
/// password (§5.4), after `rz` / `sz` was not found (§6.6).
final class HintBar: SolidView {
    var onGo: (() -> Void)?
    var onClose: (() -> Void)?
    var onNeverAgain: (() -> Void)?

    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let go = NSButton(title: "", target: nil, action: nil)
    private let never = NSButton(title: L("不再提示"), target: nil, action: nil)

    /// The login hint.
    static func keyLogin() -> HintBar {
        let b = HintBar(frame: .zero)
        b.set(symbol: "key", text: L("这次登录输入了密码。"), go: L("以后免密登录…"), never: true)
        return b
    }

    /// Says for a moment that a clicked path is not there; nil: no more. Over the terminal's
    /// last rows: a terminal made smaller would have the program in it draw everything again.
    static func notFound(_ path: String?, in view: NSView) {
        notFoundBar(in: view)?.removeFromSuperview()
        guard let path else { return }
        let b = HintBar(frame: .zero)
        b.identifier = notFoundID
        b.set(symbol: "questionmark.folder", text: L("找不到 \(path)"), go: "", never: false)
        b.onClose = { [weak b] in b?.removeFromSuperview() }
        b.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(b)
        NSLayoutConstraint.activate([
            b.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            b.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            b.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak b] in MainActor.assumeIsolated { b?.removeFromSuperview() } }
    }
    static func notFoundBar(in view: NSView) -> HintBar? { view.subviews.lazy.compactMap { $0 as? HintBar }.first { $0.identifier == notFoundID } }
    private static let notFoundID = NSUserInterfaceItemIdentifier("notFound")

    func set(symbol: String, text: String, go title: String, never: Bool) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        label.stringValue = text
        label.toolTip = text
        go.title = title
        go.isHidden = title.isEmpty
        self.never.isHidden = !never
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        color = { $0.chrome }
        icon.contentTintColor = .secondaryLabelColor
        label.font = Fonts.ui
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        go.target = self
        go.action = #selector(goAhead)
        never.target = self
        never.action = #selector(neverAgain)
        for b in [go, never] { b.controlSize = .small; b.bezelStyle = .rounded }
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: L("关闭")) ?? NSImage(),
                             target: self, action: #selector(closeHint))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [icon, label, spacer, never, go, close])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let top = SeparatorLine(vertical: false)
        addSubview(top)
        addSubview(stack)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor),
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: top.bottomAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func paletteChanged() {
        super.paletteChanged()
        label.textColor = Palette.current.text
    }

    @objc private func goAhead() { onGo?() }
    @objc private func closeHint() { onClose?() }
    @objc private func neverAgain() { onNeverAgain?() }
}
