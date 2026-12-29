import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import UserNotifications

/// Per-host settings: auto-attach command and remote LANG.
@MainActor
enum SessionSettingsSheet {
    static func present(alias: String, in window: NSWindow, onSave: @escaping () -> Void) {
        let store = AppContext.shared.settings
        var s = store.hostSettings(for: alias)

        let command = NSTextField(string: s.remoteCommand ?? "")
        command.placeholderString = L("留空为普通登录 shell，例如 tmux new -A -s main")
        let lang = NSTextField(string: s.remoteLang ?? "")
        lang.placeholderString = L("留空则不发送")
        // §5.12: other addresses of the same machine, tried when connecting.
        let alternates = NSTextField(string: s.alternates.joined(separator: " "))
        alternates.placeholderString = L("例如 192.168.1.20 nas.example.com:2222")
        for f in [command, lang, alternates] { f.widthAnchor.constraint(equalToConstant: 320).isActive = true }
        // tmux integration (§15): the session's windows become tabs; replaces the command.
        let tmux = NSButton(checkboxWithTitle: L("用 tmux 集成接入，会话名："), target: nil, action: nil)
        tmux.state = s.tmuxSession == nil ? .off : .on
        let tmuxName = NSTextField(string: s.tmuxSession ?? "main")
        tmuxName.widthAnchor.constraint(equalToConstant: 120).isActive = true
        // §23.7: a tmux session is kept by tmux.
        let keeps = NSButton(checkboxWithTitle: L("断线后程序继续运行"), target: nil, action: nil)
        keeps.state = s.keepsRunning ? .on : .off
        keeps.toolTip = L("断网、合上 Mac 或退出 carTerm，标签页里的程序在服务器上接着运行，重新连上后接着用")
        let red = AppContext.shared.target(for: alias).map(AgentService.shared.isProduction) ?? false
        let direct = NSButton(checkboxWithTitle: L("手机和网页直接连这台服务器"), target: nil, action: nil)
        direct.state = s.webDirect ? .on : .off
        direct.isEnabled = !red || s.webDirect
        direct.toolTip = red ? L("标记为红色的主机在手机和网页上只能看") : L("不经过这台 Mac，Mac 关着也能用。服务器上要有 Tailscale，设备在 设置 ▸ 网页访问 里配对")
        let sync = ControlAction { command.isEnabled = tmux.state == .off; tmuxName.isEnabled = tmux.state == .on; keeps.isEnabled = tmux.state == .off }
        tmux.target = sync
        tmux.action = #selector(ControlAction.run)
        sync.run()
        let tmuxRow = NSStackView(views: [tmux, tmuxName])
        tmuxRow.spacing = 4

        let note = NSTextField(wrappingLabelWithString:
            L("设置在下次连接时生效。若服务器经 PAM 设置了默认 locale（如 Debian 的 /etc/default/locale），以服务器为准。")
            + "\n" + L("备用地址：同一台机器的其他地址，空格分隔，可带端口。连接时先试主地址，连不上再依次用能连上的备用地址；主机指纹按主地址核对。")
            + "\n" + L("密码存在这台 Mac 的登录钥匙串里，连接时自动填上。"))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.preferredMaxLayoutWidth = 420

        let password = PasswordRow(name: alias, width: 320)
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L("自动执行命令：")), command],
            [NSGridCell.emptyContentView, tmuxRow],
            [NSGridCell.emptyContentView, keeps],
            [NSGridCell.emptyContentView, direct],
            [NSTextField(labelWithString: L("远端 LANG：")), lang],
            [NSTextField(labelWithString: L("备用地址：")), alternates],
            [NSTextField(labelWithString: L("密码：")), password],
        ])
        // A container is entered without logging in.
        if alias.hasPrefix(ContainerRef.namePrefix) { for i in [2, 3, 6] { grid.row(at: i).isHidden = true } }
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        let stack = NSStackView(views: [grid, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 440, height: stack.fittingSize.height)

        let alert = NSAlert()
        alert.messageText = L("会话设置：\(alias)")
        alert.accessoryView = stack
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("取消"))
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            let cmd = command.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let l = lang.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let session = tmuxName.stringValue.trimmingCharacters(in: .whitespaces)
            _ = sync
            s.tmuxSession = tmux.state == .on && TmuxCommand.isValidSessionName(session) ? session : nil
            s.remoteCommand = cmd.isEmpty ? nil : cmd
            s.remoteLang = l.isEmpty ? nil : l
            let parsed = HostAddress.parseList(alternates.stringValue)
            s.alternates = parsed.addresses.map(\.description)
            let was = ServerPrograms.Wants(keeps: s.keepsRunning, direct: s.webDirect), now = ServerPrograms.Wants(keeps: keeps.state == .on, direct: direct.state == .on)
            // Off at once, on when that has been asked.
            let still = ServerPrograms.Wants(keeps: was.keeps && now.keeps, direct: was.direct && now.direct)
            (s.keepsRunning, s.webDirect) = (still.keeps, still.direct)
            store.setHostSettings(s, for: alias)
            onSave()
            if now == still {
                if still != was { ServerPrograms.shared.switchedOff(now, alias, in: window) }
            } else {
                ServerPrograms.shared.mayInstall(now, was: was, on: alias, in: window) { yes in
                    guard yes else { return }
                    var s = store.hostSettings(for: alias)
                    (s.keepsRunning, s.webDirect) = (now.keeps, now.direct)
                    store.setHostSettings(s, for: alias)
                    ServerPrograms.shared.switchedOn(now, was: was, alias, in: window)
                }
            }
            do throws(PasswordStore.Problem) { try password.save(as: alias) } catch {
                let a = NSAlert()
                a.messageText = L("密码没有存下")
                a.informativeText = error.description
                a.beginSheetModal(for: window)
            }
            // What could not be read as an address is not kept: say which.
            if !parsed.invalid.isEmpty {
                let a = NSAlert()
                a.messageText = L("这些备用地址无效，没有保存")
                a.informativeText = parsed.invalid.joined(separator: "  ")
                a.beginSheetModal(for: window)
            }
        }
    }
}

/// A control's action as a closure (the control does not retain its target: keep this alive).
@MainActor
final class ControlAction: NSObject {
    private let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
    @objc func run() { block() }
}

