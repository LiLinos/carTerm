import AppKit
import SessionCore
import TerminalEngine
import UserNotifications

/// Per-host settings: auto-attach command and remote LANG.
@MainActor
enum SessionSettingsSheet {
    static func present(alias: String, in window: NSWindow, onSave: @escaping () -> Void) {
        let store = AppContext.shared.settings
        var s = store.hostSettings(for: alias)

        let command = NSTextField(string: s.remoteCommand ?? "")
        command.placeholderString = "留空为普通登录 shell，例如 tmux new -A -s main"
        let lang = NSTextField(string: s.remoteLang ?? "")
        lang.placeholderString = "留空则不发送"
        for f in [command, lang] { f.widthAnchor.constraint(equalToConstant: 320).isActive = true }

        let note = NSTextField(wrappingLabelWithString:
            "设置在下次连接时生效。若服务器经 PAM 设置了默认 locale（如 Debian 的 /etc/default/locale），以服务器为准。")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.preferredMaxLayoutWidth = 420

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "自动执行命令："), command],
            [NSTextField(labelWithString: "远端 LANG："), lang],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        let stack = NSStackView(views: [grid, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 440, height: 110)

        let alert = NSAlert()
        alert.messageText = "会话设置：\(alias)"
        alert.accessoryView = stack
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { resp in
            guard resp == .alertFirstButtonReturn else { return }
            let cmd = command.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let l = lang.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            s.remoteCommand = cmd.isEmpty ? nil : cmd
            s.remoteLang = l.isEmpty ? nil : l
            store.setHostSettings(s, for: alias)
            onSave()
        }
    }
}

/// carTerm ▸ 设置…: font, size, theme, Option key, tab behaviour. Applied live.
@MainActor
final class PreferencesWindowController: NSWindowController {
    private let fontPopup = NSPopUpButton()
    /// Chinese font (§4.4); items carry the family name, "" = none.
    private let cjkPopup = NSPopUpButton()
    private let sizeField = NSTextField()
    private let sizeStepper = NSStepper()
    private let themePopup = NSPopUpButton()
    private let optionPopup = NSPopUpButton()
    private let pastePopup = NSPopUpButton()
    static let themeChoices: [(String, String)] = [(TerminalTheme.automaticID, "carTerm（跟随系统外观）")]
        + TerminalTheme.builtIn.map { ($0.id, $0.name) }
    static let pasteChoices: [(TerminalConfig.PasteProtection, String)] = [
        (.unsafe, "可能直接执行时（推荐）"), (.multiline, "总是"), (.off, "从不"),
    ]
    private let closeOnExit = NSButton(checkboxWithTitle: "ssh 正常退出（exit）时自动关闭标签页", target: nil, action: nil)
    private let copyOnSelect = NSButton(checkboxWithTitle: "选中文字即复制到剪贴板", target: nil, action: nil)
    private let rightClickPaste = NSButton(checkboxWithTitle: "右键粘贴", target: nil, action: nil)
    private let confirmClose = NSButton(checkboxWithTitle: "关闭仍在运行的会话前确认", target: nil, action: nil)
    private let openLocal = NSButton(checkboxWithTitle: "启动时打开本地终端", target: nil, action: nil)
    private let editorConveniences = NSButton(checkboxWithTitle: "打开远程文件时使用临时编辑器设置（vim 行号、语法高亮、鼠标等；不改服务器上的配置）", target: nil, action: nil)
    private let agentEnabled = NSButton(checkboxWithTitle: "允许本地终端中的程序通过 carTerm 操作远程主机", target: nil, action: nil)
    private let agentConfirm = NSPopUpButton()
    private let agentSetup = NSButton(title: "接入 agent…", target: nil, action: nil)
    static let agentConfirmChoices: [(String, String)] = [("production", "仅红色标记的主机需要确认"), ("all", "所有写入与命令都需要确认"), ("never", "不需要确认")]
    private let outputHighlighting = NSButton(checkboxWithTitle: "按内容给输出着色（错误、警告、权限、数字、日期、路径等，参照 WindTerm）", target: nil, action: nil)
    private let highlightFullScreen = NSButton(checkboxWithTitle: "在全屏程序（tmux、vim 等）中也着色", target: nil, action: nil)
    private let lineGutter = NSButton(checkboxWithTitle: "终端左侧显示时间戳与行号", target: nil, action: nil)
    private let stopContainers = NSButton(checkboxWithTitle: "关闭容器的最后一个标签页时，停止由 carTerm 启动的容器", target: nil, action: nil)
    private let serverLoad = NSButton(checkboxWithTitle: "显示服务器负载（CPU、内存、网速、磁盘）", target: nil, action: nil)
    /// Files (§6.4): the download folder and the per-suffix open rules.
    private let downloadPath = NSTextField(labelWithString: "")
    private let downloadChoose = NSButton(title: "选择…", target: nil, action: nil)
    private let downloadReset = NSButton(title: "恢复默认", target: nil, action: nil)
    private let openRulesButton = NSButton(title: "按后缀设置打开方式…", target: nil, action: nil)
    private let previewLimit = NSTextField()
    private let separateTransfers = NSButton(checkboxWithTitle: "传输使用独立连接（需免密登录；下载更快，但链路跑满时终端仍会变慢）", target: nil, action: nil)

