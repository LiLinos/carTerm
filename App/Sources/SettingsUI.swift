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