/// carTerm ▸ 设置…: font, size, theme, Option key, tab behaviour. Applied live.
@MainActor
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    /// 语言 (§9.8): applies at the next launch.
    private let languagePopup = NSPopUpButton()
    private let fontPopup = NSPopUpButton()
    /// Chinese font (§4.4); items carry the family name, "" = none.
    private let cjkPopup = NSPopUpButton()
    private let sizeField = NSTextField()
    private let sizeStepper = NSStepper()
    private let ligatures = NSButton(checkboxWithTitle: L("连字（->、!= 这样的符号连成一个）"), target: nil, action: nil)
    private let themePopup = NSPopUpButton()
    private let cursorPopup = NSPopUpButton()
    private let cursorBlink = NSButton(checkboxWithTitle: L("闪烁"), target: nil, action: nil)
    static let cursorChoices: [(TerminalConfig.CursorShape, String)] = [(.block, L("方块")), (.bar, L("竖线")), (.underline, L("下划线"))]
    private let bellSound = NSButton(checkboxWithTitle: L("程序响铃时发出提示音"), target: nil, action: nil)
    /// Titles say the MB, items carry them.
    private let historyPopup = NSPopUpButton()
    private static let historyChoices = [10, 50, 100, 250, 500]
    /// Links whose app opens without asking (§13 终端里的链接); the row is there when there are any.
    private let schemes = NSTextField(labelWithString: "")
    private let schemesReset = NSButton(title: L("恢复询问"), target: nil, action: nil)
    private var schemesRow: (grid: NSGridView, row: Int, page: NSTabViewItem)?
    private let optionPopup = NSPopUpButton()
    private let pastePopup = NSPopUpButton()
    static let themeChoices: [(String, String)] = [(TerminalTheme.automaticID, L("carTerm（跟随系统外观）"))]
        + TerminalTheme.builtIn.map { ($0.id, $0.name) }
    static let pasteChoices: [(TerminalConfig.PasteProtection, String)] = [
        (.unsafe, L("可能直接执行时（推荐）")), (.multiline, L("总是")), (.off, L("从不")),
    ]
    private let closeOnExit = NSButton(checkboxWithTitle: L("ssh 正常退出（exit）时自动关闭标签页"), target: nil, action: nil)
    private let copyOnSelect = NSButton(checkboxWithTitle: L("选中文字即复制到剪贴板"), target: nil, action: nil)
    private let rightClickPaste = NSButton(checkboxWithTitle: L("右键粘贴"), target: nil, action: nil)
    private let swipeTabs = NSButton(checkboxWithTitle: L("触控板双指左右滑动切换标签页"), target: nil, action: nil)
    private let mouseAppsScroll = NSButton(checkboxWithTitle: L("横向滑动交给开启鼠标的程序（例如 vim 横向滚动长行）"), target: nil, action: nil)
    private let confirmClose = NSButton(checkboxWithTitle: L("有程序在跑时，退出前先确认"), target: nil, action: nil)
    private let notifyLong = NSButton(checkboxWithTitle: L("命令运行超过"), target: nil, action: nil)
    private let notifyAfter = NSPopUpButton()
    private var notifyRow: NSStackView?
    private let openLocal = NSButton(checkboxWithTitle: L("启动时打开本地终端"), target: nil, action: nil)
    private let keepPrograms = NSButton(checkboxWithTitle: L("退出时可以让正在运行的程序留在后台"), target: nil, action: nil)
    private let restoreTabs = NSButton(checkboxWithTitle: L("启动时恢复上次退出时的窗口和标签"), target: nil, action: nil)
    private let editorConveniences = NSButton(checkboxWithTitle: L("打开远程文件时使用临时编辑器设置（vim 行号、语法高亮、鼠标等；不改服务器上的配置）"), target: nil, action: nil)
    private let agentEnabled = NSButton(checkboxWithTitle: L("允许本地终端中的程序通过 carTerm 操作远程主机"), target: nil, action: nil)
    private let agentConfirm = NSPopUpButton()
    private let agentSetup = NSButton(title: L("接入 agent…"), target: nil, action: nil)
    static let agentConfirmChoices: [(String, String)] = [("production", L("仅红色标记的主机需要确认")), ("all", L("所有写入与命令都需要确认")), ("never", L("不需要确认"))]
    private let outputHighlighting = NSButton(checkboxWithTitle: L("按内容给输出着色（错误、警告、权限、数字、日期、路径等，参照 WindTerm）"), target: nil, action: nil)
    private let highlightFullScreen = NSButton(checkboxWithTitle: L("在全屏程序（tmux、vim 等）中也着色"), target: nil, action: nil)
    private let lineGutter = NSButton(checkboxWithTitle: L("终端左侧显示时间戳与行号"), target: nil, action: nil)
    private let settingsFiles = NSButton(checkboxWithTitle: L("保存为文本文件，可以放进 git"), target: nil, action: nil)
    private let editFiles = NSButton(title: L("编辑"), target: nil, action: nil)
    private let filesNote = NSTextField(wrappingLabelWithString: "")
    private let autoUpdate = NSButton(checkboxWithTitle: L("自动更新：在后台下载，退出 carTerm 时安装"), target: nil, action: nil)
    /// ssh:// links of other apps (§13 与系统配合): macOS keeps who opens them.
    private let sshLinks = NSButton(checkboxWithTitle: L("用 carTerm 打开"), target: nil, action: nil)
    private let stopContainers = NSButton(checkboxWithTitle: L("关闭容器的最后一个标签页时，停止由 carTerm 启动的容器"), target: nil, action: nil)
    private let serverLoad = NSButton(checkboxWithTitle: L("显示服务器负载（CPU、内存）"), target: nil, action: nil)
    /// Files (§6.4): the download folder and the per-suffix open rules.
    private let downloadPath = NSTextField(labelWithString: "")
    private let downloadChoose = NSButton(title: L("选择…"), target: nil, action: nil)
    private let downloadReset = NSButton(title: L("恢复默认"), target: nil, action: nil)
    private let openRulesButton = NSButton(title: L("按后缀设置打开方式…"), target: nil, action: nil)
    private let previewLimit = NSTextField()
    private let separateTransfers = NSButton(checkboxWithTitle: L("传输使用独立连接（需免密登录；下载更快，但链路跑满时终端仍会变慢）"), target: nil, action: nil)
    private let useRsync = NSButton(checkboxWithTitle: L("服务器有 rsync 时用 rsync 传输（只传有变化的部分）"), target: nil, action: nil)
    private let gitMarks = NSButton(checkboxWithTitle: L("在文件列表里显示 git 状态"), target: nil, action: nil)

    private static let optionChoices: [(String, String)] = [
        ("false", L("关闭（Option 输入特殊字符）")), ("true", L("两侧 Option 都作 Alt")),
        ("left", L("仅左侧 Option 作 Alt")), ("right", L("仅右侧 Option 作 Alt")),
    ]

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        DemoMode.keepOutOfTiling(w)
        w.title = L("设置")
        w.isReleasedWhenClosed = false
        super.init(window: w)
        build()
        load()
        w.delegate = self
        w.center()
        // ⌃⌘L switches the column too; keep the box in step so a
        // later change here does not switch it back.
        NotificationCenter.default.addObserver(forName: AppContext.gutterSettingDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lineGutter.state = AppContext.shared.settings.preferences.showLineGutter ? .on : .off
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        for l in AppLanguage.allCases { languagePopup.addItem(withTitle: l.title) }
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)
        languagePopup.toolTip = L("重启 carTerm 后生效")
        fontPopup.addItem(withTitle: L("默认（JetBrains Mono）"))
        fontPopup.menu?.addItem(.separator())
        for f in Self.monospacedFamilies() { fontPopup.addItem(withTitle: f) }
        cjkPopup.toolTip = L("终端字体缺少的中文字符用这个字体显示（粗体用它的粗体）。只列出字库完整的中文字体。")
        fillCJKPopup(families: [], selected: AppContext.shared.settings.preferences.cjkFontFamily)
        Task.detached {
            let list = TerminalFonts.completeCJKFamilies()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.fillCJKPopup(families: list, selected: AppContext.shared.settings.preferences.cjkFontFamily)
            }
        }

        sizeField.formatter = {
            let n = NumberFormatter(); n.minimum = 6; n.maximum = 72; n.maximumFractionDigits = 1; return n
        }()
        sizeField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        sizeStepper.minValue = 6; sizeStepper.maxValue = 72; sizeStepper.increment = 1
        let sizeRow = NSStackView(views: [sizeField, sizeStepper, NSTextField(labelWithString: "pt")])

        cursorBlink.toolTip = L("程序自己指定光标的样子时（例如 vim 的插入模式）以程序为准。")
        for (_, title) in Self.cursorChoices { cursorPopup.addItem(withTitle: title) }
        let cursorRow = NSStackView(views: [cursorPopup, cursorBlink])
        bellSound.toolTip = L("关掉后不响，标签上照样标出来。")
        historyPopup.toolTip = L("屏幕上方保留多少输出，每个终端各算各的。行数按 130 列估算，终端越宽行数越少。")
        historyPopup.target = self; historyPopup.action = #selector(changed)
        let historyNote = NSTextField(labelWithString: L("之后打开的终端生效"))
        historyNote.textColor = .secondaryLabelColor
        let historyRow = NSStackView(views: [historyPopup, historyNote])
        schemes.lineBreakMode = .byTruncatingTail
        schemes.widthAnchor.constraint(lessThanOrEqualToConstant: 320).isActive = true
        schemesReset.target = self; schemesReset.action = #selector(askAgain)
        schemesReset.controlSize = .small
        let schemesLine = NSStackView(views: [schemes, schemesReset])

        for (_, title) in Self.themeChoices { themePopup.addItem(withTitle: title) }
        for (_, title) in Self.optionChoices { optionPopup.addItem(withTitle: title) }
        for (_, title) in Self.pasteChoices { pastePopup.addItem(withTitle: title) }
        pastePopup.toolTip = L("“可能直接执行时”：文本含换行、且当前程序没有开启 bracketed paste（换行会被当作回车直接执行）时询问。")

        for (_, title) in Self.agentConfirmChoices { agentConfirm.addItem(withTitle: title) }
        agentEnabled.toolTip = L("在 carTerm 本地标签里启动的程序（例如 Claude Code，经 MCP：CarTerm --mcp）可以通过已建立的连接在远程主机上执行命令、读写文件，并打开标签页或文件。")
        for c in [fontPopup, cjkPopup, themePopup, cursorPopup, optionPopup, pastePopup, agentConfirm] as [NSControl] { c.target = self; c.action = #selector(changed) }
        agentSetup.target = self; agentSetup.action = #selector(showAgentSetup)
        agentSetup.toolTip = L("把 carTerm 添加到 Claude Code、Codex 等 agent")
        downloadPath.lineBreakMode = .byTruncatingMiddle
        downloadPath.textColor = .secondaryLabelColor
        downloadPath.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        downloadPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        downloadChoose.target = self; downloadChoose.action = #selector(chooseDownloadFolder)
        downloadReset.target = self; downloadReset.action = #selector(resetDownloadFolder)
        openRulesButton.target = self; openRulesButton.action = #selector(showOpenRules)
        openRulesButton.toolTip = L("例如让 .md 文件双击后用本机的默认应用打开。没有设置的后缀：文本用终端编辑器，图片、PDF 等用本机默认应用。")
        let downloadRow = NSStackView(views: [NSTextField(labelWithString: L("下载到")), downloadPath, downloadChoose, downloadReset])
        previewLimit.formatter = { let n = NumberFormatter(); n.minimum = 1; n.maximum = 10_000; n.maximumFractionDigits = 0; return n }()
        previewLimit.widthAnchor.constraint(equalToConstant: 64).isActive = true
        previewLimit.target = self; previewLimit.action = #selector(changed)
        previewLimit.toolTip = L("按空格预览远程文件时要先下载；超过这个大小的文件不下载、不预览。本机文件不受限制。")
        let previewRow = NSStackView(views: [NSTextField(labelWithString: L("远程文件预览上限")), previewLimit, NSTextField(labelWithString: "MB")])
        sizeField.target = self; sizeField.action = #selector(sizeFieldChanged)
        sizeStepper.target = self; sizeStepper.action = #selector(stepperChanged)
        swipeTabs.toolTip = L("在终端或标签栏上左右滑动，切换这一区域的标签；上下滚动不受影响。")
        mouseAppsScroll.toolTip = L("程序开了鼠标上报时（vim mouse=a、htop、Claude Code 等），终端上的横向滑动发给程序、不切换标签。多数这类程序不用横向滚动，所以默认关；在标签栏上滑动总是切换标签。")
        outputHighlighting.toolTip = L("只给程序没有自己上色的普通文字着色；vim、htop 等全屏程序和大量输出不着色。")
        separateTransfers.toolTip = L("下载更快，但链路跑满时终端仍会变慢。没有终端可以输入口令，所以需要公钥或 ssh-agent 免密登录。")
        editorConveniences.toolTip = L("只在这次编辑中有效，不改服务器上的 vim、nano 配置。")
        gitMarks.toolTip = L("面板显示的目录在 git 仓库里时，名字后面标出改动（M）、新增（A）、未跟踪（U）等。关掉后只有打开 Git 面板才运行 git。")
        useRsync.toolTip = L("没变的文件跳过，变了的只传差异，中断后接着传。服务器上没有 rsync 时自动改用 SFTP；容器总是用 SFTP。")
        for s in CommandWatch.thresholdChoices { notifyAfter.addItem(withTitle: s < 60 ? L("\(s) 秒") : L("\(s / 60) 分钟")) }
        notifyAfter.target = self; notifyAfter.action = #selector(changed)
        notifyLong.toolTip = L("标签在后台、窗口不在最前或 carTerm 不在前台时，命令结束后发一条系统通知；点通知回到那个标签。")
        let notifyRow = NSStackView(views: [notifyLong, notifyAfter, NSTextField(labelWithString: L("后结束时通知"))])
        notifyRow.spacing = 6
        self.notifyRow = notifyRow
        keepPrograms.toolTip = L("打开后，有程序在跑时按 ⌘Q 会问要不要留下它们。留下的继续运行，下次打开 carTerm 时，标签页连同这段时间的输出一起回来。注销或关机时，它们会结束。")
        restoreTabs.toolTip = L("每个标签回到原来的主机和目录（远程标签会重新连接），分屏布局不变。正在运行的命令不会重新运行。")
        openLocal.toolTip = L("新窗口先打开一个本地终端；启动时恢复了上次的标签就不再另开。")
        for b in [ligatures, cursorBlink, bellSound, keepPrograms, restoreTabs, notifyLong, closeOnExit, copyOnSelect, rightClickPaste, swipeTabs, mouseAppsScroll, confirmClose, gitMarks, separateTransfers, useRsync, openLocal, serverLoad, editorConveniences, agentEnabled, outputHighlighting, highlightFullScreen, lineGutter, stopContainers, autoUpdate] { b.target = self; b.action = #selector(changed) }

        sshLinks.target = self; sshLinks.action = #selector(sshLinksChanged)
        sshLinks.toolTip = L("网页和其他应用里的 ssh:// 链接交给 carTerm，连接前会先问你。取消后交还给系统的“终端”。")
        settingsFiles.target = self; settingsFiles.action = #selector(settingsFilesChanged)
        settingsFiles.toolTip = L("在这里改和直接改文件都立刻生效，文件里只写和默认不同的。换台 Mac 时把文件放到同一个位置，carTerm 会自己用上。")
        editFiles.target = self; editFiles.action = #selector(editSettingsFiles)
        let filesHelp = NSButton(title: "", target: self, action: #selector(showFilesReference))
        filesHelp.bezelStyle = .helpButton
        filesHelp.toolTip = L("文件里可以写什么")
        filesNote.font = .systemFont(ofSize: 11)
        filesNote.maximumNumberOfLines = 2
        filesNote.widthAnchor.constraint(equalToConstant: 420).isActive = true
        let filesRow = NSStackView(views: [settingsFiles, editFiles, filesHelp])
        NotificationCenter.default.addObserver(forName: SettingsFiles.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load(); self?.shortcuts.reload() }
        }

        // One page per kind of setting (technical-design.md §16.1), as macOS settings windows do.
        func page(_ title: String, _ symbol: String, _ rows: [[NSView]]) -> NSTabViewItem {
            let grid = NSGridView(views: rows)
            grid.column(at: 0).xPlacement = .trailing
            grid.rowAlignment = .firstBaseline
            grid.rowSpacing = 10
            grid.translatesAutoresizingMaskIntoConstraints = false
            let v = NSView()
            v.addSubview(grid)
            NSLayoutConstraint.activate([
                grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 22),
                grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
                grid.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -24),
                // At least this far from the bottom: while the window slides from one page's
                // height to another's, the page is taller than its content.
                grid.bottomAnchor.constraint(lessThanOrEqualTo: v.bottomAnchor, constant: -22),
            ])
            let c = NSViewController()
            c.view = v
            let fit = v.fittingSize
            c.preferredContentSize = NSSize(width: fit.width, height: fit.height)
            return item(title, symbol, c)
        }
        let tabs = SettingsTabs()
        // The page's size is kept by the tab controller, which resizes the window itself,
        // animated; a preferred size left on the page would make AppKit jump there first.
        func item(_ title: String, _ symbol: String, _ c: NSViewController) -> NSTabViewItem {
            let i = NSTabViewItem(viewController: c)
            i.label = title
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            _ = c.view
            tabs.sizes[i] = c.preferredContentSize
            c.preferredContentSize = .zero
            return i
        }
        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        let none = NSGridCell.emptyContentView
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(page(L("通用"), "gearshape", [
            [label(L("语言：")), languagePopup],
            [label(L("标签页：")), closeOnExit],
            [none, confirmClose],
        ] + (KeptPrograms.shared.canStay ? [[none, keepPrograms]] : []) + [
            [none, restoreTabs],
            [none, openLocal],
            [label(L("通知：")), notifyRow ?? NSView()],
            [label(L("ssh:// 链接：")), sshLinks],
            [label(L("容器：")), stopContainers],
            [label(L("设置文件：")), filesRow],
            [none, filesNote],
        ] + (AppContext.shared.updater != nil ? [[label(L("更新：")), autoUpdate]] : [])))
        tabs.addTabViewItem(page(L("外观"), "paintpalette", [
            [label(L("字体：")), fontPopup],
            [label(L("中文字体：")), cjkPopup],
            [label(L("字号：")), sizeRow],
            [none, ligatures],
            [label(L("配色：")), themePopup],
            [label(L("光标：")), cursorRow],
            [label(L("输出：")), outputHighlighting],
            [none, highlightFullScreen],
            [none, lineGutter],
            [label(L("标签栏：")), serverLoad],
        ]))
        tabs.addTabViewItem(item(L("配置方案"), "square.stack.3d.up", profilesPane))
        let terminal = page(L("终端"), "terminal", [
            [label(L("Option 键：")), optionPopup],
            [label(L("鼠标：")), copyOnSelect],
            [none, rightClickPaste],
            [label(L("粘贴多行文本前确认：")), pastePopup],
            [label(L("触控板：")), swipeTabs],
            [none, mouseAppsScroll],
            [label(L("响铃：")), bellSound],
            [label(L("历史：")), historyRow],
            [label(L("链接：")), schemesLine],
        ])
        tabs.addTabViewItem(terminal)
        if let grid = terminal.viewController?.view.subviews.first as? NSGridView { schemesRow = (grid, grid.numberOfRows - 1, terminal) }
        tabs.addTabViewItem(page(L("文件"), "folder", [
            [label(L("下载：")), downloadRow],
            [label(L("打开：")), openRulesButton],
            [none, previewRow],
            [none, editorConveniences],
            [label(L("Git：")), gitMarks],
            [label(L("传输：")), useRsync],
            [none, separateTransfers],
        ]))
        shortcuts = ShortcutsPane()
        tabs.addTabViewItem(item(L("快捷键"), "keyboard", shortcuts))
        tabs.addTabViewItem(page(L("本地程序"), "cpu", [
            [label(L("本地程序：")), agentEnabled],
            [none, agentConfirm],
            [none, agentSetup],
        ]))
        tabs.addTabViewItem(item(L("网页访问"), "iphone", WebAccessPane()))
        self.tabs = tabs
        tabs.useOneWidth()
        window?.contentViewController = tabs
        // Opens where it was left.
        var last = UserDefaults.standard.integer(forKey: "settingsTab")
        #if DEBUG
        if UserDefaults.standard.string(forKey: "selfTest") != nil { last = 0 }
        #endif
        if last > 0, last < tabs.tabViewItems.count { tabs.selectedTabViewItemIndex = last }
        tabs.fitWindow(animated: false)
    }

    /// The pages; "快捷键" among them.
    private var tabs: SettingsTabs?
    private(set) var shortcuts = ShortcutsPane()
    private(set) var profilesPane = ProfilesPane()

    /// Shows a page by its position (self-tests and "open at shortcuts").
    func selectTab(_ index: Int) {
        guard let tabs, index >= 0, index < tabs.tabViewItems.count else { return }
        tabs.selectedTabViewItemIndex = index
    }

    #if DEBUG
    var pageForTests: String { tabs.map { $0.tabViewItems[$0.selectedTabViewItemIndex].label } ?? "-" }
    #endif
    func showShortcuts() { selectTab(tabTitles.firstIndex(of: L("快捷键")) ?? 0) }

    var tabTitles: [String] { tabs?.tabViewItems.map(\.label) ?? [] }

    /// Remembers the page for next time.
    func windowWillClose(_ notification: Notification) {
        #if DEBUG
        // Self-tests share the author's defaults: they leave no trace there.
        if UserDefaults.standard.string(forKey: "selfTest") != nil { return }
        #endif
        if let tabs { UserDefaults.standard.set(tabs.selectedTabViewItemIndex, forKey: "settingsTab") }
    }

    private func load() {
        languagePopup.selectItem(at: AppLanguage.allCases.firstIndex(of: AppLanguage.chosen) ?? 0)
        let p = AppContext.shared.settings.preferences
        if let f = p.fontFamily, fontPopup.itemTitles.contains(f) { fontPopup.selectItem(withTitle: f) } else { fontPopup.selectItem(at: 0) }
        sizeField.doubleValue = p.fontSize
        sizeStepper.doubleValue = p.fontSize
        ligatures.state = p.ligatures ? .on : .off
        themePopup.selectItem(at: Self.themeChoices.firstIndex { $0.0 == p.themeID } ?? 0)
        cursorPopup.selectItem(at: Self.cursorChoices.firstIndex { $0.0.rawValue == p.cursorShape } ?? 0)
        cursorBlink.state = p.cursorBlink ? .on : .off
        bellSound.state = p.bellSound ? .on : .off
        historyPopup.removeAllItems()
        for mb in Set(Self.historyChoices + [p.historyMB]).sorted() {
            historyPopup.addItem(withTitle: Self.historyTitle(mb))
            historyPopup.lastItem?.tag = mb
        }
        historyPopup.selectItem(withTag: p.historyMB)
        showSchemes()
        optionPopup.selectItem(at: Self.optionChoices.firstIndex { $0.0 == p.optionAsAlt } ?? 0)
        closeOnExit.state = p.closeTabOnCleanExit ? .on : .off
        copyOnSelect.state = p.copyOnSelect ? .on : .off
        rightClickPaste.state = p.rightClickPaste ? .on : .off
        swipeTabs.state = p.swipeBetweenTabs ? .on : .off
        mouseAppsScroll.state = p.horizontalScrollToMouseApps ? .on : .off
        mouseAppsScroll.isEnabled = p.swipeBetweenTabs
        notifyLong.state = p.notifyLongCommands ? .on : .off
        notifyAfter.selectItem(at: CommandWatch.thresholdChoices.firstIndex(of: p.longCommandSeconds) ?? 1)
        notifyAfter.isEnabled = p.notifyLongCommands
        pastePopup.selectItem(at: Self.pasteChoices.firstIndex { $0.0.rawValue == p.pasteProtection } ?? 0)
        confirmClose.state = p.confirmCloseRunning ? .on : .off
        openLocal.state = p.openLocalOnLaunch ? .on : .off
        keepPrograms.state = p.keepProgramsOnQuit ? .on : .off
        restoreTabs.state = p.restoreWorkspace ? .on : .off
        serverLoad.state = p.showServerLoad ? .on : .off
        outputHighlighting.state = p.outputHighlighting ? .on : .off
        highlightFullScreen.state = p.highlightFullScreen ? .on : .off
        lineGutter.state = p.showLineGutter ? .on : .off
        stopContainers.state = p.stopStartedContainers ? .on : .off
        sshLinks.state = AppDelegate.opensSSHLinks ? .on : .off
        autoUpdate.state = AppContext.shared.updater?.isAutomatic == true ? .on : .off
        highlightFullScreen.isEnabled = p.outputHighlighting
        editorConveniences.state = p.editorConveniences ? .on : .off
        agentEnabled.state = p.agentEnabled ? .on : .off
        agentConfirm.selectItem(at: Self.agentConfirmChoices.firstIndex { $0.0 == p.agentConfirm } ?? 0)
        separateTransfers.state = p.separateTransferConnection ? .on : .off
        useRsync.state = p.useRsync ? .on : .off
        gitMarks.state = p.gitMarks ? .on : .off
        previewLimit.integerValue = p.previewMaxMB
        updateDownloadRow()
        let files = SettingsFiles.shared
        settingsFiles.state = files.isOn ? .on : .off
        editFiles.isEnabled = files.isOn
        let more = files.problems.count - 2
        filesNote.stringValue = files.problems.isEmpty ? L("~/.config/carterm 里的 settings.json（设置）和 hosts.json（连接）")
            : files.problems.prefix(2).joined(separator: "\n") + (more > 0 ? L("（还有 \(more) 处）") : "")
        filesNote.toolTip = files.problems.isEmpty ? nil : files.problems.joined(separator: "\n")
        filesNote.textColor = files.problems.isEmpty ? .secondaryLabelColor : .systemRed
    }

    static func historyTitle(_ mb: Int) -> String {
        let rows = Double(mb * TerminalConfig.historyRowsPerMB), ten = pow(10, floor(log10(max(rows, 1))))
        return L("\(mb) MB，约 \(Int((rows / ten).rounded() * ten).formatted()) 行")
    }

    /// The row of what opens without asking, and the page's height with or without it.
    private func showSchemes() {
        let open = AppContext.shared.settings.preferences.openedSchemes
        schemes.stringValue = L("\(open.joined(separator: L("、"))) 链接直接打开，不再询问")
        schemes.toolTip = schemes.stringValue
        guard let (grid, i, page) = schemesRow, grid.row(at: i).isHidden != open.isEmpty else { return }
        grid.row(at: i).isHidden = open.isEmpty
        guard let tabs, let view = page.viewController?.view, let size = tabs.sizes[page] else { return }
        tabs.sizes[page] = NSSize(width: size.width, height: view.fittingSize.height)
        if tabs.tabViewItems[max(0, tabs.selectedTabViewItemIndex)] === page { tabs.fitWindow(animated: false) }
    }

    @objc private func askAgain() {
        var p = AppContext.shared.settings.preferences
        p.openedSchemes = []
        AppContext.shared.updatePreferences(p)
        showSchemes()
    }

    @objc private func sshLinksChanged() {
        let on = sshLinks.state == .on
        Task {
            do { try await AppDelegate.openSSHLinks(on) } catch { if let window { NSAlert(error: error).beginSheetModal(for: window) { _ in } } }
            sshLinks.state = AppDelegate.opensSSHLinks ? .on : .off
        }
    }

    /// What changes outside this window: a link answered with "always", another app that
    /// took the ssh:// links.
    func windowDidBecomeKey(_ notification: Notification) {
        showSchemes()
        sshLinks.state = AppDelegate.opensSSHLinks ? .on : .off
    }

    @objc private func settingsFilesChanged() { SettingsFiles.shared.setOn(settingsFiles.state == .on) }
    @objc private func editSettingsFiles() { SettingsFiles.shared.edit() }
    @objc private func showFilesReference() { NSWorkspace.shared.open(SettingsFiles.reference) }

    private func updateDownloadRow() {
        let p = AppContext.shared.settings.preferences
        let shown = AppContext.shared.downloadsDirectory.path
        downloadPath.stringValue = (shown as NSString).abbreviatingWithTildeInPath
        downloadPath.toolTip = p.downloadDirectory.map { $0 == shown ? $0 : L("\($0)（不存在，暂用“下载”文件夹）") } ?? shown
        downloadReset.isEnabled = p.downloadDirectory != nil
    }

    @objc private func chooseDownloadFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("选择")
        panel.message = L("从远程主机下载的文件放在这里")
        panel.directoryURL = AppContext.shared.downloadsDirectory
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let u = panel.url else { return }
            var p = AppContext.shared.settings.preferences
            p.downloadDirectory = u.path
            AppContext.shared.updatePreferences(p)
            self?.updateDownloadRow()
        }
    }

    @objc private func resetDownloadFolder() {
        var p = AppContext.shared.settings.preferences
        p.downloadDirectory = nil
        AppContext.shared.updatePreferences(p)
        updateDownloadRow()
    }

    @objc private func showOpenRules() {
        guard let window else { return }
        OpenRulesEditor.present(in: window)
    }

    @objc private func sizeFieldChanged() { sizeStepper.doubleValue = sizeField.doubleValue; changed() }
    @objc private func stepperChanged() { sizeField.doubleValue = sizeStepper.doubleValue; changed() }

    /// Complete Chinese families (serif first), then "none". A saved family that is no
    /// longer installed stays selectable so the setting is not silently changed.
    private func fillCJKPopup(families: [TerminalFonts.CJKFamily], selected: String) {
        cjkPopup.removeAllItems()
        func add(_ title: String, _ family: String) {
            cjkPopup.addItem(withTitle: title)
            cjkPopup.lastItem?.representedObject = family
        }
        var shown = families
        if shown.isEmpty || !shown.contains(where: { $0.family == TerminalConfig.defaultCJKFontFamily }) {
            // Before the list has loaded (or if Songti were missing), keep the default visible.
            add(L("宋体（\(TerminalConfig.defaultCJKFontFamily)）"), TerminalConfig.defaultCJKFontFamily)
        }
        for f in shown {
            add(f.localizedName == f.family ? f.family : L("\(f.localizedName)（\(f.family)）"), f.family)
        }
        shown.removeAll()
        if !selected.isEmpty, !(cjkPopup.itemArray.contains { $0.representedObject as? String == selected }) {
            add(L("\(selected)（未安装或字库不全）"), selected)
        }
        cjkPopup.menu?.addItem(.separator())
        add(L("不指定（由系统逐字选择）"), "")
        if let item = cjkPopup.itemArray.first(where: { $0.representedObject as? String == selected }) { cjkPopup.select(item) }
    }

    @objc private func showAgentSetup() { AgentSetupWindowController.show() }

    @objc private func languageChanged() {
        let l = AppLanguage.allCases[max(0, languagePopup.indexOfSelectedItem)]
        AppLanguage.choose(l)
        guard AppLanguage.wouldShow(l) != AppLanguage.running, let window else { return }
        let alert = NSAlert()
        alert.messageText = L("重启 carTerm 后切换语言")
        alert.informativeText = KeptPrograms.shared.isActive ? L("界面文字在启动时载入。标签里的程序继续运行，重启后接回来。")
            : L("界面文字在启动时载入。现在重启会关闭所有会话。")
        alert.addButton(withTitle: L("现在重启"))
        alert.addButton(withTitle: L("稍后"))
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            AppLanguage.relaunchOnQuit = true
            NSApp.terminate(nil)
            // Still here, and not on the way out: the quit was cancelled, so no restart later either.
            if !KeptPrograms.shared.isLeaving { AppLanguage.relaunchOnQuit = false }
        }
    }

    @objc private func changed() {
        var p = AppContext.shared.settings.preferences
        p.fontFamily = fontPopup.indexOfSelectedItem <= 0 ? nil : fontPopup.titleOfSelectedItem
        if let family = cjkPopup.selectedItem?.representedObject as? String { p.cjkFontFamily = family }
        p.fontSize = min(72, max(6, sizeField.doubleValue))
        p.themeID = Self.themeChoices[max(0, themePopup.indexOfSelectedItem)].0
        p.ligatures = ligatures.state == .on
        p.cursorShape = Self.cursorChoices[max(0, cursorPopup.indexOfSelectedItem)].0.rawValue
        p.cursorBlink = cursorBlink.state == .on
        p.bellSound = bellSound.state == .on
        p.historyMB = historyPopup.selectedTag()
        p.optionAsAlt = Self.optionChoices[max(0, optionPopup.indexOfSelectedItem)].0
        p.closeTabOnCleanExit = closeOnExit.state == .on
        p.copyOnSelect = copyOnSelect.state == .on
        p.keepProgramsOnQuit = keepPrograms.state == .on
        p.restoreWorkspace = restoreTabs.state == .on
        p.notifyLongCommands = notifyLong.state == .on
        p.longCommandSeconds = CommandWatch.thresholdChoices[max(0, notifyAfter.indexOfSelectedItem)]
        notifyAfter.isEnabled = p.notifyLongCommands
        p.horizontalScrollToMouseApps = mouseAppsScroll.state == .on
        mouseAppsScroll.isEnabled = swipeTabs.state == .on
        p.swipeBetweenTabs = swipeTabs.state == .on
        p.rightClickPaste = rightClickPaste.state == .on
        p.pasteProtection = Self.pasteChoices[max(0, pastePopup.indexOfSelectedItem)].0.rawValue
        p.confirmCloseRunning = confirmClose.state == .on
        p.openLocalOnLaunch = openLocal.state == .on
        p.showServerLoad = serverLoad.state == .on
        p.outputHighlighting = outputHighlighting.state == .on
        p.highlightFullScreen = highlightFullScreen.state == .on
        p.showLineGutter = lineGutter.state == .on
        p.stopStartedContainers = stopContainers.state == .on
        highlightFullScreen.isEnabled = p.outputHighlighting
        p.editorConveniences = editorConveniences.state == .on
        p.agentEnabled = agentEnabled.state == .on
        p.agentConfirm = Self.agentConfirmChoices[max(0, agentConfirm.indexOfSelectedItem)].0
        p.separateTransferConnection = separateTransfers.state == .on
        p.useRsync = useRsync.state == .on
        p.gitMarks = gitMarks.state == .on
        p.previewMaxMB = min(10_000, max(1, previewLimit.integerValue))
        AppContext.shared.updatePreferences(p)
        if let u = AppContext.shared.updater, u.isAutomatic != (autoUpdate.state == .on) { u.isAutomatic.toggle() }
    }

    /// Installed fixed-pitch families.
    static func monospacedFamilies() -> [String] {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            .filter { !$0.hasPrefix(".") }
        return families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Desktop notifications from OSC 9/777 (e.g. Claude Code finishing) when not focused.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationPresenter()

    /// `session`: clicking the notification brings that tab forward.
    func post(title: String, body: String, session: UUID? = nil) {
        #if DEBUG
        // Self-tests log what they would show; nothing appears on the author's screen.
        if UserDefaults.standard.string(forKey: "selfTest") != nil {
            appLog.info("SELFTEST notification: \(title, privacy: .public) | \(body, privacy: .public)")
            return
        }
        #endif
        Task {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            c.sound = .default
            if let session { c.userInfo = ["session": session.uuidString] }
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = (response.notification.request.content.userInfo["session"] as? String).flatMap(UUID.init(uuidString:))
        completionHandler()
        guard let id else { return }
        Task { @MainActor in (NSApp.delegate as? AppDelegate)?.showSession(id) }
    }
}

/// "Close the window?", "Quit?" while programs run (closing a tab can be undone, §13), with a "don't ask again" checkbox that turns the preference off.
@MainActor
enum CloseConfirmation {
    /// `s`, and the tabs it is about, those with a program at work first.
    static func detail(_ s: String, of tabs: [SessionViewController]) -> String {
        let running = tabs.filter { $0.isRunning && !$0.isAtPrompt } + tabs.filter { $0.isRunning && $0.isAtPrompt }
        let names = running.prefix(6).map { "• " + $0.displayName + ($0.plainTitle == $0.displayName ? "" : " · " + $0.plainTitle) }
        return ([s, ""] + names + (running.count > 6 ? [L("…以及另外 \(running.count - 6) 个")] : [])).joined(separator: "\n")
    }

    /// `go`: what the button does.
    static func ask(_ title: String, _ go: String, detail: String, in window: NSWindow?, _ done: @escaping (Bool) -> Void) {
        guard AppContext.shared.settings.preferences.confirmCloseRunning else { done(true); return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.alertStyle = .warning
        a.addButton(withTitle: go).hasDestructiveAction = true
        a.addButton(withTitle: L("取消"))
        a.showsSuppressionButton = true
        a.suppressionButton?.title = L("不再询问")
        let finish: (NSApplication.ModalResponse) -> Void = { resp in
            let ok = resp == .alertFirstButtonReturn
            if ok, a.suppressionButton?.state == .on {
                var p = AppContext.shared.settings.preferences
                p.confirmCloseRunning = false
                AppContext.shared.updatePreferences(p)
            }
            done(ok)
        }
        if let window { a.beginSheetModal(for: window, completionHandler: finish) } else { finish(a.runModal()) }
    }

    enum Stays { case stay, end, cancel }
    /// ⌘Q while programs may go on without carTerm (technical-design.md §23.8).
    static func whatStays(_ running: Int, transfers: Int, of tabs: [SessionViewController]) -> NSAlert {
        let a = NSAlert()
        a.messageText = L("退出 carTerm？")
        a.informativeText = detail(L("有 \(running) 个会话仍在运行。留在后台的会继续运行，下次打开 carTerm 时，标签页连同这段时间的输出一起回来。")
            + (transfers > 0 ? L("正在进行的 \(transfers) 个传输会中断。") : ""), of: tabs)
        a.addButton(withTitle: L("留在后台"))
        a.addButton(withTitle: L("全部结束")).hasDestructiveAction = true
        a.addButton(withTitle: L("取消")).keyEquivalent = "\u{1B}"
        return a
    }
    static func askWhatStays(_ running: Int, transfers: Int, of tabs: [SessionViewController]) -> Stays {
        switch whatStays(running, transfers: transfers, of: tabs).runModal() {
        case .alertFirstButtonReturn: .stay
        case .alertSecondButtonReturn: .end
        default: .cancel
        }
    }
}

/// Settings ▸ 文件 ▸ 按后缀设置打开方式 (technical-design.md §6.4): one row per suffix. Saved
/// on every change.
@MainActor
final class OpenRulesEditor: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static var current: OpenRulesEditor?
    private let sheet: NSWindow
    private let table = NSTableView()
    private var rules: [OpenRule]
    private let removeButton = NSButton(title: "−", target: nil, action: nil)

    static func present(in window: NSWindow) {
        let e = OpenRulesEditor()
        current = e
        window.beginSheet(e.sheet) { _ in current = nil }
    }

    private override init() {
        rules = AppContext.shared.settings.preferences.openRules
        sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        build()
    }

    private func build() {
        for (id, title, width) in [("suffix", L("后缀"), 100.0), ("action", L("打开方式"), 210.0), ("sync", L("保存后上传"), 115.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            table.addTableColumn(c)
        }
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let add = NSButton(title: "+", target: self, action: #selector(addRule))
        removeButton.target = self
        removeButton.action = #selector(removeRule)
        for b in [add, removeButton] { b.bezelStyle = .smallSquare; b.widthAnchor.constraint(equalToConstant: 24).isActive = true }
        let hint = NSTextField(wrappingLabelWithString: L("双击文件、⌘ 点击终端里的路径都按这里打开。后缀如 md、tar.gz，也可以是完整文件名（如 Makefile），不区分大小写；多条都匹配时取最长的。没有设置的文件：文本用终端编辑器，图片、PDF 等二进制文件用本机默认应用。远程文件用本机应用打开时是下载的副本；勾选“保存后上传”则在本机保存后自动传回服务器。"))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let done = NSButton(title: L("完成"), target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [add, removeButton])
        buttons.spacing = 0
        let v = NSView()
        for sub in [scroll, buttons, hint, done] as [NSView] { sub.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(sub) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
            scroll.heightAnchor.constraint(equalToConstant: 170),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -1),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            hint.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            done.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 12),
            done.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
        ])
        sheet.contentView = v
        updateRemove()
    }

    private func save() {
        var p = AppContext.shared.settings.preferences
        p.openRules = rules
        AppContext.shared.updatePreferences(p)
    }

    private func updateRemove() { removeButton.isEnabled = table.selectedRow >= 0 }

    @objc private func addRule() {
        rules.append(OpenRule(suffix: "", action: .defaultApp))
        table.reloadData()
        let row = rules.count - 1
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.editColumn(0, row: row, with: nil, select: true)
    }

    @objc private func removeRule() {
        let row = table.selectedRow
        guard rules.indices.contains(row) else { return }
        rules.remove(at: row)
        table.reloadData()
        save()
        updateRemove()
    }

    @objc private func close() {
        sheet.makeFirstResponder(nil)       // commit an edit in progress
        rules.removeAll { $0.normalized.isEmpty }
        save()
        sheet.sheetParent?.endSheet(sheet)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rules.count }

    func tableViewSelectionDidChange(_ notification: Notification) { updateRemove() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = rules[row]
        if tableColumn?.identifier.rawValue == "sync" {
            // Only with a Mac app: the copy is edited there and uploaded on save.
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(syncToggled(_:)))
            b.state = r.syncBack ? .on : .off
            b.isEnabled = r.action != .editor
            b.tag = row
            b.toolTip = L("远程文件用本机应用编辑，保存后自动上传回服务器")
            let cell = NSTableCellView()
            b.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(b)
            NSLayoutConstraint.activate([b.centerXAnchor.constraint(equalTo: cell.centerXAnchor), b.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }
        if tableColumn?.identifier.rawValue == "suffix" {
            // In a cell view so the text sits in the middle of the row, like the popup.
            let cell = NSTableCellView()
            let f = NSTextField(string: r.suffix)
            f.isBordered = false
            f.drawsBackground = false
            f.placeholderString = L("如 md")
            f.delegate = self
            f.tag = row
            f.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(f)
            cell.textField = f
            NSLayoutConstraint.activate([
                f.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                f.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                f.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
        let popup = NSPopUpButton()
        popup.controlSize = .small
        popup.isBordered = false
        popup.addItem(withTitle: L("终端编辑器（新标签页）"))
        popup.addItem(withTitle: L("本机默认应用"))
        popup.menu?.addItem(.separator())
        if case .app(let path) = r.action {
            popup.addItem(withTitle: Self.appName(path))
            popup.lastItem?.toolTip = path
        }
        popup.addItem(withTitle: L("选择应用…"))
        switch r.action {
        case .editor: popup.selectItem(at: 0)
        case .defaultApp: popup.selectItem(at: 1)
        case .app: popup.selectItem(at: 3)
        }
        popup.tag = row
        popup.target = self
        popup.action = #selector(actionChosen(_:))
        return popup
    }

    @objc private func syncToggled(_ b: NSButton) {
        guard rules.indices.contains(b.tag) else { return }
        rules[b.tag].syncBack = b.state == .on
        save()
    }

    /// "预览" rather than "预览.app".
    static func appName(_ path: String) -> String {
        let n = FileManager.default.displayName(atPath: path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    @objc private func actionChosen(_ popup: NSPopUpButton) {
        let row = popup.tag
        guard rules.indices.contains(row) else { return }
        let i = popup.indexOfSelectedItem
        if i == 0 { rules[row].action = .editor; rules[row].syncBack = false }
        else if i == 1 { rules[row].action = .defaultApp }
        else if popup.titleOfSelectedItem == L("选择应用…") {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.prompt = L("选择")
            panel.beginSheetModal(for: sheet) { [weak self] resp in
                guard let self else { return }
                if resp == .OK, let u = panel.url { self.rules[row].action = .app(u.path); self.save() }
                self.table.reloadData(forRowIndexes: [row], columnIndexes: [1, 2])
            }
            return
        }
        save()
        table.reloadData(forRowIndexes: [row], columnIndexes: [1, 2])
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let f = obj.object as? NSTextField, rules.indices.contains(f.tag) else { return }
        rules[f.tag].suffix = f.stringValue.trimmingCharacters(in: .whitespaces)
        save()
    }
}

/// The settings window's pages (technical-design.md §16.1). Every page has the same width, so
/// switching only changes the window's height, and that change slides: AppKit's own resize to
/// a page's preferred size is immediate (the author: the width jumps, with no transition).
@MainActor
final class SettingsTabs: NSTabViewController {
    /// What each page needs; set while the pages are added.
    var sizes: [NSTabViewItem: NSSize] = [:]

    /// The widest page's width for all of them.
    func useOneWidth() {
        let width = sizes.values.map(\.width).max() ?? 560
        for (item, size) in sizes { sizes[item] = NSSize(width: max(width, 560), height: size.height) }
    }

    override func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, willSelect: tabViewItem)
        // The new page comes in as the window reaches its size.
        if view.window?.isVisible == true { tabViewItem?.view?.alphaValue = 0 }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitWindow(animated: view.window?.isVisible == true)
    }

    /// Sizes the window for the selected page, its top edge staying where it is.
    func fitWindow(animated: Bool) {
        guard let window = view.window, selectedTabViewItemIndex >= 0, selectedTabViewItemIndex < tabViewItems.count else { return }
        let item = tabViewItems[selectedTabViewItemIndex]
        guard let size = sizes[item] else { return }
        // The toolbar is part of the frame, not of the content: only the content changes.
        let chrome = window.frame.height - window.contentLayoutRect.height
        var frame = window.frame
        let height = size.height + chrome
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: size.width, height: height)
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.setFrame(frame, display: true)
            item.view?.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            window.animator().setFrame(frame, display: true)
            item.view?.animator().alphaValue = 1
        }
    }
}
