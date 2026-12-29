import AppKit
import Quartz
import SessionCore
import SFTPKit
import SSHControl
import TerminalEngine
import UniformTypeIdentifiers

/// One row of the remote tree. Children load lazily on expand.
@MainActor
final class RemoteNode {
    let path: String
    let name: String
    var attrs: SFTPAttributes
    /// For symlinks: what the link points to (nil if dangling or not a link).
    var linkTarget: SFTPAttributes?
    var children: [RemoteNode]?
    weak var parent: RemoteNode?
    /// The ".." row at the top of the list (go up; drop here to move up a level).
    let isParentLink: Bool
    /// Shown instead of `name` (a search result's path relative to the searched folder).
    var display: String?
    /// `du` result for a folder ("计算大小", §6.4), and when it was taken.
    var computedSize: (bytes: UInt64, at: Date)?

    init(path: String, name: String, attrs: SFTPAttributes, parent: RemoteNode?, isParentLink: Bool = false) {
        self.path = path; self.name = name; self.attrs = attrs; self.parent = parent
        self.isParentLink = isParentLink
    }

    /// Directories and symlinks to directories (navigable).
    var isDirectory: Bool { attrs.isDirectory || (linkTarget?.isDirectory ?? false) }
}

/// Left panel: file browser for the active tab — the SSH host over SFTP (technical-design.md
/// §6.4) or, for a local tab, this Mac. Double-click / Return on a file opens it in the
/// editor in a new tab.
@MainActor
final class RemoteFilesViewController: NSViewController {
    /// Types a shell command into the followed tab (for "cd here"); returns why not, if it
    /// could not (an editor tab, a full-screen program).
    var typeInTerminal: ((String) -> String?)?
    /// Opens a remote file in `$EDITOR` in a new tab.
    var onEditFile: ((String) -> Void)?
    /// A root-owned file on the server: the user's editor through sudoedit (§6.4 用 sudo 编辑).
    var onEditFileWithSudo: ((String) -> Void)?
    /// Opens a new terminal tab on this host, started in the directory (§6.4).
    var onOpenTerminal: ((String) -> Void)?
    /// A command in a new tab on the panel's host, with this title (the Git view's diffs, §19.3).
    /// `whenClosed`: called once the tab is gone.
    /// `diff`: the repository and the file in it, when that is what the tab shows.
    var onRunInTab: ((_ command: String, _ title: String, _ diff: (root: String, file: String)?, _ whenClosed: (() -> Void)?) -> Void)?

    // MARK: Git (§19)

    let git = GitWatcher()
    private lazy var gitPane = GitPaneView(watcher: git)
    private var gitButton: NSButton!
    /// The Git view takes the tree's place.
    private(set) var showingGit = false
    /// A recent directory chosen in 最近 (§6.4 收藏与最近); `newTab`: never reuse a tab.
    var onOpenRecent: ((RecentDirectory, _ newTab: Bool) -> Void)?
    /// 收藏 and 最近 under the tree.
    let places = PlacesView()

    private(set) var service: SFTPService?
    private var backend: FileBackend?
    private var stateObserver: UUID?
    private var uploadButton: NSButton!
    private var downloadButton: NSButton!

    private var isLocal: Bool { backend?.isLocal ?? false }
    private var isReady: Bool {
        guard let backend else { return false }
        return backend.isLocal || service?.state == .ready
    }
    private var currentDir: String? { didSet { if currentDir != oldValue { currentDirChanged() } } }
    private var roots: [RemoteNode] = []
    /// The directory `roots` lists (differs from `currentDir` while a listing is loading).
    private var rootsDir: String?
    private var loadTask: Task<Void, Never>?

    private let outline = KeyOutlineView()
    private let pathField = NSTextField()
    /// The path as clickable segments (§6.4); the text field shows while editing.
    private let crumbs = NSPathControl()
    /// The path each segment of `crumbs` opens.
    private var crumbPaths: [String] = []
    /// Sort order of the tree (§6.4), global.
    private(set) var sort = FileSort.load()
    private var sortButton: NSButton!
    /// Filters the loaded tree by name (§13 面板查找); empty = everything.
    private let filterField = FlatSearchField()
    private var filterMatcher: ((String) -> Bool)?
    /// Folders the user had expanded while a filter is on. A folder the filter hides drops
    /// out of the outline (and its expansion), so this is what restores it afterwards; the
    /// filter also consults it, since the outline's own expansion is in flux while reloading.
    private var filterExpanded: [RemoteNode] = []
    private var applyingFilter = false
    private let status = NSTextField(labelWithString: "")
    private var clipObserver: NSObjectProtocol?
    /// Under `status` when the server has no `sftp-server` and carTerm knows how to install it.
    private let installButton = NSButton(title: "", target: nil, action: nil)
    private var buttons: [NSButton] = []
    private var paletteObserver: NSObjectProtocol?
    private var changeObserver: NSObjectProtocol?
    private var followButton: NSButton!
    /// Follow the active terminal's directory (technical-design.md §7.5).
    private(set) var followTerminal = UserDefaults.standard.object(forKey: "followTerminal") as? Bool ?? true
    private var pendingFollow: String?
    private var followWork: DispatchWorkItem?
    private lazy var promiseDelegate = FilePromiseDelegate(owner: self)
    /// Set while re-expanding after a reload (allowed even during a drag).
    private var restoringExpansion = false
    /// Rows being dragged inside the panel (for drag-to-move).
    private var draggedNodes: [RemoteNode] = []
    /// Show names starting with "." (global, default on; §6.4).
    private(set) var showHidden = UserDefaults.standard.object(forKey: "filesShowHidden") as? Bool ?? true
    private var hiddenButton: NSButton!
    private var zoomButton: NSButton!
    private(set) var header: PanelHeader!
    /// Auto refresh (§6.4): each listed directory's mtime when it was listed, and the
    /// directories to list once more on the next round (changes within the same second).
    private var dirMtimes: [String: UInt32] = [:]
    private var settle: Set<String> = []
    private var watchTimer: Timer?
    private var watching = false
    private var menuOpen = false
    /// Back / forward (§6.4): directories left behind, newest last.
    private var backStack: [String] = []
    private var forwardStack: [String] = []
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    /// Quick Look (§6.4): what the panel shows, and a token so a slow download for an old
    /// selection does not replace a newer one.
    private var previewURLs: [URL] = []
    private var previewToken = 0
    private var previewWork: DispatchWorkItem?
    /// Search results shown (§6.4): the panel as it was before, to go back to.
    private var searchState: (saved: PanelState, dir: String, query: String)?
    private let searchBanner = NSView()
    private let searchLabel = NSTextField(labelWithString: "")
    private var bannerHeight: NSLayoutConstraint!
    /// Inline rename in progress (§6.4).
    private var renaming: (node: RemoteNode, field: NSTextField)?
    private var activeObserver: NSObjectProtocol?
    private var prefsObserver: NSObjectProtocol?
    /// Files open in running editor tabs on this panel's host (the window provides them).
    var editedFiles: (() -> [String])?

