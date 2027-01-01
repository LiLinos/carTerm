import AppKit

/// Menu bar. Terminal key bindings (Cmd+C/V, Cmd+±, Cmd+1…9 …) are handled by libghostty
/// first; these items cover the same actions for mouse users and the responder chain.
@MainActor
enum MainMenu {
    private static weak var updateItem: NSMenuItem?
    /// An update is downloaded: programs in tabs go on across the restart (§20).
    static func showUpdate(_ version: String) { updateItem?.title = L("重启并更新到 \(version)") }

    static func build() -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "carTerm")
        app.addItem(withTitle: L("关于 carTerm"), action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "")
        if AppContext.shared.updater != nil {
            updateItem = app.addItem(withTitle: L("检查更新…"), action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
        }
        app.addItem(.separator())
        app.addItem(withTitle: L("设置…"), action: #selector(AppDelegate.showPreferences(_:)), keyEquivalent: ",")
        app.addItem(.separator())
        let services = NSMenuItem(title: L("服务"), action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        app.addItem(services)
        app.addItem(.separator())
        app.addItem(withTitle: L("隐藏 carTerm"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(withTitle: L("隐藏其他"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: L("全部显示"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: L("退出 carTerm"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let shell = submenu(main, L("会话"))
        shell.delegate = fitter
        shell.addItem(withTitle: L("新建窗口"), action: #selector(AppDelegate.newWindow(_:)), keyEquivalent: "n")
        shell.addItem(withTitle: L("新建标签页"), action: #selector(AppDelegate.newTab(_:)), keyEquivalent: "t")
        shell.addItem(withTitle: L("新建本机终端"), action: #selector(MainWindowController.newLocalTab(_:)), keyEquivalent: "t")
            .keyEquivalentModifierMask = [.command, .control]
        shell.addItem(.separator())
        shell.addItem(withTitle: L("连接到机器…"), action: #selector(MainWindowController.focusSessions(_:)), keyEquivalent: "o")
        shell.addItem(withTitle: L("添加机器…"), action: #selector(MainWindowController.newConnection(_:)), keyEquivalent: "o")
            .keyEquivalentModifierMask = [.command, .shift]
        shell.addItem(withTitle: L("重新连接"), action: #selector(MainWindowController.reconnect(_:)), keyEquivalent: "r")
            .keyEquivalentModifierMask = [.command, .shift]
        shell.addItem(withTitle: L("机器设置…"), action: #selector(MainWindowController.editSessionSettings(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("服务器集成…"), action: #selector(MainWindowController.serverIntegration(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("以后免密登录…"), action: #selector(MainWindowController.keyLogin(_:)), keyEquivalent: "")
        // Files through the terminal itself, for servers with nothing installed (§6.6).
        shell.addItem(withTitle: L("经终端上传文件…"), action: #selector(MainWindowController.uploadThroughTerminal(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("经终端下载文件…"), action: #selector(MainWindowController.downloadThroughTerminal(_:)), keyEquivalent: "")
        shell.addItem(.separator())
        // tmux integration (§15): a session's windows as tabs.
        shell.addItem(withTitle: L("tmux 会话…"), action: #selector(MainWindowController.tmuxSessions(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("显示收起的 tmux 窗口"), action: #selector(MainWindowController.tmuxShowHidden(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("断开 tmux 会话"), action: #selector(MainWindowController.tmuxDetach(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("结束 tmux 窗格…"), action: #selector(MainWindowController.tmuxKillPane(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("结束 tmux 窗口…"), action: #selector(MainWindowController.tmuxKillWindow(_:)), keyEquivalent: "")
        shell.addItem(.separator())
        // ⇧⌘↑/↓ are libghostty's own bindings when the terminal has focus; the menu carries the
        // same keys so they show, and can be changed like any other shortcut (§16.2).
        shell.addItem(withTitle: L("上一条命令"), action: #selector(MainWindowController.previousCommand(_:)),
                      keyEquivalent: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))).keyEquivalentModifierMask = [.command, .shift]
        shell.addItem(withTitle: L("下一条命令"), action: #selector(MainWindowController.nextCommand(_:)),
                      keyEquivalent: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))).keyEquivalentModifierMask = [.command, .shift]
        shell.addItem(withTitle: L("上一条失败的命令"), action: #selector(MainWindowController.previousFailure(_:)),
                      keyEquivalent: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))).keyEquivalentModifierMask = [.command, .shift, .option]
        shell.addItem(.separator())
        // Splits (§13 标签页分屏). In a terminal libghostty's own bindings (same keys) act first.
        shell.addItem(withTitle: L("向右分屏（新区域）"), action: #selector(MainWindowController.splitRight(_:)), keyEquivalent: "d")
        shell.addItem(withTitle: L("向下分屏（新区域）"), action: #selector(MainWindowController.splitDown(_:)), keyEquivalent: "d")
            .keyEquivalentModifierMask = [.command, .shift]
        shell.addItem(.separator())
        shell.addItem(withTitle: L("重命名标签页…"), action: #selector(MainWindowController.renameTab(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("复制标签页"), action: #selector(MainWindowController.duplicateTab(_:)), keyEquivalent: "")
        shell.addItem(withTitle: L("关闭标签页"), action: #selector(MainWindowController.closeTab(_:)), keyEquivalent: "w")
        shell.addItem(withTitle: L("关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
            .keyEquivalentModifierMask = [.command, .shift]
        let end = shell.addItem(withTitle: L("关闭窗口并结束程序"), action: #selector(MainWindowController.endWindow(_:)), keyEquivalent: "w")
        end.keyEquivalentModifierMask = [.command, .shift, .option]
        end.isAlternate = true
        shell.addItem(withTitle: L("重新打开关闭的标签页"), action: #selector(MainWindowController.reopenClosedTab(_:)), keyEquivalent: "t")
            .keyEquivalentModifierMask = [.command, .shift]

        let edit = submenu(main, L("编辑"))
        edit.addItem(withTitle: L("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("重做"), action: Selector(("redo:")), keyEquivalent: "z").keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: L("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        // Without the mouse (technical-design.md §13 快速选取).
        edit.addItem(withTitle: L("快速选取"), action: #selector(SessionViewController.quickPick(_:)), keyEquivalent: "j")
        edit.addItem(withTitle: L("拷贝上一条命令的输出"), action: #selector(SessionViewController.copyLastOutput(_:)), keyEquivalent: "c")
            .keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(withTitle: L("交给 agent…"), action: #selector(SessionViewController.handToAgent(_:)), keyEquivalent: "l")
        edit.addItem(.separator())
        // Per terminal (technical-design.md §4.6): the focused terminal's own search bar.
        edit.addItem(withTitle: L("查找…"), action: #selector(SessionViewController.terminalFind(_:)), keyEquivalent: "f")
        edit.addItem(withTitle: L("查找下一个"), action: #selector(SessionViewController.terminalFindNext(_:)), keyEquivalent: "g")
        edit.addItem(withTitle: L("查找上一个"), action: #selector(SessionViewController.terminalFindPrevious(_:)), keyEquivalent: "g")
            .keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(withTitle: L("用所选内容查找"), action: #selector(SessionViewController.terminalFindSelection(_:)), keyEquivalent: "e")

        let view = submenu(main, L("显示"))
        view.addItem(withTitle: L("命令面板…"), action: #selector(MainWindowController.showCommandPalette(_:)), keyEquivalent: "p")
            .keyEquivalentModifierMask = [.command, .shift]
        view.addItem(Scripts.shared.menuItem)
        view.addItem(.separator())
        view.addItem(withTitle: L("显示/隐藏文件面板"), action: #selector(MainWindowController.toggleFilesPanel(_:)), keyEquivalent: "e")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("显示/隐藏机器面板"), action: #selector(MainWindowController.toggleSessionsPanel(_:)), keyEquivalent: "s")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("显示/隐藏底部面板"), action: #selector(MainWindowController.toggleBottomDock(_:)), keyEquivalent: "b")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("Git 面板"), action: #selector(MainWindowController.toggleGitPane(_:)), keyEquivalent: "")
        view.addItem(withTitle: L("显示/隐藏行号和时间"), action: #selector(MainWindowController.toggleLineGutter(_:)), keyEquivalent: "l")
            .keyEquivalentModifierMask = [.command, .control]
        let zoom = view.addItem(withTitle: L("最大化当前面板"), action: #selector(MainWindowController.toggleZoom(_:)), keyEquivalent: "\r")
        zoom.keyEquivalentModifierMask = [.command, .shift]
        view.addItem(.separator())
        view.addItem(withTitle: L("显示隐藏文件"), action: #selector(MainWindowController.toggleHiddenFiles(_:)), keyEquivalent: ".")
            .keyEquivalentModifierMask = [.command, .shift]
        view.addItem(.separator())
        view.addItem(withTitle: L("传输"), action: #selector(MainWindowController.showTransfers(_:)), keyEquivalent: "1")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("本机 Shell"), action: #selector(MainWindowController.showLocalShell(_:)), keyEquivalent: "2")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("发送器"), action: #selector(MainWindowController.showSender(_:)), keyEquivalent: "3")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("命令历史"), action: #selector(MainWindowController.showHistory(_:)), keyEquivalent: "4")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("端口转发"), action: #selector(MainWindowController.showForwards(_:)), keyEquivalent: "5")
            .keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: L("最近的后台操作…"), action: #selector(CenterViewController.showBackgroundHistory(_:)), keyEquivalent: "")
        view.addItem(.separator())
        view.addItem(withTitle: L("进入全屏幕"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]

        let window = submenu(main, L("窗口"))
        window.addItem(withTitle: L("最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: L("缩放"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: L("显示上一个标签页"), action: #selector(MainWindowController.selectPreviousTab(_:)), keyEquivalent: "{")
        window.addItem(withTitle: L("显示下一个标签页"), action: #selector(MainWindowController.selectNextTab(_:)), keyEquivalent: "}")
        window.addItem(withTitle: L("跳到在等你的标签页"), action: #selector(AppDelegate.showWaitingTab(_:)), keyEquivalent: "u")
        window.addItem(withTitle: L("回到刚才的标签页"), action: #selector(AppDelegate.showPreviousTab(_:)), keyEquivalent: "u")
            .keyEquivalentModifierMask = [.command, .shift]
        window.addItem(.separator())
        window.addItem(withTitle: L("上一个区域"), action: #selector(MainWindowController.previousPane(_:)), keyEquivalent: "[")
        window.addItem(withTitle: L("下一个区域"), action: #selector(MainWindowController.nextPane(_:)), keyEquivalent: "]")
        window.addItem(withTitle: L("只放大当前区域"), action: #selector(MainWindowController.toggleEnlarged(_:)), keyEquivalent: "\r")
            .keyEquivalentModifierMask = [.command, .option]
        window.addItem(withTitle: L("均分分屏"), action: #selector(MainWindowController.equalizePanes(_:)), keyEquivalent: "=")
            .keyEquivalentModifierMask = [.command, .control]
        window.addItem(.separator())
        window.addItem(withTitle: L("新建工作区…"), action: #selector(MainWindowController.newWorkspace(_:)), keyEquivalent: "")
        window.addItem(withTitle: L("上一个工作区"), action: #selector(MainWindowController.previousWorkspace(_:)), keyEquivalent: "[")
            .keyEquivalentModifierMask = [.command, .control]
        window.addItem(withTitle: L("下一个工作区"), action: #selector(MainWindowController.nextWorkspace(_:)), keyEquivalent: "]")
            .keyEquivalentModifierMask = [.command, .control]
        window.addItem(withTitle: L("重命名工作区…"), action: #selector(MainWindowController.renameWorkspace(_:)), keyEquivalent: "")
        window.addItem(withTitle: L("关闭工作区"), action: #selector(MainWindowController.closeWorkspace(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: L("快速终端"), action: #selector(AppDelegate.toggleQuickTerminal(_:)), keyEquivalent: "")
        window.addItem(BackgroundWindows.shared.menuItem)
        window.delegate = BackgroundWindows.shared
        window.addItem(.separator())
        window.addItem(withTitle: L("前置全部窗口"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        // With macOS's own field that finds a command by its name.
        let help = submenu(main, L("帮助"))
        help.addItem(withTitle: L("使用手册"), action: #selector(AppDelegate.showGuide(_:)), keyEquivalent: "")
        help.addItem(withTitle: L("快捷键"), action: #selector(AppDelegate.showShortcuts(_:)), keyEquivalent: "")
        help.addItem(.separator())
        help.addItem(withTitle: L("各版本的更新内容"), action: #selector(AppDelegate.showReleases(_:)), keyEquivalent: "")
        help.addItem(withTitle: L("反馈问题…"), action: #selector(AppDelegate.reportProblem(_:)), keyEquivalent: "")
        NSApp.helpMenu = help

        return main
    }

    private static let fitter = ShellMenuFitter()

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        main.addItem(item)
        return menu
    }
}

/// What cannot be meant for the tab in front is not in the 会话 menu (technical-design.md §13
/// 菜单与连接入口): tmux's commands without tmux, a server's on this Mac. Their shortcuts work
/// as ever.
@MainActor
final class ShellMenuFitter: NSObject, NSMenuDelegate {
    private static let tmux: Set<Selector> = [#selector(MainWindowController.tmuxShowHidden(_:)), #selector(MainWindowController.tmuxDetach(_:)),
                                              #selector(MainWindowController.tmuxKillPane(_:)), #selector(MainWindowController.tmuxKillWindow(_:))]
    private static let server: Set<Selector> = [#selector(MainWindowController.keyLogin(_:)), #selector(MainWindowController.uploadThroughTerminal(_:)),
                                                #selector(MainWindowController.downloadThroughTerminal(_:))]

    func menuNeedsUpdate(_ menu: NSMenu) { fit(menu, to: (NSApp.delegate as? AppDelegate)?.frontWindowController?.activeSession) }

    func fit(_ menu: NSMenu, to tab: SessionViewController?) {
        for i in menu.items {
            guard let a = i.action else { continue }
            let isTmux = Self.tmux.contains(a)
            guard isTmux || Self.server.contains(a) else { continue }
            i.allowsKeyEquivalentWhenHidden = true
            i.isHidden = isTmux ? tab?.tmuxWindow == nil : tab?.target == nil
        }
    }
}