    private static let optionChoices: [(String, String)] = [
        ("false", "关闭（Option 输入特殊字符）"), ("true", "两侧 Option 都作 Alt"),
        ("left", "仅左侧 Option 作 Alt"), ("right", "仅右侧 Option 作 Alt"),
    ]

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "设置"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        build()
        load()
        w.center()
        // The status bar button and ⌥⌘L switch the column too; keep the box in step so a
        // later change here does not switch it back.
        NotificationCenter.default.addObserver(forName: AppContext.gutterSettingDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lineGutter.state = AppContext.shared.settings.preferences.showLineGutter ? .on : .off
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func build() {
        fontPopup.addItem(withTitle: "默认（JetBrains Mono）")
        fontPopup.menu?.addItem(.separator())
        for f in Self.monospacedFamilies() { fontPopup.addItem(withTitle: f) }
        cjkPopup.toolTip = "终端字体缺少的中文字符用这个字体显示（粗体用它的粗体）。只列出字库完整的中文字体。"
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

        for (_, title) in Self.themeChoices { themePopup.addItem(withTitle: title) }
        for (_, title) in Self.optionChoices { optionPopup.addItem(withTitle: title) }
        for (_, title) in Self.pasteChoices { pastePopup.addItem(withTitle: title) }
        pastePopup.toolTip = "“可能直接执行时”：文本含换行、且当前程序没有开启 bracketed paste（换行会被当作回车直接执行）时询问。"

        for (_, title) in Self.agentConfirmChoices { agentConfirm.addItem(withTitle: title) }
        agentEnabled.toolTip = "在 carTerm 本地标签里启动的程序（例如 Claude Code，经 MCP：CarTerm --mcp）可以通过已建立的连接在远程主机上执行命令、读写文件，并打开标签页或文件。"
        for c in [fontPopup, cjkPopup, themePopup, optionPopup, pastePopup, agentConfirm] as [NSControl] { c.target = self; c.action = #selector(changed) }
        agentSetup.target = self; agentSetup.action = #selector(showAgentSetup)
        agentSetup.toolTip = "把 carTerm 添加到 Claude Code、Codex 等 agent"
        downloadPath.lineBreakMode = .byTruncatingMiddle
        downloadPath.textColor = .secondaryLabelColor
        downloadPath.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        downloadPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        downloadChoose.target = self; downloadChoose.action = #selector(chooseDownloadFolder)
        downloadReset.target = self; downloadReset.action = #selector(resetDownloadFolder)
        openRulesButton.target = self; openRulesButton.action = #selector(showOpenRules)
        openRulesButton.toolTip = "例如让 .md 文件双击后用本机的默认应用打开。没有设置的后缀：文本用终端编辑器，图片、PDF 等用本机默认应用。"
        let downloadRow = NSStackView(views: [NSTextField(labelWithString: "下载到"), downloadPath, downloadChoose, downloadReset])
        previewLimit.formatter = { let n = NumberFormatter(); n.minimum = 1; n.maximum = 10_000; n.maximumFractionDigits = 0; return n }()
        previewLimit.widthAnchor.constraint(equalToConstant: 64).isActive = true
        previewLimit.target = self; previewLimit.action = #selector(changed)
        previewLimit.toolTip = "按空格预览远程文件时要先下载；超过这个大小的文件不下载、不预览。本机文件不受限制。"
        let previewRow = NSStackView(views: [NSTextField(labelWithString: "远程文件预览上限"), previewLimit, NSTextField(labelWithString: "MB")])
        sizeField.target = self; sizeField.action = #selector(sizeFieldChanged)
        sizeStepper.target = self; sizeStepper.action = #selector(stepperChanged)
        outputHighlighting.toolTip = "只给程序没有自己上色的普通文字着色；vim、htop 等全屏程序和大量输出不着色。"
        for b in [closeOnExit, copyOnSelect, rightClickPaste, confirmClose, separateTransfers, openLocal, serverLoad, editorConveniences, agentEnabled, outputHighlighting, highlightFullScreen, lineGutter, stopContainers] { b.target = self; b.action = #selector(changed) }

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "字体："), fontPopup],
            [NSTextField(labelWithString: "中文字体："), cjkPopup],
            [NSTextField(labelWithString: "字号："), sizeRow],
            [NSTextField(labelWithString: "配色："), themePopup],
            [NSGridCell.emptyContentView, outputHighlighting],
            [NSGridCell.emptyContentView, highlightFullScreen],
            [NSGridCell.emptyContentView, lineGutter],
            [NSTextField(labelWithString: "Option 键："), optionPopup],
            [NSTextField(labelWithString: "鼠标："), copyOnSelect],
            [NSGridCell.emptyContentView, rightClickPaste],
            [NSTextField(labelWithString: "粘贴多行文本前确认："), pastePopup],
            [NSTextField(labelWithString: "标签页："), closeOnExit],
            [NSGridCell.emptyContentView, confirmClose],
            [NSGridCell.emptyContentView, openLocal],
            [NSTextField(labelWithString: "容器："), stopContainers],
            [NSTextField(labelWithString: "文件："), downloadRow],
            [NSGridCell.emptyContentView, openRulesButton],
            [NSGridCell.emptyContentView, previewRow],
            [NSTextField(labelWithString: "传输："), separateTransfers],
            [NSTextField(labelWithString: "状态栏："), serverLoad],
            [NSTextField(labelWithString: "编辑器："), editorConveniences],
            [NSTextField(labelWithString: "本地程序："), agentEnabled],
            [NSGridCell.emptyContentView, agentConfirm],
            [NSGridCell.emptyContentView, agentSetup],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -20),
        ])
        window?.contentView = v
    }

    private func load() {
        let p = AppContext.shared.settings.preferences
        if let f = p.fontFamily, fontPopup.itemTitles.contains(f) { fontPopup.selectItem(withTitle: f) } else { fontPopup.selectItem(at: 0) }
        sizeField.doubleValue = p.fontSize
        sizeStepper.doubleValue = p.fontSize
        themePopup.selectItem(at: Self.themeChoices.firstIndex { $0.0 == p.themeID } ?? 0)
        optionPopup.selectItem(at: Self.optionChoices.firstIndex { $0.0 == p.optionAsAlt } ?? 0)
        closeOnExit.state = p.closeTabOnCleanExit ? .on : .off
        copyOnSelect.state = p.copyOnSelect ? .on : .off
        rightClickPaste.state = p.rightClickPaste ? .on : .off
        pastePopup.selectItem(at: Self.pasteChoices.firstIndex { $0.0.rawValue == p.pasteProtection } ?? 0)
        confirmClose.state = p.confirmCloseRunning ? .on : .off
        openLocal.state = p.openLocalOnLaunch ? .on : .off
        serverLoad.state = p.showServerLoad ? .on : .off
        outputHighlighting.state = p.outputHighlighting ? .on : .off
        highlightFullScreen.state = p.highlightFullScreen ? .on : .off
        lineGutter.state = p.showLineGutter ? .on : .off
        stopContainers.state = p.stopStartedContainers ? .on : .off
        highlightFullScreen.isEnabled = p.outputHighlighting
        editorConveniences.state = p.editorConveniences ? .on : .off
        agentEnabled.state = p.agentEnabled ? .on : .off
        agentConfirm.selectItem(at: Self.agentConfirmChoices.firstIndex { $0.0 == p.agentConfirm } ?? 0)
        separateTransfers.state = p.separateTransferConnection ? .on : .off
        previewLimit.integerValue = p.previewMaxMB
        updateDownloadRow()
    }

    private func updateDownloadRow() {
        let p = AppContext.shared.settings.preferences
        let shown = AppContext.shared.downloadsDirectory.path
        downloadPath.stringValue = (shown as NSString).abbreviatingWithTildeInPath
        downloadPath.toolTip = p.downloadDirectory.map { $0 == shown ? $0 : "\($0)（不存在，暂用“下载”文件夹）" } ?? shown
        downloadReset.isEnabled = p.downloadDirectory != nil
    }

    @objc private func chooseDownloadFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "从远程主机下载的文件放在这里"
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
            add("宋体（\(TerminalConfig.defaultCJKFontFamily)）", TerminalConfig.defaultCJKFontFamily)
        }
        for f in shown {
            add(f.localizedName == f.family ? f.family : "\(f.localizedName)（\(f.family)）", f.family)
        }
        shown.removeAll()
        if !selected.isEmpty, !(cjkPopup.itemArray.contains { $0.representedObject as? String == selected }) {
            add("\(selected)（未安装或字库不全）", selected)
        }
        cjkPopup.menu?.addItem(.separator())
        add("不指定（由系统逐字选择）", "")
        if let item = cjkPopup.itemArray.first(where: { $0.representedObject as? String == selected }) { cjkPopup.select(item) }
    }

    @objc private func showAgentSetup() { AgentSetupWindowController.show() }

    @objc private func changed() {
        var p = AppContext.shared.settings.preferences
        p.fontFamily = fontPopup.indexOfSelectedItem <= 0 ? nil : fontPopup.titleOfSelectedItem
        if let family = cjkPopup.selectedItem?.representedObject as? String { p.cjkFontFamily = family }
        p.fontSize = min(72, max(6, sizeField.doubleValue))
        p.themeID = Self.themeChoices[max(0, themePopup.indexOfSelectedItem)].0
        p.optionAsAlt = Self.optionChoices[max(0, optionPopup.indexOfSelectedItem)].0
        p.closeTabOnCleanExit = closeOnExit.state == .on
        p.copyOnSelect = copyOnSelect.state == .on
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
        p.previewMaxMB = min(10_000, max(1, previewLimit.integerValue))
        AppContext.shared.updatePreferences(p)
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

    func post(title: String, body: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            c.sound = .default
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

/// "Close running session?" with a "don't ask again" checkbox that turns the preference off.
@MainActor
enum CloseConfirmation {
    static func ask(_ title: String, detail: String, in window: NSWindow?, _ done: @escaping (Bool) -> Void) {
        guard AppContext.shared.settings.preferences.confirmCloseRunning else { done(true); return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.alertStyle = .warning
        a.addButton(withTitle: "关闭").hasDestructiveAction = true
        a.addButton(withTitle: "取消")
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "不再询问"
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
        for (id, title, width) in [("suffix", "后缀", 100.0), ("action", "打开方式", 230.0), ("sync", "保存后上传", 90.0)] {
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
        let hint = NSTextField(wrappingLabelWithString: "后缀如 md、tar.gz，也可以是完整文件名（如 Makefile），不区分大小写；多条都匹配时取最长的。没有设置的文件：文本用终端编辑器，图片、PDF 等二进制文件用本机默认应用。远程文件用本机应用打开时是下载的副本；勾选“保存后上传”则在本机保存后自动传回服务器。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let done = NSButton(title: "完成", target: self, action: #selector(close))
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
            b.toolTip = "远程文件用本机应用编辑，保存后自动上传回服务器"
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
            f.placeholderString = "如 md"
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
        popup.addItem(withTitle: "终端编辑器（新标签页）")
        popup.addItem(withTitle: "本机默认应用")
        popup.menu?.addItem(.separator())
        if case .app(let path) = r.action {
            popup.addItem(withTitle: Self.appName(path))
            popup.lastItem?.toolTip = path
        }
        popup.addItem(withTitle: "选择应用…")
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
        else if popup.titleOfSelectedItem == "选择应用…" {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.prompt = "选择"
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