    private static let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter(); f.countStyle = .file; return f
    }()
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private static let thisYear: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f
    }()
    private static let otherYear: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    static func shortDate(_ d: Date) -> String {
        let cal = Calendar.current
        return cal.component(.year, from: d) == cal.component(.year, from: Date())
            ? thisYear.string(from: d) : otherYear.string(from: d)
    }

    // MARK: View

    override func loadView() {
        let v = SolidView()
        v.color = { $0.panel }
        // The split view keeps the panel this wide while it shows (§13 面板布局); collapsed, it
        // has no width at all, and this gives way.
        v.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).yielding().isActive = true

        func button(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
            let b = PanelHeader.iconButton(symbol, tip, target: self, action: action)
            buttons.append(b)
            return b
        }
        followButton = PanelHeader.iconButton("link", L("跟随终端目录"), target: self, action: #selector(toggleFollow))
        sortButton = PanelHeader.iconButton("arrow.up.arrow.down", L("排序"), target: self, action: #selector(showSortMenu(_:)))
        backButton = PanelHeader.iconButton("chevron.left", L("后退（⌘[）"), target: self, action: #selector(goBack))
        forwardButton = PanelHeader.iconButton("chevron.right", L("前进（⌘]）"), target: self, action: #selector(goForward))
        hiddenButton = PanelHeader.iconButton("eye", L("显示隐藏文件（⇧⌘.）"), target: self, action: #selector(toggleHiddenFiles(_:)))
        zoomButton = PanelHeader.iconButton("arrow.up.left.and.arrow.down.right", L("最大化文件面板（⇧⌘↩）"), target: nil,
                                            action: #selector(MainWindowController.zoomFilesPanel(_:)))
        gitButton = PanelHeader.iconButton("arrow.triangle.branch", L("Git：分支、改动和提交历史"), target: self, action: #selector(toggleGit(_:)))
        let header = PanelHeader(title: "", buttons: [
            gitButton,
            backButton,
            forwardButton,
            followButton,
            hiddenButton,
            button("arrow.up", L("上级目录（⌫）"), #selector(goUp)),
            button("house", L("主目录"), #selector(goHome)),
            button("arrow.clockwise", L("刷新（F5）"), #selector(refresh)),
            sortButton,
            button("folder.badge.plus", L("新建文件夹"), #selector(newFolder)),
            { uploadButton = button("arrow.up.doc", L("上传…"), #selector(uploadChoose)); return uploadButton }(),
            { downloadButton = button("arrow.down.doc", L("下载选中项"), #selector(downloadToDownloads)); return downloadButton }(),
            zoomButton,
        ])
        self.header = header
        // Overflow order when the panel is narrow (§13 面板布局): the rest is in the context
        // menu or on a shortcut.
        // buttons: up, home, refresh, new folder, upload, download. Bookmarks are under the
        // tree (§6.4 收藏与最近).
        header.setPriority(2, for: sortButton)
        // Never folded into "⋯": it is the way into (and out of) the Git view.
        header.setPriority(10, for: gitButton)
        for (b, p) in [(zoomButton!, 9), (followButton!, 8), (backButton!, 7), (buttons[0], 7), (forwardButton!, 6), (buttons[2], 6), (buttons[1], 5),
                       (hiddenButton!, 4), (buttons[3], 2), (uploadButton!, 1), (downloadButton!, 1)] {
            header.setPriority(p, for: b)
        }

        // In sight: back, up, refresh, and Git, the way into and out of its view. The rest is
        // one click further, or on a shortcut (§13 界面外观收拾).
        header.folded = [forwardButton, followButton, hiddenButton, buttons[1], sortButton, buttons[3], uploadButton, downloadButton, zoomButton]

        pathField.placeholderString = L("远端路径")
        pathField.lineBreakMode = .byTruncatingHead
        pathField.target = self
        pathField.action = #selector(pathEntered)
        pathField.font = Fonts.mono
        pathField.controlSize = .small
        pathField.isBordered = false
        pathField.drawsBackground = true
        pathField.focusRingType = .none
        pathField.delegate = self
        pathField.isHidden = true
        crumbs.pathStyle = .standard
        crumbs.font = Fonts.mono
        crumbs.controlSize = .small
        crumbs.backgroundColor = .clear
        crumbs.focusRingType = .none
        crumbs.target = self
        crumbs.action = #selector(crumbClicked)
        crumbs.doubleAction = #selector(beginPathEditing)

        filterField.placeholderString = L("过滤（⌘F，支持 * ?）")
        filterField.controlSize = .small
        filterField.font = Fonts.ui
        filterField.delegate = self

        // No header row: size and date are dimmed and right-aligned; permissions in tooltips.
        let columns: [(String, CGFloat)] = [("name", 160), ("size", 58), ("mtime", 86)]
        for (id, width) in columns {
            let c = NSTableColumn(identifier: .init(id))
            c.width = width
            c.minWidth = 40
            outline.addTableColumn(c)
            if id == "name" { outline.outlineTableColumn = c }
        }
        outline.headerView = nil
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.rowHeight = 22
        outline.intercellSpacing = NSSize(width: 4, height: 0)
        outline.indentationPerLevel = 12
        outline.allowsMultipleSelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.menu = makeMenu()
        // Our own rows travel as file promises (so they can also go to Finder); Finder's
        // files as file URLs. Registering only .fileURL silently disabled drag-to-move.
        outline.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        // Inside the app: move within the panel, copy = path typed into a terminal.
        outline.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        // Or each level opened makes the name column wider, and the others leave the panel.
        outline.autoresizesOutlineColumn = false
        outline.onKey = { [weak self] e in self?.key(e) ?? false }

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.contentView.postsFrameChangedNotifications = true
        clipObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitColumns() }
        }
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        status.font = Fonts.ui
        status.alignment = .center
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 10
        // What went wrong can be copied, to look up or to send on.
        status.isSelectable = true
        installButton.title = L("安装 SFTP…")
        installButton.bezelStyle = .rounded
        installButton.controlSize = .regular
        installButton.target = self
        installButton.action = #selector(installSFTPServer)
        installButton.isHidden = true
        installButton.translatesAutoresizingMaskIntoConstraints = false

        let pathSep = SeparatorLine(vertical: false)
        searchLabel.font = Fonts.ui
        searchLabel.lineBreakMode = .byTruncatingMiddle
        searchLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let back = NSButton(title: L("返回"), target: self, action: #selector(leaveSearch))
        back.controlSize = .small
        back.bezelStyle = .rounded
        for sub in [searchLabel, back] as [NSView] { sub.translatesAutoresizingMaskIntoConstraints = false; searchBanner.addSubview(sub) }
        NSLayoutConstraint.activate([
            searchLabel.leadingAnchor.constraint(equalTo: searchBanner.leadingAnchor, constant: 10),
            searchLabel.centerYAnchor.constraint(equalTo: searchBanner.centerYAnchor),
            back.leadingAnchor.constraint(greaterThanOrEqualTo: searchLabel.trailingAnchor, constant: 6),
            back.trailingAnchor.constraint(equalTo: searchBanner.trailingAnchor, constant: -8),
            back.centerYAnchor.constraint(equalTo: searchBanner.centerYAnchor),
        ])
        searchBanner.isHidden = true
        places.onOpenBookmark = { [weak self] p in self?.navigate(to: p) }
        places.onTerminalHere = { [weak self] p in self?.onOpenTerminal?(p) }
        places.onOpenRecent = { [weak self] r, newTab in self?.onOpenRecent?(r, newTab) }
        for sub in [header, pathField, crumbs, filterField, pathSep, searchBanner, scroll, status, installButton, places] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: v.topAnchor),
            header.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            pathField.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            pathField.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
            pathField.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8).yielding(),
            crumbs.leadingAnchor.constraint(equalTo: pathField.leadingAnchor, constant: -2),
            crumbs.trailingAnchor.constraint(equalTo: pathField.trailingAnchor),
            crumbs.centerYAnchor.constraint(equalTo: pathField.centerYAnchor),
            filterField.topAnchor.constraint(equalTo: pathField.bottomAnchor, constant: 4),
            filterField.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
            filterField.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6).yielding(),
            pathSep.topAnchor.constraint(equalTo: filterField.bottomAnchor, constant: 5),
            pathSep.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            pathSep.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            searchBanner.topAnchor.constraint(equalTo: pathSep.bottomAnchor),
            searchBanner.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            searchBanner.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            { bannerHeight = searchBanner.heightAnchor.constraint(equalToConstant: 0); return bannerHeight }(),
            scroll.topAnchor.constraint(equalTo: searchBanner.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            scroll.bottomAnchor.constraint(equalTo: places.topAnchor),
            places.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            places.trailingAnchor.constraint(equalTo: v.trailingAnchor).yielding(),
            places.bottomAnchor.constraint(equalTo: v.bottomAnchor).yielding(),
            status.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16).yielding(),
            installButton.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10),
            installButton.centerXAnchor.constraint(equalTo: status.centerXAnchor),
        ])
        view = v
        setUpGit()
        paletteObserver = NotificationCenter.default.addObserver(forName: Palette.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPalette() }
        }
        changeObserver = NotificationCenter.default.addObserver(forName: RemoteFileChange.notification, object: nil, queue: .main) { [weak self] n in
            guard let host = n.userInfo?["host"] as? String, let path = n.userInfo?["path"] as? String else { return }
            MainActor.assumeIsolated { self?.remoteFileChanged(host: host, path: path) }
        }
        applyPalette()
        apply(state: .idle)
        updateDownloadTooltip()
        prefsObserver = NotificationCenter.default.addObserver(forName: AppContext.preferencesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDownloadTooltip(); self?.gitPreferenceChanged() }
        }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        watchTimer = t
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // Back from another app: files may have been edited there.
            MainActor.assumeIsolated { self?.watchTick(); self?.gitIfShown { $0.workTreeMayHaveChanged() } }
        }
    }

    private func applyPalette() {
        let p = Palette.current
        followButton.contentTintColor = followTerminal ? p.accent : p.secondaryText
        followButton.toolTip = followTerminal ? L("跟随终端目录：开（点击关闭）") : L("跟随终端目录：关（点击开启）")
        hiddenButton.image = NSImage(systemSymbolName: showHidden ? "eye" : "eye.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        hiddenButton.contentTintColor = p.secondaryText
        hiddenButton.toolTip = showHidden ? L("隐藏文件：显示（⇧⌘.）") : L("隐藏文件：不显示（⇧⌘.）")
        pathField.backgroundColor = p.panel
        pathField.textColor = p.text
        updateCrumbs()
        status.textColor = p.secondaryText
        outline.reloadData()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateCrumbs()
        fitColumns()
    }

    /// The name column takes whatever the fixed columns leave of the visible width. Also when
    /// only that width changes: a scroller that takes room (a mouse connected) comes and goes
    /// with the listing, and the panel itself is not laid out again for it (§6.4 列宽).
    private func fitColumns() {
        guard let clip = outline.enclosingScrollView?.contentView, outline.tableColumns.count > 1 else { return }
        // Narrow panel: drop the date column so names stay readable (needs ~150 pt).
        let mtime = outline.tableColumns.first { $0.identifier.rawValue == "mtime" }
        let sizeW = outline.tableColumns.first { $0.identifier.rawValue == "size" }?.width ?? 0
        mtime?.isHidden = clip.bounds.width - sizeW - (mtime?.width ?? 0) - outline.indentationPerLevel - 20 < 150
        let fixed = outline.tableColumns.dropFirst().filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
            + CGFloat(outline.numberOfColumns + 1) * outline.intercellSpacing.width
        let w = max(100, clip.bounds.width - fixed - outline.indentationPerLevel - 4)
        if abs(outline.tableColumns[0].width - w) > 0.5 { outline.tableColumns[0].width = w }
    }

    // MARK: Binding

    /// Binds to a remote host's SFTP service, to this Mac (`local`), or to nothing.
    func bind(_ s: SFTPService?, local: Bool = false) {
        let unchanged = local ? (backend?.isLocal == true)
                              : (backend?.isLocal != true && s === service && (s == nil) == (backend == nil))
        guard !unchanged else { return }
        if let id = stateObserver { service?.removeObserver(id) }
        stateObserver = nil
        service = s
        backend = local ? LocalBackend() : s.map { RemoteBackend(service: $0, controlPath: AppContext.shared.controlPath) }
        roots = []
        rootsDir = nil
        currentDir = nil
        pendingFollow = nil
        dirMtimes = [:]
        settle = []
        backStack = []
        forwardStack = []
        updateHistoryButtons()
        outline.reloadData()
        header.setWanted(uploadButton, !local)
        header.setWanted(downloadButton, !local)
        places.host = bookmarkHost
        if local { apply(state: .ready); return }
        guard let s else { apply(state: .idle); return }
        stateObserver = s.observe { [weak self] st in self?.apply(state: st) }
    }

    /// What the panel showed for one tab (§7.5): restored when the tab is followed again.
    struct PanelState {
        fileprivate let local: Bool
        fileprivate let service: SFTPService?
        fileprivate let currentDir: String
        fileprivate let rootsDir: String?
        fileprivate let roots: [RemoteNode]
        fileprivate let expanded: [RemoteNode]
        fileprivate let selected: [RemoteNode]
        fileprivate let scroll: NSPoint
        fileprivate let filter: String
        fileprivate let filterExpanded: [RemoteNode]
        fileprivate let back: [String]
        fileprivate let forward: [String]
        fileprivate let dirMtimes: [String: UInt32]
    }

    /// The panel as it is now, or nil when nothing is shown.
    func snapshot() -> PanelState? {
        if renaming != nil { finishRename(cancelled: true) }
        if let s = searchState { return s.saved }
        guard let cur = currentDir, backend != nil else { return nil }
        return PanelState(local: isLocal, service: service, currentDir: cur, rootsDir: rootsDir, roots: roots,
                          expanded: expandedNodes(),
                          selected: outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? RemoteNode },
                          scroll: outline.enclosingScrollView?.contentView.bounds.origin ?? .zero,
                          filter: filterField.stringValue, filterExpanded: filterExpanded,
                          back: backStack, forward: forwardStack, dirMtimes: dirMtimes)
    }

    /// Shows a saved state again, if it belongs to what the panel is bound to now (same host,
    /// or this Mac). Directories changed meanwhile are re-listed by the auto refresh.
    func restore(_ st: PanelState) -> Bool {
        guard st.local == isLocal, st.local || st.service === service else { return false }
        searchState = nil
        showSearchBanner(nil)
        loadTask?.cancel()
        followWork?.cancel()
        pendingFollow = nil
        currentDir = st.currentDir
        setPathText(st.currentDir)
        pathField.toolTip = nil
        roots = st.roots
        rootsDir = st.rootsDir
        filterField.stringValue = st.filter
        filterMatcher = NameFilter(st.filter).map { f in { f.matches($0) } }
        filterExpanded = st.filterExpanded
        backStack = st.back
        forwardStack = st.forward
        dirMtimes = st.dirMtimes
        settle = []
        outline.reloadData()
        restoreExpansion(st.expanded)
        let rows = IndexSet(st.selected.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if let clip = outline.enclosingScrollView?.contentView {
            outline.layoutSubtreeIfNeeded()
            clip.scroll(to: st.scroll)
            outline.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        let empty = !roots.contains { !$0.isParentLink }
        statusIsNoMatch = false
        status.stringValue = empty && isReady ? L("（空目录）") : ""
        status.isHidden = !(empty && isReady)
        updateFilterStatus()
        updateHistoryButtons()
        // Left while its listing was still loading: load it now.
        if st.rootsDir != st.currentDir { navigate(to: st.currentDir, quiet: false, select: nil, history: false) }
        DispatchQueue.main.async { [weak self] in self?.watchTick() }
        return true
    }

    private func apply(state: SFTPService.State) {
        let ready = isLocal || state == .ready
        outline.alphaValue = ready ? 1 : 0.45
        outline.isEnabled = ready
        buttons.forEach { $0.isEnabled = ready }
        updateHistoryButtons()
        pathField.isEnabled = ready
        crumbs.isEnabled = ready
        statusIsNoMatch = false
        switch state {
        case .idle: status.stringValue = service == nil ? L("打开一个会话后显示文件") : L("等待连接…")
        case .connecting: status.stringValue = L("正在打开 SFTP…")
        case .ready: status.stringValue = ""
        case .unavailable(let why): status.stringValue = L("SFTP 不可用\n\(why)")
        case .noServer:
            // No "sftp-server" here: the label would break it at its hyphen.
            status.stringValue = service?.installPlan == nil
                ? L("这台服务器没有 SFTP 服务，文件面板用不了；终端不受影响。\n需要在服务器上安装 OpenSSH 的 SFTP 组件，carTerm 认不出这台服务器的包管理器。")
                : L("这台服务器没有 SFTP 服务，文件面板用不了；终端不受影响。")
        }
        installButton.isHidden = !(state == .noServer && service?.installPlan != nil)
        status.isHidden = ready && !roots.isEmpty || (ready && currentDir != nil)
        if ready && currentDir == nil, let start = pendingFollow ?? backend?.home {
            pendingFollow = nil
            navigate(to: start)
        }
    }

    // MARK: A server without sftp-server (§6.5)

    /// Asks first, then installs `sftp-server` with the server's own package manager in a
    /// terminal tab; when the tab closes, the channel is opened again.
    @objc private func installSFTPServer() {
        guard let service, let plan = service.installPlan else { return }
        let host = service.target.value
        #if DEBUG
        if let answer = confirmInstallForTests {
            if answer(plan.command) { runInstall(plan, on: service) }
            return
        }
        #endif
        guard let window = view.window else { return }
        let a = NSAlert()
        a.messageText = L("在 \(host) 上安装 SFTP？")
        let password = switch plan.privilege {
        case .root: ""
        case .sudo: L("sudo 会在标签里问你的密码。")
        case .su: L("su 会在标签里问 root 的密码。")
        }
        a.informativeText = L("将用服务器自己的包管理器执行：\n\n\(plan.command)\n\n在一个终端标签里执行，过程和结果都看得见。\(password)不会修改 sshd 的配置，也不会重启 sshd。")
        a.addButton(withTitle: L("安装"))
        a.addButton(withTitle: L("取消"))
        a.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.runInstall(plan, on: service) }
        }
    }

    private func runInstall(_ plan: SFTPServerInstall.Plan, on service: SFTPService) {
        let script = TabCommand.runner(plan.command, shown: plan.command,
                                       done: L("完成。按回车关闭，文件面板会重新连接。"), failed: L("没有成功。按回车关闭。"))
        onRunInTab?(script, L("安装 SFTP"), nil) { [weak service] in service?.reopen() }
    }

    #if DEBUG
    /// Answers the confirmation in a self-test (the command is passed in).
    var confirmInstallForTests: ((String) -> Bool)?
    func installForTests() { installSFTPServer() }
    var installButtonShownForTests: Bool { !installButton.isHidden }
    var statusTextForTests: String { status.isHidden ? "" : status.stringValue }
    #endif

    // MARK: Navigation and loading

    /// `quiet`: a follow-the-terminal navigation. On failure (no permission, deleted) the
    /// panel stays where it was and says so in the path bar instead of an alert (§7.5).
    /// `select`: a row to select once listed (the folder just left, a file typed in the path bar).
    func navigate(to dir: String, quiet: Bool = false, select: String? = nil) {
        navigate(to: dir, quiet: quiet, select: select, history: true)
    }

    /// `history`: record the directory left behind (off for back / forward themselves).
    private func navigate(to dir: String, quiet: Bool, select: String?, history: Bool) {
        if searchState != nil { searchState = nil; showSearchBanner(nil) }
        let previous = currentDir
        let savedHistory = (backStack, forwardStack)
        if history, let previous, previous != dir {
            backStack.append(previous)
            if backStack.count > 50 { backStack.removeFirst() }
            forwardStack = []
        }
        updateHistoryButtons()
        // The filter belongs to the directory it was typed in (§7.5): a leftover one made a
        // followed directory look empty.
        if dir != previous && !filterField.stringValue.isEmpty {
            filterField.stringValue = ""
            filterMatcher = nil
            filterExpanded = []
        }
        currentDir = dir
        setPathText(dir)
        loadTask?.cancel()
        appLog.debug("navigate start \(dir, privacy: .public)")
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let nodes = try await self.load(dir, parent: nil)
                appLog.debug("navigate loaded \(dir, privacy: .public) n=\(nodes.count) current=\(self.currentDir ?? "nil", privacy: .public) cancelled=\(Task.isCancelled)")
                guard self.currentDir == dir else { return }
                let up = dir == "/" ? [] : [RemoteNode(path: RemotePath.parent(dir), name: "..",
                                                       attrs: SFTPAttributes(permissions: 0o040755), parent: nil, isParentLink: true)]
                self.roots = up + nodes
                self.rootsDir = dir
                self.outline.reloadData()
                self.status.isHidden = true
                if nodes.isEmpty { self.statusIsNoMatch = false; self.status.stringValue = L("（空目录）"); self.status.isHidden = false }
                else { self.updateFilterStatus() }
                if let select, let n = self.roots.first(where: { $0.path == select }) {
                    let row = self.outline.row(forItem: n)
                    if row >= 0 { self.outline.selectRowIndexes([row], byExtendingSelection: false); self.outline.scrollRowToVisible(row) }
                }
            } catch is CancellationError {
                appLog.debug("navigate cancelled \(dir, privacy: .public)")
            } catch {
                appLog.debug("navigate failed \(dir, privacy: .public): \(String(describing: error), privacy: .public)")
                // A directory that could not be opened is not part of the history.
                (self.backStack, self.forwardStack) = savedHistory
                self.updateHistoryButtons()
                if quiet, let previous {
                    self.currentDir = previous
                    self.setPathText(previous)
                    self.setPathText(previous, warning: L("无法跟随到 \(dir)：\(String(describing: error))"))
                } else {
                    // The list still shows the previous directory: so does the path bar.
                    if let previous, previous != dir, self.currentDir == dir {
                        self.currentDir = previous
                        self.setPathText(previous)
                    }
                    self.showError(L("无法打开 \(dir)"), error)
                }
            }
        }
    }

    /// The active terminal reported `path`. Debounced 150 ms; ignored when following is off
    /// or the panel already shows it; remembered until SFTP is ready.
    func terminalDirectoryChanged(_ path: String) {
        guard followTerminal else { return }
        guard isReady else { pendingFollow = path; return }
        followWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.followTerminal, path != self.currentDir else { return }
                self.navigate(to: path, quiet: true)
            }
        }
        followWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// The active terminal's directory, as last reported (the window provides it).
    var terminalDirectory: (() -> String?)?

    @objc private func toggleFollow() {
        followTerminal.toggle()
        UserDefaults.standard.set(followTerminal, forKey: "followTerminal")
        applyPalette()
        // Back on: go to where the terminal is now, not after the next cd (§7.5).
        if followTerminal, let p = terminalDirectory?() { terminalDirectoryChanged(p) }
    }

    private func load(_ dir: String, parent: RemoteNode?) async throws -> [RemoteNode] {
        guard let c = backend else { return [] }
        // Before listing: a change during the listing then shows up as a newer mtime.
        if let m = try? await c.stat(dir).mtime { dirMtimes[dir] = m }
        let entries = try await c.entries(dir).filter { showHidden || !$0.filename.hasPrefix(".") }
        let nodes = entries.map { RemoteNode(path: RemotePath.join(dir, $0.filename), name: $0.filename, attrs: $0.attributes, parent: parent) }
        // Resolve symlinks so links to directories can be opened (few per listing).
        for n in nodes where n.attrs.isSymlink { n.linkTarget = try? await c.stat(n.path) }
        return sorted(nodes)
    }

    /// Re-lists `dir` wherever it is shown (the root level or a loaded node) after a file
    /// operation, keeping the tree as the user left it: existing rows keep their node
    /// objects (so their loaded children stay), only added/removed names change, and
    /// folders that were expanded are expanded again (M4: a move used to rebuild the root
    /// and collapse everything).
    private func reload(dir: String, reportErrors: Bool = false) {
        let node: RemoteNode? = dir == currentDir ? nil : findNode(dir, in: roots)
        guard dir == currentDir || node?.children != nil else { return }
        Task {
            let fresh: [RemoteNode]
            do { fresh = try await load(dir, parent: node) } catch {
                if reportErrors { showError(L("无法刷新 \(dir)"), error) }
                return
            }
            let expanded = expandedNodes()
            let selected = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? RemoteNode }
            let old = node?.children ?? roots.filter { !$0.isParentLink }
            var byName: [String: RemoteNode] = [:]
            for o in old { byName[o.name] = o }
            let merged = fresh.map { f -> RemoteNode in
                guard let o = byName[f.name], o.isDirectory == f.isDirectory else { return f }
                o.attrs = f.attrs
                o.linkTarget = f.linkTarget
                return o
            }
            if let node {
                node.children = merged
                outline.reloadItem(node, reloadChildren: true)
            } else {
                guard currentDir == dir else { return }
                roots = roots.filter(\.isParentLink) + merged
                outline.reloadData()
            }
            restoreExpansion(expanded)
            // Rows shift when names come and go: keep the same items selected, not the rows.
            let rows = IndexSet(selected.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
            if rows != outline.selectedRowIndexes { outline.selectRowIndexes(rows, byExtendingSelection: false) }
        }
    }

    // MARK: Auto refresh (§6.4)

    /// Every 2 s while the panel can be seen: re-lists shown directories whose mtime moved,
    /// and the directory of an edited file whose size or mtime moved.
    private func watchTick() {
        var foreground = NSApp.isActive
        #if DEBUG
        // Self-tests launched from a shell are never the active app.
        if UserDefaults.standard.bool(forKey: "selfTestIgnoreActive") { foreground = true }
        #endif
        guard !watching, isReady, let c = backend, let cur = currentDir, !roots.isEmpty,
              foreground, let w = view.window, w.isVisible, w.attachedSheet == nil,
              !view.isHiddenOrHasHiddenAncestor, draggedNodes.isEmpty, !outline.isDragDestination,
              !menuOpen, renaming == nil, searchState == nil else { return }
        let dirs = [cur] + expandedNodes().map(\.path).prefix(15)
        let shown = Set(dirs)
        let files = (editedFiles?() ?? []).filter { shown.contains(RemotePath.parent($0)) }
        watching = true
        Task {
            defer { watching = false }
            await git.tick()
            var changed = Set<String>()
            for d in dirs {
                guard let m = try? await c.stat(d).mtime else { continue }
                if m != dirMtimes[d] { changed.insert(d) }
            }
            for f in files {
                let dir = RemotePath.parent(f)
                guard !changed.contains(dir), let a = try? await c.lstat(f) else { continue }
                let n = dir == currentDir ? roots.first { $0.path == f } : findNode(f, in: roots)
                if n == nil || n?.attrs.size != a.size || n?.attrs.mtime != a.mtime { changed.insert(dir) }
            }
            guard currentDir == cur else { return }
            // A folder changed, or an editor saved: what git says of the files may have too.
            if !changed.isEmpty { git.workTreeMayHaveChanged() }
            let again = settle.subtracting(changed).intersection(shown)
            settle = changed
            for d in changed.union(again) {
                appLog.debug("auto refresh \(d, privacy: .public)")
                reload(dir: d)
            }
        }
    }

    /// Expanded folders, parents before children.
    private func expandedNodes() -> [RemoteNode] {
        var out: [RemoteNode] = []
        func walk(_ nodes: [RemoteNode]) {
            for n in nodes where n.children != nil && outline.isItemExpanded(n) {
                out.append(n)
                walk(n.children ?? [])
            }
        }
        walk(roots)
        return out
    }

    private func restoreExpansion(_ nodes: [RemoteNode]) {
        restoringExpansion = true
        defer { restoringExpansion = false }
        for n in nodes where outline.row(forItem: n) >= 0 && !outline.isItemExpanded(n) {
            outline.expandItem(n)
        }
    }

    private func findNode(_ path: String, in nodes: [RemoteNode]) -> RemoteNode? {
        for n in nodes where !n.isParentLink {
            if n.path == path { return n }
            if path.hasPrefix(n.path + "/"), let kids = n.children, let f = findNode(path, in: kids) { return f }
        }
        return nil
    }

    func focus() { view.window?.makeFirstResponder(outline) }

    func setTitleInsets(left: CGFloat, right: CGFloat) {
        if header.leadingInset != left { header.leadingInset = left }
        if header.trailingInset != right { header.trailingInset = right }
    }

    weak var zoomTarget: AnyObject? { didSet { zoomButton?.target = zoomTarget } }

    /// Opens `path`'s directory (or `path` itself) and highlights the file
    /// (technical-design.md §14.2 show_in_files).
    func reveal(_ path: String, isDirectory: Bool) async {
        let dir = isDirectory ? path : RemotePath.parent(path)
        if currentDir != dir { navigate(to: dir) }
        await loadTask?.value
        if !isDirectory { flash(path, select: true) }
    }

    /// Briefly highlights the row of `path` if it is in the tree.
    func flash(_ path: String, select: Bool = false) {
        guard let node = findNode(path, in: roots) ?? roots.first(where: { $0.path == path }) else { return }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        if select { outline.selectRowIndexes([row], byExtendingSelection: false) }
        outline.scrollRowToVisible(row)
        guard let rv = outline.rowView(atRow: row, makeIfNecessary: true) else { return }
        rv.wantsLayer = true
        let glow = CALayer()
        glow.frame = rv.bounds
        glow.backgroundColor = Palette.current.accent2.withAlphaComponent(0.35).cgColor
        rv.layer?.addSublayer(glow)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 1.6
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        glow.opacity = 0
        glow.add(fade, forKey: "fade")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { glow.removeFromSuperlayer() }
    }

    /// A file changed through carTerm on this panel's host: refresh where it is shown and
    /// highlight it, as after the user's own change.
    private func remoteFileChanged(host: String, path: String) {
        guard !isLocal, service?.target.value == host else { return }
        let dir = RemotePath.parent(path)
        guard dir == currentDir || (findNode(dir, in: roots).map { outline.isItemExpanded($0) } ?? false) else { return }
        reload(dir: dir)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated { self?.flash(path) }
        }
    }

    /// The panel fills the window (pane zoom); the header button shows "restore".
    func setZoomed(_ z: Bool) {
        guard let zoomButton else { return }
        zoomButton.image = NSImage(systemSymbolName: z ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                   accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        zoomButton.toolTip = z ? L("还原（⇧⌘↩）") : L("最大化文件面板（⇧⌘↩）")
    }

    // MARK: Filter (§13 面板查找)

    /// Rows passing the filter: the name matches, or an expanded folder holds a match. The
    /// ".." row always stays. Expansion itself is never changed by filtering.
    private func shown(_ nodes: [RemoteNode]) -> [RemoteNode] {
        guard let m = filterMatcher else { return nodes }
        return nodes.filter { $0.isParentLink || passes($0, m) }
    }

    private func passes(_ n: RemoteNode, _ m: (String) -> Bool) -> Bool {
        if m(n.name) { return true }
        guard filterExpanded.contains(where: { $0 === n }) || outline.isItemExpanded(n), let kids = n.children else { return false }
        return kids.contains { passes($0, m) }
    }

    private func applyFilter() {
        let wasFiltering = filterMatcher != nil
        let now = expandedNodes()
        filterExpanded = wasFiltering ? filterExpanded + now.filter { n in !filterExpanded.contains { $0 === n } } : now
        filterMatcher = NameFilter(filterField.stringValue).map { f in { f.matches($0) } }
        applyingFilter = true
        outline.reloadData()
        // Parents first, so a child's row exists when it is expanded.
        let depth: (RemoteNode) -> Int = { var d = 0, p = $0.parent; while let q = p { d += 1; p = q.parent }; return d }
        restoreExpansion(filterExpanded.sorted { depth($0) < depth($1) })
        applyingFilter = false
        if filterMatcher == nil { filterExpanded = [] }
        updateFilterStatus()
    }

    /// The status line shows the filter's "no match" note (not some other note).
    private var statusIsNoMatch = false

    private func updateFilterStatus() {
        guard filterMatcher != nil else {
            // Filter cleared: drop its "no match" note (the empty-directory note stays).
            if statusIsNoMatch { status.stringValue = ""; status.isHidden = true; statusIsNoMatch = false }
            return
        }
        guard currentDir != nil else { return }
        let any = shown(roots).contains { !$0.isParentLink }
        status.stringValue = any ? "" : L("没有匹配“\(filterField.stringValue)”的项目")
        status.isHidden = any
        statusIsNoMatch = !any
    }

    /// ⌘F with the files panel focused (the Edit menu's 查找 reaches the focused panel).
    @objc func terminalFind(_ sender: Any?) {
        view.window?.makeFirstResponder(filterField)
        filterField.currentEditor()?.selectAll(nil)
    }

    // MARK: Hidden files and bookmarks (§6.4)

    /// Shows or hides dot files; re-lists the current level and every expanded folder in
    /// place, so the tree keeps its shape.
    @objc func toggleHiddenFiles(_ sender: Any?) {
        showHidden.toggle()
        UserDefaults.standard.set(showHidden, forKey: "filesShowHidden")
        applyPalette()
        guard let d = currentDir else { return }
        reload(dir: d)
        for n in expandedNodes() { reload(dir: n.path) }
    }

    /// Bookmark list key: the host alias, or this Mac.
    var bookmarkHost: String? {
        isLocal ? SettingsStore.localBookmarksKey : service?.target.value
    }

    /// The panel's directory moved: mark it in 收藏. (最近 counts work in the terminal, not
    /// stays here: §6.4 收藏与最近.)
    private func currentDirChanged() {
        places.home = backend?.home
        places.currentDir = currentDir
        git.follow(backend, dir: currentDir)
    }

    // MARK: Git (§19)

    private func setUpGit() {
        gitPane.translatesAutoresizingMaskIntoConstraints = false
        gitPane.isHidden = true
        view.addSubview(gitPane)
        NSLayoutConstraint.activate([
            // From under the path down to the bookmarks: the filter field and the tree's place.
            gitPane.topAnchor.constraint(equalTo: pathField.bottomAnchor, constant: 4),
            gitPane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gitPane.trailingAnchor.constraint(equalTo: view.trailingAnchor).yielding(),
            gitPane.bottomAnchor.constraint(equalTo: places.topAnchor),
        ])
        git.wantsMarks = AppContext.shared.settings.preferences.gitMarks
        git.onChange = { [weak self] in self?.gitChanged() }
        func viewer(_ command: String) -> String {
            var c = command
            #if DEBUG
            // Self-tests: a plain pager and no configuration of the author's (their pager may
            // be another program, and less keeps a history file in their home).
            if UserDefaults.standard.string(forKey: "selfTestGit") != nil {
                c = "GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_PAGER=less LESSHISTFILE=- " + c
            }
            #endif
            return Git.viewer(c, hint: L("[回车关闭]"))
        }
        // Pull, push and fetch: in a tab, where git and ssh can ask and the user can go on
        // from whatever comes of it (§19.8).
        gitPane.onSync = { [weak self] sync in
            guard let self, let root = self.git.repo?.root, let s = self.git.status else { return }
            let words = Git.syncWords(sync, branch: s.branch, hasUpstream: s.upstream != nil)
            let command = GitWatcher.tabEnvironment + Git.syncCommand(sync, root: root, branch: s.branch, hasUpstream: s.upstream != nil)
            let title = switch sync {
            case .pull: "↓ pull"
            case .push: "↑ push"
            case .fetch: "↓ fetch"
            }
            // A push moves none of the files the panel watches: read again when the tab closes.
            self.onRunInTab?(Git.runner(command, shown: "git " + words, done: L("完成。按回车关闭。"), failed: L("没有成功。按回车关闭。")), title, nil) { [weak self] in
                self?.git.reload()
                if sync == .pull { self?.relist() }
            }
        }
        // A checkout or a discard changed files under the tree.
        gitPane.onFilesChanged = { [weak self] in self?.relist() }
        gitPane.onShowDiff = { [weak self] root, change, staged in
            let untracked = !staged && change.unstaged == .untracked
            self?.onRunInTab?(viewer(Git.diffCommand(root: root, path: change.path, staged: staged, untracked: untracked)),
                              "± " + (change.path as NSString).lastPathComponent, (root, change.path), nil)
        }
        gitPane.onShowCommit = { [weak self] root, commit in
            self?.onRunInTab?(viewer(Git.showCommand(root: root, hash: commit.hash)), "◆ " + commit.short, nil, nil)
        }
        gitChanged()
    }

    /// What the watcher knows changed: the marks in the tree, the Git view, the button.
    private func gitChanged() {
        let p = Palette.current
        gitButton.contentTintColor = showingGit ? p.accent : p.secondaryText
        // Grey outside a repository — unless the tree's marks are off: then nothing has asked
        // git yet, and the button is how to ask.
        gitButton.isEnabled = showingGit || git.repo != nil || (!git.wantsMarks && currentDir != nil)
        if showingGit { gitPane.update() }
        if searchState == nil, outline.numberOfRows > 0, outline.tableColumns.first != nil {
            outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows), columnIndexes: [0])
        }
    }

    private func gitIfShown(_ body: (GitWatcher) -> Void) {
        guard isViewLoaded, !view.isHiddenOrHasHiddenAncestor else { return }
        body(git)
    }

    private func gitPreferenceChanged() {
        let on = AppContext.shared.settings.preferences.gitMarks
        guard on != git.wantsMarks else { return }
        git.wantsMarks = on
        if on { git.reload() }
        gitChanged()
    }

    /// 显示 ▸ Git 面板, and the header's branch button: the Git view in the tree's place.
    @objc func toggleGit(_ sender: Any?) {
        setShowingGit(!showingGit)
    }

    func setShowingGit(_ on: Bool) {
        guard on != showingGit, isViewLoaded else { return }
        if on, searchState != nil { leaveSearch() }
        showingGit = on
        gitPane.isHidden = !on
        outline.enclosingScrollView?.isHidden = on
        filterField.isHidden = on
        if on { status.isHidden = true } else { status.isHidden = !(roots.isEmpty && currentDir != nil && statusText != nil) }
        installButton.isHidden = on || !(service?.state == .noServer && service?.installPlan != nil)
        git.wantsHistory = on
        if on { git.reload() }
        gitChanged()
    }
    private var statusText: String? { status.stringValue.isEmpty ? nil : status.stringValue }

    /// representedObject: the directory; nil = the selected folder.
    @objc private func toggleBookmark(_ sender: NSMenuItem) {
        guard let host = bookmarkHost,
              let dir = sender.representedObject as? String ?? selectedNodes.first(where: \.isDirectory)?.path else { return }
        let added = AppContext.shared.settings.toggleBookmark(dir, for: host)
        appLog.info("bookmark \(added ? "added" : "removed", privacy: .public): \(dir, privacy: .public)")
    }

    // MARK: Permissions (§6.4)

    @objc private func editPermissions() {
        let nodes = selectedNodes
        guard let first = nodes.first, let c = backend, let window = view.window else { return }
        let start = (first.attrs.permissions ?? 0o644) & 0o777
        let editor = PermissionsEditor(mode: start)
        let a = NSAlert()
        a.messageText = nodes.count == 1 ? L("“\(first.name)”的权限") : L("\(nodes.count) 个项目的权限")
        a.informativeText = nodes.count == 1 ? first.path : L("同一组权限会应用到全部选中项（各自的 setuid/setgid/sticky 位保持不变）。")
        a.accessoryView = editor
        a.addButton(withTitle: L("应用"))
        a.addButton(withTitle: L("取消")).keyEquivalent = "\u{1b}"
        a.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self, let rwx = editor.mode else { return }
            Task { await self.applyPermissions(rwx, to: nodes, using: c) }
        }
    }

    func applyPermissions(_ rwx: UInt32, to nodes: [RemoteNode], using c: FileBackend) async {
        var dirs = Set<String>()
        for n in nodes {
            let mode = FileMode.applying(rwx, to: n.attrs.permissions ?? 0)
            do { try await c.setMode(n.path, mode) } catch { showError(L("修改“\(n.name)”的权限失败"), error); break }
            dirs.insert(RemotePath.parent(n.path))
        }
        dirs.forEach { reload(dir: $0) }
    }

    @objc private func goBack() {
        guard let cur = currentDir, let d = backStack.popLast() else { return }
        forwardStack.append(cur)
        navigate(to: d, quiet: false, select: cur, history: false)
    }

    @objc private func goForward() {
        guard let cur = currentDir, let d = forwardStack.popLast() else { return }
        backStack.append(cur)
        navigate(to: d, quiet: false, select: cur, history: false)
    }

    private func updateHistoryButtons() {
        let ready = isReady
        backButton?.isEnabled = ready && !backStack.isEmpty
        forwardButton?.isEnabled = ready && !forwardStack.isEmpty
    }

    /// Mouse side buttons: back and forward, as in Finder and browsers.
    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 3: goBack()
        case 4: goForward()
        default: super.otherMouseDown(with: event)
        }
    }

    /// Up one level, selecting the folder just left (§6.4).
    @objc private func goUp() {
        guard let d = currentDir, d != "/" else { return }
        navigate(to: RemotePath.parent(d), select: d)
    }
    @objc private func goHome() { if let h = backend?.home { navigate(to: h) } }

    /// Re-lists the current directory and the expanded folders in place: the tree keeps its
    /// shape (§6.4). With nothing listed yet, a full navigate says what is wrong.
    @objc private func refresh() {
        git.reload()
        relist()
    }

    /// The current directory and the expanded folders, listed again in place.
    private func relist() {
        guard let d = currentDir else { return }
        guard !roots.isEmpty else { navigate(to: d); return }
        reload(dir: d, reportErrors: true)
        for n in expandedNodes() { reload(dir: n.path) }
    }

    /// A directory opens; a file opens its directory with the file selected (§6.4).
    @objc private func pathEntered() { enterPath(pathField.stringValue) }

    /// What was typed or pasted (quotes, escapes, a file URL or an scp address are taken off),
    /// with `~` from this host's home and relative paths from the current directory.
    private func enterPath(_ text: String) {
        let typed = PathInput.clean(text)
        guard !typed.isEmpty else { endPathEditing(restore: true); return }
        let p = TerminalLink.resolve(typed, base: currentDir, home: backend?.home) ?? typed
        endPathEditing(restore: false)
        // The panel may show another host by the time the answer is back (a tab switched
        // meanwhile): the path was typed for this one.
        let asked = backend
        Task {
            let a = try? await asked?.stat(p)
            guard backend === asked else { return }
            if let a, !a.isDirectory {
                navigate(to: RemotePath.parent(p), select: p)
            } else {
                navigate(to: p)
            }
        }
    }

    // MARK: Path bar (§6.4)

    /// Shows `path` in the path bar; `warning` (a follow that failed) colours it orange for
    /// a few seconds and explains in the tooltip.
    private func setPathText(_ path: String, warning: String? = nil) {
        pathField.stringValue = path
        pathField.toolTip = warning
        crumbs.toolTip = warning ?? path
        updateCrumbs(warning: warning != nil)
        guard warning != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated { self?.updateCrumbs(warning: false) }
        }
    }

    private var crumbWarning = false
    /// Paths of the segments hidden behind "…" (shown as a menu).
    private var hiddenCrumbs: [(title: String, path: String)] = []

    private func updateCrumbs(warning: Bool? = nil) {
        if let warning { crumbWarning = warning }
        let path = currentDir ?? pathField.stringValue
        let (titles, paths) = Self.crumbs(for: path, home: backend?.home)
        // Whole names: the first segment and as many of the last as fit, "…" between.
        let width = max(60, crumbs.bounds.width - 8)
        let font = Fonts.mono
        func w(_ t: String) -> CGFloat { (t as NSString).size(withAttributes: [.font: font]).width + 22 }
        let keep = Self.fit(titles.map(w), width: width, ellipsis: w("…"))
        var shownTitles: [String] = [], shownPaths: [String] = []
        hiddenCrumbs = []
        for i in titles.indices {
            if keep.contains(i) { shownTitles.append(titles[i]); shownPaths.append(paths[i]) }
            else {
                if hiddenCrumbs.isEmpty { shownTitles.append("…"); shownPaths.append("") }
                hiddenCrumbs.append((titles[i], paths[i]))
            }
        }
        crumbPaths = shownPaths
        let colour = crumbWarning ? Palette.current.warn : Palette.current.inPanel(Palette.current.text)
        crumbs.pathItems = shownTitles.map { t in
            let item = NSPathControlItem()
            item.attributedTitle = NSAttributedString(string: t, attributes: [.font: font, .foregroundColor: colour])
            return item
        }
    }

    /// Indexes of segments to show whole: the first, then from the last backwards while the
    /// widths (plus an ellipsis when something is left out) fit.
    static func fit(_ widths: [CGFloat], width: CGFloat, ellipsis: CGFloat) -> Set<Int> {
        guard !widths.isEmpty else { return [] }
        if widths.reduce(0, +) <= width { return Set(widths.indices) }
        var keep: Set<Int> = [0, widths.count - 1]
        var used = widths[0] + (widths.count > 1 ? widths[widths.count - 1] : 0) + ellipsis
        var i = widths.count - 2
        while i > 0, used + widths[i] <= width { keep.insert(i); used += widths[i]; i -= 1 }
        return keep
    }

    /// Segments of `path` and the directory each opens: `~` first inside home, else `/`.
    static func crumbs(for path: String, home: String?) -> (titles: [String], paths: [String]) {
        guard path.hasPrefix("/") else { return ([path], [path]) }
        var titles: [String], paths: [String], rest: Substring
        if let home, home != "/", path == home || path.hasPrefix(home + "/") {
            titles = ["~"]; paths = [home]; rest = path.dropFirst(home.count)
        } else {
            titles = ["/"]; paths = ["/"]; rest = Substring(path)
        }
        var cur = paths[0]
        for part in rest.split(separator: "/") {
            cur = cur == "/" ? "/" + part : cur + "/" + part
            titles.append(String(part)); paths.append(cur)
        }
        return (titles, paths)
    }

    @objc private func crumbClicked() {
        guard let item = crumbs.clickedPathItem, let i = crumbs.pathItems.firstIndex(of: item), crumbPaths.indices.contains(i) else {
            beginPathEditing(); return
        }
        if crumbPaths[i].isEmpty { showHiddenCrumbs(); return }
        openCrumb(i)
    }

    /// "…": the levels it stands for, as a menu.
    private func showHiddenCrumbs() {
        let menu = NSMenu()
        for (t, p) in hiddenCrumbs {
            let item = menu.addItem(withTitle: t, action: #selector(hiddenCrumbChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = p
            item.toolTip = p
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: crumbs.bounds.height + 2), in: crumbs)
    }

    @objc private func hiddenCrumbChosen(_ item: NSMenuItem) {
        guard let p = item.representedObject as? String, let cur = currentDir else { return }
        let rest = cur.dropFirst(p == "/" ? 1 : p.count + 1).split(separator: "/").first.map(String.init)
        navigate(to: p, select: rest.map { RemotePath.join(p, $0) })
    }

    /// Opens segment `i`; going up selects the folder on the way back down, as ⌫ does.
    private func openCrumb(_ i: Int) {
        let target = crumbPaths[i]
        guard !target.isEmpty else { showHiddenCrumbs(); return }
        guard target != currentDir else { beginPathEditing(); return }
        let next = crumbPaths.indices.contains(i + 1) && !crumbPaths[i + 1].isEmpty ? crumbPaths[i + 1] : nil
        navigate(to: target, select: next)
    }

    /// The text field in place of the segments (⌘L, a click on empty space, "/" or "~").
    @objc func beginPathEditing() {
        guard isReady else { return }
        crumbs.isHidden = true
        pathField.isHidden = false
        view.window?.makeFirstResponder(pathField)
        pathField.currentEditor()?.selectAll(nil)
    }

    private func endPathEditing(restore: Bool) {
        guard !pathField.isHidden else { return }
        if restore, let d = currentDir { pathField.stringValue = d }
        pathField.isHidden = true
        crumbs.isHidden = false
        if view.window?.firstResponder === pathField.currentEditor() { view.window?.makeFirstResponder(outline) }
    }

    // MARK: Sorting (§6.4)

    @objc private func showSortMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (key, title) in [(FileSort.Key.name, L("名称")), (.modified, L("修改时间")), (.size, L("大小"))] {
            let item = menu.addItem(withTitle: title, action: #selector(sortKeyChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.state = sort.key == key ? .on : .off
        }
        menu.addItem(.separator())
        for (asc, title) in [(true, L("升序")), (false, L("降序"))] {
            let item = menu.addItem(withTitle: title, action: #selector(sortOrderChosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = asc ? 1 : 0
            item.state = sort.ascending == asc ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func sortKeyChosen(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let key = FileSort.Key(rawValue: raw) else { return }
        // Newest and largest first are what one usually wants from those orders.
        setSort(FileSort(key: key, ascending: key == .name))
    }

    @objc private func sortOrderChosen(_ item: NSMenuItem) {
        setSort(FileSort(key: sort.key, ascending: item.tag == 1))
    }

    /// Re-sorts the loaded tree in place: same nodes, so expansion and selection stay.
    private func setSort(_ s: FileSort) {
        guard s != sort else { return }
        sort = s
        s.save()
        let expanded = expandedNodes()
        let selected = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? RemoteNode }
        func resort(_ nodes: [RemoteNode]) -> [RemoteNode] {
            for n in nodes { if let kids = n.children { n.children = resort(kids) } }
            return sorted(nodes)
        }
        roots = roots.filter(\.isParentLink) + resort(roots.filter { !$0.isParentLink })
        outline.reloadData()
        restoreExpansion(expanded)
        outline.selectRowIndexes(IndexSet(selected.map { outline.row(forItem: $0) }.filter { $0 >= 0 }), byExtendingSelection: false)
    }

    /// Folders first, then the chosen order (names break ties).
    private func sorted(_ nodes: [RemoteNode]) -> [RemoteNode] {
        nodes.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let byName = a.name.localizedStandardCompare(b.name) == .orderedAscending
            switch sort.key {
            case .name: return sort.ascending ? byName : !byName && a.name != b.name
            case .modified:
                let x = a.attrs.mtime ?? 0, y = b.attrs.mtime ?? 0
                return x == y ? byName : (sort.ascending ? x < y : x > y)
            case .size:
                let x = a.isDirectory ? 0 : a.attrs.size ?? 0, y = b.isDirectory ? 0 : b.attrs.size ?? 0
                return x == y ? byName : (sort.ascending ? x < y : x > y)
            }
        }
    }

    /// The directory a toolbar/menu action targets: the selected directory, else current.
    private var targetDirectory: String? {
        let sel = selectedNodes
        if sel.count == 1, sel[0].isDirectory { return sel[0].path }
        return currentDir
    }

    private var selectedNodes: [RemoteNode] {
        var rows = outline.selectedRowIndexes
        if outline.clickedRow >= 0 && !rows.contains(outline.clickedRow) { rows = [outline.clickedRow] }
        return rows.compactMap { outline.item(atRow: $0) as? RemoteNode }.filter { !$0.isParentLink }
    }

    @objc private func doubleClicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? RemoteNode else { return }
        open(node)
    }

    #if DEBUG
    var openedForTests: [String] = []
    var outlineRoots: [RemoteNode] { roots }
    var outlineForTests: NSOutlineView { outline }
    func setDraggedForTests(_ nodes: [RemoteNode]) { draggedNodes = nodes }
    func setFollowForTests(_ on: Bool) { followTerminal = on }
    func toggleFollowForTests() { toggleFollow() }
    var filterTextForTests: String { filterField.stringValue }
    func refreshForTests() { refresh() }
    var currentDirForTests: String? { currentDir }
    /// The columns against the visible width: how far the last shown column ends past the
    /// visible width (> 0: cut off), and the gap it leaves before the edge.
    var columnFitForTests: (overflow: Int, shown: [String], clip: Int) {
        guard let clip = outline.enclosingScrollView?.contentView else { return (0, [], 0) }
        outline.layoutSubtreeIfNeeded()
        let shown = outline.tableColumns.filter { !$0.isHidden }
        let last = outline.tableColumns.lastIndex { !$0.isHidden } ?? 0
        return (Int((outline.rect(ofColumn: last).maxX - clip.bounds.width).rounded()), shown.map { "\($0.identifier.rawValue) \(Int($0.width))" }, Int(clip.bounds.width))
    }
    func expandLastFolderForTests() {
        for r in (0..<outline.numberOfRows).reversed() where !outline.isItemExpanded(outline.item(atRow: r)) && outline.isExpandable(outline.item(atRow: r)) {
            outline.expandItem(outline.item(atRow: r)); return
        }
    }
    func collapseFirstFolderForTests() {
        for r in 0..<outline.numberOfRows where outline.isItemExpanded(outline.item(atRow: r)) { outline.collapseItem(outline.item(atRow: r)); return }
    }
    /// The first row's cells where they stand now, without laying anything out.
    var drawnRowForTests: String {
        let row = outline.rows(in: outline.visibleRect).location
        guard row >= 0, let r = outline.rowView(atRow: min(row + 1, outline.numberOfRows - 1), makeIfNecessary: false) else { return "-" }
        return "table \(Int(outline.frame.width)) row \(Int(r.frame.width)) cells " + r.subviews.map { "\(Int($0.frame.minX))-\(Int($0.frame.maxX))" }.joined(separator: " ")
    }
    /// As with a mouse connected: scrollers shown and taking room.
    func useLegacyScrollerForTests() { outline.enclosingScrollView?.scrollerStyle = .legacy }
    var backendForTests: FileBackend? { backend }
    func toggleBookmarkForTests(_ dir: String) {
        let item = NSMenuItem()
        item.representedObject = dir
        toggleBookmark(item)
    }
    var bookmarkHostForTests: String? { bookmarkHost }
    var isLocalForTests: Bool { isLocal }
    var headerForTests: PanelHeader { header }
    var hiddenButtonForTests: NSButton { hiddenButton }
    var followForTests: Bool { followTerminal }
    func setFilterForTests(_ q: String) { filterField.stringValue = q; applyFilter() }
    var filterFieldForTests: NSTextField { filterField }
    var statusForTests: String { status.isHidden ? "" : status.stringValue }
    func goUpForTests() { goUp() }
    func goBackForTests() { goBack() }
    func editLocallyForTests(_ path: String) {
        if let n = findNode(path, in: roots) ?? roots.first(where: { $0.path == path }) { editLocally(n, app: nil) }
    }
    func copyForTests(_ paths: [String], cut: Bool) {
        outline.deselectAll(nil)
        for p in paths { if let n = findNode(p, in: roots) ?? roots.first(where: { $0.path == p }), case let r = outline.row(forItem: n), r >= 0 { outline.selectRowIndexes([r], byExtendingSelection: true) } }
        if cut { self.cut(nil) } else { self.copy(nil) }
    }
    func pasteForTests() async {
        guard let dir = targetDirectory, let clip = FileClipboard.shared.current else { return }
        await paste(clip, into: dir)
    }
    var searchBannerForTests: String? { searchState == nil ? nil : searchLabel.stringValue }
    var displayNamesForTests: [String] { roots.map { $0.display ?? $0.name } }
    func leaveSearchForTests() { leaveSearch() }
    var gitPaneForTests: GitPaneView { gitPane }
    var gitButtonEnabledForTests: Bool { gitButton.isEnabled }
    var headerTitleForTests: String { header.title }
    func revealResultForTests() { revealResult() }
    func togglePreviewForTests() { togglePreview() }
    var previewForTests: (visible: Bool, items: [String]) { (previewVisible, previewURLs.map(\.lastPathComponent)) }
    func computeSizeForTests() { computeSize() }
    func extractForTests() { extractSelected() }
    func compressForTests(_ nodes: [String], as name: String) async {
        let sel = nodes.compactMap { p in findNode(p, in: roots) ?? roots.first { $0.path == p } }
        guard let first = sel.first else { return }
        let dir = RemotePath.parent(first.path)
        _ = await runShown(L("压缩为 \(name)："), sel.map(\.path), cwd: dir, FileArchive.compressScript, [dir, name] + sel.map(\.name))
        reload(dir: dir)
    }
    func computedSizeForTests(_ path: String) -> UInt64? {
        (findNode(path, in: roots) ?? roots.first { $0.path == path })?.computedSize?.bytes
    }
    var crumbTitlesForTests: [String] { crumbs.pathItems.map(\.title) }
    var crumbPathsForTests: [String] { crumbPaths }
    var pathEditingForTests: Bool { !pathField.isHidden }
    func clickCrumbForTests(_ i: Int) { if crumbPaths.indices.contains(i) { openCrumb(i) } }
    func setSortForTests(_ s: FileSort) { setSort(s) }
    func copyNameForTests() { copyName() }
    func copyScpForTests() { copyScpAddress() }
    func downloadToDownloadsForTests() { downloadToDownloads() }
    var expandedPathsForTests: [String] { expandedNodes().map(\.path) }
    var scrollYForTests: CGFloat { outline.enclosingScrollView?.contentView.bounds.origin.y ?? 0 }
    func goForwardForTests() { goForward() }
    var historyForTests: (back: Int, forward: Int) { (backStack.count, forwardStack.count) }
    func openTerminalHereForTests(_ dir: String) { onOpenTerminal?(dir) }
    func selectForTests(_ path: String) {
        if let n = findNode(path, in: roots) ?? roots.first(where: { $0.path == path }), case let row = outline.row(forItem: n), row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
        }
    }
    func renameForTests() { renameSelected() }
    var renameFieldForTests: NSTextField? { renaming?.field }
    func openForTests(_ path: String) {
        if let n = findNode(path, in: roots) ?? roots.first(where: { $0.path == path }) { open(n) }
    }
    func createFileForTests(_ name: String, in dir: String) async { await createFile(name, in: dir) }
    func nodeSizeForTests(_ path: String) -> UInt64? {
        (findNode(path, in: roots) ?? roots.first(where: { $0.path == path }))?.attrs.size
    }
    var rootNamesForTests: [String] { roots.filter { !$0.isParentLink }.map(\.name) }
    func enterPathForTests(_ p: String) { pathField.stringValue = p; pathEntered() }
    /// A paste and Return the way the keyboard does them: the text goes into the field
    /// editor from a private pasteboard (the author's clipboard is untouched), then
    /// Return goes through `doCommand(by:)`, as from the keyboard. Returns what the field held.
    func pastePathAndReturnForTests(_ text: String, clickAway: Bool = false) -> String {
        beginPathEditing()
        guard let ed = pathField.currentEditor() as? NSTextView else { return "<no editor>" }
        let pb = NSPasteboard(name: .init("dev.carterm.selftest.\(UUID().uuidString)"))
        pb.clearContents()
        pb.setString(text, forType: .string)
        ed.selectAll(nil)
        _ = ed.readSelection(from: pb)
        pb.releaseGlobally()
        let held = ed.string
        if clickAway { view.window?.makeFirstResponder(outline) }
        else { ed.doCommand(by: #selector(NSResponder.insertNewline(_:))) }   // what the Return key sends
        return held
    }
    func cdHereForTests() { cdHere() }
    var pathFieldForTests: String { pathField.stringValue }
    var selectedPathsForTests: [String] {
        outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? RemoteNode)?.path }
    }
    func expandForTests(_ path: String) {
        if let n = findNode(path, in: roots) ?? roots.first(where: { $0.path == path }) { outline.expandItem(n) }
    }
    func isExpandedForTests(_ path: String) -> Bool {
        (findNode(path, in: roots) ?? roots.first(where: { $0.path == path })).map { outline.isItemExpanded($0) } ?? false
    }
    #endif

    /// Row under the keyboard selection, including "..".
    private var focusedNode: RemoteNode? {
        outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) as? RemoteNode : nil
    }

    /// Directories navigate; files open in the remote editor in a new tab.
    private func open(_ node: RemoteNode) {
        if node.isParentLink { goUp() }
        else if node.isDirectory { navigate(to: node.path) }
        else { openByContent(node) }
    }

    /// Text in the editor, binary in the Mac's default app (§6.4). A file that cannot be
    /// read goes to the editor, which says why.
    private func openByContent(_ node: RemoteNode) {
        guard let c = backend else { return }
        // The user's rule for this suffix comes first (§6.4).
        if let rule = OpenRule.match(node.name, in: AppContext.shared.settings.preferences.openRules) {
            if rule.syncBack, !isLocal {
                switch rule.action {
                case .defaultApp: editLocally(node, app: nil); return
                case .app(let path): editLocally(node, app: URL(fileURLWithPath: path)); return
                case .editor: break
                }
            }
            switch rule.action {
            case .editor: onEditFile?(node.path)
            case .defaultApp: openInDefaultApp([node])
            case .app(let path): openInDefaultApp([node], app: URL(fileURLWithPath: path))
            }
            return
        }
        Task {
            let head = try? await c.readPrefix(node.path, length: FileSniff.prefixLength)
            if let head, FileSniff.isBinary(head) { openInDefaultApp([node]) } else { onEditFile?(node.path) }
        }
    }

    @objc private func editSelectedWithSudo() {
        for n in selectedNodes where !n.isDirectory { onEditFileWithSudo?(n.path) }
    }

    @objc private func editSelected() {
        for n in selectedNodes where !n.isDirectory { onEditFile?(n.path) }
    }

    @objc private func openSelectedInDefaultApp() {
        openInDefaultApp(selectedNodes.filter { !$0.isDirectory })
    }

    /// Local files open directly; remote ones are downloaded to a cache folder first (a copy:
    /// changes are not written back). Over 200 MB asks first.
    private func openInDefaultApp(_ nodes: [RemoteNode], app: URL? = nil) {
        guard !nodes.isEmpty else { return }
        if isLocal {
            for n in nodes { openLocally(URL(fileURLWithPath: n.path), app: app) }
            return
        }
        guard let q = service?.queue else { return }
        Task {
            let total = nodes.reduce(UInt64(0)) { $0 + ($1.attrs.size ?? 0) }
            if total > 200 << 20 {
                let size = Self.sizeFormatter.string(fromByteCount: Int64(total))
                guard await confirm(L("要下载 \(size) 后打开吗？"), detail: L("文件会下载到本机的缓存文件夹，用默认应用打开。在那里的修改不会写回服务器。"), ok: L("下载并打开"))
                else { return }
            }
            let base = Self.openedCache()
            for n in nodes {
                let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let job = q.download(n.path, toDirectory: dir, as: n.name)
                Task {
                    await job.wait()
                    if job.state == .done, let u = job.resultURL { self.openLocally(u, app: app) }
                }
            }
        }
    }

    /// `app`: that application; nil: the default one.
    private func openLocally(_ u: URL, app: URL? = nil) {
        #if DEBUG
        // Self-tests record instead of launching Preview & co. on the author's desktop.
        if UserDefaults.standard.bool(forKey: "selfTestNoOpen") {
            openedForTests.append(u.path + (app.map { " with " + $0.lastPathComponent } ?? ""))
            return
        }
        #endif
        guard let app else { NSWorkspace.shared.open(u); return }
        NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { appLog.error("open with \(app.path, privacy: .public): \(String(describing: error), privacy: .public)") }
        }
    }

    /// A local copy edited in a Mac app, uploaded on save (§6.4).
    private func editLocally(_ node: RemoteNode, app: URL?) {
        guard !isLocal else { openLocally(URL(fileURLWithPath: node.path), app: app); return }
        guard let s = service else { return }
        Task {
            if (node.attrs.size ?? 0) > 200 << 20 {
                let size = Self.sizeFormatter.string(fromByteCount: Int64(node.attrs.size ?? 0))
                guard await confirm(L("要下载 \(size) 来编辑吗？"), detail: L("保存后会整份上传回服务器。"), ok: L("下载并编辑")) else { return }
            }
            if let e = await EditSync.shared.edit(node.path, service: s, open: { [weak self] u in self?.openLocally(u, app: app) }) {
                showMessage(L("无法编辑“\(node.name)”"), e)
            }
        }
    }

    @objc private func editSelectedLocally() {
        for n in selectedNodes where !n.isDirectory { editLocally(n, app: nil) }
    }

    /// Right-click "open with another app": pick one for this time only (§6.4).
    @objc private func openSelectedWithOtherApp() {
        let nodes = selectedNodes.filter { !$0.isDirectory }
        guard !nodes.isEmpty, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L("打开")
        panel.message = isLocal ? L("选择用来打开的应用") : L("选择用来打开的应用（文件会先下载到本机，是副本）")
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let app = panel.url else { return }
            self?.openInDefaultApp(nodes, app: app)
        }
    }

    /// `~/Library/Caches/<bundle id>/Opened`, emptied of copies older than a day.
    static func openedCache() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.carterm.CarTerm", isDirectory: true)
            .appendingPathComponent("Opened", isDirectory: true)
        let old = Date().addingTimeInterval(-86_400)
        for u in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if m < old { try? fm.removeItem(at: u) }
        }
        return base
    }

    /// To the download folder from the settings (§6.4).
    @objc private func downloadToDownloads() {
        guard !isLocal else { return }
        let nodes = selectedNodes
        guard !nodes.isEmpty else { NSSound.beep(); return }
        download(nodes, to: AppContext.shared.downloadsDirectory, reveal: nodes.count == 1)
    }

    private var downloadsName: String {
        FileManager.default.displayName(atPath: AppContext.shared.downloadsDirectory.path)
    }

    private func updateDownloadTooltip() {
        downloadButton?.toolTip = L("下载选中项到“\(downloadsName)”（可在设置中更改）")
    }

    // MARK: Keyboard (panel navigation without the mouse)

    private func key(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.contains(.command)
        switch e.keyCode {
        case 36, 76: // Return / Enter: open
            if let n = focusedNode { open(n) }
            return true
        case 125 where cmd: // Cmd+Down: open
            if let n = selectedNodes.first { open(n) }
            return true
        case 126 where cmd, 51 where !cmd: // Cmd+Up, Backspace: parent
            goUp()
            return true
        case 117, 51 where cmd: // Forward Delete, Cmd+Backspace: delete
            deleteSelected()
            return true
        case 120: // F2: rename
            renameSelected()
            return true
        case 49 where !cmd: // Space: Quick Look
            togglePreview()
            return true
        case 37 where cmd: // Cmd+L: type a path
            beginPathEditing()
            return true
        case 33 where cmd: // Cmd+[: back
            goBack()
            return true
        case 30 where cmd: // Cmd+]: forward
            goForward()
            return true
        case 96: // F5: refresh
            refresh()
            return true
        case 53 where searchState != nil: // Esc leaves search results
            leaveSearch()
            return true
        case 3 where cmd && e.modifierFlags.contains(.shift): // Shift+Cmd+F: search in this folder
            searchHere()
            return true
        case 53 where !filterField.stringValue.isEmpty: // Esc clears the filter
            filterField.stringValue = ""
            applyFilter()
            return true
        default:
            break
        }
        // "/" and "~" start typing a path; other printable characters filter.
        if e.modifierFlags.intersection([.command, .control, .option]).isEmpty, let ch = e.characters, ch == "/" || ch == "~" {
            beginPathEditing()
            pathField.stringValue = ch
            pathField.currentEditor()?.selectedRange = NSRange(location: 1, length: 0)
            return true
        }
        // Printable characters start (or extend) the filter, like the sessions panel.
        if e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let ch = e.characters, ch.count == 1, let sc = ch.unicodeScalars.first, sc.value >= 0x21, sc.value < 0x7f {
            filterField.stringValue += ch
            applyFilter()
            view.window?.makeFirstResponder(filterField)
            filterField.currentEditor()?.selectedRange = NSRange(location: filterField.stringValue.utf16.count, length: 0)
            return true
        }
        return false
    }

    // MARK: File operations

    @objc private func newFolder() {
        guard let dir = targetDirectory else { return }
        prompt(title: L("新建文件夹"), message: L("在 \(dir) 中"), value: L("新建文件夹")) { [weak self] name in
            guard let self, let c = self.backend else { return }
            guard RemotePath.isSafeComponent(name) else { NSSound.beep(); return }
            Task {
                do {
                    try await c.mkdir(RemotePath.join(dir, name))
                    self.reload(dir: dir)
                } catch { self.showError(L("新建文件夹失败"), error) }
            }
        }
    }

    /// An empty file in the selected folder (else the current one), then the editor (§6.4).
    @objc private func newFile() {
        guard let dir = targetDirectory else { return }
        prompt(title: L("新建文件"), message: L("在 \(dir) 中"), value: "") { [weak self] name in
            Task { await self?.createFile(name, in: dir) }
        }
    }

    private func createFile(_ name: String, in dir: String) async {
        guard let c = backend else { return }
        guard RemotePath.isSafeComponent(name) else { NSSound.beep(); return }
        let path = RemotePath.join(dir, name)
        if (try? await c.lstat(path)) != nil { showMessage(L("“\(name)”已存在"), L("没有改动已有的项目。")); return }
        do {
            try await c.createFile(path)
            reload(dir: dir)
            onEditFile?(path)
        } catch { showError(L("新建文件失败"), error) }
    }

    /// Edits the name in place (§6.4): the base name is selected, Return or clicking away
    /// commits, Esc cancels.
    @objc private func renameSelected() {
        guard renaming == nil, let node = selectedNodes.first else { return }
        let row = outline.row(forItem: node)
        guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        renaming = (node, field)
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = Palette.current.terminalBackground
        field.textColor = Palette.current.text
        field.focusRingType = .exterior
        field.delegate = self
        view.window?.makeFirstResponder(field)
        // Finder-style: the name without its extension ("archive.tar.gz" keeps ".gz").
        let ext = node.isDirectory ? "" : (node.name as NSString).pathExtension
        let base = ext.isEmpty || node.name.hasPrefix(".") && !node.name.dropFirst().contains(".")
            ? node.name.utf16.count : node.name.utf16.count - ext.utf16.count - 1
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: max(0, base))
    }

    /// Ends the inline edit; renames unless cancelled or unchanged.
    private func finishRename(cancelled: Bool) {
        guard let (node, field) = renaming else { return }
        renaming = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.delegate = nil
        field.stringValue = node.name
        outline.reloadItem(node)
        view.window?.makeFirstResponder(outline)
        guard !cancelled, !name.isEmpty, name != node.name else { return }
        guard RemotePath.isSafeComponent(name) else { NSSound.beep(); return }
        rename(node, to: name)
    }

    private func rename(_ node: RemoteNode, to name: String) {
        guard let c = backend else { return }
        let parent = RemotePath.parent(node.path)
        let dest = RemotePath.join(parent, name)
        Task {
            do {
                if (try? await c.lstat(dest)) != nil {
                    guard await self.confirm(L("“\(name)”已存在，要替换吗？"), destructive: true) else { return }
                    try await c.delete(dest)
                }
                try await c.rename(node.path, dest)
                self.reload(dir: parent)
                // Select the renamed item once it is listed.
                try? await Task.sleep(for: .milliseconds(300))
                let n = parent == self.currentDir ? self.roots.first { $0.path == dest } : self.findNode(dest, in: self.roots)
                if let n, case let row = self.outline.row(forItem: n), row >= 0 {
                    self.outline.selectRowIndexes([row], byExtendingSelection: false)
                }
            } catch { self.showError(L("重命名失败"), error) }
        }
    }

    @objc private func deleteSelected() {
        let nodes = selectedNodes
        guard !nodes.isEmpty, let c = backend else { return }
        let what = nodes.count == 1 ? "“\(nodes[0].name)”" : L("\(nodes.count) 个项目")
        let hasDir = nodes.contains { $0.isDirectory }
        let detail = c.isLocal ? L("可以在废纸篓中恢复。")
            : hasDir ? L("文件夹会连同其中所有内容一起删除，无法撤销。") : L("此操作无法撤销。")
        Task {
            let question = c.isLocal ? L("要把\(what)移到废纸篓吗？") : L("要删除\(what)吗？")
            guard await confirm(question, detail: detail, destructive: true, ok: c.deleteVerb) else { return }
            var dirs = Set<String>()
            for n in nodes {
                do { try await c.delete(n.path) } catch {
                    showError(c.isLocal ? L("无法把“\(n.name)”移到废纸篓") : L("无法删除“\(n.name)”"), error)
                    break
                }
                dirs.insert(RemotePath.parent(n.path))
            }
            dirs.forEach { reload(dir: $0) }
        }
    }

    @objc private func downloadSelected() {
        let nodes = selectedNodes
        guard !nodes.isEmpty, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("下载到这里")
        panel.directoryURL = AppContext.shared.downloadsDirectory
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let dir = panel.url else { return }
            self?.download(nodes, to: dir, reveal: false)
        }
    }

    private func download(_ nodes: [RemoteNode], to dir: URL, reveal: Bool) {
        guard let q = service?.queue else { return }
        for n in nodes {
            let job = q.download(n.path, toDirectory: dir, as: uniqueLocalName(n.name, in: dir))
            if reveal {
                Task {
                    await job.wait()
                    if job.state == .done, let u = job.resultURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                }
            }
        }
    }

    @objc private func uploadChoose() {
        guard let dir = targetDirectory, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = L("上传")
        panel.message = L("上传到 \(dir)")
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK else { return }
            self?.upload(panel.urls, to: dir)
        }
    }

    /// Asks before replacing existing remote items, then queues the uploads.
    func upload(_ urls: [URL], to dir: String) {
        if let local = backend as? LocalBackend { copyLocal(urls, into: dir, using: local); return }
        guard let c = try? service?.browser(), let q = service?.queue else { return }
        Task {
            var conflicts: [String] = []
            for u in urls where (try? await c.lstat(RemotePath.join(dir, u.lastPathComponent))) != nil {
                conflicts.append(u.lastPathComponent)
            }
            if !conflicts.isEmpty {
                let list = conflicts.prefix(5).joined(separator: L("、")) + (conflicts.count > 5 ? L(" 等") : "")
                guard await confirm(L("\(dir) 中已有同名项目：\(list)"), detail: L("上传会覆盖同名文件，文件夹会合并。"), destructive: true, ok: L("覆盖"))
                else { return }
            }
            for u in urls {
                let job = q.upload(u, toDirectory: dir)
                Task {
                    await job.wait()
                    if job.state == .done { reload(dir: dir) }
                }
            }
        }
    }

    /// Finder items dropped on the local panel are copied (like Finder across folders).
    private func copyLocal(_ urls: [URL], into dir: String, using local: LocalBackend) {
        Task {
            let conflicts = urls.map(\.lastPathComponent).filter { FileManager.default.fileExists(atPath: RemotePath.join(dir, $0)) }
            if !conflicts.isEmpty {
                guard await confirm(L("\(dir) 中已有同名项目：\(conflicts.prefix(5).joined(separator: L("、")))"),
                                    detail: L("原有项目会被移到废纸篓。"), destructive: true, ok: L("替换"))
                else { return }
                for name in conflicts { try? await local.delete(RemotePath.join(dir, name)) }
            }
            do { try local.copy(urls, into: dir) } catch { showError(L("拷贝失败"), error) }
            reload(dir: dir)
        }
    }

    /// Moves items into `dir` (SFTP rename, falling back to `mv` on the server across
    /// filesystems; FileManager locally); asks before replacing existing names.
    private func move(_ nodes: [RemoteNode], into dir: String) {
        guard let c = backend, !nodes.isEmpty else { return }
        Task {
            var conflicts: [String] = []
            for n in nodes where (try? await c.lstat(RemotePath.join(dir, n.name))) != nil { conflicts.append(n.name) }
            if !conflicts.isEmpty {
                guard await confirm(L("\(dir) 中已有同名项目：\(conflicts.prefix(5).joined(separator: L("、")))"),
                                    detail: L("移动会替换它们（文件夹会被整个替换）。"), destructive: true, ok: L("替换"))
                else { return }
            }
            var touched = Set([dir])
            for n in nodes {
                let dest = RemotePath.join(dir, n.name)
                do {
                    if conflicts.contains(n.name) { try await c.delete(dest) }
                    try await c.move(n.path, dest)
                    touched.insert(RemotePath.parent(n.path))
                } catch {
                    showError(L("移动 \(n.name) 失败"), error)
                    break
                }
            }
            touched.forEach { reload(dir: $0) }
        }
    }

    @objc private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting(selectedNodes.map { URL(fileURLWithPath: $0.path) })
    }


    @objc private func copyPath() { copyLines(selectedNodes.map(\.path)) }
    @objc private func copyName() { copyLines(selectedNodes.map(\.name)) }

    /// `alias:path` for scp (SSH hosts only); quoted when the path needs it.
    @objc private func copyScpAddress() {
        guard let host = service?.target, !host.isContainer else { return }
        copyLines(selectedNodes.map { host.value + ":" + SSHCommandLine.shellQuoteIfNeeded($0.path) })
    }

    private func copyLines(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    // MARK: Quick Look (§6.4)

    private var previewVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    private func togglePreview() {
        if previewVisible { QLPreviewPanel.shared().orderOut(nil); return }
        Task {
            guard await preparePreview(alert: true), let panel = QLPreviewPanel.shared() else { return }
            // Also set directly: the panel finds its controller through the key window's
            // responder chain, which misses the panel when carTerm is not the active app.
            panel.dataSource = self
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// The selected files as local URLs: this Mac's directly, a host's downloaded to the
    /// cache unless larger than the limit in the settings. False when there is nothing to show.
    private func preparePreview(alert: Bool) async -> Bool {
        previewToken += 1
        let token = previewToken
        let files = selectedNodes.filter { !$0.isDirectory }
        guard !files.isEmpty else { return false }
        if isLocal {
            previewURLs = files.map { URL(fileURLWithPath: $0.path) }
            return true
        }
        guard let q = service?.queue else { return false }
        let limitMB = AppContext.shared.settings.preferences.previewMaxMB
        let limit = UInt64(max(1, limitMB)) << 20
        let (small, big) = (files.filter { ($0.attrs.size ?? 0) <= limit }, files.filter { ($0.attrs.size ?? 0) > limit })
        if small.isEmpty {
            if alert, let b = big.first {
                let size = Self.sizeFormatter.string(fromByteCount: Int64(b.attrs.size ?? 0))
                showMessage(L("“\(b.name)”太大，不预览"), L("它有 \(size)，超过设置里的远程文件预览上限 \(limitMB) MB（设置 ▸ 文件）。"))
            }
            return false
        }
        var urls: [URL] = []
        for n in small {
            let dir = Self.openedCache().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let job = q.download(n.path, toDirectory: dir, as: n.name)
            await job.wait()
            guard token == previewToken else { return false }        // the selection moved on
            if job.state == .done, let u = job.resultURL { urls.append(u) }
        }
        previewURLs = urls
        return !urls.isEmpty
    }

    /// While the preview is open it follows the selection (debounced: arrowing through a
    /// remote folder would otherwise download every file passed).
    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard previewVisible, !AgentPreview.shared.isShowing else { return }
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task {
                    if await self.preparePreview(alert: false), let panel = QLPreviewPanel.shared() {
                        panel.dataSource = self
                        panel.reloadData()
                    }
                }
            }
        }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { !AgentPreview.shared.isShowing }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if panel.dataSource === self { panel.dataSource = nil }
    }

    // MARK: Search in a folder (§6.4)

    @objc private func searchHere() {
        guard let dir = searchState?.dir ?? targetDirectory else { return }
        prompt(title: L("在文件夹中搜索"), message: L("在 \(dir) 及其子文件夹中按名称查找（不区分大小写，可用 * ?）"), value: searchState?.query ?? "") { [weak self] q in
            Task { await self?.search(q, in: dir) }
        }
    }

    func search(_ query: String, in dir: String) async {
        guard let c = backend, let saved = searchState?.saved ?? snapshot() else { return }
        let shownAtStart = currentDir
        let id = BackgroundCommands.shared.begin(host: c.hostLabel, kind: .command, text: "find \(dir) -iname \(FileSearch.pattern(query))", cwd: dir)
        let r = await c.runScript(FileSearch.script, arguments: [dir, FileSearch.pattern(query), showHidden ? "1" : "0"])
        let (paths, more) = FileSearch.parse(r.stdout)
        BackgroundCommands.shared.finish(id, status: r.status, detail: more ? L("\(paths.count)+ 个结果") : L("\(paths.count) 个结果"))
        // Types and sizes for the rows, a batch of requests at a time.
        var attrs: [String: SFTPAttributes] = [:]
        for chunk in stride(from: 0, to: paths.count, by: 32).map({ Array(paths[$0..<min($0 + 32, paths.count)]) }) {
            // Started together (the SFTP requests overlap), awaited in turn.
            let tasks = chunk.map { p in Task { (p, try? await c.lstat(p)) } }
            for t in tasks { let (p, a) = await t.value; if let a { attrs[p] = a } }
        }
        guard currentDir == shownAtStart else { return }   // the panel moved on meanwhile
        let prefix = dir == "/" ? "/" : dir + "/"
        let nodes = paths.compactMap { p -> RemoteNode? in
            guard let a = attrs[p] else { return nil }
            let n = RemoteNode(path: p, name: (p as NSString).lastPathComponent, attrs: a, parent: nil)
            n.display = p.hasPrefix(prefix) ? String(p.dropFirst(prefix.count)) : p
            return n
        }
        for n in nodes where n.attrs.isSymlink { n.linkTarget = try? await c.stat(n.path) }
        loadTask?.cancel()
        searchState = (saved, dir, query)
        roots = nodes.sorted { ($0.display ?? $0.name).localizedStandardCompare($1.display ?? $1.name) == .orderedAscending }
        outline.reloadData()
        let folder = dir == "/" ? "/" : (dir as NSString).lastPathComponent
        showSearchBanner(more ? L("在“\(folder)”中搜索“\(query)”：前 \(FileSearch.limit) 个结果")
                              : L("在“\(folder)”中搜索“\(query)”：\(nodes.count) 个结果"))
        searchLabel.toolTip = L("在 \(dir) 及其子文件夹中搜索名称包含“\(query)”的项目")
            + (more ? L("；结果超过 \(FileSearch.limit) 个，只显示前 \(FileSearch.limit) 个，可以换个更具体的名称") : "")
        status.stringValue = nodes.isEmpty ? L("没有找到名称包含“\(query)”的项目") : ""
        status.isHidden = !nodes.isEmpty
        view.window?.makeFirstResponder(outline)
    }

    @objc private func leaveSearch() {
        guard let s = searchState else { return }
        _ = restore(s.saved)
    }

    private func showSearchBanner(_ text: String?) {
        searchLabel.stringValue = text ?? ""
        searchLabel.textColor = Palette.current.text
        searchBanner.wantsLayer = true
        searchBanner.layer?.backgroundColor = Palette.current.accent2.withAlphaComponent(0.12).cgColor
        searchBanner.isHidden = text == nil
        bannerHeight.constant = text == nil ? 0 : 28
    }

    /// A result's folder, with the result selected.
    @objc private func revealResult() {
        guard let n = selectedNodes.first else { return }
        navigate(to: RemotePath.parent(n.path), select: n.path)
    }

    // MARK: Copy, cut, paste (§6.4)

    @objc func copy(_ sender: Any?) { clipSelected(cut: false) }
    @objc func cut(_ sender: Any?) { clipSelected(cut: true) }

    private func clipSelected(cut: Bool) {
        guard let c = backend else { return }
        let nodes = selectedNodes
        guard !nodes.isEmpty else { NSSound.beep(); return }
        FileClipboard.shared.set(nodes.map { .init(path: $0.path, name: $0.name, isDirectory: $0.isDirectory) }, from: c, cut: cut)
    }

    @objc func paste(_ sender: Any?) {
        guard let dir = targetDirectory, searchState == nil else { NSSound.beep(); return }
        if let clip = FileClipboard.shared.current {
            Task { await paste(clip, into: dir) }
            return
        }
        // Copied elsewhere (Finder): files on the system clipboard are uploaded or copied.
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { NSSound.beep(); return }
        upload(urls, to: dir)
    }

    private var canPaste: Bool {
        FileClipboard.shared.current != nil
            || NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    private func paste(_ clip: FileClipboard.Clip, into dir: String) async {
        guard let target = backend else { return }
        let items = clip.items.filter { !(clip.cut && RemotePath.parent($0.path) == dir) }
        guard !items.isEmpty else { return }
        if clip.cut, let bad = items.first(where: { !RemotePath.canMove($0.path, into: dir) }) {
            showMessage(L("不能把“\(bad.name)”移到它自己里面"), ""); return
        }
        // Names: a copy into its own folder gets "副本"; otherwise existing names are replaced
        // after asking.
        var taken = Set((try? await target.entries(dir))?.map(\.filename) ?? [])
        var plan: [(item: FileClipboard.Item, dest: String)] = []
        var conflicts: [String] = []
        for i in items {
            var name = i.name
            if !clip.cut && clip.backend.sameEnd(as: target) && RemotePath.parent(i.path) == dir {
                name = FileSearch.copyName(i.name, isDirectory: i.isDirectory, taken: taken)
            } else if taken.contains(name) { conflicts.append(name) }
            taken.insert(name)
            plan.append((i, RemotePath.join(dir, name)))
        }
        if !conflicts.isEmpty {
            guard await confirm(L("\(dir) 中已有同名项目：\(conflicts.prefix(5).joined(separator: L("、")))"),
                                detail: L("粘贴会替换它们（文件夹会被整个替换）。"), destructive: true, ok: L("替换")) else { return }
            for p in plan where conflicts.contains((p.dest as NSString).lastPathComponent) {
                do { try await target.delete(p.dest) } catch { showError(L("无法替换 \(p.dest)"), error); return }
            }
        }
        var failed: String?
        if clip.backend.sameEnd(as: target) {
            if clip.cut {
                for p in plan {
                    do { try await target.move(p.item.path, p.dest) } catch { failed = L("移动 \(p.item.name) 失败：\(String(describing: error))"); break }
                }
            } else {
                let id = BackgroundCommands.shared.begin(host: target.hostLabel, kind: .command,
                                                         text: FileArchive.describe("cp -Rp", plan.map(\.item.path)) + " → " + dir, cwd: dir)
                failed = await target.copyItems(plan.map { ($0.item.path, $0.dest) })
                BackgroundCommands.shared.finish(id, status: failed == nil ? 0 : 1, detail: failed ?? "")
            }
        } else {
            failed = await transfer(plan, from: clip.backend, to: target, dir: dir)
            if failed == nil, clip.cut {
                for p in plan { try? await clip.backend.delete(p.item.path) }
            }
        }
        if clip.cut && failed == nil { FileClipboard.shared.clear() }
        reload(dir: dir)
        for d in Set(plan.map { RemotePath.parent($0.item.path) }) where d != dir { reload(dir: d) }
        if let failed { showMessage(L("粘贴没有全部完成"), failed); return }
        try? await Task.sleep(for: .milliseconds(400))
        for p in plan { flash(p.dest, select: p.dest == plan.first?.dest) }
    }

    /// Between two sides through the transfer queues: upload, download, or download to a
    /// temporary folder on this Mac and upload from there (host to host).
    private func transfer(_ plan: [(item: FileClipboard.Item, dest: String)], from source: FileBackend,
                          to target: FileBackend, dir: String) async -> String? {
        func wait(_ job: TransferJob) async -> String? {
            await job.wait()
            if case .failed(let why) = job.state { return why }
            return job.state == .done ? nil : L("已取消")
        }
        let names = plan.map { ($0.dest as NSString).lastPathComponent }
        if source.isLocal, let q = target.sftpService?.queue {
            // Across sides a name is kept or replaced, never changed: upload as it is.
            for p in plan {
                if let e = await wait(q.upload(URL(fileURLWithPath: p.item.path), toDirectory: dir)) { return L("上传 \(p.item.name)：\(e)") }
            }
            return nil
        }
        guard let sq = source.sftpService?.queue else { return L("源主机已断开") }
        if target.isLocal {
            for (p, name) in zip(plan, names) {
                if let e = await wait(sq.download(p.item.path, toDirectory: URL(fileURLWithPath: dir), as: name)) { return L("下载 \(p.item.name)：\(e)") }
            }
            return nil
        }
        guard let tq = target.sftpService?.queue else { return L("目标主机已断开") }
        let tmp = Self.openedCache().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for (p, name) in zip(plan, names) {
            if let e = await wait(sq.download(p.item.path, toDirectory: tmp, as: name)) { return L("下载 \(p.item.name)：\(e)") }
            if let e = await wait(tq.upload(tmp.appendingPathComponent(name), toDirectory: dir)) { return L("上传 \(name)：\(e)") }
        }
        return nil
    }

    // MARK: Size, compress, extract (§6.4)

    /// Runs `script` where the files are, shown among the status line's background commands.
    private func runShown(_ verb: String, _ items: [String], cwd: String?, _ script: String, _ args: [String]) async -> SSHRunResult? {
        guard let c = backend else { return nil }
        let id = BackgroundCommands.shared.begin(host: c.hostLabel, kind: .command, text: FileArchive.describe(verb, items), cwd: cwd)
        let r = await c.runScript(script, arguments: args)
        BackgroundCommands.shared.finish(id, status: r.status, detail: r.status == 0 ? r.stdout : r.stderr)
        return r
    }

    @objc private func computeSize() {
        let nodes = selectedNodes
        guard !nodes.isEmpty else { return }
        Task {
            guard let r = await runShown("du -sk", nodes.map(\.path), cwd: currentDir, FileArchive.diskUsageScript, nodes.map(\.path)) else { return }
            let sizes = FileArchive.parseDiskUsage(r.stdout)
            let now = Date()
            for n in nodes { if let b = sizes[n.path] { n.computedSize = (b, now) } }
            for n in nodes { outline.reloadItem(n) }
            if r.status != 0 && sizes.isEmpty { showMessage(L("无法计算大小"), r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    @objc private func compressSelected() {
        let nodes = selectedNodes
        guard let first = nodes.first else { return }
        let dir = RemotePath.parent(first.path)
        guard nodes.allSatisfy({ RemotePath.parent($0.path) == dir }) else {
            showMessage(L("只能压缩同一个文件夹里的项目"), L("请在同一层里选择要压缩的文件。")); return
        }
        let base = nodes.count == 1 ? first.name : (dir as NSString).lastPathComponent
        let ext = isLocal ? "zip" : "tar.gz"
        prompt(title: L("压缩"), message: L("按扩展名选择格式：.zip、.tar.gz、.tar.xz、.tar.bz2、.tar"), value: "\(base.isEmpty ? "archive" : base).\(ext)") { [weak self] name in
            guard let self else { return }
            guard RemotePath.isSafeComponent(name), FileArchive.format(of: name) != nil else {
                self.showMessage(L("无法压缩为“\(name)”"), L("文件名需以 .zip、.tar.gz、.tgz、.tar.xz、.tar.bz2 或 .tar 结尾。")); return
            }
            Task {
                guard let r = await self.runShown(L("压缩为 \(name)："), nodes.map(\.path), cwd: dir, FileArchive.compressScript,
                                                  [dir, name] + nodes.map(\.name)) else { return }
                self.reload(dir: dir)
                if r.status != 0 { self.showMessage(L("压缩失败"), FileArchive.failureMessage(status: r.status, stderr: r.stderr, archive: name, extracting: false)) }
                else {
                    try? await Task.sleep(for: .milliseconds(400))
                    self.flash(RemotePath.join(dir, name), select: true)
                }
            }
        }
    }

    @objc private func extractSelected() {
        guard let node = selectedNodes.first(where: { !$0.isDirectory && FileArchive.format(of: $0.name) != nil }),
              let base = FileArchive.baseName(of: node.name), let c = backend else { return }
        let dir = RemotePath.parent(node.path)
        Task {
            // A new folder next to the archive: "name", else "name 2", "name 3"…
            var dest = RemotePath.join(dir, base), n = 2
            while (try? await c.lstat(dest)) != nil { dest = RemotePath.join(dir, "\(base) \(n)"); n += 1 }
            guard let r = await self.runShown(L("解压"), [node.path], cwd: dir, FileArchive.extractScript, [node.path, dest]) else { return }
            self.reload(dir: dir)
            if r.status != 0 { self.showMessage(L("解压失败"), FileArchive.failureMessage(status: r.status, stderr: r.stderr, archive: node.name, extracting: true)) }
            else {
                try? await Task.sleep(for: .milliseconds(400))
                self.flash(dest, select: true)
            }
        }
    }

    @objc private func openTerminalHere() {
        guard let dir = targetDirectory else { return }
        onOpenTerminal?(dir)
    }

    @objc private func cdHere() {
        guard let dir = targetDirectory, let why = typeInTerminal?("cd " + Self.shellQuote(dir)) else { return }
        guard let window = view.window else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = L("没有在终端中执行 cd")
        a.informativeText = why
        a.beginSheetModal(for: window)
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        return m
    }

    // MARK: Dialogs

    private func prompt(title: String, message: String, value: String, _ done: @escaping (String) -> Void) {
        guard let window = view.window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: L("确定"))
        a.addButton(withTitle: L("取消"))
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window) { resp in
            let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if resp == .alertFirstButtonReturn && !v.isEmpty { done(v) }
        }
    }

    private func confirm(_ text: String, detail: String = "", destructive: Bool = false, ok: String = L("确定")) async -> Bool {
        guard let window = view.window else { return false }
        let a = NSAlert()
        a.messageText = text
        a.informativeText = detail
        a.alertStyle = destructive ? .warning : .informational
        let b = a.addButton(withTitle: ok)
        b.hasDestructiveAction = destructive
        a.addButton(withTitle: L("取消"))
        return await withCheckedContinuation { cont in
            a.beginSheetModal(for: window) { cont.resume(returning: $0 == .alertFirstButtonReturn) }
        }
    }

    private func showMessage(_ title: String, _ detail: String) {
        guard let window = view.window else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.beginSheetModal(for: window)
    }

    private func showError(_ title: String, _ error: Error) {
        appLog.error("\(title, privacy: .public): \(String(describing: error), privacy: .public)")
        guard let window = view.window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = String(describing: error)
        a.beginSheetModal(for: window)
    }
}

// MARK: - Outline data source / delegate

extension RemoteFilesViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? RemoteNode else { return shown(roots).count }
        return shown(n.children ?? []).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? RemoteNode else { return shown(roots)[index] }
        return shown(n.children ?? [])[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? RemoteNode else { return false }
        return n.isDirectory && !n.isParentLink
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        // No spring-loaded expansion while something is dragged over the panel.
        if outline.isDragDestination && !restoringExpansion { return false }
        guard let n = item as? RemoteNode, n.children == nil else { return true }
        Task {
            do {
                n.children = try await load(n.path, parent: n)
                outline.reloadItem(n, reloadChildren: true)
                outline.expandItem(n)
            } catch { showError(L("无法打开 \(n.path)"), error) }
        }
        return false
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { FlatRowView() }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? RemoteNode, let col = tableColumn?.identifier.rawValue else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell-\(col)")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id, withIcon: col == "name")
        let p = Palette.current
        cell.textField?.textColor = p.inPanel(col == "name" ? p.text : p.secondaryText)
        switch col {
        case "name" where n.isParentLink:
            cell.textField?.stringValue = ".."
            cell.imageView?.image = NSImage(systemSymbolName: "arrow.turn.left.up", accessibilityDescription: L("上级目录"))
            cell.imageView?.contentTintColor = p.inPanel(p.secondaryText)
            cell.toolTip = L("上级目录：\(n.path)（双击进入；把文件拖到这里即移到上级目录）")
        case _ where n.isParentLink:
            cell.textField?.stringValue = ""
        case "name":
            cell.textField?.stringValue = n.display ?? n.name
            cell.imageView?.image = icon(for: n)
            cell.imageView?.contentTintColor = p.inPanel(p.secondaryText)
            // Coloured like `ls --color` (§6 文件树着色); dot files dimmed.
            let kind = FileKind.classify(name: n.name, isDirectory: n.attrs.isDirectory, isSymlink: n.attrs.isSymlink,
                                         linkResolved: n.linkTarget != nil, permissions: n.attrs.permissions)
            var color = p.inPanel(kind.ansiIndex.map { p.ansi[$0] } ?? p.text)
            if FileKind.isHidden(n.name) { color = color.withAlphaComponent(0.6) }
            cell.textField?.textColor = color
            cell.toolTip = "\(n.path)\n\(n.attrs.permissionString)\(n.attrs.isSymlink ? L("（符号链接）") : "")"
            // What git says of it (§19.3a): its name in that colour, a letter after it (a dot
            // for a folder with changes inside). Middle truncation keeps the letter in sight.
            if searchState == nil, let m = git.mark(forPanelPath: n.path, isDirectory: n.isDirectory) {
                let c = GitColors.mark(m)
                let s = NSMutableAttributedString(string: n.display ?? n.name, attributes: [.foregroundColor: c, .font: Fonts.ui])
                s.append(NSAttributedString(string: "  " + (n.isDirectory ? "•" : m.letter), attributes: [
                    .foregroundColor: c, .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
                ]))
                s.keepOnOneLine(.byTruncatingMiddle)
                cell.textField?.attributedStringValue = s
            }
        case "size":
            if let c = n.computedSize {
                cell.textField?.stringValue = Self.sizeFormatter.string(fromByteCount: Int64(c.bytes))
                cell.toolTip = L("共 \(Self.sizeFormatter.string(fromByteCount: Int64(c.bytes)))（计算于 \(Self.clockFormatter.string(from: c.at))）")
            } else {
                cell.textField?.stringValue = n.isDirectory ? "—" : Self.sizeFormatter.string(fromByteCount: Int64(n.attrs.size ?? 0))
                cell.toolTip = nil
            }
        case "mtime":
            cell.textField?.stringValue = n.attrs.mtime.map { Self.shortDate(Date(timeIntervalSince1970: TimeInterval($0))) } ?? ""
        default:
            cell.textField?.stringValue = n.attrs.permissionString
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
        let c = NSTableCellView()
        c.identifier = id
        let text = NSTextField(labelWithString: "")
        text.font = Fonts.ui
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        c.addSubview(text)
        c.textField = text
        if withIcon {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(image)
            c.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5),
            ])
        } else {
            text.font = Fonts.monoDigits
            text.alignment = .right
            text.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([
            text.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: c.centerYAnchor),
        ])
        return c
    }

    private func icon(for n: RemoteNode) -> NSImage {
        // Lines, as in the sessions panel: the name's colour says what kind it is.
        if n.attrs.isSymlink && n.linkTarget == nil { return Self.symbol("link", L("断开的链接")) }
        return Self.symbol(n.isDirectory ? "folder" : "doc", nil)
    }
    private static var symbols: [String: NSImage] = [:]
    private static func symbol(_ name: String, _ says: String?) -> NSImage {
        if let i = symbols[name] { return i }
        let i = NSImage(systemSymbolName: name, accessibilityDescription: says)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular)) ?? NSImage()
        symbols[name] = i
        return i
    }

    // Drag out to Finder: one file promise per item; Finder picks the destination.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let n = item as? RemoteNode, !n.isParentLink, isReady else { return nil }
        if isLocal { return NSURL(fileURLWithPath: n.path) }
        let type = n.isDirectory ? UTType.folder : (UTType(filenameExtension: (n.name as NSString).pathExtension) ?? .data)
        let p = PathPromiseProvider(fileType: type.identifier, delegate: promiseDelegate)
        p.userInfo = PromiseInfo(path: n.path, name: n.name)
        return p
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        draggedNodes = draggedItems.compactMap { $0 as? RemoteNode }
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        draggedNodes = []
    }

    // Drop from Finder: onto a folder row, or anywhere else = current directory.
    // Drop from this panel: move onto a folder row (or the current directory).
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard isReady else { return [] }
        guard let target = dropTarget(for: item) else { return [] }
        if info.draggingSource as? NSOutlineView === outline {
            guard !draggedNodes.isEmpty,
                  draggedNodes.allSatisfy({ RemotePath.canMove($0.path, into: target.dir) }) else { return [] }
            outlineView.setDropItem(target.node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }
        // From outside: only real files (not other apps' promises).
        guard info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        else { return [] }
        outlineView.setDropItem(target.node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .copy
    }

    /// The directory a drop at `item` goes to: a folder row is that folder, a file row is
    /// the folder it is in, and the top level (empty space, between top-level rows) is the
    /// current directory. `node` is the row to highlight (nil: the whole list).
    private func dropTarget(for item: Any?) -> (dir: String, node: RemoteNode?)? {
        guard let n = item as? RemoteNode else { return currentDir.map { ($0, nil) } }
        if n.isDirectory { return (n.path, n) }
        if let p = n.parent { return (p.path, p) }
        return currentDir.map { ($0, nil) }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if info.draggingSource as? NSOutlineView === outline {
            guard let dir = dropTarget(for: item)?.dir,
                  draggedNodes.allSatisfy({ RemotePath.canMove($0.path, into: dir) }) else { return false }
            appLog.info("move \(self.draggedNodes.map(\.path), privacy: .public) -> \(dir, privacy: .public)")
            move(draggedNodes, into: dir)
            return true
        }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty, let dir = dropTarget(for: item)?.dir else { return false }
        upload(urls, to: dir)
        return true
    }


    /// Called by the promise delegate on the main actor.
    func fulfil(_ info: PromiseInfo, at url: URL) async -> Error? {
        guard let q = service?.queue else { return SFTPError.connectionLost(L("SFTP 未连接")) }
        let job = q.download(info.path, toDirectory: url.deletingLastPathComponent(), as: url.lastPathComponent)
        await job.wait()
        switch job.state {
        case .done: return nil
        case .failed(let why): return SFTPError.localIO(why)
        default: return CocoaError(.userCancelled)
        }
    }
}

// MARK: - Context menu (built on open so it reflects the selection)

extension RemoteFilesViewController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard isReady else { return }
        let sel = selectedNodes
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        if searchState != nil {
            // Search results: what does not depend on the folder shown.
            if sel.contains(where: { !$0.isDirectory }) {
                add(L("用编辑器打开（新标签页）"), #selector(editSelected))
                add(isLocal ? L("用本机默认应用打开") : L("下载并用本机默认应用打开"), #selector(openSelectedInDefaultApp))
            }
            if sel.count == 1 { add(L("在所在文件夹中显示"), #selector(revealResult)) }
            if !sel.isEmpty {
                menu.addItem(.separator())
                add(L("拷贝（⌘C）"), #selector(copy(_:)))
                add(L("拷贝路径"), #selector(copyPath))
                if !isLocal { add(L("下载到“\(downloadsName)”"), #selector(downloadToDownloads)) }
            }
            menu.addItem(.separator())
            add(L("重新搜索…"), #selector(searchHere))
            add(L("返回"), #selector(leaveSearch))
            return
        }
        if sel.contains(where: { !$0.isDirectory }) {
            add(L("用编辑器打开（新标签页）"), #selector(editSelected))
            // An SSH host's files only: in a container the user is usually root already.
            if !isLocal, service?.target.isContainer == false { add(L("用 sudo 编辑（新标签页）"), #selector(editSelectedWithSudo)) }
            add(isLocal ? L("用本机默认应用打开") : L("下载并用本机默认应用打开"), #selector(openSelectedInDefaultApp))
            add(L("用其他应用打开…"), #selector(openSelectedWithOtherApp))
            if !isLocal { add(L("用本机应用编辑（保存后上传）"), #selector(editSelectedLocally)) }
            menu.addItem(.separator())
        }
        if isLocal {
            if !sel.isEmpty { add(L("在访达中显示"), #selector(revealInFinder)) }
        } else {
            if !sel.isEmpty {
                add(sel.count == 1 ? L("下载到“\(downloadsName)”") : L("下载 \(sel.count) 个项目到“\(downloadsName)”"), #selector(downloadToDownloads))
                add(L("下载到…"), #selector(downloadSelected))
            }
            add(L("上传到此处…"), #selector(uploadChoose))
        }
        if !sel.isEmpty {
            add(L("拷贝（⌘C）"), #selector(copy(_:)))
            add(L("剪切（⌘X）"), #selector(cut(_:)))
        }
        if canPaste { add(L("粘贴到此处（⌘V）"), #selector(paste(_:))) }
        menu.addItem(.separator())
        add(L("新建文件…"), #selector(newFile))
        add(L("新建文件夹…"), #selector(newFolder))
        if sel.count == 1 { add(L("重命名（F2）"), #selector(renameSelected)) }
        if !sel.isEmpty { add(L("权限…"), #selector(editPermissions)) }
        if !sel.isEmpty {
            menu.addItem(.separator())
            add(L("计算大小"), #selector(computeSize))
            add(L("压缩…"), #selector(compressSelected))
            if sel.count == 1, !sel[0].isDirectory, FileArchive.format(of: sel[0].name) != nil { add(L("解压到同名文件夹"), #selector(extractSelected)) }
        }
        if sel.count == 1, sel[0].isDirectory, let host = bookmarkHost {
            let on = AppContext.shared.settings.bookmarks(for: host).contains(sel[0].path)
            add(on ? L("取消收藏") : L("加入收藏"), #selector(toggleBookmark(_:)))
        }
        menu.addItem(.separator())
        if !sel.isEmpty {
            add(L("拷贝路径"), #selector(copyPath))
            add(L("拷贝名称"), #selector(copyName))
            if !isLocal, service?.target.isContainer == false { add(L("拷贝为 scp 地址（主机:路径）"), #selector(copyScpAddress)) }
        }
        add(L("在终端中 cd 到此处"), #selector(cdHere))
        add(L("在此处打开新终端"), #selector(openTerminalHere))
        add(L("在此文件夹中搜索…（⇧⌘F）"), #selector(searchHere))
        if !sel.isEmpty {
            menu.addItem(.separator())
            add(L("\(backend?.deleteVerb ?? L("删除"))…（⌦）"), #selector(deleteSelected))
        }
        menu.addItem(.separator())
        let hidden = menu.addItem(withTitle: L("显示隐藏文件"), action: #selector(toggleHiddenFiles(_:)), keyEquivalent: "")
        hidden.target = self
        hidden.state = showHidden ? .on : .off
    }
}

/// Carries a remote path through NSFilePromiseProvider.userInfo.
/// A file promise (for Finder) that also carries the remote path (for a terminal drop).
final class PathPromiseProvider: NSFilePromiseProvider {
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [DroppedPaths.pasteboardType]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == DroppedPaths.pasteboardType { return (userInfo as? PromiseInfo)?.path }
        return super.pasteboardPropertyList(forType: type)
    }
}

final class PromiseInfo: NSObject, Sendable {
    let path: String
    let name: String
    init(path: String, name: String) { self.path = path; self.name = name }
}

/// NSFilePromiseProviderDelegate runs on a background operation queue; it hops to the
/// main actor and waits for the queued download.
final class FilePromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private weak var owner: RemoteFilesViewController?

    init(owner: RemoteFilesViewController) { self.owner = owner }

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 4
        return q
    }()

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (provider.userInfo as? PromiseInfo)?.name ?? "download"
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        guard let info = provider.userInfo as? PromiseInfo else { completionHandler(CocoaError(.fileNoSuchFile)); return }
        Task { @MainActor [weak self] in
            guard let owner = self?.owner else { completionHandler(CocoaError(.fileNoSuchFile)); return }
            completionHandler(await owner.fulfil(info, at: url))
        }
    }
}

/// rwx checkboxes for owner / group / others plus an octal field, kept in sync.
@MainActor
final class PermissionsEditor: NSView, NSTextFieldDelegate {
    private var boxes: [NSButton] = []
    private let octal = NSTextField(string: "")
    private let symbolic = NSTextField(labelWithString: "")

    /// nil while the octal field holds something invalid.
    var mode: UInt32? { FileMode.parseOctal(octal.stringValue) }

    init(mode: UInt32) {
        super.init(frame: .zero)
        var rows: [[NSView]] = [[NSGridCell.emptyContentView] + [L("读"), L("写"), L("执行")].map { NSTextField(labelWithString: $0) }]
        for (r, who) in [L("所有者"), L("组"), L("其他")].enumerated() {
            var row: [NSView] = [NSTextField(labelWithString: who)]
            for c in 0..<3 {
                let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(boxChanged))
                b.tag = 0o400 >> (r * 3 + c)
                boxes.append(b)
                row.append(b)
            }
            rows.append(row)
        }
        octal.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        octal.delegate = self
        octal.widthAnchor.constraint(equalToConstant: 60).isActive = true
        symbolic.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        symbolic.textColor = .secondaryLabelColor
        let grid = NSGridView(views: rows)
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 6
        grid.columnSpacing = 14
        for c in 1...3 { grid.column(at: c).xPlacement = .center }
        let line = NSStackView(views: [NSTextField(labelWithString: L("八进制：")), octal, symbolic])
        let stack = NSStackView(views: [grid, line])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        set(mode)
        frame = NSRect(origin: .zero, size: fittingSize)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    private func set(_ m: UInt32) {
        for b in boxes { b.state = m & UInt32(b.tag) != 0 ? .on : .off }
        octal.stringValue = FileMode.octal(m)
        symbolic.stringValue = FileMode.symbolic(m)
    }

    @objc private func boxChanged() {
        let m = boxes.reduce(UInt32(0)) { $0 | ($1.state == .on ? UInt32($1.tag) : 0) }
        octal.stringValue = FileMode.octal(m)
        symbolic.stringValue = FileMode.symbolic(m)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let m = mode else { symbolic.stringValue = L("无效"); return }
        for b in boxes { b.state = m & UInt32(b.tag) != 0 ? .on : .off }
        symbolic.stringValue = FileMode.symbolic(m)
    }
}

// MARK: - Filter field

extension RemoteFilesViewController: NSTextFieldDelegate {
    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !applyingFilter, let n = notification.userInfo?["NSObject"] as? RemoteNode else { return }
        filterExpanded.removeAll { $0 === n }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === filterField else { return }
        applyFilter()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // Clicked elsewhere: the typing is given up. Return never gets here (see below).
        if (obj.object as? NSTextField) === pathField { endPathEditing(restore: true); return }
        guard let r = renaming, (obj.object as? NSTextField) === r.field else { return }
        finishRename(cancelled: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === pathField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // AppKit ends the editing before it sends the action, and ending puts the
                // current directory back: the action would only ever see that (§6.4).
                enterPath(textView.string)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                endPathEditing(restore: true)
                return true
            default:
                return false
            }
        }
        if let r = renaming, control === r.field {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            r.field.abortEditing()
            finishRename(cancelled: true)
            return true
        }
        guard control === filterField else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            filterField.stringValue = ""
            applyFilter()
            view.window?.makeFirstResponder(outline)
            return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
            view.window?.makeFirstResponder(outline)
            if outline.selectedRow < 0, let i = (0..<outline.numberOfRows).first(where: { !((outline.item(atRow: $0) as? RemoteNode)?.isParentLink ?? true) }) {
                outline.selectRowIndexes([i], byExtendingSelection: false)
            }
            return true
        default:
            return false
        }
    }
}


extension RemoteFilesViewController: QLPreviewPanelDataSource {
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewURLs.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        // URL is Sendable; the NSURL is made on this side.
        let u: URL? = MainActor.assumeIsolated { previewURLs.indices.contains(index) ? previewURLs[index] : nil }
        return u.map { $0 as NSURL }
    }
}

extension RemoteFilesViewController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): return isReady && !selectedNodes.isEmpty
        case #selector(paste(_:)): return isReady && searchState == nil && canPaste
        default: return true
        }
    }
}
