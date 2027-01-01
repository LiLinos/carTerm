#if DEBUG
import AppKit
import Quartz
import SFTPKit
import SessionCore
import SSHControl
import TerminalEngine

/// Debug-only checks for things that need a real window (launch with `-selfTest dragMove`).
/// Synthesised mouse drags need Accessibility permission, so the drag is driven through the
/// outline's data-source entry points with a stub NSDraggingInfo; the pasteboard is the real
/// one our rows produce.
@MainActor
enum DebugSelfTests {
    final class StubDrag: NSObject, NSDraggingInfo {
        let source: AnyObject
        let pasteboard: NSPasteboard
        init(source: AnyObject, pasteboard: NSPasteboard) { self.source = source; self.pasteboard = pasteboard }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { [.move, .copy] }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { pasteboard }
        var draggingSource: Any? { source }
        var draggingSequenceNumber: Int { 1 }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
    }
}

extension RemoteFilesViewController {
    /// Creates /tmp/carterm-dragtest/{test, sub/} through SFTP, "drags" `test` onto `sub`
    /// and onto "..", and logs what happened. Cleans up afterwards.
    func selfTestDragMove() async {
        func log(_ s: String) { appLog.info("SELFTEST \(s, privacy: .public)") }
        guard let c = try? service?.browser() else { log("no SFTP"); return }
        let root = "/tmp/carterm-dragtest"
        try? await c.removeRecursive(root)
        do {
            try await c.mkdir(root)
            try await c.mkdir(root + "/carterm-sub")
            try await c.writeFileAtomically(root + "/carterm-file", data: Data("hello\n".utf8))
        } catch { log("setup failed: \(error)"); return }

        let follow = followTerminal
        setFollowForTests(false) // the terminal's directory would pull the panel away
        defer { setFollowForTests(follow) }
        log("navigating to \(root) (currentDir was \(currentDirForTests ?? "nil"))")
        navigate(to: root)
        // Wait until the rows really are the test directory's ("..", file, sub; ".." → /tmp).
        for _ in 0..<50 {
            let r = outlineRoots
            if r.count == 3, r.contains(where: { $0.isParentLink && $0.path == "/tmp" }),
               r.contains(where: { $0.name == "carterm-file" }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let file = outlineRoots.first(where: { $0.name == "carterm-file" }),
              let sub = outlineRoots.first(where: { $0.name == "carterm-sub" }),
              let up = outlineRoots.first(where: { $0.isParentLink }) else {
            log("listing failed: currentDir=\(currentDirForTests ?? "nil") state=\(String(describing: service?.state)) roots=\(outlineRoots.map(\.name))")
            do { _ = try await c.entries(root); log("direct list of \(root) works") } catch { log("direct list failed: \(error)") }
            try? await c.removeRecursive(root)
            return
        }

        // 1. What our rows put on the pasteboard vs. what the outline accepts.
        let pb = NSPasteboard(name: .init("carterm-selftest-\(UUID().uuidString)"))
        pb.clearContents()
        if let writer = outlineView(outlineForTests, pasteboardWriterForItem: file) { pb.writeObjects([writer]) }
        let produced = Set(pb.types ?? [])
        let accepted = Set(outlineForTests.registeredDraggedTypes)
        log("row types=\(produced.map(\.rawValue).sorted())")
        log("contains public.file-url (the only type registered before the fix): \(produced.contains(.fileURL))")
        log("accepted ∩ row types now: \(produced.intersection(accepted).map(\.rawValue).sorted())")

        // 2. Drop onto "sub", then from sub onto ".." (back to the parent).
        let drag = DebugSelfTests.StubDrag(source: outlineForTests, pasteboard: pb)
        setDraggedForTests([file])
        let op = outlineView(outlineForTests, validateDrop: drag, proposedItem: sub, proposedChildIndex: -1)
        log("validate onto sub: \(op.rawValue == NSDragOperation.move.rawValue ? "move" : "rejected(\(op.rawValue))")")
        let opFile = outlineView(outlineForTests, validateDrop: drag, proposedItem: file, proposedChildIndex: -1)
        log("validate onto a file row: \(opFile.isEmpty ? "rejected (expected)" : "accepted?!")")
        _ = outlineView(outlineForTests, acceptDrop: drag, item: sub, childIndex: -1)
        try? await Task.sleep(for: .seconds(1.5))
        let inSub = (try? await c.stat(root + "/carterm-sub/carterm-file")) != nil
        let gone = (try? await c.stat(root + "/carterm-file")) == nil
        log("after drop onto sub: carterm-sub/carterm-file exists=\(inSub) carterm-file gone=\(gone)")

        // 3. Across filesystems: a symlink to a directory on /dev/shm (tmpfs), like the
        //    author's ~/projects -> /srv/storage. SFTP rename fails there; mv must take over.
        let shm = "/dev/shm/carterm-dragtest-dst"
        try? await c.removeRecursive(shm)
        do {
            try await c.mkdir(shm)
            try await c.symlink(target: shm, link: root + "/carterm-link")
            try await c.writeFileAtomically(root + "/carterm-file2", data: Data("cross\n".utf8))
        } catch { log("cross-fs setup failed: \(error)") }
        refreshForTests()
        for _ in 0..<50 {
            if outlineRoots.contains(where: { $0.name == "carterm-file2" }) && outlineRoots.contains(where: { $0.name == "carterm-link" && $0.isDirectory }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let f2 = outlineRoots.first(where: { $0.name == "carterm-file2" }),
           let link = outlineRoots.first(where: { $0.name == "carterm-link" }) {
            setDraggedForTests([f2])
            _ = outlineView(outlineForTests, acceptDrop: drag, item: link, childIndex: -1)
            try? await Task.sleep(for: .seconds(2))
            let arrived = (try? await c.stat(shm + "/carterm-file2")) != nil
            let left = (try? await c.stat(root + "/carterm-file2")) == nil
            log("cross-filesystem move into symlinked dir: arrived=\(arrived) source gone=\(left)")
        } else { log("cross-fs listing failed: \(outlineRoots.map(\.name))") }
        try? await c.removeRecursive(shm)

        let upOp = outlineView(outlineForTests, validateDrop: drag, proposedItem: up, proposedChildIndex: -1)
        log("validate test (already in /tmp/carterm-dragtest) onto ..: \(upOp.isEmpty ? "rejected" : "move") (parent is /tmp)")

        try? await c.removeRecursive(root)
        log("cleaned up \(root)")
        setDraggedForTests([])
    }
}
extension RemoteFilesViewController {
    /// `-selfTest panel` (local tab): stale hover after scrolling, no expansion during drags.
    func selfTestPanel() async {
        func log(_ s: String) { appLog.info("SELFTEST \(s, privacy: .public)") }
        let ov = outlineForTests
        for _ in 0..<50 where outlineRoots.count < 5 { try? await Task.sleep(for: .milliseconds(100)) }

        // Hover: mark several rows hovered (stale state), scroll, count. Needs a list
        // longer than the panel: /usr/bin.
        let follow = followTerminal
        setFollowForTests(false)
        let startDir = currentDirForTests
        navigate(to: "/usr/bin")
        for _ in 0..<50 where outlineRoots.count < 100 { try? await Task.sleep(for: .milliseconds(100)) }
        let visible = ov.rows(in: ov.visibleRect)
        for r in visible.location..<min(visible.location + 6, ov.numberOfRows) {
            (ov.rowView(atRow: r, makeIfNecessary: false) as? FlatRowView)?.isHovered = true
        }
        ov.scroll(NSPoint(x: 0, y: 40))
        try? await Task.sleep(for: .milliseconds(300))
        var hovered: [Int] = []
        ov.enumerateAvailableRowViews { rv, row in if (rv as? FlatRowView)?.isHovered == true { hovered.append(row) } }
        let pointer = ov.convert(ov.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        let underPointer = ov.visibleRect.contains(pointer) && ov.window?.isKeyWindow == true ? ov.row(at: pointer) : -1
        let scrolled = ov.enclosingScrollView?.contentView.bounds.origin.y ?? 0
        log("hover after scroll (clip y=\(Int(scrolled)), rows=\(ov.numberOfRows), dir=\(currentDirForTests ?? "-")): hovered rows=\(hovered) row under pointer=\(underPointer) -> \(scrolled == 0 ? "NOT SCROLLED (list fits; test inconclusive)" : hovered.isEmpty || hovered == [underPointer] ? "ok" : "STALE")")
        ov.scroll(.zero)
        if let startDir { navigate(to: startDir) }
        for _ in 0..<50 where outlineRoots.count > 100 || outlineRoots.count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
        setFollowForTests(follow)
        guard let folder = outlineRoots.first(where: { $0.isDirectory && !$0.isParentLink }) else { log("no folder"); return }

        // Expansion during a drag.
        let pb = NSPasteboard(name: .init("carterm-selftest-\(UUID().uuidString)"))
        pb.clearContents()
        let drag = DebugSelfTests.StubDrag(source: ov, pasteboard: pb)
        _ = ov.draggingEntered(drag)
        ov.expandItem(folder)
        try? await Task.sleep(for: .seconds(1))
        log("expand \(folder.name) while dragging: expanded=\(ov.isItemExpanded(folder)) (expected false)")
        ov.draggingExited(drag)
        ov.expandItem(folder)
        try? await Task.sleep(for: .seconds(1))
        log("expand \(folder.name) after drag left: expanded=\(ov.isItemExpanded(folder)) (expected true)")
        ov.collapseItem(folder)

        // The end of a drag, as AppKit delivers it to the destination (crashed in M4).
        _ = ov.draggingEntered(drag)
        ov.draggingExited(drag)
        ov.draggingEnded(drag)
        _ = ov.draggingEntered(drag)
        ov.concludeDragOperation(drag)
        ov.draggingEnded(drag)
        log("drag end sequence survived; isDragDestination=\((ov as? KeyOutlineView)?.isDragDestination ?? true) (expected false)")
    }
}
extension RemoteFilesViewController {
    /// `-selfTest treeKeep <dir>` (local tab): moving a file into a nested folder must keep
    /// every expanded folder expanded. Builds <dir>/{A/B, C, f}, expands A, A/B and C, drags
    /// f onto A/B, then A/B/f onto C.
    func selfTestTreeKeep(in base: String) async {
        func log(_ s: String) { appLog.info("SELFTEST \(s, privacy: .public)") }
        let fm = FileManager.default
        let root = base + "/carterm-tree"
        try? fm.removeItem(atPath: root)
        try? fm.createDirectory(atPath: root + "/A/B", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: root + "/C", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/f", contents: Data("x".utf8))
        fm.createFile(atPath: root + "/A/keep", contents: Data())
        defer { try? fm.removeItem(atPath: root) }
        setFollowForTests(false)
        navigate(to: root)
        let ov = outlineForTests
        func node(_ path: String) -> RemoteNode? {
            for r in 0..<ov.numberOfRows { if let n = ov.item(atRow: r) as? RemoteNode, n.path == path, !n.isParentLink { return n } }
            return nil
        }
        func waitFor(_ cond: () -> Bool) async { for _ in 0..<40 where !cond() { try? await Task.sleep(for: .milliseconds(100)) } }
        await waitFor { node(root + "/f") != nil }
        for p in ["/A", "/A/B", "/C"] {
            await waitFor { node(root + p) != nil }
            if let n = node(root + p) { ov.expandItem(n) }
            await waitFor { node(root + p).map { ov.isItemExpanded($0) } ?? false }
        }
        func state() -> String {
            ["/A", "/A/B", "/C"].map { p in "\(p.dropFirst())=\(node(root + p).map { ov.isItemExpanded($0) ? "open" : "closed" } ?? "missing")" }
                .joined(separator: " ")
        }
        log("before: \(state())")
        let pb = NSPasteboard(name: .init("carterm-selftest-\(UUID().uuidString)"))
        let drag = DebugSelfTests.StubDrag(source: ov, pasteboard: pb)

        guard let f = node(root + "/f"), let b = node(root + "/A/B") else { log("setup failed"); return }
        setDraggedForTests([f])
        _ = outlineView(ov, acceptDrop: drag, item: b, childIndex: -1)
        await waitFor { node(root + "/A/B/f") != nil && node(root + "/f") == nil }
        try? await Task.sleep(for: .milliseconds(300))
        log("after f -> A/B: \(state()) | A/B/f shown=\(node(root + "/A/B/f") != nil) f gone from root=\(node(root + "/f") == nil)")

        guard let bf = node(root + "/A/B/f"), let c = node(root + "/C") else { log("second step setup failed"); return }
        setDraggedForTests([bf])
        _ = outlineView(ov, acceptDrop: drag, item: c, childIndex: -1)
        await waitFor { node(root + "/C/f") != nil && node(root + "/A/B/f") == nil }
        try? await Task.sleep(for: .milliseconds(300))
        log("after A/B/f -> C: \(state()) | C/f shown=\(node(root + "/C/f") != nil) on disk=\(fm.fileExists(atPath: root + "/C/f"))")

        // Top level (empty space / between top-level rows: item nil) = the current directory.
        guard let cf = node(root + "/C/f") else { log("third step setup failed"); return }
        setDraggedForTests([cf])
        let opTop = outlineView(ov, validateDrop: drag, proposedItem: nil, proposedChildIndex: 2)
        _ = outlineView(ov, acceptDrop: drag, item: nil, childIndex: -1)
        await waitFor { node(root + "/f") != nil && node(root + "/C/f") == nil }
        try? await Task.sleep(for: .milliseconds(300))
        log("C/f -> top level: validate=\(opTop == .move ? "move" : "rejected") \(state()) | f at top=\(fm.fileExists(atPath: root + "/f"))")

        // Already at the top level: dropping on the top level again is refused (no-op).
        guard let topF = node(root + "/f") else { return }
        setDraggedForTests([topF])
        let opSame = outlineView(ov, validateDrop: drag, proposedItem: nil, proposedChildIndex: 0)
        log("f (top) -> top level again: \(opSame.isEmpty ? "rejected (expected)" : "accepted?!")")

        // On a file row inside an expanded folder = that folder.
        guard let keep = node(root + "/A/keep") else { return }
        let opFile = outlineView(ov, validateDrop: drag, proposedItem: keep, proposedChildIndex: -1)
        _ = outlineView(ov, acceptDrop: drag, item: node(root + "/A"), childIndex: -1)
        await waitFor { node(root + "/A/f") != nil }
        try? await Task.sleep(for: .milliseconds(300))
        log("f -> file row A/keep: validate=\(opFile == .move ? "move" : "rejected") \(state()) | A/f on disk=\(fm.fileExists(atPath: root + "/A/f"))")
        setDraggedForTests([])
    }
}
extension MainWindowController {
    /// `-connect <host> -selfTest termDrop`: drags the files panel's first file row (its real
    /// pasteboard) onto the terminal; the shell writes what it received to
    /// /tmp/carterm-droptest, read back over SFTP and removed.
    func selfTestTerminalDrop() async {
        func log(_ s: String) { appLog.info("SELFTEST \(s, privacy: .public)") }
        guard let session = activeSessionForTests, let service = filesForTests.service else { log("no session"); return }
        func firstFile() -> RemoteNode? { filesForTests.outlineRoots.first { !$0.isParentLink && !$0.isDirectory } }
        for _ in 0..<50 where firstFile() == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard let row = firstFile() else { log("no file row"); return }
        let ov = filesForTests.outlineForTests
        let pb = NSPasteboard(name: .init("carterm-selftest-\(UUID().uuidString)"))
        pb.clearContents()
        if let w = filesForTests.outlineView(ov, pasteboardWriterForItem: row) { pb.writeObjects([w]) }
        log("row carries path type: \(pb.types?.contains(DroppedPaths.pasteboardType) == true)")

        func surfaceView(in v: NSView) -> NSView? {
            if v.registeredDraggedTypes.contains(DroppedPaths.pasteboardType) { return v }
            for s in v.subviews { if let f = surfaceView(in: s) { return f } }
            return nil
        }
        guard let target = surfaceView(in: session.view) else { log("no terminal view"); return }
        let out = "/tmp/carterm-droptest"
        _ = session.typeInTerminal("printf '%s\\n' ", pressReturn: false)
        try? await Task.sleep(for: .milliseconds(300))
        let drag = DebugSelfTests.StubDrag(source: ov, pasteboard: pb)
        let op = target.draggingEntered(drag)
        let ok = target.performDragOperation(drag)
        log("terminal drop: validate=\(op == .copy ? "copy" : "rejected(\(op.rawValue))") performed=\(ok)")
        try? await Task.sleep(for: .milliseconds(300))
        _ = session.typeInTerminal("> \(out)", pressReturn: true)
        try? await Task.sleep(for: .seconds(1.5))
        guard let c = try? service.browser() else { log("no SFTP"); return }
        let got = (try? await c.readFile(out)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
        log("shell received: \(got.map { "\"" + $0.replacingOccurrences(of: "\n", with: "\\n") + "\"" } ?? "nothing") (expected \"\(row.path)\\n\")")
        try? await c.remove(out)
        log("removed \(out): \((try? await c.lstat(out)) == nil)")
    }
}

extension MainWindowController {
    /// `-selfTest search` (local tabs only): every terminal keeps its own search
    /// (technical-design.md §4.6).
    func selfTestSearch() async {
        func log(_ s: String) { appLog.info("SELFTEST search: \(s, privacy: .public)") }
        func wait(_ what: String, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<60 { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            log("timed out waiting for \(what)"); return false
        }
        let center = centerForTests
        guard let a = center.active, a.isLocal else { log("needs the launch local tab"); return }
        // Needles never appear in the typed command lines, only in the output.
        _ = a.typeInTerminal("printf 'wom%s\\n' bat1 bat2 bat3")
        try? await Task.sleep(for: .seconds(1))
        a.terminalFind(nil)
        a.search.setQueryForTests("wombat")
        _ = await wait("tab A total") { a.search.total == 3 }
        a.terminalFindNext(nil)
        _ = await wait("tab A selection") { a.search.selected != nil }
        log("tab A: open=\(a.search.isOpen) query=\(a.search.query) count=\(a.search.countTextForTests)")

        let b = center.openTab(nil)
        try? await Task.sleep(for: .seconds(1.5))
        _ = b.typeInTerminal("printf 'kang%s\\n' aroo1 aroo2")
        try? await Task.sleep(for: .seconds(1))
        b.terminalFind(nil)
        b.search.setQueryForTests("kangaroo")
        _ = await wait("tab B total") { b.search.total == 2 }
        log("tab B: open=\(b.search.isOpen) query=\(b.search.query) count=\(b.search.countTextForTests)")
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") { AppDelegate.snapshot(to: shot) }
        log("tab A while hidden: open=\(a.search.isOpen) query=\(a.search.query) count=\(a.search.countTextForTests)")

        center.select(a.id)
        try? await Task.sleep(for: .milliseconds(300))
        log("back on tab A: open=\(a.search.isOpen) barVisible=\(!a.search.bar.isHiddenOrHasHiddenAncestor) query=\(a.search.query) count=\(a.search.countTextForTests)")
        a.search.close()
        log("tab A closed: open=\(a.search.isOpen); tab B still open=\(b.search.isOpen) query=\(b.search.query)")

        // ⌘F through the window, with the terminal focused: libghostty's binding or the menu.
        a.focus()
        try? await Task.sleep(for: .milliseconds(200))
        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window?.windowNumber ?? 0, context: nil, characters: "f",
                                     charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3) {
            let byTerminal = window?.performKeyEquivalent(with: ev) ?? false
            let byMenu = byTerminal ? false : (NSApp.mainMenu?.performKeyEquivalent(with: ev) ?? false)
            try? await Task.sleep(for: .milliseconds(300))
            log("cmd-F: handled by terminal binding=\(byTerminal) menu=\(byMenu) -> tab A open=\(a.search.isOpen) query=\(a.search.query) fieldFocused=\(window?.firstResponder is NSTextView)")
        }
        a.search.close()

        // The dock's local shell has a search of its own.
        center.showDock(.localShell)
        try? await Task.sleep(for: .seconds(1.5))
        let shell = center.dock.shellForTests
        shell.terminalFind(nil)
        shell.search.setQueryForTests("zzz-not-there")
        _ = await wait("dock total") { shell.search.total != nil }
        log("dock shell: open=\(shell.search.isOpen) count=\(shell.search.countTextForTests); tab B query still=\(b.search.query)")
        shell.search.close()
        center.closeTab(b.id)
        log("done")
    }
}

extension MainWindowController {
    /// `-selfTest paste` (local tab): the multi-line paste confirmation per mode
    /// (technical-design.md §4.4). Applies each mode to libghostty without saving it, and
    /// restores the clipboard afterwards.
    func selfTestPaste() async {
        func log(_ s: String) { appLog.info("SELFTEST paste: \(s, privacy: .public)") }
        guard let a = centerForTests.active, a.isLocal, let window else { log("needs the launch local tab"); return }
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { d[t] = item.data(forType: t) }
            return d
        }
        let prefs = AppContext.shared.settings.preferences
        defer {
            TerminalEngine.shared.apply(config: AppContext.shared.terminalConfig(prefs))
            pb.clearContents()
            pb.writeObjects(saved.map { d in
                let item = NSPasteboardItem()
                for (t, v) in d { item.setData(v, forType: t) }
                return item
            })
        }
        let marker = NSTemporaryDirectory() + "carterm-paste-\(UUID().uuidString)"
        let text = "touch \(marker)\necho second-line\n"
        let fm = FileManager.default

        func run(_ mode: String, answer: NSApplication.ModalResponse?) async {
            var p = prefs
            p.pasteProtection = mode
            TerminalEngine.shared.apply(config: AppContext.shared.terminalConfig(p))
            pb.clearContents()
            pb.setString(text, forType: .string)
            a.focus()
            a.runBinding("paste_from_clipboard")
            try? await Task.sleep(for: .milliseconds(600))
            let sheet = window.attachedSheet
            let title = sheet.flatMap { s in
                (s.contentView?.subviews ?? []).compactMap { ($0 as? NSTextField)?.stringValue }.first { $0.hasPrefix(L("粘贴")) }
            }
            if let sheet { window.endSheet(sheet, returnCode: answer ?? .alertSecondButtonReturn) }
            try? await Task.sleep(for: .milliseconds(400))
            _ = a.typeInTerminal("", pressReturn: true)   // run whatever reached the prompt
            try? await Task.sleep(for: .seconds(1))
            let ran = fm.fileExists(atPath: marker)
            try? fm.removeItem(atPath: marker)
            let choice = answer == .alertFirstButtonReturn ? "粘贴" : answer == nil ? "-" : "取消"
            log("mode=\(mode) asked=\(sheet != nil) title=\(title ?? "-") answer=\(choice) commandRan=\(ran)")
        }
        await run("multiline", answer: .alertSecondButtonReturn)
        await run("multiline", answer: .alertFirstButtonReturn)
        await run("unsafe", answer: nil)
        await run("off", answer: nil)
        // /bin/sh has no bracketed paste: the default mode must ask there.
        _ = a.typeInTerminal("/bin/sh")
        try? await Task.sleep(for: .seconds(1))
        await run("unsafe", answer: .alertSecondButtonReturn)
        _ = a.typeInTerminal("exit")
        log("done")
    }
}


extension MainWindowController {
    /// `-selfTest color -selfTestShot <png>`: two throwaway aliases tagged red and blue
    /// (their ssh fails, the tabs stay), a snapshot, then the tags are removed again.
    func selfTestColor() async {
        func log(_ s: String) { appLog.info("SELFTEST color: \(s, privacy: .public)") }
        let store = AppContext.shared.settings
        let aliases = ["carterm-selftest-red", "carterm-selftest-blue"]
        defer { for a in aliases { store.setHostSettings(HostSettings(), for: a) } }
        store.setHostSettings(HostSettings(color: .red), for: aliases[0])
        store.setHostSettings(HostSettings(color: .blue), for: aliases[1])
        guard let red = try? SSHTarget(aliases[0]), let blue = try? SSHTarget(aliases[1]) else { return }
        centerForTests.openTab(blue)
        centerForTests.openTab(red)
        try? await Task.sleep(for: .seconds(2))
        log("tags: \(aliases.map { store.hostSettings(for: $0).color?.rawValue ?? "nil" })")
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") { AppDelegate.snapshot(to: shot) }
        log("done")
    }
}


extension MainWindowController {
    /// `-selfTest quick [-selfTestShot png]` (local tab): sends saved commands to the current
    /// tab, with and without Return. The user's own list is restored afterwards.
    func selfTestQuick() async {
        func log(_ s: String) { appLog.info("SELFTEST quick: \(s, privacy: .public)") }
        guard let a = centerForTests.active, a.isLocal else { log("needs the launch local tab"); return }
        let store = AppContext.shared.settings
        let saved = store.quickCommands
        defer { store.quickCommands = saved }
        let fm = FileManager.default
        let m1 = NSTemporaryDirectory() + "carterm-quick-\(UUID().uuidString)"
        let m2 = m1 + "-noreturn"
        let run = QuickCommand(name: "selftest 回车", command: "touch \(m1)")
        let typeOnly = QuickCommand(name: "selftest 不回车", command: "touch \(m2)", pressReturn: false)
        store.quickCommands = saved + [run, typeOnly]
        centerForTests.showDock(.sender)
        let sender = centerForTests.dock.sender
        let q = sender.quick
        q.selectForTests(run.id)
        q.sendSelected()
        try? await Task.sleep(for: .seconds(1))
        log("with Return: ran=\(fm.fileExists(atPath: m1)) result=\(sender.resultForTests)")
        q.selectForTests(typeOnly.id)
        q.sendSelected()
        try? await Task.sleep(for: .seconds(1))
        log("without Return: ran=\(fm.fileExists(atPath: m2)) (expected false) result=\(sender.resultForTests)")
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") { AppDelegate.snapshot(to: shot) }
        q.editForTests()
        try? await Task.sleep(for: .milliseconds(600))
        if let sheet = window?.attachedSheet, let v = sheet.contentView,
           let shot = UserDefaults.standard.string(forKey: "selfTestShot"),
           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot + "-sheet.png"))
            window?.endSheet(sheet, returnCode: .alertSecondButtonReturn)
            log("editor sheet shown")
        }
        _ = a.typeInTerminal("\u{15}", pressReturn: false) // Ctrl-U clears the typed line
        try? fm.removeItem(atPath: m1)
        try? fm.removeItem(atPath: m2)
        log("done")
    }
}


extension RemoteFilesViewController {
    /// `-selfTest files -selfTestDir <dir>` (local) or `-connect <host> -selfTest files`
    /// (remote, in /tmp/carterm-filestest): hidden-file toggle keeps the tree, permissions,
    /// bookmarks. Removes what it created; the hidden setting and bookmarks are restored.
    func selfTestFiles(root: String) async {
        func log(_ s: String) { appLog.info("SELFTEST files(\(self.isLocalForTests ? "local" : "remote")): \(s, privacy: .public)") }
        guard let c = backendForTests else { log("no backend"); return }
        func names() -> [String] {
            (0..<outlineForTests.numberOfRows).compactMap { (outlineForTests.item(atRow: $0) as? RemoteNode)?.name }
        }
        func wait(_ what: String, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<60 { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            log("timed out: \(what)"); return false
        }
        let follow = followTerminal
        setFollowForTests(false)
        let hiddenBefore = showHidden
        defer { setFollowForTests(follow) }
        if c.isLocal { try? FileManager.default.removeItem(atPath: root) } else { try? await c.delete(root) }
        do {
            try await c.mkdir(root)
            try await c.mkdir(root + "/sub")
            for f in [".dot", "plain", "sub/.inner", "sub/visible"] {
                if c.isLocal { FileManager.default.createFile(atPath: root + "/" + f, contents: Data("x".utf8)) }
                else { try await service?.browser().writeFileAtomically(root + "/" + f, data: Data("x".utf8)) }
            }
            try await c.setMode(root + "/plain", 0o640)
        } catch { log("setup failed: \(error)"); return }

        if !showHidden { toggleHiddenFiles(nil) }
        navigate(to: root)
        guard await wait("listing", { names().contains("plain") }) else { return }
        if let sub = outlineRoots.first(where: { $0.name == "sub" }) { outlineForTests.expandItem(sub) }
        _ = await wait("expand", { names().contains("visible") })
        log("shown: \(names())")
        toggleHiddenFiles(nil)
        _ = await wait("hide", { !names().contains(".dot") && !names().contains(".inner") })
        let sub = outlineRoots.first { $0.name == "sub" }
        log("hidden off: \(names()) subStillExpanded=\(sub.map { outlineForTests.isItemExpanded($0) } ?? false)")
        toggleHiddenFiles(nil)
        _ = await wait("show", { names().contains(".dot") && names().contains(".inner") })
        log("hidden on again: \(names())")

        if let plain = outlineRoots.first(where: { $0.name == "plain" }) {
            let before = try? await c.stat(plain.path).permissions
            await applyPermissions(0o755, to: [plain], using: c)
            let after = try? await c.stat(plain.path).permissions
            log("chmod plain: \(before.map { FileMode.octal($0) } ?? "?") -> \(after.map { FileMode.octal($0) } ?? "?") (expected 640 -> 755)")
            _ = await wait("row refresh", { (outlineRoots.first { $0.name == "plain" }?.attrs.permissions ?? 0) & 0o777 == 0o755 })
            log("row shows: \(FileMode.symbolic(outlineRoots.first { $0.name == "plain" }?.attrs.permissions ?? 0))")
        }

        if let host = bookmarkHostForTests {
            let store = AppContext.shared.settings
            let had = store.bookmarks(for: host).contains(root)
            toggleBookmarkForTests(root)
            let now = store.bookmarks(for: host).contains(root)
            toggleBookmarkForTests(root)
            log("bookmark \(root): added=\(now != had) restored=\(store.bookmarks(for: host).contains(root) == had)")
        }

        if showHidden != hiddenBefore { toggleHiddenFiles(nil) }
        navigate(to: backendForTests?.home ?? "/")
        if c.isLocal { try? FileManager.default.removeItem(atPath: root) } else { try? await service?.browser().removeRecursive(root) }
        log("removed \(root): \((try? await c.lstat(root)) == nil)")
    }
}


extension MainWindowController {
    /// `-selfTest layout -selfTestDir <dir>` (local): files filter, ⌘F routing per panel,
    /// sessions filter, pane zoom and restore. Saved panel visibility must be untouched.
    func selfTestLayout(dir: String) async {
        func log(_ s: String) { appLog.info("SELFTEST layout: \(s, privacy: .public)") }
        guard let window else { return }
        let files = filesForTests, outline = files.outlineForTests
        let keys = ["filesPanelCollapsed", "sessionsPanelCollapsed", "bottomDockHidden"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) as? Bool }
        func names() -> [String] { (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? RemoteNode)?.name } }
        func wait(_ cond: () -> Bool) async { for _ in 0..<50 { if cond() { return }; try? await Task.sleep(for: .milliseconds(100)) } }
        func vis() -> String {
            "files=\(!filesForTests.view.isHidden) sessions=\(!sessionsForTests.view.isHidden) dock=\(!centerForTests.dock.view.isHidden) " +
            "terminalArea=\(centerForTests.active?.view.isHiddenOrHasHiddenAncestor == false) buttons=\(switchesLitForTests)"
        }
        defer {
            for (k, v) in zip(keys, saved) {
                if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
            }
            try? FileManager.default.removeItem(atPath: dir)
        }
        let fm = FileManager.default
        try? fm.removeItem(atPath: dir)
        try? fm.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        for f in ["a.log", "b.txt", "sub/c.log", "sub/d.txt"] { fm.createFile(atPath: dir + "/" + f, contents: Data()) }

        // Files filter
        files.setFollowForTests(false)
        files.navigate(to: dir)
        await wait { names().contains("a.log") }
        if let sub = files.outlineRoots.first(where: { $0.name == "sub" }) { outline.expandItem(sub) }
        await wait { names().contains("c.log") }
        log("files all: \(names())")
        files.setFilterForTests("*.log")
        log("files *.log: \(names())")
        files.setFilterForTests("TXT")
        log("files TXT: \(names())")
        files.setFilterForTests("zzz")
        log("files zzz: \(names()) status=\(files.statusForTests)")
        files.setFilterForTests("")
        let sub = files.outlineRoots.first { $0.name == "sub" }
        log("files cleared: \(names()) subExpanded=\(sub.map { outline.isItemExpanded($0) } ?? false) status=[\(files.statusForTests)]")

        // ⌘F goes to the focused panel
        func editing(_ f: NSTextField) -> Bool { (window.firstResponder as? NSTextView)?.delegate === f }
        window.makeFirstResponder(outline)
        _ = window.firstResponder?.tryToPerform(#selector(SessionViewController.terminalFind(_:)), with: nil)
        log("cmd-F in files -> files filter focused=\(editing(files.filterFieldForTests))")
        let sp = sessionsForTests
        window.makeFirstResponder(sp.tableForTests)
        _ = window.firstResponder?.tryToPerform(#selector(SessionViewController.terminalFind(_:)), with: nil)
        log("cmd-F in sessions -> sessions filter focused=\(editing(sp.filterForTests))")
        let all = sp.shownForTests.count
        sp.setFilterForTests("debian")
        log("sessions filter 'debian': \(all) -> \(sp.shownForTests.count) rows (all contain it: \(sp.shownForTests.allSatisfy { $0.lowercased().contains("debian") }))")
        sp.setFilterForTests("")

        // Zoom
        centerForTests.setDockHidden(false)
        log("before zoom: \(vis())")
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") {
            try? await Task.sleep(for: .milliseconds(300))
            AppDelegate.snapshot(to: shot + "-normal.png")
        }
        centerForTests.focusActive()
        toggleZoom(nil)
        log("zoom terminal: \(vis())")
        toggleZoom(nil)
        log("restored: \(vis())")
        files.focus()
        toggleZoom(nil)
        log("zoom files: files width=\(Int(filesForTests.view.frame.width)) of \(Int(splitForTests.bounds.width)) center hidden=\(centerForTests.view.isHidden) \(vis())")
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") {
            files.setFilterForTests("*.log")
            try? await Task.sleep(for: .milliseconds(500))
            AppDelegate.snapshot(to: shot)
            files.setFilterForTests("")
        }
        toggleZoom(nil)
        centerForTests.showDock(.sender)
        toggleZoom(nil)
        log("zoom dock: dock height=\(Int(centerForTests.dock.view.frame.height)) of \(Int(centerForTests.vsplitForTests.bounds.height)) \(vis())")
        toggleZoom(nil)
        centerForTests.focusActive()
        toggleZoom(nil)
        toggleFilesPanel(nil)
        log("zoomed terminal, then cmd-opt-F: zoomed=\(zoomed.map { "\($0)" } ?? "nil") \(vis())")

        // libghostty's own ⇧⌘↩ in the terminal
        centerForTests.focusActive()
        try? await Task.sleep(for: .milliseconds(200))
        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                     characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            let handled = window.performKeyEquivalent(with: ev)
            try? await Task.sleep(for: .milliseconds(300))
            log("shift-cmd-Return in terminal: handledByTerminal=\(handled) zoomed=\(zoomed.map { "\($0)" } ?? "nil")")
        }
        if zoomed != nil { setZoom(nil) }
        let after = keys.map { UserDefaults.standard.object(forKey: $0) as? Bool }
        log("saved visibility unchanged by zoom: \(after == saved || keys.indices.allSatisfy { (after[$0] ?? false) == (saved[$0] ?? false) })")
        log("done")
    }
}


extension MainWindowController {
    /// `-selfTest collapse`: real divider drags (mouse events posted into our own queue, then
    /// NSSplitView's tracking loop runs), header overflow, no divider for hidden panes.
    func selfTestCollapse() async {
        func log(_ s: String) { appLog.info("SELFTEST collapse: \(s, privacy: .public)") }
        guard let window else { return }
        let keys = ["filesPanelCollapsed", "sessionsPanelCollapsed", "bottomDockHidden", "filesPanelWidth"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (k, v) in zip(keys, saved) {
                if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
            }
        }
        let split = splitForTests, center = centerForTests, files = filesForTests
        let vsplit = center.vsplitForTests as! NSSplitView

        /// Drags divider `i` of `sv` so it ends at `to` (split-view coordinates).
        func drag(_ sv: NSSplitView, _ i: Int, to: NSPoint) async {
            let a = sv.arrangedSubviews.isEmpty ? sv.subviews : sv.arrangedSubviews
            let f = a[i].frame
            let start = sv.isVertical ? NSPoint(x: f.maxX + 0.5, y: sv.bounds.midY) : NSPoint(x: sv.bounds.midX, y: f.maxY + 0.5)
            func ev(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: t, location: sv.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            for k in 1...8 {
                let t = CGFloat(k) / 8
                if let e = ev(.leftMouseDragged, NSPoint(x: start.x + (to.x - start.x) * t, y: start.y + (to.y - start.y) * t)) { NSApp.postEvent(e, atStart: false) }
            }
            if let e = ev(.leftMouseUp, to) { NSApp.postEvent(e, atStart: false) }
            if let down = ev(.leftMouseDown, start) { sv.mouseDown(with: down) }
            try? await Task.sleep(for: .milliseconds(300))
        }
        func state() -> String {
            let d = UserDefaults.standard
            return "files=\(!files.view.isHidden)(\(Int(files.view.frame.width))) sessions=\(!sessionsForTests.view.isHidden) dock=\(!center.dock.view.isHidden) " +
                "saved[f,s,d]=\([d.bool(forKey: keys[0]), d.bool(forKey: keys[1]), d.bool(forKey: keys[2])]) " +
                "center x=\(Int(center.view.frame.minX))..\(Int(center.view.frame.maxX))/\(Int(split.bounds.width)) buttons=\(switchesLitForTests)"
        }
        if files.view.isHidden { toggleFilesPanel(nil) }
        if sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
        if center.dock.view.isHidden { center.setDockHidden(false) }
        try? await Task.sleep(for: .milliseconds(300))
        log("start: \(state())")

        for w in [400.0, 270, 200] {
            await drag(split, 0, to: NSPoint(x: w, y: split.bounds.midY))
            files.view.layoutSubtreeIfNeeded()
            let h = files.headerForTests
            log("files width \(Int(files.view.frame.width)): buttons shown=\(h.visibleButtonsForTests.count) overlap=\(h.overlapsForTests) ⋯=\(h.overflowShownForTests) menu=\(h.overflowItemsForTests)")
        }
        let h = files.headerForTests
        let before = files.showHidden
        defer { if files.showHidden != before { files.toggleHiddenFiles(nil) } }
        h.runOverflowForTests(String(L("隐藏文件：显示（⇧⌘.）").split(whereSeparator: { "：:".contains($0) }).first ?? ""))
        try? await Task.sleep(for: .milliseconds(300))
        log("⋯ › 隐藏文件: showHidden \(before) -> \(files.showHidden)")
        h.runOverflowForTests(String(L("隐藏文件：显示（⇧⌘.）").split(whereSeparator: { "：:".contains($0) }).first ?? ""))
        try? await Task.sleep(for: .milliseconds(300))
        log("⋯ › 隐藏文件 again: showHidden=\(files.showHidden)")
        await drag(split, 0, to: NSPoint(x: 700, y: split.bounds.midY))
        files.view.layoutSubtreeIfNeeded()
        log("files width \(Int(files.view.frame.width)): ⋯=\(h.overflowShownForTests) shown=\(h.visibleButtonsForTests.count)")

        await drag(split, 0, to: NSPoint(x: 320, y: split.bounds.midY))
        log("files set to \(Int(files.view.frame.width)) before collapsing")
        await drag(split, 0, to: NSPoint(x: 50, y: split.bounds.midY))
        log("files dragged to 50: \(state()) divider0Hidden=\(splitView(split, shouldHideDividerAt: 0))")
        toggleFilesPanel(nil)
        try? await Task.sleep(for: .milliseconds(200))
        log("cmd-opt-F after drag-collapse: \(state())")

        await drag(split, 1, to: NSPoint(x: split.bounds.width - 30, y: split.bounds.midY))
        log("sessions dragged to the edge: \(state()) divider1Hidden=\(splitView(split, shouldHideDividerAt: 1))")
        toggleFilesPanel(nil)
        try? await Task.sleep(for: .milliseconds(200))
        log("both hidden via drag + toggle: \(state())")
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") { AppDelegate.snapshot(to: shot) }
        toggleFilesPanel(nil)
        toggleSessionsPanel(nil)

        let vb = vsplit.bounds
        await drag(vsplit, 0, to: NSPoint(x: vb.midX, y: vb.maxY - 15))
        log("dock dragged to the bottom: \(state())")
        toggleBottomDock(nil)
        try? await Task.sleep(for: .milliseconds(200))
        log("cmd-opt-B after drag-collapse: \(state()) dockHeight=\(Int(center.dock.view.frame.height))")
        log("done")
    }
}


extension MainWindowController {
    /// `-selfTest dividers`: clicks the status bar's layout buttons every 3 s so a script can
    /// screen-capture the window (real on-screen pixels, unlike cacheDisplay). Writes the
    /// window number to $TMPDIR/carterm-wid.
    func selfTestDividers() async {
        func log(_ s: String) { appLog.info("SELFTEST dividers: \(s, privacy: .public)") }
        guard let window else { return }
        NSApp.activate()
        window.orderFrontRegardless()
        window.makeKey()
        // Screen rect for `screencapture -R` (top-left origin, points).
        let f = window.frame, top = (NSScreen.screens.first?.frame.height ?? 0)
        try? "\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),\(Int(f.height))"
            .write(toFile: NSTemporaryDirectory() + "carterm-wid", atomically: true, encoding: .utf8)
        let keys = ["filesPanelCollapsed", "sessionsPanelCollapsed", "bottomDockHidden"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (k, v) in zip(keys, saved) {
                if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
            }
        }
        func dump(_ v: NSView, _ name: String) {
            log("\(name) subviews=\(v.subviews.map { String(describing: type(of: $0)) }) sublayers=\(v.layer?.sublayers?.map { "\(type(of: $0)):\($0.name ?? "-"):\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? [])")
        }
        dump(splitForTests, "split")
        dump(centerForTests.vsplitForTests, "vsplit")
        let b = switchesForTests
        let steps: [(String, Int)] = [("start", -1), ("files off", 0), ("sessions off", 2), ("dock off", 1),
                                      ("files on", 0), ("sessions on", 2), ("dock on", 1)]
        for (name, idx) in steps {
            if idx >= 0 { b[idx].performClick(nil) }
            log("step \(name): files=\(!filesForTests.view.isHidden) sessions=\(!sessionsForTests.view.isHidden) dock=\(!centerForTests.dock.view.isHidden)")
            try? await Task.sleep(for: .seconds(3))
        }
        log("done")
    }
}


extension MainWindowController {
    /// `-selfTest prompt` (local tab, the user's own zsh config): width changes at a prompt
    /// must not leave stacked copies of the prompt. Launch with CARTERM_NO_SHELL_INTEGRATION=1
    /// for the before picture.
    func selfTestPrompt() async {
        func log(_ s: String) { appLog.info("SELFTEST prompt: \(s, privacy: .public)") }
        guard let a = centerForTests.active, a.isLocal, let surface = a.surfaceForTests else { log("needs the launch local tab"); return }
        let keys = ["filesPanelCollapsed", "sessionsPanelCollapsed", "filesPanelWidth"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (k, v) in zip(keys, saved) {
                if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
            }
        }
        let dir = NSTemporaryDirectory() + "carterm-prompttest"
        let info = dir + "/info"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try? await Task.sleep(for: .seconds(3))   // oh-my-zsh startup
        let fresh = UserDefaults.standard.bool(forKey: "selfTestFresh")
        if !fresh { _ = a.typeInTerminal("cd \(dir) && print -r -- \"ZDOTDIR=${ZDOTDIR-unset} integration=${__carterm_integration-none} lastHook=${precmd_functions[-1]} TERMINFO=${TERMINFO-unset} colors=$(tput colors) infocmp=$(infocmp xterm-256color >/dev/null 2>&1 && echo ok)\" > info && clear") }
        try? await Task.sleep(for: .seconds(2))
        log("shell: \((try? String(contentsOfFile: info, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "no info")")
        let out = UserDefaults.standard.string(forKey: "selfTestOut")
        func dumpScreen(_ tag: String) {
            guard let out else { return }
            try? (surface.visibleTextForTests ?? "").write(toFile: "\(out)/\(tag).txt", atomically: true, encoding: .utf8)
        }
        if let w = window {
            let f = w.frame, top = NSScreen.screens.first?.frame.height ?? 0
            try? "\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),\(Int(f.height))"
                .write(toFile: NSTemporaryDirectory() + "carterm-wid", atomically: true, encoding: .utf8)
            NSApp.activate(); w.orderFrontRegardless()
        }
        func prompts() -> Int {
            (surface.visibleTextForTests ?? "").split(separator: "\n").filter { $0.contains(fresh ? "╭─" : "carterm-prompttest") }.count
        }
        log("before resizing: prompt lines=\(prompts())")
        dumpScreen("0-before")
        for k in 0..<3 {
            let pause = Duration.milliseconds(fresh ? 1500 : 700)
            toggleFilesPanel(nil); try? await Task.sleep(for: pause)
            toggleSessionsPanel(nil); try? await Task.sleep(for: pause)
            toggleFilesPanel(nil); try? await Task.sleep(for: pause)
            toggleSessionsPanel(nil); try? await Task.sleep(for: pause)
            log("after toggle round \(k + 1): prompt lines=\(prompts())")
            dumpScreen("\(k + 1)-round")
        }
        // A divider drag: many small width changes.
        for x in Array(stride(from: 260.0, through: 420, by: 8)) + Array(stride(from: 420.0, through: 260, by: -8)) {
            splitForTests.setPosition(x, ofDividerAt: 0)
            try? await Task.sleep(for: .milliseconds(25))
        }
        try? await Task.sleep(for: .seconds(1))
        log("after a 40-step drag: prompt lines=\(prompts())")
        dumpScreen("9-drag")
        log("screen:\n\((surface.visibleTextForTests ?? "").split(separator: "\n").prefix(12).joined(separator: "\n"))")
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") { AppDelegate.snapshot(to: shot) }
        log("done")
    }
}


extension MainWindowController {
    /// `-connect <host> -selfTest forwards`: forward a port the server listens on, fetch it
    /// over HTTP, SOCKS through -D, a busy local port, and restore after the master restarts.
    /// Also checks the status bar's load segment. Read-only on the server.
    func selfTestForwards() async {
        func log(_ s: String) { appLog.info("SELFTEST forwards: \(s, privacy: .public)") }
        func wait(_ what: String, _ secs: Double = 10, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(secs * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            log("timed out: \(what)"); return false
        }
        func http(_ port: Int, socks: Int? = nil) async -> String {
            var args = ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "4"]
            if let socks { args += ["--socks5-hostname", "127.0.0.1:\(socks)"] }
            args.append("http://127.0.0.1:\(port)/")
            return await withCheckedContinuation { cont in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                p.arguments = args
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.terminationHandler = { _ in
                    cont.resume(returning: String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
                }
                do { try p.run() } catch { cont.resume(returning: "curl failed") }
            }
        }
        if !UserDefaults.standard.bool(forKey: "selfTestNoActivate") { NSApp.activate() }; window?.orderFrontRegardless()
        guard let s = centerForTests.active, let t = s.target else { log("needs -connect"); return }
        guard await wait("connected", 20, { s.isConnected == true }) else { return }
        let store = AppContext.shared.settings
        let savedHost = store.hostSettings(for: t.value)
        defer { store.setHostSettings(savedHost, for: t.value) }
        let m = AppContext.shared.registry.forwards(for: t)
        centerForTests.showDock(.forwards)
        let page = centerForTests.dock.forwards
        page.openedForTests = { log("would open \($0)") }
        defer { page.openedForTests = nil }
        guard await wait("listeners", 10, { !page.listenersForTests.isEmpty }) else { return }
        if UserDefaults.standard.integer(forKey: "selfTestPort") == 0 { log("server listeners: \(page.listenersForTests.map { "\($0.address):\($0.port)\($0.process.map { "(" + $0 + ")" } ?? "")" })") }
        // -selfTestPort: this one and no other (a server that is somebody's own machine).
        let only = UserDefaults.standard.integer(forKey: "selfTestPort")
        guard let target = only > 0 ? page.listenersForTests.first(where: { $0.port == only }) : page.listenersForTests.first(where: { $0.address == "127.0.0.1" && $0.process != nil })
                ?? page.listenersForTests.first(where: { $0.forwardHost == "localhost" && $0.port != 22 }) else { log("no loopback listener to try"); return }
        // As typed: the port, Return.
        func typeAndReturn(_ s: String) {
            page.fieldForTests.stringValue = s
            page.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: page.fieldForTests))
            _ = page.control(page.fieldForTests, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        typeAndReturn(String(target.port))
        guard await wait("running", 10, { page.itemsForTests.contains { $0.state == .running } }) else {
            log("items: \(page.itemsForTests)"); return
        }
        let f = page.itemsForTests.first { $0.state == .running }!.forward
        typeAndReturn(String(target.port))      // running already: opens it
        log("its line: \(page.linesForTests.filter { $0.contains("|\(target.port)|") })")
        log("started \(f.summary); local HTTP status through it: \(await http(f.listenPort)); status bar: \(centerForTests.statusForTests.forwardsTextForTests)")

        // Busy local port: refused before the master sees it.
        let err = await m.add(.local(f.listenPort, to: "localhost", target.port + 1))
        log("same local port again: \(err ?? "accepted?!")")
        if let e = page.itemsForTests.first(where: { $0.forward == .local(f.listenPort, to: "localhost", target.port + 1) }) { await m.remove(e.forward) }

        // SOCKS
        var socksPort = 18080
        while !PortForwards.localPortFree(socksPort) { socksPort += 1 }
        let d = PortForward(kind: .dynamic, listenPort: socksPort)
        let derr = await m.add(d)
        log("SOCKS on \(socksPort): \(derr ?? "running"); server's 127.0.0.1:\(target.port) through it: \(await http(target.port, socks: socksPort))")
        await m.remove(d)

        // Master restart: the forward comes back with the connection.
        _ = await ProcessSSHRunner().run(SSHCommandLine.controlArguments(t, controlPath: AppContext.shared.controlPath, .exit))
        _ = await wait("disconnected", 20, { m.items.first { $0.forward == f }?.state == .stopped })
        log("after ssh -O exit: state=\(String(describing: m.items.first { $0.forward == f }?.state)) http=\(await http(f.listenPort))")
        s.reconnect()
        _ = await wait("restored", 30, { m.items.first { $0.forward == f }?.state == .running })
        log("after reconnect: state=\(String(describing: m.items.first { $0.forward == f }?.state)) http=\(await http(f.listenPort))")

        // Load segment (two samples needed for CPU and rates).
        _ = await wait("load", 12, { centerForTests.statusForTests.loadTextForTests.contains("CPU") })
        log("status bar load: \(centerForTests.statusForTests.loadTextForTests)")

        page.pressForTests("停止", row: page.rowsForTests.firstIndex { $0.item?.forward == f } ?? -1)   // l10n: ignore
        _ = await wait("stopped", 5, { m.items.first { $0.forward == f }?.state == .stopped })
        log("stopped: http=\(await http(f.listenPort)) status bar: [\(centerForTests.statusForTests.forwardsTextForTests)]")
        await m.remove(f)
        log("done; saved forwards restored")
    }

    /// `-selfTest badges` (local): bell and OSC 9;4 progress in a background tab.
    func selfTestBadges() async {
        func log(_ s: String) { appLog.info("SELFTEST badges: \(s, privacy: .public)") }
        guard let a = centerForTests.active, a.isLocal else { return }
        let b = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2.5))
        _ = b.typeInTerminal("sleep 2; printf '\\a'; printf '\\e]9;4;1;40\\a'")
        centerForTests.select(a.id)
        try? await Task.sleep(for: .seconds(3.5))
        log("background tab after bell + progress 40: attention=\(b.needsAttention) progress=\(String(describing: b.progress))")
        func shotTabs(_ suffix: String) {
            guard let bar = centerForTests.tabBarForTests else { return }
            if let shot = UserDefaults.standard.string(forKey: "selfTestShot"), let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) {
                bar.cacheDisplay(in: bar.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot + suffix))
            }
        }
        shotTabs("-progress.png")
        _ = a.typeInTerminal("printf '\\e]9;4;0\\a'")
        _ = b.typeInTerminal("printf '\\e]9;4;0\\a'")
        try? await Task.sleep(for: .seconds(1))
        log("progress removed while in background: attention=\(b.needsAttention) progress=\(String(describing: b.progress))")
        shotTabs("-bell.png")
        centerForTests.select(b.id)
        try? await Task.sleep(for: .milliseconds(300))
        log("after switching to it: attention=\(b.needsAttention) progress=\(String(describing: b.progress))")
        _ = b.typeInTerminal("printf '\\e]9;4;3\\a'")
        try? await Task.sleep(for: .seconds(1))
        log("indeterminate: \(String(describing: b.progress))")
        _ = b.typeInTerminal("printf '\\e]9;4;0\\a'")
        try? await Task.sleep(for: .seconds(1))
        log("removed: \(String(describing: b.progress))")
        centerForTests.closeTab(b.id)
        log("done")
    }
}


extension MainWindowController {
    /// `-connect <host> -selfTest load`: the status bar's load segment after a few samples.
    func selfTestLoad() async {
        func log(_ s: String) { appLog.info("SELFTEST load: \(s, privacy: .public)") }
        NSApp.activate(); window?.makeKeyAndOrderFront(nil)
        for _ in 0..<150 {
            if centerForTests.statusForTests.loadTextForTests.contains("CPU") { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        log("status bar: \(centerForTests.statusForTests.loadTextForTests)")
        let bar = centerForTests.statusForTests
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot"), let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) {
            bar.cacheDisplay(in: bar.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot))
        }
        if let w = window {
            let f = w.frame, top = NSScreen.screens.first?.frame.height ?? 0
            try? "\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),32".write(toFile: NSTemporaryDirectory() + "carterm-wid", atomically: true, encoding: .utf8)
        }
        log("done")
    }
}


extension MainWindowController {
    /// `-selfTest headers`: window-space bottom edge of each pane's top bar.
    func selfTestHeaders() async {
        func log(_ s: String) { appLog.info("SELFTEST headers: \(s, privacy: .public)") }
        try? await Task.sleep(for: .seconds(1))
        func headers(in v: NSView, _ name: String) -> [String] {
            var out: [String] = []
            func walk(_ x: NSView) {
                if x is PanelHeader || x is TabBarView {
                    let r = x.convert(x.bounds, to: nil)
                    out.append("\(name):\(type(of: x)) top=\(Int(r.maxY)) bottom=\(Int(r.minY)) h=\(Int(r.height))")
                }
                x.subviews.forEach(walk)
            }
            walk(v)
            return out
        }
        for line in headers(in: filesForTests.view, "files") + headers(in: centerForTests.view, "center") + headers(in: sessionsForTests.view, "sessions") {
            log(line)
        }
        centerForTests.showDock(.sender)
        filesForTests.outlineForTests.selectRowIndexes([3], byExtendingSelection: false)
        sessionsForTests.tableForTests.selectRowIndexes([3], byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(500))
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot") { AppDelegate.snapshot(to: shot) }
        log("done")
    }
}


extension MainWindowController {
    /// `-selfTest titlebar`: traffic light and titlebar geometry (window coordinates).
    func selfTestTitlebar() async {
        func log(_ s: String) { appLog.info("SELFTEST titlebar: \(s, privacy: .public)") }
        try? await Task.sleep(for: .seconds(1))
        guard let w = window else { return }
        log("window frame=\(NSStringFromRect(w.frame)) contentLayoutRect=\(NSStringFromRect(w.contentLayoutRect)) content=\(NSStringFromRect(w.contentView?.frame ?? .zero)) fullSize=\(w.styleMask.contains(.fullSizeContentView))")
        for (n, b) in [("close", NSWindow.ButtonType.closeButton), ("min", .miniaturizeButton), ("zoom", .zoomButton)] {
            guard let v = w.standardWindowButton(b) else { continue }
            log("\(n): frame-in-window=\(NSStringFromRect(v.convert(v.bounds, to: nil))) superview=\(String(describing: type(of: v.superview!))) superH=\(v.superview!.frame.height)")
        }
        func frame(_ v: NSView) -> String { NSStringFromRect(v.convert(v.bounds, to: nil)) }
        func find<T: NSView>(_ t: T.Type, in v: NSView) -> T? {
            if let x = v as? T { return x }
            for s in v.subviews { if let f = find(t, in: s) { return f } }
            return nil
        }
        if let h = find(PanelHeader.self, in: filesForTests.view) { log("files header \(frame(h)) inset=\(h.leadingInset)") }
        if let h = find(PanelHeader.self, in: sessionsForTests.view) { log("sessions header \(frame(h))") }
        if let t = find(TabBarView.self, in: centerForTests.view) { log("tab bar \(frame(t)) inset=\(t.leadingInset)") }
        toggleFilesPanel(nil)
        try? await Task.sleep(for: .milliseconds(300))
        if let t = find(TabBarView.self, in: centerForTests.view) { log("files hidden: tab bar inset=\(t.leadingInset)") }
        if let shot = UserDefaults.standard.string(forKey: "selfTestShot"), let theme = w.contentView?.superview,
           let rep = theme.bitmapImageRepForCachingDisplay(in: theme.bounds) {
            theme.cacheDisplay(in: theme.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot + "-nofiles.png"))
        }
        toggleFilesPanel(nil)
        try? await Task.sleep(for: .milliseconds(300))
        if let theme = w.contentView?.superview, let shot = UserDefaults.standard.string(forKey: "selfTestShot"),
           let rep = theme.bitmapImageRepForCachingDisplay(in: theme.bounds) {
            theme.cacheDisplay(in: theme.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot))
        }
        log("done")
    }
}


extension MainWindowController {
    /// `-connect <host> -selfTest editor`: remote file in the real vim and nano with the
    /// temporary settings; nano's temp dir must vanish on exit and on tab close.
    func selfTestEditor() async {
        func log(_ s: String) { appLog.info("SELFTEST editor: \(s, privacy: .public)") }
        func wait(_ secs: Double = 8, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(secs * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return false
        }
        guard let s = centerForTests.active, let t = s.target else { log("needs -connect"); return }
        guard await wait(20, { s.isConnected == true }), let c = try? AppContext.shared.registry.sftp(for: t).browser() else { log("no connection"); return }
        let dir = "/tmp/carterm-edittest", file = dir + "/hello.txt"
        try? await c.removeRecursive(dir)
        do { try await c.mkdir(dir); try await c.writeFileAtomically(file, data: Data("hello\nworld\n".utf8)) } catch { log("setup: \(error)"); return }
        func screen(_ tab: SessionViewController) -> [String] {
            (tab.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").map(String.init)
        }
        func tempDirs() async -> String {
            let r = await ProcessSSHRunner().run(SSHCommandLine.execArguments(t, controlPath: AppContext.shared.controlPath,
                command: "ls -d ${TMPDIR:-/tmp}/carterm-edit.* 2>/dev/null | wc -l"))
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // vim (the double-click path)
        debugEdit(file)
        guard let vim = centerForTests.active, vim !== s else { log("no editor tab"); return }
        _ = await wait { screen(vim).contains { $0.contains("hello") } }
        log("vim screen: \(screen(vim).prefix(2).map { $0.trimmingCharacters(in: .whitespaces) })")
        _ = vim.typeInTerminal(":set number? mouse? hlsearch? fileencodings?", pressReturn: true)
        try? await Task.sleep(for: .milliseconds(800))
        log("vim settings: \(screen(vim).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(5).map { $0.trimmingCharacters(in: .whitespaces) })")
        _ = vim.typeInTerminal("", pressReturn: true)
        _ = vim.typeInTerminal(":echo $MYVIMRC", pressReturn: true)
        try? await Task.sleep(for: .milliseconds(800))
        log("user's vimrc still loaded: \(screen(vim).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(2).map { $0.trimmingCharacters(in: .whitespaces) })")
        _ = vim.typeInTerminal(":set relativenumber? number?", pressReturn: true)
        try? await Task.sleep(for: .milliseconds(800))
        log("user's own choices kept: \(screen(vim).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(2).map { $0.trimmingCharacters(in: .whitespaces) })")
        log("temp dirs while vim is open: \(await tempDirs())")
        _ = vim.typeInTerminal(":q", pressReturn: true)
        try? await Task.sleep(for: .seconds(1))

        // nano, quit normally
        let cmd = "EDITOR=nano " + RemoteEditor.command(for: file)
        let nano = centerForTests.openTab(t, remoteCommand: cmd, title: "nano test")
        _ = await wait { screen(nano).contains { $0.contains("hello") } }
        log("nano screen: \(screen(nano).prefix(3).map { $0.trimmingCharacters(in: .whitespaces) })")
        log("temp dirs while nano is open: \(await tempDirs())")
        _ = nano.typeInTerminal("\u{18}", pressReturn: false)   // ^X
        try? await Task.sleep(for: .seconds(1.5))
        log("after ^X: temp dirs=\(await tempDirs())")

        // nano, tab closed while it runs (SIGHUP)
        let nano2 = centerForTests.openTab(t, remoteCommand: cmd, title: "nano test 2")
        _ = await wait { screen(nano2).contains { $0.contains("hello") } }
        log("second nano open: temp dirs=\(await tempDirs())")
        centerForTests.closeTab(nano2.id)
        try? await Task.sleep(for: .seconds(2))
        log("after closing its tab: temp dirs=\(await tempDirs())")

        let left = (try? await c.list(dir))?.map(\.filename).filter { $0 != "." && $0 != ".." } ?? []
        log("files in the test dir: \(left)")
        try? await c.removeRecursive(dir)
        log("removed \(dir): \((try? await c.lstat(dir)) == nil)")
    }
}


extension MainWindowController {
    /// `-selfTest follow [-connect host]`: the files panel follows `cd`, before and after
    /// hidden files are switched off and on again with the header button.
    func selfTestFollow() async {
        func log(_ s: String) { appLog.info("SELFTEST follow: \(s, privacy: .public)") }
        func wait(_ secs: Double = 8, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(secs * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return false
        }
        guard let s = centerForTests.active else { return }
        if s.target != nil { _ = await wait(20) { s.isConnected == true } }
        let files = filesForTests
        try? await Task.sleep(for: .seconds(3))
        let dirs = s.isLocal ? ["/usr/share", "/usr/bin", "/usr/lib"] : ["/usr/share", "/usr/bin", "/usr/lib"]
        log("start: follow=\(files.followForTests) panel=\(files.currentDirForTests ?? "-") pwd=\(s.pwd ?? "-")")
        _ = s.typeInTerminal("cd \(dirs[0])")
        let ok1 = await wait { files.currentDirForTests == dirs[0] }
        log("cd \(dirs[0]): followed=\(ok1) panel=\(files.currentDirForTests ?? "-")")
        files.hiddenButtonForTests.performClick(nil)
        try? await Task.sleep(for: .milliseconds(800))
        files.hiddenButtonForTests.performClick(nil)
        try? await Task.sleep(for: .milliseconds(800))
        log("hidden toggled twice: showHidden=\(files.showHidden) follow=\(files.followForTests) panel=\(files.currentDirForTests ?? "-") firstResponder=\(String(describing: type(of: window?.firstResponder as Any)))")
        _ = s.typeInTerminal("cd \(dirs[1])")
        let ok2 = await wait { files.currentDirForTests == dirs[1] }
        log("cd \(dirs[1]): followed=\(ok2) panel=\(files.currentDirForTests ?? "-") pwd=\(s.pwd ?? "-")")
        _ = s.typeInTerminal("cd \(dirs[2])")
        let ok3 = await wait { files.currentDirForTests == dirs[2] }
        log("cd \(dirs[2]): followed=\(ok3) panel=\(files.currentDirForTests ?? "-") pwd=\(s.pwd ?? "-")")

        // 1. Follow off, cd, follow on: the panel catches up at once.
        files.toggleFollowForTests()
        _ = s.typeInTerminal("cd /usr/share")
        try? await Task.sleep(for: .seconds(2.5))
        let stayed = files.currentDirForTests
        files.toggleFollowForTests()
        let caught = await wait(3) { files.currentDirForTests == "/usr/share" }
        log("follow off + cd: panel stayed at \(stayed ?? "-"); follow back on: synced=\(caught) panel=\(files.currentDirForTests ?? "-")")

        // 2. A leftover filter is dropped when the panel moves on.
        files.setFilterForTests("zzz")
        _ = s.typeInTerminal("cd /usr/bin")
        _ = await wait { files.currentDirForTests == "/usr/bin" }
        _ = await wait(3) { files.outlineRoots.count > 3 }
        log("filter 'zzz' then cd /usr/bin: panel=\(files.currentDirForTests ?? "-") filter=[\(files.filterTextForTests)] rows=\(files.outlineForTests.numberOfRows)")

        // 3. One stray OSC 7, then none: probing still follows (remote; local never stopped).
        if !s.isLocal {
            _ = s.typeInTerminal("printf '\\033]7;file://localhost/tmp\\007'")
            _ = await wait(3) { files.currentDirForTests == "/tmp" }
            log("one OSC 7 to /tmp: panel=\(files.currentDirForTests ?? "-")")
            try? await Task.sleep(for: .seconds(4))
            _ = s.typeInTerminal("cd /usr/lib")
            let ok = await wait(6) { files.currentDirForTests == "/usr/lib" }
            log("then cd /usr/lib (no more OSC 7): followed=\(ok) panel=\(files.currentDirForTests ?? "-")")
        }
        log("done")
    }
}

extension MainWindowController {
    /// `-selfTest zoomLayout`: frames in each zoom state (temporary state only, no saved
    /// settings change). Quits afterwards.
    func selfTestZoomLayout() async {
        func log(_ s: String) { appLog.info("SELFTEST zoomLayout: \(s, privacy: .public)") }
        func r(_ v: NSView) -> String {
            let f = v.convert(v.bounds, to: nil)
            return v.isHiddenOrHasHiddenAncestor ? "hidden" : "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
        }
        func dump(_ name: String) {
            log("\(name): files=\(r(filesForTests.view)) terminal=\(r(centerForTests.view)) sessions=\(r(sessionsForTests.view)) dock=\(r(centerForTests.dock.view)) status=\(r(centerForTests.status))")
        }
        if centerForTests.dock.view.isHidden { centerForTests.dock.view.isHidden = false; centerForTests.layoutSplit() }
        try? await Task.sleep(for: .milliseconds(300))
        dump("normal")
        for (name, z) in [("terminal", ZoomPane.terminal), ("dock", .dock), ("files", .files)] {
            setZoom(z)
            try? await Task.sleep(for: .milliseconds(250))
            dump("zoom \(name)")
            setZoom(nil)
            try? await Task.sleep(for: .milliseconds(250))
        }
        dump("restored")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest dragHarness -selfTestOut <json>`: a fixed window with three local tabs
    /// for real mouse tests driven from outside (CGEvent). Writes the tabs' centres, a
    /// point on the strip's empty area and the terminal area, in global top-left screen
    /// coordinates; quits after 60 s.
    func selfTestDragHarness() async {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 720, width: 1200, height: 720), display: true)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        let want = max(1, UserDefaults.standard.integer(forKey: "selfTestTabs") > 0 ? UserDefaults.standard.integer(forKey: "selfTestTabs") : 3)
        while centerForTests.sessions.count < want { openLocal() }
        // -selfTestSelect <n>: which tab is selected before the drag (0-based).
        let sel = UserDefaults.standard.integer(forKey: "selfTestSelect")
        if UserDefaults.standard.object(forKey: "selfTestSelect") != nil, centerForTests.sessions.indices.contains(sel) {
            centerForTests.select(centerForTests.sessions[sel].id)
        }
        try? await Task.sleep(for: .milliseconds(1200))
        func global(_ p: NSPoint) -> [Double] {
            let s = w.convertPoint(toScreen: p)
            return [Double(s.x), Double(screen.frame.height - s.y)]
        }
        // Positions for the driver, rewritten every second (drags change the layout).
        func writeInfo() {
            guard let bar = centerForTests.tabBarForTests else { return }
            var tabs: [[Double]] = []
            for i in 0..<(centerForTests.groups.first?.sessions.count ?? 0) { if let c = bar.tabCentreForTests(i) { tabs.append(global(c)) } }
            let last = bar.tabCentreForTests(max(0, tabs.count - 1)) ?? .zero
            let empty = global(NSPoint(x: last.x + bar.tabWidthForTests * 1.5, y: last.y))
            var groups: [[String: Any]] = []
            for g in centerForTests.groups {
                var centres: [[Double]] = []
                for i in 0..<g.sessions.count { if let c = g.bar.tabCentreForTests(i) { centres.append(global(c)) } }
                let content = g.view.content.convert(g.view.content.bounds, to: nil)
                groups.append(["tabs": centres, "content": [global(NSPoint(x: content.minX, y: content.maxY)), global(NSPoint(x: content.maxX, y: content.minY))],
                               "strip": global(g.bar.convert(NSPoint(x: g.bar.bounds.midX, y: g.bar.bounds.midY), to: nil))])
            }
            let term = centerForTests.view.convert(NSPoint(x: centerForTests.view.bounds.midX, y: centerForTests.view.bounds.midY), to: nil)
            let info: [String: Any] = ["pid": Int(ProcessInfo.processInfo.processIdentifier), "tabs": tabs, "empty": empty,
                                       "terminal": global(term), "tabWidth": Double(bar.tabWidthForTests), "groups": groups,
                                       "files": filesForTests.currentDirForTests ?? "-"]
            if let out = UserDefaults.standard.string(forKey: "selfTestOut"),
               let d = try? JSONSerialization.data(withJSONObject: info) { try? d.write(to: URL(fileURLWithPath: out)) }
        }
        // -selfTestCdSecond <dir>: the second tab changes directory, so the files panel shows
        // which group it follows.
        if let dir = UserDefaults.standard.string(forKey: "selfTestCdSecond"), centerForTests.sessions.count > 1 {
            _ = centerForTests.sessions[1].typeInTerminal("cd \(dir)", pressReturn: true, focus: false)
            try? await Task.sleep(for: .milliseconds(800))
        }
        writeInfo()
        appLog.info("SELFTEST dragHarness ready")
        // Report the tab order and split state now and then, for the driver to read.
        for _ in 0..<120 {
            try? await Task.sleep(for: .milliseconds(500))
            // Groups left to right / top to bottom, each with its tabs (short ids).
            let order = centerForTests.groups.map { g in "[" + g.sessions.map { String($0.id.uuidString.prefix(4)) }.joined(separator: " ") + "]" }.joined(separator: " ")
            writeInfo()
            appLog.info("SELFTEST dragHarness state groups=\(self.centerForTests.groups.count) \(order, privacy: .public) frame=\(NSStringFromRect(w.frame), privacy: .public) files=\(self.filesForTests.currentDirForTests ?? "-", privacy: .public)")
        }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest hostIO [-selfTestRemote <alias>] -selfTestControlDir <dir>`: terminals on
    /// carTerm's own pty (technical-design.md §4.7). Local: environment, size, shell
    /// integration (command-finished), directory follow, exit. Remote (read-only commands):
    /// output, size, exit. Quits afterwards.
    func selfTestHostIO() async {
        func log(_ s: String) { appLog.info("SELFTEST hostIO: \(s, privacy: .public)") }
        func screen(_ s: SessionViewController) -> [String] {
            (s.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        func wait(_ what: String, _ secs: Double, _ ok: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(secs)
            while Date() < end { if ok() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            log("timeout waiting for \(what)"); return false
        }
        if centerForTests.sessions.isEmpty { openLocal() }
        guard let a = centerForTests.active, a.isLocal else { log("no local tab"); NSApp.terminate(nil); return }
        _ = await wait("local prompt", 8) { screen(a).count >= 1 }
        try? await Task.sleep(for: .milliseconds(800))
        _ = a.typeInTerminal("echo \"ENV T=$TERM P=$TERM_PROGRAM Z=${ZDOTDIR:-unset} INTEGRATION=${__carterm_integration:-none}\"; stty size; tty")
        _ = await wait("local echo", 6) { screen(a).contains { $0.hasPrefix("ENV T=") } }
        for l in screen(a) where l.hasPrefix("ENV T=") || l.range(of: #"^\d+ \d+$"#, options: .regularExpression) != nil || l.hasPrefix("/dev/ttys") { log("local: \(l)") }
        _ = await wait("command finished (OSC 133 D)", 5) { a.lastCommand != nil }
        log("local lastCommand=\(String(describing: a.lastCommand))")
        let grid = a.surfaceForTests?.gridSizeForTests
        log("terminal grid=\(String(describing: grid))")
        _ = a.typeInTerminal("cd /tmp")
        _ = await wait("files follow /tmp", 6) { (self.filesForTests.currentDirForTests ?? "").hasSuffix("/tmp") }
        log("files panel after cd /tmp: \(self.filesForTests.currentDirForTests ?? "-")")

        if let alias = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: alias) {
            let r = centerForTests.openTab(t)
            _ = await wait("remote connected", 20) { r.isConnected == true && screen(r).count >= 1 }
            try? await Task.sleep(for: .seconds(1.5))
            _ = r.typeInTerminal("echo remote-$((6*7)); stty size")
            _ = await wait("remote echo", 8) { screen(r).contains("remote-42") }
            for l in screen(r) where l == "remote-42" || l.range(of: #"^\d+ \d+$"#, options: .regularExpression) != nil { log("remote: \(l)") }
            let before = centerForTests.sessions.count
            _ = r.typeInTerminal("exit")
            _ = await wait("remote tab closed after exit", 8) { self.centerForTests.sessions.count == before - 1 }
            log("remote exit: tabs \(before) -> \(centerForTests.sessions.count)")
        }
        let before = centerForTests.sessions.count
        _ = a.typeInTerminal("exit")
        _ = await wait("local tab closed after exit", 6) { self.centerForTests.sessions.count == before - 1 }
        log("local exit: tabs \(before) -> \(centerForTests.sessions.count)")
        log("done")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest keyHarness -selfTestOut <json>`: a local tab with a command typed but not
    /// sent; an external driver clicks the terminal and presses real Return / Ctrl-C keys.
    /// Logs what happened. Quits after 40 s.
    func selfTestKeyHarness() async {
        func log(_ s: String) { appLog.info("SELFTEST keyHarness: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 600, width: 1000, height: 600), display: true)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        if centerForTests.sessions.isEmpty { openLocal() }
        try? await Task.sleep(for: .seconds(2))
        guard let a = centerForTests.active else { return }
        func lines() -> [String] {
            (a.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        _ = a.typeInTerminal("echo key-path-$((40+2))", pressReturn: false)
        let c = a.view.convert(NSPoint(x: a.view.bounds.midX, y: a.view.bounds.midY), to: nil)
        let g = w.convertPoint(toScreen: c)
        let info: [String: Any] = ["terminal": [Double(g.x), Double(screen.frame.height - g.y)]]
        if let out = UserDefaults.standard.string(forKey: "selfTestOut"),
           let d = try? JSONSerialization.data(withJSONObject: info) { try? d.write(to: URL(fileURLWithPath: out)) }
        log("ready")
        var sawEcho = false, sawSleep = false
        for i in 0..<400 {
            try? await Task.sleep(for: .milliseconds(100))
            if i == 10 { log("active=\(NSApp.isActive) key=\(w.isKeyWindow)") }
            if !sawEcho, lines().contains("key-path-42") {
                sawEcho = true
                log("real Return ran the command: key-path-42 printed")
                _ = a.typeInTerminal("sleep 30", pressReturn: false)
            }
            if sawEcho, !sawSleep, let lc = a.lastCommand, lc.exitCode == 130 || lc.exitCode == 2 || (lc.seconds > 0.3 && lc.seconds < 25) {
                sawSleep = true
                log("Ctrl-C ended sleep: exit=\(String(describing: lc.exitCode)) after \(String(format: "%.1f", lc.seconds)) s")
                break
            }
        }
        if !sawEcho { log("Return did not run the command; screen tail: \(lines().filter { !$0.isEmpty }.suffix(3))") }
        if sawEcho && !sawSleep { log("Ctrl-C did not end sleep; lastCommand=\(String(describing: a.lastCommand))") }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest colourShowcase`: a fixed window running `ls -al ~` and sample messages for a
    /// real screen capture of output colouring (§4.8). Quits after 12 s.
    func selfTestColourShowcase() async {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 760, width: 1200, height: 760), display: true)
        // Above every other app's windows for the capture (the author may be using another app).
        w.level = .floating
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        if centerForTests.sessions.isEmpty { openLocal() }
        try? await Task.sleep(for: .seconds(2.5))
        guard let a = centerForTests.active else { return }
        _ = a.typeInTerminal("clear; ls -al ~ | head -16; echo 'error: permission denied; warning: deprecated option; tests passed, OK'; echo \"listen 192.168.1.20:22 since 2026-11-25 04:46:24 file /etc/hosts flag --color=auto use 42% 0x1F 'quoted'\"; printf '\\033[31mred from the program: error\\033[0m then plain: error\\n'")
        appLog.info("SELFTEST colourShowcase ready")
        try? await Task.sleep(for: .seconds(10))
        if let alias = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: alias) {
            let r = centerForTests.openTab(t)
            for _ in 0..<100 where r.isConnected != true { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(2))
            if UserDefaults.standard.bool(forKey: "selfTestTmux") {
                // A tmux server of its own (-L), so the author's sessions are never touched.
                _ = r.typeInTerminal("tmux -L carterm-test new -s t")
                try? await Task.sleep(for: .seconds(2.5))
                _ = r.typeInTerminal("ls -al / | head -12; echo 'error: denied; warning: deprecated; OK; 192.168.1.20 2026-11-25 /etc/hosts --flag 42%'")
                appLog.info("SELFTEST colourShowcase tmux ready")
                try? await Task.sleep(for: .seconds(8))
                _ = r.typeInTerminal("tmux -L carterm-test kill-server")
                try? await Task.sleep(for: .seconds(1.5))
                _ = r.typeInTerminal("tmux -L carterm-test ls >/dev/null 2>&1; echo tmux-test-server-left=$((1-$?))")
                try? await Task.sleep(for: .seconds(1.5))
                let left = (r.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").filter { $0.contains("tmux-test-server-left=") && !$0.contains("echo") }
                appLog.info("SELFTEST colourShowcase cleanup: \(left.map(String.init).joined(separator: " | "), privacy: .public)")
            } else {
                _ = r.typeInTerminal("clear; ls -al --color=auto / | head -14; time (seq 1 300000 | tail -1)")
                appLog.info("SELFTEST colourShowcase remote ready")
                try? await Task.sleep(for: .seconds(10))
            }
        }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest gutterShowcase`: timestamps and line numbers (§4.9) on lines written over a
    /// few seconds, for a real screen capture. Floats above other windows; quits after 16 s.
    func selfTestGutterShowcase() async {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 760, width: 1200, height: 760), display: true)
        w.level = .floating
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        if centerForTests.sessions.isEmpty { openLocal() }
        try? await Task.sleep(for: .seconds(2.5))
        guard let a = centerForTests.active else { return }
        // `-selfTestCommand` replaces the default lines (e.g. to check `clear`).
        let command = UserDefaults.standard.string(forKey: "selfTestCommand")
            ?? "for i in 1 2 3; do echo line-$i; sleep 1.2; done; ls -al ~ | head -6; echo done"
        _ = a.typeInTerminal(command)
        appLog.info("SELFTEST gutterShowcase ready")
        try? await Task.sleep(for: .seconds(13))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest container -selfTestRemote docker:<name>`: opens the container, checks the
    /// shell, state, follow probe and files panel, then closes the tab and quits (§5.11).
    func selfTestContainer() async {
        func log(_ s: String) { appLog.info("SELFTEST container: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 760, width: 1200, height: 760), display: true)
        w.level = .floating
        NSApp.activate()
        AppContext.shared.refreshContainers()
        try? await Task.sleep(for: .seconds(2))
        log("listed: \(AppContext.shared.containers.map { "\($0.ref.name)(\($0.running ? "up" : "down"), user=\($0.ref.user ?? "-"), ctx=\($0.ref.context ?? "-"))" }.joined(separator: " "))")
        guard let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name) else {
            log("no target"); NSApp.terminate(nil); return
        }
        let r = centerForTests.openTab(t)
        var waited = 0.0
        while r.isConnected != true, waited < 20 { try? await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
        log("connected=\(r.isConnected.map(String.init) ?? "nil") after \(String(format: "%.1f", waited)) s")
        try? await Task.sleep(for: .seconds(1.5))
        _ = r.typeInTerminal("echo PWD=$(pwd) USER=$(id -un) SHELL0=$0 TERM=$TERM LANG=$LANG; ls | head -5")
        try? await Task.sleep(for: .seconds(1.5))
        let lines = (r.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").map(String.init)
        log("shell: \(lines.filter { $0.contains("PWD=") && !$0.contains("echo") }.joined(separator: " | "))")
        log("status bar: \(centerForTests.statusForTests.leftTextForTests)")
        appLog.info("SELFTEST container capture")
        try? await Task.sleep(for: .seconds(2))
        _ = r.typeInTerminal("cd /tmp")
        try? await Task.sleep(for: .seconds(1))
        r.probeDirectory()
        try? await Task.sleep(for: .seconds(2))
        log("follow: pwd=\(r.pwd ?? "nil") files=\(filesForTests.currentDirForTests ?? "nil") filesStatus=\(filesForTests.statusForTests)")
        let sftp = AppContext.shared.registry.sftp(for: t)
        log("sftp: \(String(describing: sftp.state))")
        centerForTests.closeTab(r.id)
        try? await Task.sleep(for: .seconds(1))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest containerFiles -selfTestRemote docker:<name> -selfTestOut <local dir>`: the
    /// files panel and SFTP over the bridge in a container (§5.11 C). Works only in
    /// /tmp/carterm-bridge-test in the container, removed afterwards. Quits when done.
    func selfTestContainerFiles() async {
        func log(_ s: String) { appLog.info("SELFTEST containerFiles: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 760, width: 1200, height: 760), display: true)
        w.level = .floating
        NSApp.activate()
        AppContext.shared.refreshContainers()
        try? await Task.sleep(for: .seconds(1.5))
        guard let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name),
              let outDir = UserDefaults.standard.string(forKey: "selfTestOut") else { NSApp.terminate(nil); return }
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        let r = centerForTests.openTab(t)
        let service = AppContext.shared.registry.sftp(for: t)
        var waited = 0.0
        while service.state != .ready, waited < 20 { try? await Task.sleep(for: .milliseconds(100)); waited += 0.1 }
        log("sftp \(String(describing: service.state)) after \(String(format: "%.1f", waited)) s, bridge=\(service.containerWithoutServer), home=\(service.home ?? "nil")")
        try? await Task.sleep(for: .seconds(2))
        log("files panel: dir=\(filesForTests.currentDirForTests ?? "nil") status='\(filesForTests.statusForTests)'")
        appLog.info("SELFTEST containerFiles capture")
        try? await Task.sleep(for: .seconds(2.5))
        do {
            let c = try service.browser()
            let dir = "/tmp/carterm-bridge-test"
            var t0 = Date()
            let listed = try await c.list(service.home ?? "/")
            log("list home: \(listed.count) entries in \(Int(Date().timeIntervalSince(t0) * 1000)) ms: \(listed.map(\.filename).filter { $0 != "." && $0 != ".." }.sorted().prefix(6).joined(separator: ","))")
            try await c.mkdir(dir)
            let src = URL(fileURLWithPath: outDir + "/bridge-src.bin")
            let data = Data((0..<(4 << 20) + 777).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 13) })
            try data.write(to: src)
            let opts = TransferOptions.recommended(for: try? await c.limits())
            t0 = Date()
            _ = try await c.upload(src, to: dir + "/big.bin", options: opts)
            let up = Date().timeIntervalSince(t0)
            let back = URL(fileURLWithPath: outDir + "/bridge-back.bin")
            t0 = Date()
            _ = try await c.download(dir + "/big.bin", to: back, options: opts)
            let down = Date().timeIntervalSince(t0)
            let same = (try? Data(contentsOf: back)) == data
            log(String(format: "4 MiB upload %.2f s, download %.2f s, identical=%@", up, down, same ? "yes" : "NO"))
            try await c.writeFileAtomically(dir + "/conf 1.txt", data: Data("你好\nline2\n".utf8))
            let text = String(decoding: try await c.readFile(dir + "/conf 1.txt") ?? Data(), as: UTF8.self)
            log("atomic write + read: \(text == "你好\nline2\n" ? "ok" : "MISMATCH \(text)")")
            try await c.rename(dir + "/conf 1.txt", dir + "/conf2.txt")
            try await c.setstat(dir + "/conf2.txt", SFTPAttributes(permissions: 0o600))
            let st = try await c.stat(dir + "/conf2.txt")
            log("rename + chmod: mode=\(String((st.permissions ?? 0) & 0o7777, radix: 8)) size=\(st.size ?? 0)")
            do { _ = try await c.stat(dir + "/missing"); log("missing: NO ERROR") } catch { log("missing: \(error)") }
            for f in try await c.list(dir) where f.filename != "." && f.filename != ".." { try await c.remove(dir + "/" + f.filename) }
            try await c.rmdir(dir)
            log("cleanup: \((try? await c.stat(dir)) == nil ? "removed" : "LEFT OVER")")
            try? FileManager.default.removeItem(at: src)
            try? FileManager.default.removeItem(at: back)
        } catch {
            log("FAILED: \(error)")
        }
        centerForTests.closeTab(r.id)
        try? await Task.sleep(for: .seconds(1))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest containerEvents`: logs the session list's containers whenever they change,
    /// for 14 s, while a script outside creates and removes one. Quits afterwards.
    func selfTestContainerEvents() async {
        var last = ""
        let start = Date()
        while Date().timeIntervalSince(start) < 14 {
            let now = AppContext.shared.containers.map { "\($0.ref.name)(\($0.running ? "up" : "down"))" }.joined(separator: " ")
            if now != last {
                appLog.info("SELFTEST containerEvents: t=\(String(format: "%.2f", Date().timeIntervalSince(start)), privacy: .public) \(now, privacy: .public)")
                last = now
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest containerMount -selfTestRemote docker:<name>`: read-only checks of a
    /// dev container's mounted project through the files panel's SFTP (§5.11 B): listing
    /// and reading inside the mount versus a container path. Writes nothing. Quits.
    func selfTestContainerMount() async {
        func log(_ s: String) { appLog.info("SELFTEST containerMount: \(s, privacy: .public)") }
        AppContext.shared.refreshContainers()
        try? await Task.sleep(for: .seconds(1.5))
        guard let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name) else {
            NSApp.terminate(nil); return
        }
        let r = centerForTests.openTab(t)
        let service = AppContext.shared.registry.sftp(for: t)
        var waited = 0.0
        while service.state != .ready, waited < 20 { try? await Task.sleep(for: .milliseconds(100)); waited += 0.1 }
        log("sftp ready=\(service.state == .ready) bridge=\(service.containerWithoutServer) home=\(service.home ?? "nil")")
        do {
            let c = try service.browser()
            let home = service.home ?? "/"
            for dir in [home, "/usr/bin"] {
                let t0 = Date()
                let l = try await c.list(dir)
                log("list \(dir): \(l.count) entries in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            }
            let files = try await c.list(home).filter { !$0.attributes.isDirectory && !$0.attributes.isSymlink && ($0.attributes.size ?? 0) > 0 }
                .sorted { $0.filename < $1.filename }
            if let f = files.first {
                let t0 = Date()
                let d = try await c.readFile(home + "/" + f.filename) ?? Data()
                log("read \(f.filename): \(d.count) bytes in \(Int(Date().timeIntervalSince(t0) * 1000)) ms, sha=\(d.hashValue)")
                log("names: \(try await c.list(home).map(\.filename).sorted().joined(separator: "|"))")
                log("file: \(f.filename) \(d.count)")
            }
        } catch {
            log("FAILED: \(error)")
        }
        centerForTests.closeTab(r.id)
        try? await Task.sleep(for: .seconds(1))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest filesUX -selfTestRoot <dir>`: the file panel behaviours of §6.4 on a local
    /// tab, in a scratch tree under `dir` (created and removed here): editor tab directory,
    /// going up, refresh keeping the tree, a file path typed in the path bar, a bad path, and
    /// "cd here" while an editor tab is followed. Logs each result; quits after.
    func selfTestFilesUX() async {
        func log(_ s: String) { appLog.info("SELFTEST filesUX: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 760, width: 1200, height: 760), display: true)
        w.level = .floating
        NSApp.activate()
        let fm = FileManager.default
        let sub = root + "/sub dir", file = sub + "/a.txt"
        try? fm.createDirectory(atPath: sub + "/inner", withIntermediateDirectories: true)
        fm.createFile(atPath: file, contents: Data("hello\n".utf8))
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        filesForTests.setFollowForTests(true)
        if centerForTests.sessions.isEmpty { openLocal() }
        try? await Task.sleep(for: .seconds(2))
        filesForTests.navigate(to: root)
        try? await Task.sleep(for: .seconds(1))

        // 1. Editor tab: the panel shows the file's directory with the file selected, and
        //    stays there after a few probe ticks.
        debugEdit(file)
        try? await Task.sleep(for: .seconds(3.5))
        let ed = centerForTests.active
        log("1 editor: tab=\(ed?.tabTitle ?? "-") editing=\(ed?.editingFile ?? "-") pwd=\(ed?.pwd ?? "-") panel=\(filesForTests.currentDirForTests ?? "-") selected=\(filesForTests.selectedPathsForTests)")

        // 2. cd here with the editor tab followed: refused with a sheet, nothing typed.
        filesForTests.cdHereForTests()
        try? await Task.sleep(for: .milliseconds(400))
        log("2 cdHere: sheet=\((w.attachedSheet as? NSPanel)?.title ?? (w.attachedSheet == nil ? "none" : "shown")) text=\((w.attachedSheet?.contentView?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty } ?? []).joined(separator: " | "))")
        if let sh = w.attachedSheet { w.endSheet(sh) }
        if let id = ed?.id { centerForTests.closeTab(id) }
        try? await Task.sleep(for: .seconds(1))

        // 3. Up one level selects the folder just left.
        filesForTests.navigate(to: sub)
        try? await Task.sleep(for: .seconds(1))
        filesForTests.goUpForTests()
        try? await Task.sleep(for: .seconds(1))
        log("3 up: panel=\(filesForTests.currentDirForTests ?? "-") selected=\(filesForTests.selectedPathsForTests)")

        // 4. Refresh keeps an expanded folder expanded and picks up a new file.
        filesForTests.expandForTests(sub)
        try? await Task.sleep(for: .seconds(1))
        fm.createFile(atPath: sub + "/new.txt", contents: Data())
        filesForTests.refreshForTests()
        try? await Task.sleep(for: .seconds(1))
        let kids = filesForTests.outlineRoots.first { $0.path == sub }?.children?.map(\.name) ?? []
        log("4 refresh: expanded=\(filesForTests.isExpandedForTests(sub)) children=\(kids)")

        // 5. A file path in the path bar: its directory, file selected.
        filesForTests.enterPathForTests(file)
        try? await Task.sleep(for: .seconds(1))
        log("5 file path: panel=\(filesForTests.currentDirForTests ?? "-") selected=\(filesForTests.selectedPathsForTests)")

        // 6. A bad path: error sheet, path bar and list stay where they were.
        filesForTests.enterPathForTests(root + "/missing")
        try? await Task.sleep(for: .seconds(1))
        log("6 bad path: panel=\(filesForTests.currentDirForTests ?? "-") pathBar=\(filesForTests.pathFieldForTests) sheet=\(w.attachedSheet != nil)")
        if let sh = w.attachedSheet { w.endSheet(sh) }

        // 7. Auto refresh: a file made outside appears in the current directory and in an
        //    expanded folder; the selection stays on the same item.
        filesForTests.navigate(to: sub)
        try? await Task.sleep(for: .seconds(1))
        filesForTests.goUpForTests()                        // root, with "sub dir" selected
        try? await Task.sleep(for: .seconds(1))
        filesForTests.expandForTests(sub)
        try? await Task.sleep(for: .seconds(1.5))
        let before = filesForTests.selectedPathsForTests
        fm.createFile(atPath: root + "/0first.txt", contents: Data())
        fm.createFile(atPath: sub + "/zz.txt", contents: Data())
        try? await Task.sleep(for: .seconds(4.5))
        let subKids = filesForTests.outlineRoots.first { $0.path == sub }?.children?.map(\.name) ?? []
        log("7 auto: root=\(filesForTests.rootNamesForTests) sub=\(subKids) selectedBefore=\(before.map { ($0 as NSString).lastPathComponent }) after=\(filesForTests.selectedPathsForTests.map { ($0 as NSString).lastPathComponent })")

        // 8. An edited file written in place (as nano does): its size updates.
        debugEdit(file)
        try? await Task.sleep(for: .seconds(2))
        let tabs = centerForTests.sessions.count
        let sizeBefore = filesForTests.nodeSizeForTests(file)
        if let h = FileHandle(forWritingAtPath: file) { h.seekToEndOfFile(); h.write(Data("more text\n".utf8)); try? h.close() }
        try? await Task.sleep(for: .seconds(4.5))
        log("8 edited in place: size \(sizeBefore.map(String.init) ?? "-") -> \(filesForTests.nodeSizeForTests(file).map(String.init) ?? "-")")

        // 9. Opening the same file again goes to its tab.
        let edTab = centerForTests.active?.id
        debugEdit(file)
        try? await Task.sleep(for: .seconds(1))
        log("9 reuse: tabs \(tabs) -> \(centerForTests.sessions.count), same tab=\(centerForTests.active?.id == edTab)")
        if let id = edTab { centerForTests.closeTab(id) }
        try? await Task.sleep(for: .seconds(1))

        // 10. Double-click: binary to the default app, text to the editor.
        let png = sub + "/pic.png"
        fm.createFile(atPath: png, contents: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]))
        filesForTests.navigate(to: sub)
        try? await Task.sleep(for: .seconds(1))
        let n0 = centerForTests.sessions.count
        filesForTests.openForTests(png)
        try? await Task.sleep(for: .seconds(1))
        log("10 binary: opened=\(filesForTests.openedForTests.map { ($0 as NSString).lastPathComponent }) newTabs=\(centerForTests.sessions.count - n0)")

        // 11. New file: created empty, opened in the editor; an existing name is refused.
        await filesForTests.createFileForTests("made.txt", in: sub)
        try? await Task.sleep(for: .seconds(1.5))
        let made = sub + "/made.txt"
        log("11 new file: exists=\(fm.fileExists(atPath: made)) size=\((try? fm.attributesOfItem(atPath: made)[.size]) as? Int ?? -1) editorTab=\(centerForTests.active?.editingFile == made)")
        if let id = centerForTests.active?.id, centerForTests.active?.editingFile == made { centerForTests.closeTab(id) }
        try? await Task.sleep(for: .seconds(0.5))
        await filesForTests.createFileForTests("made.txt", in: sub)
        try? await Task.sleep(for: .milliseconds(500))
        log("11b existing: sheet=\(w.attachedSheet != nil)")
        if let sh = w.attachedSheet { w.endSheet(sh) }

        // 13. Back / forward, including a followed directory.
        filesForTests.navigate(to: root)
        try? await Task.sleep(for: .seconds(1))
        filesForTests.navigate(to: sub)
        try? await Task.sleep(for: .seconds(1))
        filesForTests.navigate(to: sub + "/inner", quiet: true)       // as following the terminal does
        try? await Task.sleep(for: .seconds(1))
        filesForTests.goBackForTests()
        try? await Task.sleep(for: .seconds(1))
        let b1 = (filesForTests.currentDirForTests.map { ($0 as NSString).lastPathComponent } ?? "-", filesForTests.selectedPathsForTests.map { ($0 as NSString).lastPathComponent })
        filesForTests.goBackForTests()
        try? await Task.sleep(for: .seconds(1))
        let b2 = (filesForTests.currentDirForTests.map { ($0 as NSString).lastPathComponent } ?? "-", filesForTests.selectedPathsForTests.map { ($0 as NSString).lastPathComponent })
        filesForTests.goForwardForTests()
        try? await Task.sleep(for: .seconds(1))
        let f1 = filesForTests.currentDirForTests.map { ($0 as NSString).lastPathComponent } ?? "-"
        filesForTests.enterPathForTests(root + "/missing")                // fails: not in the history
        try? await Task.sleep(for: .seconds(1))
        if let sh = w.attachedSheet { w.endSheet(sh) }
        log("13 history: back→\(b1) back→\(b2) forward→\(f1) stacks=\(filesForTests.historyForTests)")

        // 14. Open a new terminal here (local): the shell runs in that directory.
        filesForTests.openTerminalHereForTests(sub + "/inner")
        try? await Task.sleep(for: .seconds(3))
        let here = centerForTests.active
        log("14 terminal here: pwd=\(here?.pwd.map { ($0 as NSString).lastPathComponent } ?? "-") foreground=\(here?.surfaceForTests?.foregroundDirectory.map { ($0 as NSString).lastPathComponent } ?? "-") local=\(here?.isLocal ?? false)")
        if let id = here?.id { centerForTests.closeTab(id) }
        try? await Task.sleep(for: .seconds(1))

        // 15. Inline rename: base name selected; Return commits; Esc cancels.
        filesForTests.setFollowForTests(false)
        filesForTests.navigate(to: sub)
        try? await Task.sleep(for: .seconds(1))
        filesForTests.selectForTests(made)
        filesForTests.renameForTests()
        try? await Task.sleep(for: .milliseconds(300))
        let field = filesForTests.renameFieldForTests
        let range = field?.currentEditor()?.selectedRange
        log("15 rename start: editing=\(field != nil) firstResponderIsEditor=\(w.firstResponder is NSTextView) selected=\(range.map { "\($0.location),\($0.length)" } ?? "-")")
        field?.currentEditor()?.replaceCharacters(in: range ?? NSRange(location: 0, length: 0), with: "renamed")
        field?.currentEditor()?.insertNewline(nil)
        try? await Task.sleep(for: .seconds(1.5))
        log("15 rename commit: made.txt=\(fm.fileExists(atPath: made)) renamed.txt=\(fm.fileExists(atPath: sub + "/renamed.txt")) selected=\(filesForTests.selectedPathsForTests.map { ($0 as NSString).lastPathComponent })")
        filesForTests.selectForTests(sub + "/renamed.txt")
        filesForTests.renameForTests()
        try? await Task.sleep(for: .milliseconds(300))
        filesForTests.renameFieldForTests?.currentEditor()?.insertText("zzz")
        filesForTests.renameFieldForTests?.currentEditor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try? await Task.sleep(for: .seconds(1))
        let names = (try? fm.contentsOfDirectory(atPath: sub))?.sorted() ?? []
        log("15 rename cancel: editing=\(filesForTests.renameFieldForTests != nil) files=\(names)")
        filesForTests.setFollowForTests(true)

        // 12 (with -selfTestRemote): a remote binary is downloaded to the cache, then opened.
        if let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name) {
            let r = centerForTests.openTab(t)
            for _ in 0..<100 where filesForTests.isLocalForTests || filesForTests.service?.state != .ready {
                try? await Task.sleep(for: .milliseconds(200))
            }
            filesForTests.setFollowForTests(false)
            filesForTests.navigate(to: "/usr/bin")
            try? await Task.sleep(for: .seconds(2))
            filesForTests.openedForTests = []
            filesForTests.openForTests("/usr/bin/ls")
            try? await Task.sleep(for: .seconds(4))
            let got = filesForTests.openedForTests.first
            let size = got.flatMap { (try? fm.attributesOfItem(atPath: $0)[.size]) as? Int } ?? -1
            log("12 remote binary: opened=\(got ?? "-") size=\(size)")
            if let got { try? fm.removeItem(atPath: (got as NSString).deletingLastPathComponent) }
            // 16. A new terminal here on the host: the probe finds the shell in that directory.
            filesForTests.openTerminalHereForTests("/usr/share")
            try? await Task.sleep(for: .seconds(4))
            let rh = centerForTests.active
            for _ in 0..<3 {
                rh?.probeDirectory()
                try? await Task.sleep(for: .seconds(1.5))
            }
            if let rh, let t = rh.target {
                let raw = await ProcessSSHRunner().run(SSHCommandLine.exec(t, controlPath: AppContext.shared.controlPath,
                                                                            command: DirectoryProbe.script(marker: rh.sessionMarkerForTests)))
                log("16 raw probe: status=\(raw.status) out=\(raw.stdout.prefix(200)) err=\(raw.stderr.prefix(300))")
            }
            let rows = (0..<6).compactMap { rh?.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty }
            log("16 remote terminal here: host=\(rh?.target?.value ?? "-") connected=\(rh?.isConnected.map(String.init) ?? "nil") probe=\(rh?.lastProbeForTests ?? "-") pwd=\(rh?.pwd ?? "-") screen=\(rows)")
            // For comparison: the plain tab on the same host (shell in the home directory).
            for _ in 0..<3 {
                r.probeDirectory()
                try? await Task.sleep(for: .seconds(1.5))
            }
            log("16b plain tab: connected=\(r.isConnected.map(String.init) ?? "nil") probe=\(r.lastProbeForTests ?? "-") pwd=\(r.pwd ?? "-")")
            // A second plain tab on the host: a mux client of the first tab's master.
            let r2 = centerForTests.openTab(t)
            try? await Task.sleep(for: .seconds(4))
            for _ in 0..<3 {
                r2.probeDirectory()
                try? await Task.sleep(for: .seconds(1.5))
            }
            log("16c second plain tab: connected=\(r2.isConnected.map(String.init) ?? "nil") probe=\(r2.lastProbeForTests ?? "-")")
            centerForTests.closeTab(r2.id)
            if let id = rh?.id { centerForTests.closeTab(id) }
            centerForTests.closeTab(r.id)
        }

        try? fm.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest resizeStress`: heavy output in a local tab while the window is resized
    /// every 20 ms for 15 s and the main thread reads the foreground directory, as the
    /// directory probe does (§4.7 deadlock). Logs progress every second; quits after.
    func selfTestResizeStress() async {
        func log(_ s: String) { appLog.info("SELFTEST resizeStress: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        w.level = .floating
        if centerForTests.sessions.isEmpty { openLocal() }
        try? await Task.sleep(for: .seconds(2))
        guard let s = centerForTests.active else { NSApp.terminate(nil); return }
        _ = s.typeInTerminal("while :; do seq -f 'line %g of a fairly long row of output to keep the terminal busy' 1 400; done")
        try? await Task.sleep(for: .seconds(1))
        let start = Date()
        var i = 0, lastLog = Date()
        while Date().timeIntervalSince(start) < 15 {
            let wide = i % 2 == 0
            let width: CGFloat = wide ? 1400 : 700
            w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 700, width: width, height: wide ? 700 : 520), display: true)
            _ = s.surfaceForTests?.foregroundDirectory
            i += 1
            if Date().timeIntervalSince(lastLog) >= 1 {
                log("t=\(Int(Date().timeIntervalSince(start)))s resizes=\(i) grid=\(s.surfaceForTests?.gridSizeForTests ?? "?")")
                lastLog = Date()
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        log("done: \(i) resizes, main thread kept running")
        s.surfaceForTests?.typeText("\u{3}", pressReturn: false)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest tabState -selfTestRoot <dir> [-selfTestRemote <alias>]`: the files panel keeps
    /// each tab's state across tab switches (§7.5). Logs results; quits after.
    func selfTestTabState() async {
        func log(_ s: String) { appLog.info("SELFTEST tabState: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 760, width: 1200, height: 760), display: true)
        w.level = .floating
        let fm = FileManager.default
        let sub = root + "/sub", inner = sub + "/inner"
        try? fm.createDirectory(atPath: inner, withIntermediateDirectories: true)
        for i in 1...120 { fm.createFile(atPath: root + String(format: "/f%03d.txt", i), contents: Data()) }
        fm.createFile(atPath: sub + "/pick.txt", contents: Data())
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        filesForTests.setFollowForTests(true)
        let a = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2.5))
        let f = filesForTests
        f.navigate(to: root)
        try? await Task.sleep(for: .seconds(1))
        f.expandForTests(sub)
        try? await Task.sleep(for: .seconds(1))
        f.selectForTests(sub + "/pick.txt")
        f.outlineForTests.scrollRowToVisible(f.outlineForTests.numberOfRows - 1)
        try? await Task.sleep(for: .milliseconds(500))
        func state() -> String {
            "dir=\((f.currentDirForTests ?? "-").replacingOccurrences(of: root, with: "<root>")) expanded=\(f.expandedPathsForTests.map { $0.replacingOccurrences(of: root, with: "<root>") }) selected=\(f.selectedPathsForTests.map { ($0 as NSString).lastPathComponent }) scrollY=\(Int(f.scrollYForTests))"
        }
        log("1 tab A before: \(state())")

        // 2. Another local tab (first visit: follows its own directory), then back to A.
        let b = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2.5))
        log("2 tab B: dir=\(f.currentDirForTests ?? "-")")
        centerForTests.select(a.id)
        try? await Task.sleep(for: .seconds(3))
        log("3 back to A: \(state())")

        // 4. A different backend in between (a host), then back to A.
        if let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name) {
            let r = centerForTests.openTab(t)
            for _ in 0..<100 where f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(2))
            log("4 remote tab: dir=\(f.currentDirForTests ?? "-") local=\(f.isLocalForTests)")
            centerForTests.select(a.id)
            try? await Task.sleep(for: .seconds(3))
            log("4 back to A: \(state())")
            centerForTests.closeTab(r.id)
            try? await Task.sleep(for: .seconds(1))
        }

        // 5. A's terminal changes directory while B is shown: back on A, the panel follows.
        centerForTests.select(b.id)
        try? await Task.sleep(for: .seconds(2))
        _ = a.typeInTerminal("cd " + SSHCommandLine.shellQuote(inner), pressReturn: true, focus: false)
        try? await Task.sleep(for: .seconds(1.5))
        centerForTests.select(a.id)
        try? await Task.sleep(for: .seconds(3.5))
        log("5 A after cd while away: \(state())")

        centerForTests.closeTab(b.id)
        centerForTests.closeTab(a.id)
        try? fm.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest openRules -selfTestRoot <dir> [-selfTestRemote <alias>]`: per-suffix open
    /// rules and the download folder (§6.4). Opening is recorded, not done (`-selfTestNoOpen`).
    /// Leaves the settings window with the rules sheet on screen for 6 s, then quits.
    func selfTestOpenRules() async {
        func log(_ s: String) { appLog.info("SELFTEST openRules: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 700, width: 1100, height: 700), display: true)
        w.level = .floating
        let fm = FileManager.default
        try? fm.createDirectory(atPath: root + "/dl", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/notes.md", contents: Data("# hi\n".utf8))
        fm.createFile(atPath: root + "/pic.png", contents: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        func setRules(_ r: [OpenRule], dl: String? = nil) {
            var p = AppContext.shared.settings.preferences
            p.openRules = r
            p.downloadDirectory = dl
            AppContext.shared.updatePreferences(p)
        }
        let f = filesForTests
        if f.view.isHidden { toggleFilesPanel(nil) }
        f.setFollowForTests(false)
        let a = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        f.navigate(to: root)
        try? await Task.sleep(for: .seconds(1))
        func open(_ path: String) async -> String {
            f.openedForTests = []
            let tabs = centerForTests.sessions.count
            f.openForTests(path)
            try? await Task.sleep(for: .seconds(1.2))
            let newTab = centerForTests.sessions.count > tabs ? centerForTests.active : nil
            let r = "opened=\(f.openedForTests.map { ($0 as NSString).lastPathComponent }) editorTab=\(newTab?.editingFile.map { ($0 as NSString).lastPathComponent } ?? "-")"
            if let t = newTab { centerForTests.closeTab(t.id); try? await Task.sleep(for: .milliseconds(500)) }
            return r
        }
        setRules([])
        log("1 md, no rule: \(await open(root + "/notes.md"))")
        setRules([OpenRule(suffix: ".MD", action: .defaultApp)])
        log("2 md → default app: \(await open(root + "/notes.md"))")
        setRules([OpenRule(suffix: "md", action: .app("/System/Applications/TextEdit.app"))])
        log("3 md → TextEdit: \(await open(root + "/notes.md"))")
        setRules([OpenRule(suffix: "png", action: .editor)])
        log("4 png → editor: \(await open(root + "/pic.png"))")

        // Download folder: a chosen one, and the fallback when it is missing.
        setRules([], dl: root + "/dl")
        log("5 download folder: \(AppContext.shared.downloadsDirectory.path.replacingOccurrences(of: root, with: "<root>"))")
        setRules([], dl: root + "/missing")
        log("6 missing folder falls back to: \(AppContext.shared.downloadsDirectory.path)")

        if let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name) {
            let r = centerForTests.openTab(t)
            for _ in 0..<100 where f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
            f.setFollowForTests(false)
            f.navigate(to: "/etc")
            try? await Task.sleep(for: .seconds(2))
            setRules([OpenRule(suffix: "conf", action: .defaultApp)], dl: root + "/dl")
            f.openedForTests = []
            f.openForTests("/etc/host.conf")
            try? await Task.sleep(for: .seconds(3))
            log("7 remote conf → default app: \(f.openedForTests.map { $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") })")
            for p in f.openedForTests { try? fm.removeItem(atPath: (p as NSString).deletingLastPathComponent) }
            f.selectForTests("/etc/host.conf")
            f.downloadToDownloadsForTests()
            try? await Task.sleep(for: .seconds(3))
            log("8 remote download → \((try? fm.contentsOfDirectory(atPath: root + "/dl")) ?? [])")
            centerForTests.closeTab(r.id)
        }

        // The settings window with the rules sheet, for a screenshot.
        setRules([OpenRule(suffix: "md", action: .defaultApp), OpenRule(suffix: "pdf", action: .app("/System/Applications/Preview.app")),
                  OpenRule(suffix: "log", action: .editor)], dl: root + "/dl")
        (NSApp.delegate as? AppDelegate)?.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(600))
        if let pw = (NSApp.delegate as? AppDelegate)?.preferencesForTests?.window {
            pw.level = .floating
            pw.setFrameTopLeftPoint(NSPoint(x: 120, y: screen.frame.height - 60))
            try? await Task.sleep(for: .milliseconds(400))
            log("9a settings alone frame=\(NSStringFromRect(pw.frame))")
            try? await Task.sleep(for: .seconds(3))
            (NSApp.delegate as? AppDelegate)?.preferencesForTests?.select(.files)
            OpenRulesEditor.present(in: pw)
            try? await Task.sleep(for: .milliseconds(600))
            if let sheet = pw.attachedSheet { _ = await DebugDesignTests.picture(sheet, "open-rules") }
            log("9 settings frame=\(NSStringFromRect(pw.frame)) sheet=\(pw.attachedSheet.map { NSStringFromRect($0.frame) } ?? "-") screenH=\(screen.frame.height)")
        }
        try? await Task.sleep(for: .seconds(6))
        centerForTests.closeTab(a.id)
        try? fm.removeItem(atPath: root)
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest filesBatchA -selfTestRoot <dir> [-selfTestRemote <alias>]`: path segments,
    /// sorting and copy formats (§6.4). Restores the clipboard; quits after.
    func selfTestFilesBatchA() async {
        func log(_ s: String) { appLog.info("SELFTEST batchA: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 700, width: 1100, height: 700), display: true)
        w.level = .floating
        let fm = FileManager.default
        let clip = NSPasteboard.general.string(forType: .string)
        try? fm.createDirectory(atPath: root + "/deep/er/still", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: root + "/c-dir", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/c-dir/inside.txt", contents: Data())
        let now = Date()
        for (n, size, age) in [("a.txt", 10, 3000.0), ("b.txt", 1000, 10.0), ("z.txt", 500, 600.0)] {
            fm.createFile(atPath: root + "/" + n, contents: Data(repeating: 65, count: size))
            try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: root + "/" + n)
        }
        let f = filesForTests
        if f.view.isHidden { toggleFilesPanel(nil) }
        f.setFollowForTests(false)
        let a = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        f.navigate(to: root + "/deep/er/still")
        try? await Task.sleep(for: .seconds(1))
        let titles = f.crumbTitlesForTests
        log("1 crumbs (outside home): last3=\(titles.suffix(3)) first=\(titles.first ?? "-") count=\(titles.count)")
        f.clickCrumbForTests(f.crumbPathsForTests.count - 3)       // up two levels to "deep"
        try? await Task.sleep(for: .seconds(1))
        log("2 clicked 'deep': dir=\((f.currentDirForTests ?? "-").replacingOccurrences(of: root, with: "<root>")) selected=\(f.selectedPathsForTests.map { ($0 as NSString).lastPathComponent })")
        f.navigate(to: NSHomeDirectory() + "/Documents")
        try? await Task.sleep(for: .seconds(1))
        log("3 crumbs (inside home): \(f.crumbTitlesForTests)")
        f.beginPathEditing()
        let editing = f.pathEditingForTests
        f.enterPathForTests(root)
        try? await Task.sleep(for: .seconds(1))
        log("4 editing: began=\(editing) afterReturn=\(f.pathEditingForTests) dir=\((f.currentDirForTests ?? "-").replacingOccurrences(of: root, with: "<root>"))")

        // Sorting, with c-dir expanded.
        f.expandForTests(root + "/c-dir")
        try? await Task.sleep(for: .seconds(1))
        func order() -> [String] { f.rootNamesForTests }
        f.setSortForTests(FileSort(key: .modified, ascending: false))
        let byTime = order()
        f.setSortForTests(FileSort(key: .size, ascending: false))
        let bySize = order()
        f.setSortForTests(FileSort(key: .name, ascending: true))
        log("5 sort: modified↓=\(byTime) size↓=\(bySize) name↑=\(order()) c-dir expanded=\(f.isExpandedForTests(root + "/c-dir"))")
        // A screenshot moment: segments and the tree.
        log("6 screenshot")
        try? await Task.sleep(for: .seconds(3))

        // Copy formats.
        f.selectForTests(root + "/b.txt")
        f.copyNameForTests()
        log("7 copy name: \(NSPasteboard.general.string(forType: .string) ?? "-")")
        if let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name) {
            let r = centerForTests.openTab(t)
            for _ in 0..<100 where f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
            f.setFollowForTests(false)
            f.navigate(to: "/usr/share")
            try? await Task.sleep(for: .seconds(2))
            log("8 remote crumbs: \(f.crumbTitlesForTests)")
            f.selectForTests("/usr/share/doc")
            f.copyScpForTests()
            log("9 copy scp: \(NSPasteboard.general.string(forType: .string) ?? "-")")
            centerForTests.closeTab(r.id)
        }
        NSPasteboard.general.clearContents()
        if let clip { NSPasteboard.general.setString(clip, forType: .string) }
        f.setSortForTests(FileSort())
        centerForTests.closeTab(a.id)
        try? fm.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest paneFocus` (§4.2 焦点要主动报清楚): two terminals side by side, the left one shown
    /// without ever having had the keyboard. Only the one with the keyboard may show a solid,
    /// blinking cursor; captured twice, half a blink apart.
    func selfTestPaneFocus() async {
        func log(_ s: String) { appLog.info("SELFTEST paneFocus: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 420, width: 1000, height: 420), display: true)
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String) async {
            guard let dir = UserDefaults.standard.string(forKey: "selfTestControlDir") else { return }
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let c = centerForTests
        if !c.dock.view.isHidden { c.toggleDock() }
        let a = c.active ?? c.openTab(nil)
        guard let left = c.focusedGroup else { log("no group"); NSApp.terminate(nil); return }
        try? await Task.sleep(for: .seconds(1))
        c.split(a.id, .right)
        try? await Task.sleep(for: .seconds(1))
        // A tab made in the background of the left group, then shown there: never focused.
        let never = c.openTab(nil, in: left, select: false)
        try? await Task.sleep(for: .seconds(1))
        c.show(never.id)
        try? await Task.sleep(for: .seconds(1.5))
        let fr = w.firstResponder as? NSView
        log("left shows the never-focused tab: \(c.isShown(never)); keyboard in the right pane: \(fr.map { !$0.isDescendant(of: never.view) } ?? false)")
        for i in 1...3 {
            await scene("blink\(i)")
            try? await Task.sleep(for: .milliseconds(370))
        }
        // As for the user: a window that is not the key one (this one never is, the app is
        // not in front) has no focused terminal, whichever has the keyboard.
        TerminalEngine.keyWindowNotRequiredForTests = false
        never.focus()
        try? await Task.sleep(for: .milliseconds(300))
        c.active?.focus()
        try? await Task.sleep(for: .milliseconds(700))
        log("window is key: \(w.isKeyWindow)")
        await scene("notkey")
        TerminalEngine.keyWindowNotRequiredForTests = true
        log("done")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest keyboardStays` (§13 键盘焦点): what happens in a pane by itself (its shell
    /// ends, its tab closes, it connects again) leaves the keyboard in the pane being typed
    /// in; the same things under the keyboard keep it in that tab.
    func selfTestKeyboardStays() async {
        func log(_ s: String) { appLog.info("SELFTEST keyboardStays: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 460, width: 1000, height: 460), display: true)
        w.level = .floating
        w.orderFrontRegardless()
        let before = AppContext.shared.settings.preferences
        var p = before
        p.closeTabOnCleanExit = true
        AppContext.shared.updatePreferences(p)
        defer { AppContext.shared.updatePreferences(before) }
        let c = centerForTests
        if !c.dock.view.isHidden { c.toggleDock() }
        let a = c.active ?? c.openTab(nil)
        guard let left = c.focusedGroup else { log("no group"); NSApp.terminate(nil); return }
        try? await Task.sleep(for: .seconds(1))
        c.split(a.id, .right)
        try? await Task.sleep(for: .seconds(1))
        guard let b = c.active, b !== a else { log("no split"); NSApp.terminate(nil); return }
        let a2 = c.openTab(nil, in: left, select: false)
        try? await Task.sleep(for: .seconds(1))
        func keyboard() -> String {
            guard let r = w.firstResponder as? NSView else { return "nobody" }
            let kind = r is NSButton ? " (button)" : ""
            if r.isDescendant(of: b.view) { return "right" + kind }
            if r.isDescendant(of: a.view) || r.isDescendant(of: a2.view) { return "left" + kind }
            if r.isDescendant(of: c.dock.view) { return "panel" }
            return "elsewhere"
        }
        log("0 start: keyboard \(keyboard())")
        // 1. A shell in the other group ends; its tab closes and the next one shows.
        a.typeInTerminal("exit", focus: false)
        try? await Task.sleep(for: .seconds(1.5))
        log("1 a tab of the other group closed itself: next shown \(c.isShown(a2)), keyboard \(keyboard()), tab in front is the right one \(c.active === b)")
        // 2. The next one ends with the bar.
        p.closeTabOnCleanExit = false
        AppContext.shared.updatePreferences(p)
        a2.typeInTerminal("exit", focus: false)
        try? await Task.sleep(for: .seconds(1.5))
        log("2 the other group shows the bar “\(a2.barMessageForTests ?? "-")”: keyboard \(keyboard())")
        // 3. It connects again by itself (as after a sleep).
        a2.reconnect()
        try? await Task.sleep(for: .seconds(1.5))
        log("3 it started again by itself: bar gone \(a2.barMessageForTests == nil), keyboard \(keyboard())")
        // 4. The same under the keyboard: the bar's button takes it, the new terminal after.
        c.select(a2.id)
        try? await Task.sleep(for: .milliseconds(500))
        let onTerminal = (w.firstResponder as? NSView).map { $0 === a2.surfaceForTests?.view } ?? false
        a2.typeInTerminal("exit", focus: false)
        try? await Task.sleep(for: .seconds(1.5))
        log("4 selected: keyboard on its terminal \(onTerminal); its shell ended: keyboard \(keyboard())")
        a2.reconnect()
        try? await Task.sleep(for: .seconds(1.5))
        log("5 reconnected from the bar: keyboard on the new terminal \((w.firstResponder as? NSView).map { $0 === a2.surfaceForTests?.view } ?? false)")
        // 6. The window becomes key again: the keyboard stays in the panel's shell.
        if c.dock.view.isHidden { c.toggleDock() }
        c.dock.show(.localShell)
        try? await Task.sleep(for: .seconds(1.5))
        c.dock.shellForTests.surfaceForTests?.focus()
        try? await Task.sleep(for: .milliseconds(300))
        let inPanel = keyboard()
        windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        log("6 keyboard \(inPanel); the window became key: keyboard \(keyboard())")
        // 7. The window closes: the panel's shell goes with the tabs.
        c.closeAll()
        log("7 window closed: the panel's shell is gone \(c.dock.shellForTests.surfaceForTests == nil)")
        log("done")
        AppContext.shared.updatePreferences(before)
        NSApp.terminate(nil)
    }

    /// `-selfTest memoryCase -selfTestCase tab|dock|quick`: what one more terminal costs, one
    /// kind per launch (measured in one run, each left something behind for the next).
    func selfTestMemoryCase() async {
        func log(_ s: String) { appLog.info("SELFTEST memoryCase: \(s, privacy: .public)") }
        func footprint() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
        func settled() async -> Double {
            var xs: [Double] = []
            for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(400)); xs.append(footprint()) }
            return xs.sorted()[2]
        }
        let kind = UserDefaults.standard.string(forKey: "selfTestCase") ?? "tab"
        QuickTerminal.activateForTests = false
        if let w = window, let sc = w.screen ?? NSScreen.main {
            w.setFrame(NSRect(x: 80, y: sc.frame.height - 80 - 700, width: 1100, height: 700), display: true)
            w.level = .floating
        }
        try? await Task.sleep(for: .seconds(2))
        let base = await settled()
        var size = ""
        switch kind {
        case "dock":
            centerForTests.showDock(.localShell)
            size = "\(Int(centerForTests.dock.view.frame.width))x\(Int(centerForTests.dock.view.frame.height))"
        case "tabs":
            // Four more tabs, only the last one shown: what a hidden tab keeps.
            var last: SessionViewController?
            for _ in 0..<4 { last = centerForTests.openTab(nil); try? await Task.sleep(for: .seconds(1.5)) }
            size = "4 tabs, shown \(Int(last?.view.frame.width ?? 0))x\(Int(last?.view.frame.height ?? 0))"
        case "churn":
            // Tabs opened and closed again: what stays behind after each.
            let n = max(1, UserDefaults.standard.integer(forKey: "selfTestChurn"))
            for _ in 0..<n {
                let s = centerForTests.openTab(nil)
                try? await Task.sleep(for: .milliseconds(700))
                centerForTests.closeTab(s.id)
                try? await Task.sleep(for: .milliseconds(300))
            }
            size = "\(n) tabs opened and closed"
        case "split":
            let a = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1.5))
            centerForTests.split(a.id, .right)
            size = "two panes side by side, each \(Int(a.view.frame.width))x\(Int(a.view.frame.height))"
        case "spin":
            // An agent's status lines rewritten ten times a second: what the app spends on
            // it, with and without the timestamp column, shown and in a tab in the background.
            func cpu() -> Double {
                var u = rusage(); getrusage(RUSAGE_SELF, &u)
                return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
            }
            let before = AppContext.shared.settings.preferences
            let a = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1.5))
            let redraw = #"clear; printf '\n%.0s' {1..15}; for i in {1..75}; do printf '\033[15A'; for j in {1..15}; do printf '\033[2K\033[3%dm  line %d  frame %d  ✻ Thinking… (esc to interrupt)\033[0m\n' $((j%7+1)) $j $i; done; sleep 0.1; done"#
            var out: [String] = []
            for (name, gutter, hidden) in [("shown, column on", true, false), ("shown, column off", false, false),
                                           ("background, column on", true, true), ("background, column off", false, true)] {
                var p = before
                p.showLineGutter = gutter
                AppContext.shared.updatePreferences(p)
                var other: SessionViewController?
                if hidden { other = centerForTests.openTab(nil); try? await Task.sleep(for: .seconds(1.5)) }
                _ = a.typeInTerminal(redraw, pressReturn: true, focus: false)
                try? await Task.sleep(for: .seconds(1))
                let c0 = cpu(), t0 = Date()
                try? await Task.sleep(for: .seconds(6))
                out.append(String(format: "%@ %.1f%%", name, (cpu() - c0) / Date().timeIntervalSince(t0) * 100))
                try? await Task.sleep(for: .seconds(2.5))
                if let other { centerForTests.closeTab(other.id); try? await Task.sleep(for: .milliseconds(500)) }
            }
            AppContext.shared.updatePreferences(before)
            var optimised = true
            assert({ optimised = false; return true }())
            size = "redraw 15 lines at 10 Hz, app CPU: " + out.joined(separator: "; ") + " (asserts on: \(!optimised))"
        case "gutter":
            // The timestamp column beside lines written a second apart and a block being
            // rewritten: a real screen capture shows whether rows redrawn one by one line up.
            let before = AppContext.shared.settings.preferences
            var p = before
            p.showLineGutter = true
            AppContext.shared.updatePreferences(p)
            if let w = window { w.setFrame(NSRect(x: 80, y: (w.screen?.frame.height ?? 900) - 80 - 420, width: 900, height: 420), display: true); w.level = .floating; w.orderFrontRegardless() }
            let a = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1.5))
            _ = a.typeInTerminal(#"clear; for i in 1 2 3; do echo "written $i"; sleep 1; done; printf '\n%.0s' {1..4}; for i in {1..25}; do printf '\033[4A'; for j in {1..4}; do printf '\033[2K  status %d  frame %d\n' $j $i; done; sleep 0.1; done; echo after"#, pressReturn: true, focus: false)
            try? await Task.sleep(for: .seconds(7.5))
            if let w = window, let dir = UserDefaults.standard.string(forKey: "selfTestControlDir") {
                let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
                try? "gutter \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
                for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-gutter") { try? await Task.sleep(for: .milliseconds(100)) }
            }
            AppContext.shared.updatePreferences(before)
            size = "column captured"
        case "occlusion":
            // Whether a terminal is drawn: not while a zoomed panel covers the tabs.
            let a = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1.5))
            func drawn() -> String { a.surfaceForTests?.isRenderingForTests == true ? "drawn" : "not drawn" }
            var out = ["shown: " + drawn()]
            centerForTests.setZoom(.dock)
            try? await Task.sleep(for: .milliseconds(300))
            out.append("bottom panel zoomed: " + drawn())
            centerForTests.setZoom(nil)
            try? await Task.sleep(for: .milliseconds(300))
            out.append("back: " + drawn())
            zoomFilesPanel(nil)
            try? await Task.sleep(for: .milliseconds(300))
            out.append("files panel zoomed: " + drawn())
            zoomFilesPanel(nil)
            try? await Task.sleep(for: .milliseconds(300))
            out.append("back: " + drawn())
            let b = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1))
            out.append("behind another tab: " + drawn())
            centerForTests.closeTab(b.id)
            try? await Task.sleep(for: .milliseconds(300))
            out.append("in front again: " + drawn())
            size = out.joined(separator: "; ")
        case "idle":
            size = "nothing opened"
        case "quick":
            QuickTerminal.shared.toggle()
            try? await Task.sleep(for: .seconds(1))
            size = QuickTerminal.shared.panelForTests.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "-"
        default:
            let t = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1))
            size = "\(Int(t.view.frame.width))x\(Int(t.view.frame.height))"
        }
        try? await Task.sleep(for: .seconds(2))
        let shown = await settled()
        log("\(kind) \(size) pt: base \(String(format: "%.1f", base)) MB, shown +\(String(format: "%.1f", shown - base)) MB")
        // Time for the caller to look at this process from outside (vmmap, top).
        if let dir = UserDefaults.standard.string(forKey: "selfTestControlDir"), UserDefaults.standard.bool(forKey: "selfTestHold") {
            try? "\(getpid())".write(toFile: dir + "/memory-hold", atomically: true, encoding: .utf8)
            // One long sleep, not a poll: the caller measures this process at rest.
            try? await Task.sleep(for: .seconds(min(60, max(1, UserDefaults.standard.double(forKey: "selfTestHoldSeconds")))))
        }
        if kind == "quick" {
            QuickTerminal.shared.toggle()
            try? await Task.sleep(for: .seconds(2))
            log("\(kind) put away, shell kept: +\(String(format: "%.1f", await settled() - base)) MB")
        }
        QuickTerminal.activateForTests = true
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest quickTerminal` (§13 快速终端): down, a command in it, up, down again with the
    /// same shell, `exit` takes it up and the next one is new; the menu item's shortcut becomes
    /// a hot key. carTerm is not brought to the front (the author's app stays there).
    func selfTestQuickTerminal() async {
        func log(_ s: String) { appLog.info("SELFTEST quickTerminal: \(s, privacy: .public)") }
        let q = QuickTerminal.shared
        QuickTerminal.activateForTests = false
        let before = AppContext.shared.settings.preferences
        let shortcutsBefore = AppContext.shared.settings.shortcuts
        let heightBefore = UserDefaults.standard.object(forKey: "quickTerminal.height")
        UserDefaults.standard.removeObject(forKey: "quickTerminal.height")
        var p = before
        p.closeTabOnCleanExit = true
        AppContext.shared.updatePreferences(p)
        func state() -> String {
            guard let panel = q.panelForTests, let screen = panel.screen else { return "no panel" }
            let v = screen.visibleFrame, f = panel.frame
            return "visible=\(panel.isVisible) top=\(f.maxY == v.maxY) width=\(f.width == v.width) height=\(String(format: "%.2f", f.height / v.height)) level=\(panel.level == .floating)"
        }
        func text() -> String { q.sessionForTests?.surfaceForTests?.visibleTextForTests ?? "" }
        func footprint() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
        /// The processes under this app (login, the shells): pid, RSS in KB, name.
        func children() -> String {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/ps")
            p.arguments = ["-A", "-o", "pid=,ppid=,rss=,comm="]
            p.standardOutput = out
            try? p.run()
            // Read before waiting: the list is bigger than the pipe holds.
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let rows = String(decoding: data, as: UTF8.self).split(separator: "\n")
                .map { $0.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true).map(String.init) }.filter { $0.count == 4 }
            var mine: Set<String> = [String(getpid())], found: [[String]] = []
            var grew = true
            while grew {
                grew = false
                for r in rows where mine.contains(r[1]) && !mine.contains(r[0]) { mine.insert(r[0]); found.append(r); grew = true }
            }
            return found.map { "\(($0[3] as NSString).lastPathComponent) \(Int($0[2])! / 1024) MB" }.joined(separator: ", ")
        }
        try? await Task.sleep(for: .seconds(1))
        log("memory before first use: app \(String(format: "%.1f", footprint())) MB; children: \(children())")
        let m1 = footprint()

        q.toggle()
        try? await Task.sleep(for: .milliseconds(80))
        let mid = q.panelForTests.map { p in Int((p.screen?.visibleFrame.maxY ?? 0) - p.frame.maxY) } ?? 0
        try? await Task.sleep(for: .seconds(1.2))
        log("1 down: \(state()) (mid-slide: top \(mid) pt above its place)")
        let first = q.sessionForTests
        _ = first?.typeInTerminal("echo quick-$((6*7))", pressReturn: true, focus: false)
        try? await Task.sleep(for: .milliseconds(700))
        log("1 shell answers: \(text().contains("quick-42"))")
        try? await Task.sleep(for: .seconds(2))
        log("memory with it down: +\(String(format: "%.1f", footprint() - m1)) MB; children: \(children())")

        q.toggle()
        try? await Task.sleep(for: .milliseconds(80))
        let midUp = q.panelForTests.map { p in Int((p.screen?.visibleFrame.maxY ?? 0) - p.frame.maxY) } ?? 0
        try? await Task.sleep(for: .milliseconds(500))
        log("2 up: \(state()) (mid-slide: top \(midUp) pt from its place)")
        log("2 up: \(state()) shell kept=\(q.sessionForTests === first && first?.isClosed == false)")
        try? await Task.sleep(for: .seconds(1.5))
        log("memory with it up (shell kept): +\(String(format: "%.1f", footprint() - m1)) MB")
        q.toggle()
        try? await Task.sleep(for: .milliseconds(500))
        log("3 down again: \(state()) same shell=\(q.sessionForTests === first) output still there=\(text().contains("quick-42"))")

        _ = first?.typeInTerminal("exit", pressReturn: true, focus: false)
        try? await Task.sleep(for: .seconds(1.5))
        log("4 exit: \(state()) session gone=\(q.sessionForTests == nil)")
        log("memory after exit: +\(String(format: "%.1f", footprint() - m1)) MB; children: \(children())")
        q.toggle()
        try? await Task.sleep(for: .seconds(1))
        log("5 down after exit: \(state()) new shell=\(q.sessionForTests != nil && q.sessionForTests !== first) old output=\(text().contains("quick-42"))")
        q.toggle()
        try? await Task.sleep(for: .milliseconds(500))

        // The hot key follows the menu item's shortcut.
        log("6 no shortcut: hot key \(q.hotKeyForTests?.display ?? "none")")
        var m = shortcutsBefore
        for combo in [KeyCombo("f12", command: true, control: true, option: true), KeyCombo("`", control: true, option: true),
                      KeyCombo("k", command: true, control: true, option: true, shift: true)] {
            m.set(combo, for: QuickTerminal.menuID, default: nil)
            AppContext.shared.updateShortcuts(m)
            log("6 shortcut \(combo.display): hot key \(q.hotKeyForTests?.display ?? "none"), key code \(QuickTerminal.keyCode(combo.key).map(String.init) ?? "-")")
        }
        AppContext.shared.updateShortcuts(shortcutsBefore)
        log("6 shortcut removed: hot key \(q.hotKeyForTests?.display ?? "none")")

        AppContext.shared.updatePreferences(before)
        if let heightBefore { UserDefaults.standard.set(heightBefore, forKey: "quickTerminal.height") }
        QuickTerminal.activateForTests = true
        try? await Task.sleep(for: .milliseconds(300))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest keyLogin -selfTestAgentSSHFile <ssh_config>` (§5.4 以后免密登录): host
    /// `sftptest-pw` logs in with a password and has a fresh test key not yet on the server;
    /// `sftptest-nokey` names a key that does not exist. The dialogs are answered by the test.
    func selfTestKeyLogin() async {
        func log(_ s: String) { appLog.info("SELFTEST keyLogin: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let t = AppContext.shared.target(for: "sftptest-pw"),
              let none = AppContext.shared.target(for: "sftptest-nokey") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 560, width: 900, height: 560), display: true)
        w.level = .floating
        var alerts: [String] = []
        KeyLoginFlow.answerForTests = { a in
            let text = a.messageText + " | " + a.informativeText.replacingOccurrences(of: "\n", with: " ⏎ ")
            alerts.append(text)
            log("dialog: \(text) [\(a.buttons.map(\.title).joined(separator: ", "))]")
            return a.buttons.contains { $0.title == L("生成密钥…") } ? 1 : 0
        }
        defer { KeyLoginFlow.answerForTests = nil }
        func waitAlerts(_ n: Int) async { for _ in 0..<100 where alerts.count < n { try? await Task.sleep(for: .milliseconds(100)) } }
        func button(_ title: String, in v: NSView) -> NSButton? {
            if let b = v as? NSButton, b.title == title, !b.isHiddenOrHasHiddenAncestor { return b }
            for s in v.subviews { if let b = button(title, in: s) { return b } }
            return nil
        }
        let c = centerForTests

        // 1. A password login: the hint comes, the terminal gives it room.
        let a = c.openTab(t)
        var prompted = false
        for _ in 0..<50 {
            if a.lastScreenLines(2).contains(where: { KeyLogin.isPasswordPrompt($0) }) { prompted = true; break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let before = a.terminalHeightForTests
        _ = a.typeInTerminal("demo-pw", pressReturn: true, focus: false)
        for _ in 0..<50 where a.isConnected != true { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .milliseconds(500))
        log("1 password prompt=\(prompted) connected=\(a.isConnected == true) hint=\(a.keyHintShownForTests) terminal \(Int(before)) -> \(Int(a.terminalHeightForTests)) pt")

        // 2. The hint's button: confirm, added, verified.
        if let b = button(L("以后免密登录…"), in: a.view) { b.performClick(nil) } else { log("2 no button") }
        await waitAlerts(2)
        try? await Task.sleep(for: .milliseconds(300))
        log("2 hint after click=\(a.keyHintShownForTests) terminal \(Int(a.terminalHeightForTests)) pt")

        // 3. Again from the menu: present already.
        keyLogin(nil)
        await waitAlerts(4)

        // 4. The master gone, a new tab: in with the key, no password, no hint.
        c.closeTab(a.id)
        if let inv = SSHCommandLine.closeMaster(t, controlPath: AppContext.shared.controlPath) { _ = await ProcessSSHRunner().run(inv) }
        try? await Task.sleep(for: .milliseconds(500))
        let b = c.openTab(t)
        let start = Date()
        for _ in 0..<50 where b.isConnected != true { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .milliseconds(500))
        log("4 new login: connected=\(b.isConnected == true) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s, asked password=\(KeyLogin.askedForPassword(b.lastScreenLines(20).joined(separator: "\n"))) hint=\(b.keyHintShownForTests)")
        c.closeTab(b.id)

        // 5. The host's own key is missing: said so, nothing offered.
        await KeyLoginFlow.run(for: none, in: w) { log("5 generate asked") }
        // 6. No key at all (ssh's default files only, none there): offered to make one;
        // cancelled. ssh -G here lists the defaults under a home with no keys.
        if let empty = AppContext.shared.target(for: "sftptest-defaults") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-nokeys-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            KeyLoginFlow.homeForTests = dir.path
            await KeyLoginFlow.run(for: empty, in: w) { log("6 generate asked") }
            KeyLoginFlow.homeForTests = nil
            try? FileManager.default.removeItem(at: dir)
        }
        log("5 done, dialogs \(alerts.count)")
        if let inv = SSHCommandLine.closeMaster(t, controlPath: AppContext.shared.controlPath) { _ = await ProcessSSHRunner().run(inv) }
        try? await Task.sleep(for: .milliseconds(300))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest terminalUpload -selfTestAgentSSHFile <ssh_config> -selfTestRemote <alias>`:
    /// a Finder file dropped on a server's terminal, an image pasted with ⌘V (from a
    /// pasteboard of the test's own), text with an image, and a local tab (§6.4). The shell
    /// writes what it got to /tmp on the server, read back over SFTP. Quits after.
    func selfTestTerminalUpload() async {
        func log(_ s: String) { appLog.info("SELFTEST terminalUpload: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let name = UserDefaults.standard.string(forKey: "selfTestRemote"),
              let t = AppContext.shared.target(for: name) else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 600, width: 900, height: 600), display: true)
        w.level = .floating
        let fm = FileManager.default
        let local = fm.temporaryDirectory.appendingPathComponent("carterm-upload-\(UUID().uuidString)")
        try? fm.createDirectory(at: local, withIntermediateDirectories: true)
        let file = local.appendingPathComponent("drop me.txt")
        try? Data(repeating: 65, count: 1234).write(to: file)
        let img = NSImage(size: NSSize(width: 8, height: 8))
        img.lockFocus(); NSColor.systemPink.setFill(); NSRect(x: 0, y: 0, width: 8, height: 8).fill(); img.unlockFocus()
        let tiff = img.tiffRepresentation ?? Data()

        let c = centerForTests
        let r = c.openTab(t)
        for _ in 0..<100 where r.isConnected != true { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(1))
        let service = AppContext.shared.registry.sftp(for: t)
        if service.state != .ready { service.connect() }
        for _ in 0..<50 where service.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
        func view(in v: NSView) -> NSView? {
            if v.registeredDraggedTypes.contains(DroppedPaths.pasteboardType) { return v }
            for s in v.subviews { if let f = view(in: s) { return f } }
            return nil
        }
        /// What the shell received as one word list, via printf into a file on the host.
        func received(_ tab: SessionViewController, _ out: String, remote: Bool, _ act: () -> Void) async -> String {
            _ = tab.typeInTerminal("printf '[%s]\\n' ", pressReturn: false, focus: false)
            try? await Task.sleep(for: .milliseconds(300))
            act()
            for _ in 0..<60 {
                if (tab.surfaceForTests?.visibleTextForTests ?? "").contains(remote ? "carterm/paste/" : local.lastPathComponent) || !remote { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            try? await Task.sleep(for: .milliseconds(500))
            _ = tab.typeInTerminal("> \(out)", pressReturn: true, focus: false)
            try? await Task.sleep(for: .seconds(1))
            if remote, let cl = try? service.browser(), let d = try? await cl.readFile(out, maxBytes: 4096) {
                return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return (try? String(contentsOfFile: out, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "-"
        }
        func words(_ s: String) -> [String] {
            s.split(separator: "\n").map { String($0.dropFirst().dropLast()) }
        }
        func size(_ p: String) async -> String {
            guard let cl = try? service.browser(), let a = try? await cl.stat(p) else { return "missing" }
            return "\(a.size ?? 0) bytes"
        }
        func short(_ p: String) -> String { p.replacingOccurrences(of: #"paste/\d{8}-\d{6}(-\d+)?"#, with: "paste/<stamp>", options: .regularExpression) }

        guard let v = view(in: r.view) else { log("no terminal view"); NSApp.terminate(nil); return }
        // 1. A Finder file dropped.
        let pb1 = NSPasteboard(name: .init("carterm-selftest-\(UUID().uuidString)"))
        pb1.clearContents(); pb1.writeObjects([file as NSURL])
        let got1 = words(await received(r, "/tmp/carterm-upload-1", remote: true) {
            let drag = DebugSelfTests.StubDrag(source: v, pasteboard: pb1)
            log("1 drop validates: \(v.draggingEntered(drag) == .copy)")
            log("1 drop taken: \(v.performDragOperation(drag))")
        })
        log("1 dropped file -> \(got1.map(short)) on server: \(await got1.asyncMap(size))")

        // 2. ⌘V with only an image.
        let pb2 = NSPasteboard(name: .init("carterm-selftest-\(UUID().uuidString)"))
        pb2.clearContents(); pb2.setData(tiff, forType: .tiff)
        TerminalEngine.clipboardForTests = pb2
        let cmdV = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: w.windowNumber, context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        let got2 = words(await received(r, "/tmp/carterm-upload-2", remote: true) { v.keyDown(with: cmdV) })
        var head = "-"
        if let p = got2.first, let cl = try? service.browser(), let d = try? await cl.readFile(p) { head = d.prefix(8).map { String(format: "%02x", $0) }.joined() }
        log("2 pasted image -> \(got2.map(short)) on server: \(await got2.asyncMap(size)) head=\(head)")

        // 3. ⌘V with text and an image: the text.
        let pb3 = NSPasteboard(name: .init("carterm-selftest-\(UUID().uuidString)"))
        pb3.clearContents(); pb3.setString("just-text", forType: .string); pb3.setData(tiff, forType: .tiff)
        TerminalEngine.clipboardForTests = pb3
        let got3 = words(await received(r, "/tmp/carterm-upload-3", remote: true) { v.keyDown(with: cmdV) })
        log("3 pasted text with an image -> \(got3)")
        TerminalEngine.clipboardForTests = nil

        // 4. A local tab: the Mac path, as before.
        let l = c.openTab(nil)
        try? await Task.sleep(for: .seconds(1.5))
        if let lv = view(in: l.view) {
            let out = local.appendingPathComponent("out4").path
            let got4 = words(await received(l, out, remote: false) {
                _ = lv.performDragOperation(DebugSelfTests.StubDrag(source: lv, pasteboard: pb1))
            })
            log("4 local tab drop -> \(got4.map { $0.replacingOccurrences(of: local.path, with: "<local>") })")
        }
        // 5. A pane of a tmux session on the server: the file goes up, the path into the pane.
        let g = c.openTab(t, remoteCommand: TmuxSessionController.launchCommand(session: "uptest", target: t))
        for _ in 0..<75 where g.tmuxSession?.allTabs.first?.surfaceForTests == nil { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(1))
        if let tab = g.tmuxSession?.allTabs.first, let pv = view(in: tab.view) {
            let got5 = words(await received(tab, "/tmp/carterm-upload-5", remote: true) {
                _ = pv.performDragOperation(DebugSelfTests.StubDrag(source: pv, pasteboard: pb1))
            })
            log("5 tmux pane drop -> \(got5.map(short)) on server: \(await got5.asyncMap(size))")
        } else {
            log("5 no tmux pane")
        }
        g.tmuxSession?.detach()
        try? await Task.sleep(for: .seconds(1))
        for s in c.sessions where s.tmuxWindow != nil || s === g { c.closeTab(s.id) }
        for pb in [pb1, pb2, pb3] { pb.releaseGlobally() }
        let cl = try? service.browser()
        for i in 1...5 { try? await cl?.remove("/tmp/carterm-upload-\(i)") }
        c.closeTab(l.id)
        c.closeTab(r.id)
        try? fm.removeItem(at: local)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension Array {
    func asyncMap<T>(_ f: (Element) async -> T) async -> [T] {
        var out: [T] = []
        for e in self { out.append(await f(e)) }
        return out
    }
}

extension MainWindowController {
    /// `-selfTest autoReconnect -selfTestAgentSSHFile <ssh_config> -selfTestRemote <alias>
    /// -selfTestDrop <sh> -selfTestStopServer <sh> -selfTestStartServer <sh>`: tabs that drop
    /// around a network event reconnect by themselves, one per host first (§5.3). Two shells
    /// and a tmux session on the test server; quits after.
    func selfTestAutoReconnect() async {
        func log(_ s: String) { appLog.info("SELFTEST autoReconnect: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let name = d.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name),
              let dropCmd = d.string(forKey: "selfTestDrop"), let stopCmd = d.string(forKey: "selfTestStopServer"),
              let startCmd = d.string(forKey: "selfTestStartServer") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 600, width: 900, height: 600), display: true)
        w.level = .floating
        func sh(_ cmd: String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "PATH=/usr/local/bin:/opt/homebrew/bin:$PATH; " + cmd]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
        }
        let c = centerForTests
        let a = c.openTab(t)
        for _ in 0..<100 where a.isConnected != true { try? await Task.sleep(for: .milliseconds(200)) }
        let b = c.openTab(t)
        let g = c.openTab(t, remoteCommand: TmuxSessionController.launchCommand(session: "autore", target: t))
        for _ in 0..<100 where g.tmuxSession?.allTabs.isEmpty != false || b.isConnected != true {
            try? await Task.sleep(for: .milliseconds(200))
        }
        let tmux = g.tmuxSession
        func state() -> String {
            func one(_ s: SessionViewController) -> String { s.ended == nil ? "up" : "\(s.ended!)" }
            return "a=\(one(a)) b=\(one(b)) tmux=\((tmux?.isLost ?? true) ? "lost" : "up")/\(tmux?.allTabs.count ?? 0)w dropped=\(AutoReconnect.shared.droppedCountForTests)"
        }
        func waitUp(_ limit: Int) async -> Double {
            let t0 = Date()
            for _ in 0..<(limit * 5) {
                if a.ended == nil && b.ended == nil && tmux?.isLost == false && a.isConnected == true { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return (Date().timeIntervalSince(t0) * 10).rounded() / 10
        }
        log("1 start: \(state())")

        sh(dropCmd)
        try? await Task.sleep(for: .seconds(4))
        log("2 dropped, no network event: \(state())")
        try? await Task.sleep(for: .seconds(4))
        log("3 four seconds on: \(state())")

        AutoReconnect.shared.networkEvent("self-test")
        let up1 = await waitUp(20)
        log("4 network event: \(state()) after \(up1)s")

        try? await Task.sleep(for: .seconds(2))
        sh(dropCmd)
        try? await Task.sleep(for: .seconds(1))
        log("5 dropped again soon after: \(state())")
        let up2 = await waitUp(20)
        log("6 \(state()) after \(up2)s more")

        // Retries: the server is down for a while after the event.
        sh(stopCmd)
        AutoReconnect.shared.networkEvent("self-test 2")
        try? await Task.sleep(for: .seconds(6))
        log("7 server down: \(state())")
        sh(startCmd)
        let up3 = await waitUp(30)
        log("8 server back: \(state()) after \(up3)s more")

        g.tmuxSession?.detach()
        try? await Task.sleep(for: .seconds(1))
        for s in c.sessions where s.target == t { c.closeTab(s.id) }
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest loopbackLink -selfTestAgentSSHFile <ssh_config> -selfTestRemote <alias>`:
    /// ⌘-clicking a URL on the server's loopback opens it through a forward (§5.7). The
    /// server must listen on 127.0.0.1:5173. The forward it adds is removed; quits after.
    func selfTestLoopbackLink() async {
        func log(_ s: String) { appLog.info("SELFTEST loopbackLink: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let name = UserDefaults.standard.string(forKey: "selfTestRemote"),
              let t = AppContext.shared.target(for: name) else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 600, width: 900, height: 600), display: true)
        w.level = .floating
        let c = centerForTests
        let r = c.openTab(t)
        for _ in 0..<100 where r.isConnected != true { try? await Task.sleep(for: .milliseconds(200)) }
        let pf = AppContext.shared.registry.forwards(for: t)
        let before = pf.items.map(\.forward)
        func opened(after n: Int) async -> URL? {
            for _ in 0..<50 where Links.openedForTests.count <= n { try? await Task.sleep(for: .milliseconds(100)) }
            return Links.openedForTests.count > n ? Links.openedForTests.last : nil
        }
        func fetch(_ u: URL?) async -> String {
            guard let u else { return "-" }
            guard let (d, _) = try? await URLSession.shared.data(from: u) else { return "<failed>" }
            return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        log("1 connected=\(r.isConnected == true) forwards before=\(before.map { "\($0.listenPort)->\($0.host):\($0.hostPort)" })")
        var n = Links.openedForTests.count
        r.openURLForTests("http://127.0.0.1:5173/index.html?q=1#top")
        let u1 = await opened(after: n)
        log("2 opened \(u1?.absoluteString ?? "-") body=\(await fetch(u1)) forwards=\(pf.items.map { "\($0.forward.listenPort)->\($0.forward.host):\($0.forward.hostPort) \($0.state)" })")
        n = Links.openedForTests.count
        r.openURLForTests("http://0.0.0.0:5173/")
        let u2 = await opened(after: n)
        log("3 again \(u2?.absoluteString ?? "-") forwards=\(pf.items.count - before.count) new")
        n = Links.openedForTests.count
        r.openURLForTests("https://example.com:5173/")
        log("4 not loopback: \(await opened(after: n)?.absoluteString ?? "-")")
        let local = c.openTab(nil)
        try? await Task.sleep(for: .seconds(1))
        n = Links.openedForTests.count
        local.openURLForTests("http://localhost:5173/")
        log("5 local tab: \(await opened(after: n)?.absoluteString ?? "-")")
        for f in pf.items.map(\.forward) where !before.contains(f) { await pf.remove(f) }
        log("6 cleaned: forwards=\(pf.items.count) running=\(pf.runningCount)")
        c.closeTab(local.id)
        c.closeTab(r.id)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest reopenTab -selfTestRoot <dir>`: ⇧⌘T brings back the tab the user closed,
    /// in the directory it had then and at its place; a shell that exits is not kept
    /// (§13 重新打开关闭的标签). Local tabs in a temp folder; quits after.
    func selfTestReopenTab() async {
        func log(_ s: String) { appLog.info("SELFTEST reopenTab: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 600, width: 900, height: 600), display: true)
        w.level = .floating
        let fm = FileManager.default
        for d in ["a", "b/inner", "c"] { try? fm.createDirectory(atPath: root + "/" + d, withIntermediateDirectories: true) }
        let before = AppContext.shared.settings.preferences
        var p = before
        p.confirmCloseRunning = false
        p.closeTabOnCleanExit = true
        AppContext.shared.updatePreferences(p)
        let c = centerForTests
        let first = c.sessions.map(\.id)
        let a = c.openTab(nil, startDirectory: root + "/a")
        let b = c.openTab(nil, startDirectory: root + "/b")
        let cc = c.openTab(nil, startDirectory: root + "/c")
        try? await Task.sleep(for: .seconds(2))
        _ = b.typeInTerminal("cd inner", focus: false)
        try? await Task.sleep(for: .seconds(1))
        func short(_ s: String?) -> String { (s ?? "-").replacingOccurrences(of: root, with: "<root>") }
        func order() -> [String] {
            (c.focusedGroup?.sessions ?? []).filter { !first.contains($0.id) }.map { short($0.currentDirectory) }
        }
        log("1 before: \(order()) canReopen=\(CenterViewController.canReopenClosedTab)")
        c.requestCloseTab(b.id)
        try? await Task.sleep(for: .milliseconds(500))
        log("2 closed b: \(order()) canReopen=\(CenterViewController.canReopenClosedTab)")
        let ok = c.reopenClosedTab()
        try? await Task.sleep(for: .seconds(2))
        log("3 reopened=\(ok): \(order()) active=\(short(c.active?.currentDirectory))")
        _ = cc.typeInTerminal("exit", focus: false)
        try? await Task.sleep(for: .seconds(2))
        log("4 c exited by itself: \(order()) canReopen=\(CenterViewController.canReopenClosedTab) reopen=\(c.reopenClosedTab())")
        for s in c.sessions where !first.contains(s.id) { c.closeTab(s.id) }
        _ = a
        AppContext.shared.updatePreferences(before)
        try? fm.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest pathPaste -selfTestRoot <dir>`: paste into the path bar and press Return
    /// through the field editor, as the keyboard does (§6.4). Local tab, temp folder; quits after.
    func selfTestPathPaste() async {
        func log(_ s: String) { appLog.info("SELFTEST pathPaste: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 600, width: 900, height: 600), display: true)
        w.level = .floating
        let fm = FileManager.default
        try? fm.createDirectory(atPath: root + "/deep/er", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: root + "/sp ace", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/deep/a.txt", contents: Data())
        let f = filesForTests
        if f.view.isHidden { toggleFilesPanel(nil) }
        f.setFollowForTests(false)
        let tab = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        func short(_ s: String?) -> String { (s ?? "-").replacingOccurrences(of: root, with: "<root>") }
        let cases: [(String, String)] = [
            ("plain", root + "/deep/er"),
            ("trailing newline", root + "/deep/er\n"),
            ("trailing spaces", "  " + root + "/deep/er  "),
            ("single-quoted", "'" + root + "/sp ace'"),
            ("double-quoted", "\"" + root + "/sp ace\""),
            ("backslash-escaped", root + "/sp\\ ace"),
            ("file URL", "file://" + (root + "/sp ace").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!),
            ("scp address", "someone@somehost:" + root + "/deep/er"),
            ("relative", "deep/er"),
            ("a file", root + "/deep/a.txt"),
        ]
        for (i, c) in cases.enumerated() {
            f.navigate(to: root)
            try? await Task.sleep(for: .milliseconds(600))
            let held = f.pastePathAndReturnForTests(c.1)
            try? await Task.sleep(for: .milliseconds(800))
            log("\(i + 1) \(c.0): field=\(short(held).debugDescription) -> dir=\(short(f.currentDirForTests)) selected=\(f.selectedPathsForTests.map(short)) editing=\(f.pathEditingForTests)")
        }
        f.navigate(to: root)
        try? await Task.sleep(for: .milliseconds(600))
        let held = f.pastePathAndReturnForTests(root + "/deep/er", clickAway: true)
        try? await Task.sleep(for: .milliseconds(800))
        log("11 clicked away: field=\(short(held).debugDescription) -> dir=\(short(f.currentDirForTests)) bar=\(short(f.pathFieldForTests)) editing=\(f.pathEditingForTests)")
        centerForTests.closeTab(tab.id)
        try? fm.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest filesBatchB -selfTestRoot <dir> [-selfTestRemote <alias>] [-selfTestContainer <docker:name>]`:
    /// size, compress, extract and Quick Look (§6.4). Container work stays in a /tmp folder
    /// that is removed; the host is only read. Quits after.
    func selfTestFilesBatchB() async {
        func log(_ s: String) { appLog.info("SELFTEST batchB: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 700, width: 1100, height: 700), display: true)
        w.level = .floating
        let fm = FileManager.default
        try? fm.createDirectory(atPath: root + "/data", withIntermediateDirectories: true)
        try? Data(repeating: 7, count: 300_000).write(to: URL(fileURLWithPath: root + "/data/blob.bin"))
        try? Data("hello preview\n".utf8).write(to: URL(fileURLWithPath: root + "/note.txt"))
        let f = filesForTests
        if f.view.isHidden { toggleFilesPanel(nil) }
        f.setFollowForTests(false)
        let a = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        f.navigate(to: root)
        try? await Task.sleep(for: .seconds(1))
        func names(_ dir: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() }

        f.selectForTests(root + "/data")
        f.computeSizeForTests()
        try? await Task.sleep(for: .seconds(1.5))
        log("1 size: data=\(f.computedSizeForTests(root + "/data").map(String.init) ?? "-")")
        await f.compressForTests([root + "/data", root + "/note.txt"], as: "pack.zip")
        try? await Task.sleep(for: .seconds(1))
        let first = BackgroundCommands.shared.entries.last
        await f.compressForTests([root + "/note.txt"], as: "pack.zip")
        try? await Task.sleep(for: .seconds(1))
        log("2 compress: files=\(names(root)) firstStatus=\(first?.status.map(String.init) ?? "-") againStatus=\(BackgroundCommands.shared.entries.last?.status.map(String.init) ?? "-")")
        f.selectForTests(root + "/pack.zip")
        f.extractForTests()
        try? await Task.sleep(for: .seconds(1.5))
        f.selectForTests(root + "/pack.zip")
        f.extractForTests()
        try? await Task.sleep(for: .seconds(1.5))
        log("3 extract: files=\(names(root)) pack=\(names(root + "/pack")) pack/data=\(names(root + "/pack/data"))")

        f.selectForTests(root + "/note.txt")
        f.togglePreviewForTests()
        try? await Task.sleep(for: .seconds(1.5))
        log("4 preview local: \(f.previewForTests)")
        log("5 screenshot")
        try? await Task.sleep(for: .seconds(3))
        f.togglePreviewForTests()
        try? await Task.sleep(for: .seconds(0.5))

        if let name = UserDefaults.standard.string(forKey: "selfTestContainer") {
            AppContext.shared.refreshContainers()
            try? await Task.sleep(for: .seconds(2))
            if let t = AppContext.shared.target(for: name) {
                let r = centerForTests.openTab(t)
                for _ in 0..<150 where f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
                f.setFollowForTests(false)
                let dir = "/tmp/carterm-batchb-\(UUID().uuidString.prefix(6))"
                let be = f.backendForTests!
                _ = await be.runScript(#"mkdir -p "$1/src/sub" && printf one > "$1/src/sub/a b.txt" && head -c 200000 /dev/zero > "$1/src/z.bin""#, arguments: [dir])
                f.navigate(to: dir)
                try? await Task.sleep(for: .seconds(1.5))
                f.selectForTests(dir + "/src")
                f.computeSizeForTests()
                try? await Task.sleep(for: .seconds(2))
                await f.compressForTests([dir + "/src"], as: "src.tar.gz")
                try? await Task.sleep(for: .seconds(1.5))
                f.selectForTests(dir + "/src.tar.gz")
                f.extractForTests()
                try? await Task.sleep(for: .seconds(2.5))
                let check = await be.runScript(#"cd "$1" && ls && cat "src 2/src/sub/a b.txt" 2>/dev/null || ls src"#, arguments: [dir])
                log("6 container: size=\(f.computedSizeForTests(dir + "/src").map(String.init) ?? "-") ls+cat=\(check.stdout.replacingOccurrences(of: "\n", with: " | ")) err=\(check.stderr.prefix(120))")
                _ = await be.runScript(#"rm -rf -- "$1""#, arguments: [dir])
                centerForTests.closeTab(r.id)
                try? await Task.sleep(for: .seconds(1))
            } else { log("6 container: \(name) not found") }
        }

        if let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: name) {
            let r = centerForTests.openTab(t)
            for _ in 0..<100 where f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
            f.setFollowForTests(false)
            f.navigate(to: "/usr/share")
            try? await Task.sleep(for: .seconds(2))
            f.selectForTests("/usr/share/doc")
            f.computeSizeForTests()
            try? await Task.sleep(for: .seconds(4))
            log("7 remote size /usr/share/doc: \(f.computedSizeForTests("/usr/share/doc").map(String.init) ?? "-")")
            f.navigate(to: "/etc")
            try? await Task.sleep(for: .seconds(2))
            f.selectForTests("/etc/hostname")
            f.togglePreviewForTests()
            try? await Task.sleep(for: .seconds(2.5))
            log("8 remote preview: \(f.previewForTests)")
            f.togglePreviewForTests()
            var p = AppContext.shared.settings.preferences
            p.previewMaxMB = 1
            AppContext.shared.updatePreferences(p)
            f.navigate(to: "/usr/bin")
            try? await Task.sleep(for: .seconds(2.5))
            if let big = f.outlineRoots.filter({ !$0.isDirectory && ($0.attrs.size ?? 0) > 1 << 20 }).max(by: { ($0.attrs.size ?? 0) < ($1.attrs.size ?? 0) }) {
                f.selectForTests(big.path)
                f.togglePreviewForTests()
                try? await Task.sleep(for: .seconds(1))
                let sheet = w.attachedSheet?.contentView?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty } ?? []
                log("9 too large (\(big.name), \(big.attrs.size ?? 0) B, limit 1 MB): visible=\(f.previewForTests.visible) sheet=\(sheet)")
                if let sh = w.attachedSheet { w.endSheet(sh) }
            }
            centerForTests.closeTab(r.id)
        }
        centerForTests.closeTab(a.id)
        try? fm.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest filesBatchC -selfTestRoot <dir> [-selfTestContainer docker:<name>] [-selfTestRemote <alias>]`:
    /// copy / cut / paste and search (§6.4). Writes only under `dir` and a /tmp folder in the
    /// container (removed); the host is only read. Restores the clipboard; quits after.
    func selfTestFilesBatchC() async {
        func log(_ s: String) { appLog.info("SELFTEST batchC: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let root = UserDefaults.standard.string(forKey: "selfTestRoot") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 700, width: 1100, height: 700), display: true)
        w.level = .floating
        // The whole clipboard, every type, to put back at the end.
        let saved = (NSPasteboard.general.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: root + "/d/sub", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: root + "/dst", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: root + "/tree/docs/deep", withIntermediateDirectories: true)
        for (p, t) in [("/a.txt", "A"), ("/b.txt", "B"), ("/d/sub/f.txt", "F"), ("/tree/README.md", "r"), ("/tree/docs/guide.MD", "g"), ("/tree/docs/deep/notes.md", "n"), ("/tree/other.txt", "o")] {
            try? Data(t.utf8).write(to: URL(fileURLWithPath: root + p))
        }
        func names(_ d: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: d)) ?? []).sorted() }
        func answer(_ ok: Bool) async {
            for _ in 0..<30 { if w.attachedSheet != nil { break }; try? await Task.sleep(for: .milliseconds(100)) }
            if let sh = w.attachedSheet { w.endSheet(sh, returnCode: ok ? .alertFirstButtonReturn : .alertSecondButtonReturn) }
        }
        let f = filesForTests
        if f.view.isHidden { toggleFilesPanel(nil) }
        f.setFollowForTests(false)
        let a = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        f.navigate(to: root)
        try? await Task.sleep(for: .seconds(1))

        // 1. Copy into the same folder: "副本" names.
        f.copyForTests([root + "/a.txt", root + "/d"], cut: false)
        f.outlineForTests.deselectAll(nil)
        await f.pasteForTests()
        try? await Task.sleep(for: .seconds(1))
        log("1 same folder: \(names(root)) d副本/sub=\(names(root + "/d 副本/sub"))")
        // 2. Into dst, then again: replace after asking.
        f.copyForTests([root + "/a.txt"], cut: false)
        f.selectForTests(root + "/dst")
        await f.pasteForTests()
        f.selectForTests(root + "/dst")
        async let again: Void = f.pasteForTests()
        await answer(true)
        await again
        try? await Task.sleep(for: .seconds(1))
        log("2 into dst twice: dst=\(names(root + "/dst"))")
        // 3. Cut b.txt into dst.
        f.copyForTests([root + "/b.txt"], cut: true)
        f.selectForTests(root + "/dst")
        await f.pasteForTests()
        try? await Task.sleep(for: .seconds(1))
        log("3 cut: root has b.txt=\(fm.fileExists(atPath: root + "/b.txt")) dst=\(names(root + "/dst")) clipboard cleared=\(FileClipboard.shared.current == nil)")

        // 4. Search here (local).
        f.navigate(to: root)
        try? await Task.sleep(for: .seconds(1))
        f.expandForTests(root + "/d")
        try? await Task.sleep(for: .seconds(0.5))
        await f.search("md", in: root + "/tree")
        log("4 search: banner=\(f.searchBannerForTests ?? "-") rows=\(f.displayNamesForTests)")
        log("4b screenshot")
        try? await Task.sleep(for: .seconds(2.5))
        f.leaveSearchForTests()
        try? await Task.sleep(for: .seconds(0.5))
        log("5 left: dir=\((f.currentDirForTests ?? "-").replacingOccurrences(of: root, with: "<root>")) d expanded=\(f.isExpandedForTests(root + "/d")) banner=\(f.searchBannerForTests ?? "none")")
        await f.search("notes", in: root + "/tree")
        f.selectForTests(root + "/tree/docs/deep/notes.md")
        f.revealResultForTests()
        try? await Task.sleep(for: .seconds(1))
        log("6 reveal: dir=\((f.currentDirForTests ?? "-").replacingOccurrences(of: root, with: "<root>")) selected=\(f.selectedPathsForTests.map { ($0 as NSString).lastPathComponent })")

        // 7. Container: same-side copy, and both directions with this Mac.
        if let name = UserDefaults.standard.string(forKey: "selfTestContainer") {
            AppContext.shared.refreshContainers()
            try? await Task.sleep(for: .seconds(2))
            if let t = AppContext.shared.target(for: name) {
                f.copyForTests([root + "/a.txt", root + "/d"], cut: false)     // copied on this Mac first
                let r = centerForTests.openTab(t)
                for _ in 0..<150 where f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
                f.setFollowForTests(false)
                let dir = "/tmp/carterm-batchc-\(UUID().uuidString.prefix(6))"
                let be = f.backendForTests!
                _ = await be.runScript(#"mkdir -p "$1" && printf C > "$1/c.txt""#, arguments: [dir])
                f.navigate(to: dir)
                try? await Task.sleep(for: .seconds(1.5))
                f.outlineForTests.deselectAll(nil)
                await f.pasteForTests()                                         // this Mac → container
                try? await Task.sleep(for: .seconds(1.5))
                f.copyForTests([dir + "/c.txt"], cut: false)
                f.outlineForTests.deselectAll(nil)
                await f.pasteForTests()                                         // same side: cp -Rp
                try? await Task.sleep(for: .seconds(1.5))
                let ls = await be.runScript(#"cd "$1" && ls && cat "d/sub/f.txt""#, arguments: [dir])
                log("7 container: \(ls.stdout.replacingOccurrences(of: "\n", with: " | ")) err=\(ls.stderr.prefix(100))")
                f.copyForTests([dir + "/c.txt"], cut: false)                    // container → this Mac
                centerForTests.select(a.id)
                try? await Task.sleep(for: .seconds(1.5))
                f.navigate(to: root + "/dst")
                try? await Task.sleep(for: .seconds(1))
                f.outlineForTests.deselectAll(nil)
                await f.pasteForTests()
                try? await Task.sleep(for: .seconds(1))
                log("8 container → Mac: dst=\(names(root + "/dst")) c=\((try? String(contentsOfFile: root + "/dst/c.txt", encoding: .utf8)) ?? "-")")

                // 9. Host → container (two hosts), and Finder's clipboard → container.
                if let hn = UserDefaults.standard.string(forKey: "selfTestRemote"), let ht = AppContext.shared.target(for: hn) {
                    let h = centerForTests.openTab(ht)
                    for _ in 0..<100 where f.isLocalForTests || f.service?.state != .ready || f.service?.target != ht { try? await Task.sleep(for: .milliseconds(200)) }
                    f.setFollowForTests(false)
                    f.navigate(to: "/etc")
                    try? await Task.sleep(for: .seconds(1.5))
                    f.copyForTests(["/etc/hostname"], cut: false)
                    centerForTests.select(r.id)
                    try? await Task.sleep(for: .seconds(1.5))
                    f.navigate(to: dir)
                    try? await Task.sleep(for: .seconds(1))
                    f.outlineForTests.deselectAll(nil)
                    await f.pasteForTests()
                    try? await Task.sleep(for: .seconds(1))
                    // Finder: a file URL on the clipboard.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([NSURL(fileURLWithPath: root + "/tree/other.txt")])
                    f.outlineForTests.deselectAll(nil)
                    f.paste(nil)
                    try? await Task.sleep(for: .seconds(3))
                    let ls2 = await be.runScript(#"cd "$1" && ls"#, arguments: [dir])
                    log("9 host → container and Finder → container: \(ls2.stdout.replacingOccurrences(of: "\n", with: " | "))")
                    // 10. A big search on the host (read-only): the 500 cap.
                    centerForTests.select(h.id)
                    try? await Task.sleep(for: .seconds(1.5))
                    await f.search("copyright", in: "/usr/share/doc")
                    log("10 host search: \(f.searchBannerForTests ?? "-") rows=\(f.displayNamesForTests.count) first=\(f.displayNamesForTests.first ?? "-")")
                    centerForTests.closeTab(h.id)
                }
                _ = await be.runScript(#"rm -rf -- "$1""#, arguments: [dir])
                centerForTests.closeTab(r.id)
            }
        }
        NSPasteboard.general.clearContents()
        let items = saved.map { pairs -> NSPasteboardItem in
            let it = NSPasteboardItem()
            for (t, d) in pairs { it.setData(d, forType: t) }
            return it
        }
        if !items.isEmpty { NSPasteboard.general.writeObjects(items) }
        centerForTests.closeTab(a.id)
        try? fm.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest filesBatchD -selfTestContainer docker:<name>`: editing a remote file in a
    /// Mac app with upload on save (§6.4), in a /tmp folder of the container (removed).
    /// Opening is recorded (`-selfTestNoOpen`); the local copy is changed directly. Quits after.
    func selfTestFilesBatchD() async {
        func log(_ s: String) { appLog.info("SELFTEST batchD: \(s, privacy: .public)") }
        guard let w = window, let screen = w.screen ?? NSScreen.main,
              let name = UserDefaults.standard.string(forKey: "selfTestContainer") else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 700, width: 1100, height: 700), display: true)
        w.level = .floating
        let f = filesForTests
        if f.view.isHidden { toggleFilesPanel(nil) }
        AppContext.shared.refreshContainers()
        try? await Task.sleep(for: .seconds(2))
        guard let t = AppContext.shared.target(for: name) else { log("no container"); NSApp.terminate(nil); return }
        let r = centerForTests.openTab(t)
        for _ in 0..<150 where f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
        f.setFollowForTests(false)
        let be = f.backendForTests!
        let dir = "/tmp/carterm-batchd-\(UUID().uuidString.prefix(6))", file = dir + "/note.md"
        _ = await be.runScript(#"mkdir -p "$1" && printf v1 > "$2""#, arguments: [dir, file])
        func remote() async -> String { await be.runScript(#"cat "$1""#, arguments: [file]).stdout }
        func write(_ u: URL, _ text: String) { try? Data(text.utf8).write(to: u) }
        f.navigate(to: dir)
        try? await Task.sleep(for: .seconds(1.5))
        f.openedForTests = []
        f.editLocallyForTests(file)
        try? await Task.sleep(for: .seconds(2))
        guard let local = EditSync.shared.localCopyForTests(t.value, file) else { log("no local copy"); NSApp.terminate(nil); return }
        log("1 opened: \(f.openedForTests.map { ($0 as NSString).lastPathComponent }) local=\((try? String(contentsOf: local, encoding: .utf8)) ?? "-") inEditing=\(local.path.contains("/Editing/"))")
        write(local, "v2 from mac")
        try? await Task.sleep(for: .seconds(4))
        let entry = BackgroundCommands.shared.entries.last
        log("2 saved here → server: \(await remote()) entry=\(entry?.kind.rawValue ?? "-") \(entry?.status.map(String.init) ?? "-")")

        var asked: [String] = []
        EditSync.shared.decide = { q in asked.append(q); return false }
        try? await Task.sleep(for: .seconds(1.1))       // a different mtime second on the server
        _ = await be.runScript(#"printf 'server change' > "$1""#, arguments: [file])
        write(local, "v3 from mac")
        try? await Task.sleep(for: .seconds(4))
        log("3 conflict, declined: server=\(await remote()) asked=\(asked)")
        EditSync.shared.decide = { q in asked.append(q); return true }
        write(local, "v4 from mac")
        try? await Task.sleep(for: .seconds(4))
        log("4 conflict, overwrite: server=\(await remote()) asked=\(asked.count)")

        // Changed on the server only: opening again fetches it.
        try? await Task.sleep(for: .seconds(1.1))
        _ = await be.runScript(#"printf 'v5 server' > "$1""#, arguments: [file])
        f.editLocallyForTests(file)
        try? await Task.sleep(for: .seconds(2))
        log("5 reopen after a server change: local=\((try? String(contentsOf: local, encoding: .utf8)) ?? "-")")
        EditSync.shared.decide = nil

        // A rule with "保存后上传": double-click goes the same way.
        var p = AppContext.shared.settings.preferences
        p.openRules = [OpenRule(suffix: "md", action: .defaultApp, syncBack: true), OpenRule(suffix: "pdf", action: .app("/System/Applications/Preview.app")),
                       OpenRule(suffix: "log", action: .editor)]
        AppContext.shared.updatePreferences(p)
        _ = await be.runScript(#"printf r > "$1/rule.md""#, arguments: [dir])
        f.navigate(to: dir)
        try? await Task.sleep(for: .seconds(1.5))
        f.openedForTests = []
        f.openForTests(dir + "/rule.md")
        try? await Task.sleep(for: .seconds(2))
        log("6 rule md (sync): opened=\(f.openedForTests.map { $0.contains("/Editing/") ? "Editing/…/" + ($0 as NSString).lastPathComponent : $0 })")
        _ = await be.runScript(#"rm -rf -- "$1""#, arguments: [dir])
        centerForTests.closeTab(r.id)

        (NSApp.delegate as? AppDelegate)?.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(600))
        if let pw = (NSApp.delegate as? AppDelegate)?.preferencesForTests?.window {
            pw.level = .floating
            pw.setFrameTopLeftPoint(NSPoint(x: 120, y: screen.frame.height - 60))
            (NSApp.delegate as? AppDelegate)?.preferencesForTests?.select(.files)
            OpenRulesEditor.present(in: pw)
            try? await Task.sleep(for: .milliseconds(600))
            log("7 screenshot")
            try? await Task.sleep(for: .seconds(3))
        }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest whereAmI -selfTestRoot <dir>`: an MCP request piped into `CarTerm --mcp` in
    /// local tab A while tab B is in front; the reply must name tab A (§14.2). Quits after.
    func selfTestWhereAmI() async {
        func log(_ s: String) { appLog.info("SELFTEST whereAmI: \(s, privacy: .public)") }
        guard let root = UserDefaults.standard.string(forKey: "selfTestRoot"), let exe = Bundle.main.executablePath else { NSApp.terminate(nil); return }
        window?.level = .floating
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let a = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        let b = centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        let out = root + "/a.json"
        let r1 = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#
        let r2 = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"where_am_i","arguments":{}}}"#
        _ = a.typeInTerminal("cd \(SSHCommandLine.shellQuote(root)) && { printf '%s\\n' '\(r1)' '\(r2)'; sleep 2; } | \(SSHCommandLine.shellQuote(exe)) --mcp > a.json",
                             pressReturn: true, focus: false)
        for _ in 0..<40 { if FileManager.default.fileExists(atPath: out), ((try? String(contentsOfFile: out, encoding: .utf8)) ?? "").contains("\"id\":2") { break }; try? await Task.sleep(for: .milliseconds(250)) }
        let text = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
        log("tabs: A=\(a.id.uuidString.prefix(8)) B=\(b.id.uuidString.prefix(8)) active=\(centerForTests.active?.id.uuidString.prefix(8) ?? "-")")
        for line in text.split(separator: "\n") {
            guard let v = JSONValue.parse(String(line)) else { continue }
            if let ins = v["result"]?["instructions"]?.string { log("instructions: \(ins.prefix(80))…") }
            if case .array(let items)? = v["result"]?["content"], let t = items.first?["text"]?.string {
                log("reply: \(t.replacingOccurrences(of: "\n", with: " ⏎ "))")
            }
        }
        centerForTests.closeTab(b.id)
        centerForTests.closeTab(a.id)
        try? FileManager.default.removeItem(atPath: root)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest plusButton [-selfTestRemote <alias>]`: the tab bar's "+" opens at the end of
    /// its own group, and its menu lists the devices (§13). Quits after.
    func selfTestPlusButton() async {
        func log(_ s: String) { appLog.info("SELFTEST plus: \(s, privacy: .public)") }
        window?.level = .floating
        let c = centerForTests
        func ids(_ g: TabGroup) -> String { g.sessions.map { String($0.id.uuidString.prefix(4)) + ($0.id == g.activeID ? "*" : "") }.joined(separator: " ") }
        while c.sessions.count < 3 { c.openTab(nil); try? await Task.sleep(for: .milliseconds(600)) }
        let g1 = c.groupsForTests[0]
        c.select(g1.sessions[0].id)                          // the first tab active
        let before = ids(g1)
        g1.bar.onNew?()
        try? await Task.sleep(for: .seconds(1))
        log("1 one group, first tab active: before=[\(before)] after=[\(ids(g1))] newIsLast=\(g1.sessions.last?.id == g1.activeID)")

        c.split(nil, .right)
        try? await Task.sleep(for: .seconds(1.5))
        guard c.groupsForTests.count == 2 else { log("no split"); NSApp.terminate(nil); return }
        let g2 = c.groupsForTests.first { $0 !== g1 }!
        c.select(g1.sessions[0].id)                          // focus back on the left group
        let (n1, n2) = (g1.sessions.count, g2.sessions.count)
        g2.bar.onNew?()
        try? await Task.sleep(for: .seconds(1))
        log("2 '+' of the right group while the left is focused: left \(n1)→\(g1.sessions.count), right \(n2)→\(g2.sessions.count) newIsLastOfRight=\(g2.sessions.last?.id == g2.activeID)")

        let bar = g2.bar
        if let menu = bar.plusMenuForTests {
            bar.menuNeedsUpdate(menu)
            let items = menu.items.map { $0.isSeparatorItem ? "—" : ($0.state == .on ? "✓" : "") + $0.title + ($0.subtitle.map { " (\($0))" } ?? "") }
            log("3 menu: \(items.joined(separator: " | "))")
            if let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let item = menu.items.first(where: { $0.title == name }) {
                let n = g2.sessions.count
                if let a = item.action { NSApp.sendAction(a, to: item.target, from: item) }
                try? await Task.sleep(for: .seconds(2))
                log("4 chose \(name): right \(n)→\(g2.sessions.count) lastHost=\(g2.sessions.last?.target?.value ?? "本机") isActive=\(g2.sessions.last?.id == g2.activeID)")
            }
        }
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest screenshots -demo YES -demoHome <dir> -selfTestOut <dir>`: stages each README
    /// scene in demo mode (technical-design.md §9.7) and waits for Scripts/dev/screenshots.sh to
    /// capture it: `scene.env` names the scene and what to capture, `ack-<n>` says it is done.
    func selfTestScreenshots() async {
        func log(_ s: String) { appLog.info("SELFTEST screenshots: \(s, privacy: .public)") }
        guard DemoMode.isOn, let out = UserDefaults.standard.string(forKey: "selfTestOut"),
              let w = window, let primary = NSScreen.screens.first else { log("needs -demo and -selfTestOut"); NSApp.terminate(nil); return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        let frame = NSRect(x: 60, y: primary.frame.height - 40 - 800, width: 1280, height: 800)
        var placed = frame
        func place(_ r: NSRect) { placed = r; w.setFrame(r, display: true) }
        place(frame)
        w.level = .floating
        if !UserDefaults.standard.bool(forKey: "selfTestNoActivate") { NSApp.activate() } else { w.orderFrontRegardless() }
        var n = 0
        // `-selfTestOnly a,b`: only these scenes are staged and taken (a retake of some pictures).
        let only = UserDefaults.standard.string(forKey: "selfTestOnly").map { Set($0.split(separator: ",").map(String.init)) }
        func want(_ names: String...) -> Bool { only.map { o in names.contains { o.contains($0) } } ?? true }
        func rectText(_ r: NSRect) -> String { "\(Int(r.minX)),\(Int(primary.frame.height - r.maxY)),\(Int(r.width)),\(Int(r.height))" }
        /// Writes the scene, then waits for the capture (or opens `menu` until it is taken).
        /// `window`: another window than the main one, captured by itself.
        func shoot(_ name: String, area: NSRect? = nil, menu: (NSMenu, NSPoint, NSView)? = nil, window: NSWindow? = nil) async {
            guard want(name) else { return }
            n += 1
            let k = n
            try? await Task.sleep(for: .milliseconds(700))      // let drawing settle
            // Something else (a tiling window manager) may have given the window another size.
            for _ in 0..<5 where w.frame != placed {
                log("\(name): the window was at \(w.frame), put back to \(placed)")
                w.setFrame(placed, display: true)
                try? await Task.sleep(for: .milliseconds(700))
            }
            if w.frame != placed { log("\(name): WRONG SIZE \(w.frame)") }
            let mode = area == nil && menu == nil ? "window" : "rect"
            let env = "n=\(k)\nname=\(name)\nmode=\(mode)\nwid=\((window ?? w).windowNumber)\nrect=\(rectText(area ?? w.frame))\n"
            try? env.write(toFile: out + "/scene.tmp", atomically: true, encoding: .utf8)
            try? fm.moveItem(atPath: out + "/scene.tmp", toPath: out + "/scene.env")
            log("scene \(k) \(name)")
            let ack = out + "/ack-\(k)"
            if let (m, at, view) = menu {
                // The menu runs its own event loop; a timer in that loop closes it once taken.
                let t = Timer(timeInterval: 0.1, repeats: true) { t in
                    if fm.fileExists(atPath: ack) { m.cancelTracking(); t.invalidate() }
                }
                RunLoop.main.add(t, forMode: .common)
                m.popUp(positioning: nil, at: at, in: view)
                t.invalidate()
            }
            for _ in 0..<300 where !fm.fileExists(atPath: ack) { try? await Task.sleep(for: .milliseconds(100)) }
            try? fm.removeItem(atPath: out + "/scene.env")
        }

        // First, the window as a plain terminal: no panels on any side, no timestamp column,
        // a local shell at work in a project (the README's opening picture).
        if zoomed != nil { setZoom(nil) }
        var prefs = AppContext.shared.settings.preferences
        if want("plain") {
        if !filesForTests.view.isHidden { toggleFilesPanel(nil) }
        if !sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
        centerForTests.setDockHidden(true)
        setZoom(.terminal)
        prefs.showLineGutter = false
        AppContext.shared.updatePreferences(prefs)
        let small = NSRect(x: 60, y: primary.frame.height - 40 - 600, width: 1000, height: 600)
        place(small)
        openLocal()
        try? await Task.sleep(for: .seconds(2.5))
        if let local = centerForTests.active {
            _ = local.typeInTerminal("clear", pressReturn: true, focus: true)
            try? await Task.sleep(for: .milliseconds(600))
            for line in ["git log --oneline -5", "git diff --stat HEAD~2", "ls", "wc -l src/*.tsx"] {
                // A key at a time, as someone types: the shell's echo then arrives a character
                // at a time and is coloured as it would be for them (a burst is echoed in
                // pieces, and a piece that ends inside `--oneline` leaves the word half coloured).
                for ch in line {
                    _ = local.typeInTerminal(String(ch), pressReturn: false, focus: true)
                    try? await Task.sleep(for: .milliseconds(25))
                }
                _ = local.typeInTerminal("", pressReturn: true, focus: true)
                try? await Task.sleep(for: .milliseconds(900))
            }
            try? await Task.sleep(for: .seconds(1))
            let rows = (0..<30).compactMap { local.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty }
            log("text plain: tab=\(local.tabTitle) status=\(centerForTests.statusForTests.leftTextForTests) ⏎ \(rows.joined(separator: " ⏎ "))")
            await shoot("plain")
            centerForTests.closeTab(local.id, quietly: true)
        }
        setZoom(nil)
        }
        prefs.showLineGutter = true
        AppContext.shared.updatePreferences(prefs)
        place(frame)
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        showSessionsForTests()
        centerForTests.setDockHidden(true)
        try? await Task.sleep(for: .milliseconds(600))

        // The demo host: the container the script started, at /srv/shop.
        AppContext.shared.refreshContainers()
        try? await Task.sleep(for: .seconds(2))
        guard let t = AppContext.shared.target(for: "docker:web-01") else { log("no web-01"); NSApp.terminate(nil); return }
        let f = filesForTests
        f.setFollowForTests(true)
        let s = centerForTests.openTab(t)
        for _ in 0..<150 where s.isConnected != true || f.isLocalForTests || f.service?.state != .ready { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(1.5))
        _ = s.typeInTerminal("cd /srv/shop && clear && ls -l && tail -n 8 logs/app.log", pressReturn: true, focus: true)
        try? await Task.sleep(for: .seconds(3))
        f.expandForTests("/srv/shop/app")
        try? await Task.sleep(for: .seconds(1))
        f.selectForTests("/srv/shop/app/main.py")
        // What the overview shows, as text: checked for personal data in a dry run.
        let rows = (0..<24).compactMap { s.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty }
        log("text terminal: \(rows.joined(separator: " ⏎ "))")
        log("text hosts: \(AppContext.shared.hostAliases()) local=\(DemoMode.localName) tab=\(s.tabTitle) files=\(f.displayNamesForTests)")
        await shoot("overview")

        // The command palette over it: pinyin initials in the Chinese interface.
        let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? true
        if want("palette") {
        CommandPalette.shared.show(in: self)
        try? await Task.sleep(for: .milliseconds(500))
        CommandPalette.shared.typeForTests(chinese ? "xj" : "new")
        try? await Task.sleep(for: .milliseconds(600))
        log("text palette: \(CommandPalette.shared.shownForTests.prefix(8).map { "\($0.title) | \($0.detail)" })")
        await shoot("palette", area: w.frame)
        CommandPalette.shared.toggle(in: self)
        try? await Task.sleep(for: .milliseconds(500))
        }

        // Split: a deployment running next to the shell (short lines on the left, which is narrow).
        // Without the sessions panel: two terminals with their timestamp columns need the width.
        if want("split") {
        if !sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
        _ = s.typeInTerminal("clear && cat config/settings.yaml requirements.txt", pressReturn: true, focus: true)
        try? await Task.sleep(for: .seconds(1.5))
        centerForTests.split(nil, .right)
        try? await Task.sleep(for: .seconds(2.5))
        if let right = centerForTests.active, right !== s {
            _ = right.typeInTerminal("cd /srv/shop && clear && ./deploy.sh", pressReturn: true, focus: true)
            try? await Task.sleep(for: .seconds(5))
            await shoot("split")
            centerForTests.closeTab(right.id, quietly: true)
            try? await Task.sleep(for: .seconds(1))
        }
        showSessionsForTests()
        centerForTests.select(s.id)
        try? await Task.sleep(for: .seconds(1))
        }

        // tmux (§15): the session the script prepared in the container. Its windows are tabs,
        // the first window's three panes share one tab. The sessions panel makes room.
        if want("tmux"), UserDefaults.standard.bool(forKey: "selfTestShotsTmux") {
            let c = centerForTests
            if !sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
            // Without the timestamp column: three panes side by side need the width.
            var plain = AppContext.shared.settings.preferences
            plain.showLineGutter = false
            AppContext.shared.updatePreferences(plain)
            attachTmux(session: "shop", on: t)
            for _ in 0..<125 where !(c.tmuxSessions.first?.state == .attached && (c.tmuxSessions.first?.windowCount ?? 0) >= 2) {
                try? await Task.sleep(for: .milliseconds(200))
            }
            if let tm = c.tmuxSessions.first, let tab = tm.allTabs.first(where: { $0.tmuxPanes.count == 3 }) {
                c.select(tab.id)
                for _ in 0..<50 where !tab.tmuxPanes.values.allSatisfy(\.tmuxGridMatches) { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(1.5))
                let panes = tab.tmuxPanes.sorted { $0.key < $1.key }.map(\.value)
                let lines = ["clear && ./deploy.sh", "clear && tail -f logs/worker.log", "clear && df -h /srv && ls -l"]
                // The left pane last: it is the one with the keyboard in the picture.
                for (pane, line) in zip(panes, lines).reversed() {
                    pane.focus()
                    try? await Task.sleep(for: .milliseconds(500))
                    _ = pane.typeInTerminal(line, pressReturn: true, focus: true)
                    try? await Task.sleep(for: .seconds(1))
                }
                try? await Task.sleep(for: .seconds(5))
                let text = panes.map { p in (0..<30).compactMap { p.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty }.joined(separator: " ⏎ ") }
                log("text tmux: tabs=\(c.sessions.map(\.tabTitle)) status=\(c.statusForTests.leftTextForTests) files=\(f.displayNamesForTests) panes=\(text)")
                await shoot("tmux")
                tm.detach()
                for _ in 0..<50 where !c.tmuxSessions.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(1))
                // The tab that ran tmux is back at the host's shell (§15.5): not needed here.
                for other in c.sessions where other !== s { c.closeTab(other.id, quietly: true) }
            } else {
                log("tmux: not attached; tabs \(c.sessions.map(\.tabTitle))")
            }
            plain.showLineGutter = true
            AppContext.shared.updatePreferences(plain)
            showSessionsForTests()
            c.select(s.id)
            try? await Task.sleep(for: .seconds(1))
        }

        // The files panel's context menu on a file: a taller window, a row near the top, so the
        // whole (long) menu is inside what is captured.
        if want("files-menu") {
        _ = s.typeInTerminal("clear && ls -l && tail -n 8 logs/app.log", pressReturn: true, focus: true)
        f.navigate(to: "/srv/shop")
        try? await Task.sleep(for: .seconds(1))
        f.expandForTests("/srv/shop/app")
        try? await Task.sleep(for: .seconds(1))
        f.selectForTests("/srv/shop/app/main.py")
        let tall = NSRect(x: frame.minX, y: primary.frame.height - 40 - 1000, width: frame.width, height: 1000)
        place(tall)
        try? await Task.sleep(for: .milliseconds(600))
        let o = f.outlineForTests
        if let menu = o.menu, o.selectedRow >= 0 {
            let r = o.rect(ofRow: o.selectedRow)
            await shoot("files-menu", menu: (menu, NSPoint(x: r.minX + 140, y: r.maxY), o))
        }
        place(frame)
        try? await Task.sleep(for: .milliseconds(600))
        }

        // Search in the folder.
        if want("files-search") {
        await f.search("py", in: "/srv/shop")
        await shoot("files-search")
        f.leaveSearchForTests()
        try? await Task.sleep(for: .seconds(1))
        }

        // Quick Look on an image.
        if want("quick-look") {
        f.navigate(to: "/srv/shop/app/static")
        try? await Task.sleep(for: .seconds(1.5))
        f.selectForTests("/srv/shop/app/static/logo.png")
        f.togglePreviewForTests()
        try? await Task.sleep(for: .seconds(2.5))
        if QLPreviewPanel.sharedPreviewPanelExists(), let ql = QLPreviewPanel.shared() {
            ql.setFrame(NSRect(x: frame.minX + 560, y: frame.minY + 160, width: 520, height: 520), display: true)
            await shoot("quick-look", area: frame)
            ql.orderOut(nil)
        }
        f.navigate(to: "/srv/shop")
        try? await Task.sleep(for: .seconds(1))
        }

        // The tab bar's "+" menu.
        if let g = centerForTests.groupsForTests.first, let m = g.bar.plusMenuForTests {
            let p = g.bar.plusFrameForTests
            await shoot("new-tab-menu", menu: (m, NSPoint(x: p.minX, y: p.minY), g.bar))
        }

        // The bottom panel: sender with quick commands and a draft, then history.
        if want("sender", "history") {
        centerForTests.showDock(.sender)
        centerForTests.dock.sender.setTextForTests("uptime\ndf -h /srv\ntail -n 3 /srv/shop/logs/app.log")
        try? await Task.sleep(for: .seconds(1))
        await shoot("sender")
        centerForTests.showDock(.history)
        try? await Task.sleep(for: .seconds(2.5))
        await shoot("history")
        centerForTests.setDockHidden(true)
        }

        // Settings with the open-with rules, and the shortcuts (§16.2).
        if want("settings-open-rules", "settings-shortcuts") {
            await settingsScenes(at: NSPoint(x: frame.minX + 280, y: primary.frame.height - 60)) { name, pw in
                if pw.sheetParent != nil { await shoot(name, window: pw) } else { await shoot(name, area: pw.frame, window: pw) }
            }
        }

        // The overview again in the light theme.
        if want("overview-light") {
        var p = AppContext.shared.settings.preferences
        p.themeID = "carterm-light"
        AppContext.shared.updatePreferences(p)
        if UserDefaults.standard.bool(forKey: "selfTestNoActivate") { w.orderFrontRegardless() } else { w.makeKeyAndOrderFront(nil) }
        if !UserDefaults.standard.bool(forKey: "selfTestNoActivate") { NSApp.activate() }
        try? await Task.sleep(for: .seconds(1.5))
        f.expandForTests("/srv/shop/app")
        f.selectForTests("/srv/shop/app/main.py")
        await shoot("overview-light")
        }

        try? "done".write(toFile: out + "/done", atomically: true, encoding: .utf8)
        centerForTests.closeTab(s.id)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest appearance -demo YES -demoHome <dir>`: the settings window follows carTerm's
    /// theme, not only the system's (§4.4). Uses demo mode's own settings. Logs; quits after.
    func selfTestAppearance() async {
        func log(_ s: String) { appLog.info("SELFTEST appearance: \(s, privacy: .public)") }
        guard DemoMode.isOn, let primary = NSScreen.screens.first else { log("needs -demo"); NSApp.terminate(nil); return }
        (NSApp.delegate as? AppDelegate)?.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(800))
        guard let pw = (NSApp.delegate as? AppDelegate)?.preferencesForTests?.window else { log("no settings window"); NSApp.terminate(nil); return }
        (NSApp.delegate as? AppDelegate)?.preferencesForTests?.select(.look)
        pw.level = .floating
        pw.setFrameTopLeftPoint(NSPoint(x: 120, y: primary.frame.height - 60))
        func name(_ a: NSAppearance?) -> String { a?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light" }
        let system = name(NSAppearance.currentDrawing())
        for id in ["carterm-dark", "carterm-light", TerminalTheme.automaticID, "carterm-dark"] {
            var p = AppContext.shared.settings.preferences
            p.themeID = id
            AppContext.shared.updatePreferences(p)
            try? await Task.sleep(for: .milliseconds(700))
            log("theme=\(id): settings=\(name(pw.effectiveAppearance)) main=\(name(window?.effectiveAppearance)) palette=\(Palette.current.isDark ? "dark" : "light") app=\(NSApp.appearance.map { name($0) } ?? "nil (system)")")
        }
        log("system (at start, before any theme): \(system)")
        log("shoot wid=\(pw.windowNumber)")
        try? await Task.sleep(for: .seconds(3))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest connectionProxy -demo YES -demoHome <dir> -selfTestOut <dir>`: the 新建连接
    /// sheet's proxy rows (§5.10), one scene per state, captured from outside like
    /// `-selfTest screenshots` (`scene.env`, then `ack-<n>`). Never presses 连接 on a valid form.
    func selfTestConnectionProxy() async {
        func log(_ s: String) { appLog.info("SELFTEST connectionProxy: \(s, privacy: .public)") }
        guard DemoMode.isOn, let out = UserDefaults.standard.string(forKey: "selfTestOut"),
              let w = window, let primary = NSScreen.screens.first else { log("needs -demo and -selfTestOut"); NSApp.terminate(nil); return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        w.setFrame(NSRect(x: 60, y: primary.frame.height - 40 - 760, width: 900, height: 760), display: true)
        // Floating but never activated: the author may be typing elsewhere (2026-11-27 an
        // activated test window took their keystrokes into its fields).
        w.level = .floating
        w.orderFrontRegardless()
        var n = 0
        func shoot(_ name: String, menu: NSPopUpButton? = nil) async {
            n += 1
            let k = n
            try? await Task.sleep(for: .milliseconds(700))
            let r = w.frame
            let rect = "\(Int(r.minX)),\(Int(primary.frame.height - r.maxY)),\(Int(r.width)),\(Int(r.height))"
            try? "n=\(k)\nname=\(name)\nmode=rect\nwid=\(w.windowNumber)\nrect=\(rect)\n".write(toFile: out + "/scene.tmp", atomically: true, encoding: .utf8)
            try? fm.moveItem(atPath: out + "/scene.tmp", toPath: out + "/scene.env")
            log("scene \(k) \(name): \(MachineSettings.currentForTests?.stateForTests ?? "no sheet")")
            let ack = out + "/ack-\(k)"
            if let b = menu, let m = b.menu {
                // The menu tracks in its own loop; a timer there closes it once captured.
                let t = Timer(timeInterval: 0.1, repeats: true) { t in
                    if fm.fileExists(atPath: ack) { m.cancelTracking(); t.invalidate() }
                }
                RunLoop.main.add(t, forMode: .common)
                m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 2), in: b)
                t.invalidate()
            }
            for _ in 0..<300 where !fm.fileExists(atPath: ack) { try? await Task.sleep(for: .milliseconds(100)) }
            try? fm.removeItem(atPath: out + "/scene.env")
        }
        // Two connections in demo mode's own settings, for the jump picker.
        let settings = AppContext.shared.settings
        settings.saveHost(SavedHost(name: "bastion", hostName: "bastion.example.com", user: "ops", port: 2200, identityFile: "~/.ssh/id_ops"))
        settings.saveHost(SavedHost(name: "dc-gate", hostName: "10.0.0.5", user: "admin", proxyJump: "bastion"))
        MachineSettings.presentNew(in: w, prefill: SavedHost(hostName: "db-01.internal", user: "postgres")) { _ in }
        try? await Task.sleep(for: .milliseconds(600))
        guard let s0 = MachineSettings.currentForTests else { log("no sheet"); NSApp.terminate(nil); return }
        await shoot("jump-picker", menu: s0.jumpPickerForTests)
        s0.pickJumpForTests("dc-gate")
        await shoot("jump-picked")
        s0.setFieldsForTests(jump: "postgres@db-01.internal")
        s0.pressOKForTests()
        await shoot("jump-loop")
        s0.cancelForTests()
        try? await Task.sleep(for: .milliseconds(600))
        log("target db via dc-gate: \((try? SavedHost(name: "db", hostName: "db-01.internal", proxyJump: "dc-gate").target(savedHosts: settings.savedHosts))?.options.last ?? "nil")")
        MachineSettings.presentNew(in: w, prefill: SavedHost(hostName: "db-01.internal", user: "postgres", proxyJump: "ops@bastion.example.com",
                                                          proxy: SSHProxy(.socks5, "127.0.0.1:7890"))) { _ in }
        try? await Task.sleep(for: .milliseconds(600))
        guard let s = MachineSettings.currentForTests else { log("no sheet"); NSApp.terminate(nil); return }
        await shoot("socks5-with-jump")
        s.setFieldsForTests(jump: "")
        s.setProxyForTests(.http, "proxy.corp.example:8080")
        await shoot("http")
        s.setProxyForTests(.http, "proxy.corp.example:80:80")
        s.pressOKForTests()
        await shoot("bad-address")
        s.setProxyForTests(.command, "cloudflared access ssh --hostname %h")
        s.pressOKForTests()
        await shoot("command-check")
        s.setProxyForTests(nil, "")
        await shoot("none")
        s.setFieldsForTests(host: #"ssh -o ProxyCommand="nc -X connect -x proxy.corp.example:8080 %h %p" -J ops@bastion me@my-vps"#)
        await shoot("pasted")
        s.cancelForTests()
        try? "".write(toFile: out + "/done", atomically: true, encoding: .utf8)
        log("done")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest language [-AppleLanguages (en)]`: which language each layer shows (§9.8).
    /// Logs; quits after.
    func selfTestLanguage() async {
        func log(_ s: String) { appLog.info("SELFTEST language: \(s, privacy: .public)") }
        try? await Task.sleep(for: .milliseconds(500))
        let menus = NSApp.mainMenu?.items.dropFirst().map(\.title).joined(separator: "|") ?? ""
        log("running=\(AppLanguage.running) chosen=\(AppLanguage.chosen) preferred=\(Bundle.main.preferredLocalizations)")
        log("menus=\(menus)")
        log("app=\(L("设置")) | \(L("有 \(1) 个会话仍在运行，退出后都会断开。")) | \(L("有 \(3) 个会话仍在运行，退出后都会断开。")) | \(L("在“\("dir")”中搜索“\("q")”：\(1) 个结果")) | \(L("在“\("dir")”中搜索“\("q")”：\(7) 个结果"))")
        log("pkg=\(SavedHost.Problem.missingHost.description) | \(SSHProxy(.socks5, "127.0.0.1:7890").summary) | \(PortForward.local(9999, 3000).summary)")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest dialogs -demo YES -demoHome <dir> -selfTestOut <dir> [-AppleLanguages (en)]`:
    /// the dialogs the README scenes miss, for layout checks in either language (§9.8). Never
    /// activates the app; each scene waits for `ack-<n>` like `-selfTest screenshots`.
    func selfTestDialogs() async {
        func log(_ s: String) { appLog.info("SELFTEST dialogs: \(s, privacy: .public)") }
        guard DemoMode.isOn, let out = UserDefaults.standard.string(forKey: "selfTestOut"),
              let w = window, let primary = NSScreen.screens.first else { log("needs -demo and -selfTestOut"); NSApp.terminate(nil); return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        w.setFrame(NSRect(x: 60, y: primary.frame.height - 40 - 760, width: 1000, height: 760), display: true)
        w.level = .floating
        w.orderFrontRegardless()
        var n = 0
        func shoot(_ name: String, _ target: NSWindow) async {
            n += 1
            try? await Task.sleep(for: .milliseconds(800))
            target.level = .floating
            target.orderFrontRegardless()
            let r = target.sheetParent?.frame ?? target.frame
            let rect = "\(Int(r.minX)),\(Int(primary.frame.height - r.maxY)),\(Int(r.width)),\(Int(r.height))"
            try? "n=\(n)\nname=\(name)\nmode=rect\nwid=\(target.windowNumber)\nrect=\(rect)\n".write(toFile: out + "/scene.tmp", atomically: true, encoding: .utf8)
            try? fm.moveItem(atPath: out + "/scene.tmp", toPath: out + "/scene.env")
            log("scene \(n) \(name)")
            for _ in 0..<300 where !fm.fileExists(atPath: out + "/ack-\(n)") { try? await Task.sleep(for: .milliseconds(100)) }
            try? fm.removeItem(atPath: out + "/scene.env")
        }
        func endSheet() { if let s = w.attachedSheet { w.endSheet(s) } }

        AppContext.shared.settings.saveHost(SavedHost(name: "bastion", hostName: "bastion.example.com", user: "ops", identityFile: "~/.ssh/id_ops"))
        MachineSettings.presentNew(in: w, prefill: SavedHost(hostName: "db-01.internal", user: "postgres", proxyJump: "bastion",
                                                          proxy: SSHProxy(.http, "proxy.corp.example:8080"))) { _ in }
        try? await Task.sleep(for: .milliseconds(500))
        if let s = w.attachedSheet { await shoot("connection", s) }
        MachineSettings.currentForTests?.cancelForTests()
        try? await Task.sleep(for: .milliseconds(500))

        MachineSettings.present("web-02", page: .start)
        try? await Task.sleep(for: .milliseconds(500))
        if let s = MachineSettings.windowForTests { await shoot("session-settings", s) }
        MachineSettings.endForTests()
        try? await Task.sleep(for: .milliseconds(500))

        if let t = AppContext.shared.target(for: "web-02") {
            ServerIntegrationWindow.present(for: t, in: w)
            try? await Task.sleep(for: .milliseconds(1500))
            if let s = w.attachedSheet { await shoot("server-integration", s) }
            else if let iw = NSApp.windows.first(where: { $0.title.hasPrefix(L("服务器集成")) }) { await shoot("server-integration", iw); iw.close() }
            endSheet()
        }
        try? await Task.sleep(for: .milliseconds(500))

        AgentSetupWindowController.show()
        try? await Task.sleep(for: .milliseconds(2500))
        if let aw = NSApp.windows.first(where: { $0.title == L("接入 agent") }) { await shoot("agents", aw); aw.close() }

        (NSApp.delegate as? AppDelegate)?.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(800))
        if let pw = (NSApp.delegate as? AppDelegate)?.preferencesForTests?.window {
            pw.setFrameTopLeftPoint(NSPoint(x: 60, y: primary.frame.height - 40))
            await shoot("settings", pw)
            pw.close()
        }
        try? "".write(toFile: out + "/done", atomically: true, encoding: .utf8)
        log("done")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest places -demo YES -demoHome <dir> -selfTestOut <dir>`: 收藏 and 最近 under the
    /// files tree (§6.4 收藏与最近) on this Mac, with invented hosts in 最近. Never activates the
    /// app; scenes are captured from outside (`scene.env`, `ack-<n>`). Collapsing is undone.
    func selfTestPlaces() async {
        func log(_ s: String) { appLog.info("SELFTEST places: \(s, privacy: .public)") }
        guard DemoMode.isOn, let home = DemoMode.home, let out = UserDefaults.standard.string(forKey: "selfTestOut"),
              let w = window, let primary = NSScreen.screens.first else { log("needs -demo"); NSApp.terminate(nil); return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        w.setFrame(NSRect(x: 60, y: primary.frame.height - 40 - 760, width: 1100, height: 760), display: true)
        w.level = .floating
        w.orderFrontRegardless()
        var n = 0
        func shoot(_ name: String) async {
            n += 1
            try? await Task.sleep(for: .milliseconds(800))
            let r = w.frame
            let rect = "\(Int(r.minX)),\(Int(primary.frame.height - r.maxY)),\(Int(r.width)),\(Int(r.height))"
            try? "n=\(n)\nname=\(name)\nmode=rect\nwid=\(w.windowNumber)\nrect=\(rect)\n".write(toFile: out + "/scene.tmp", atomically: true, encoding: .utf8)
            try? fm.moveItem(atPath: out + "/scene.tmp", toPath: out + "/scene.env")
            log("scene \(n) \(name)")
            for _ in 0..<300 where !fm.fileExists(atPath: out + "/ack-\(n)") { try? await Task.sleep(for: .milliseconds(100)) }
            try? fm.removeItem(atPath: out + "/scene.env")
        }
        // Demo settings only (their own defaults suite).
        let store = AppContext.shared.settings
        let local = SettingsStore.localBookmarksKey
        for d in ["projects/shop-web/src", "Downloads"] { try? fm.createDirectory(atPath: home + "/" + d, withIntermediateDirectories: true) }
        store.addBookmark(home + "/projects/shop-web", name: "网店前端", for: local)
        store.addBookmark(home + "/Downloads", for: local)
        let now = Date()
        for (host, path, times) in [(local, home + "/projects/shop-web", 3), ("web-02", "/srv/shop/releases", 4),
                                    ("docker:web-01", "/srv/shop", 2), ("db-prod", "/var/lib/postgresql/16/main", 1),
                                    ("gpu-box", "/home/ml/train/runs", 2), ("nas", "/volume1/backup", 1)] {
            for i in 0..<times { store.recordVisit(host: host, path: path, now: now - Double(60 * i)) }
        }
        centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        let p = filesForTests.places
        log("bookmarks=\(p.bookmarkTitlesForTests) recent=\(p.recentTitlesForTests)")
        await shoot("places")

        p.clickBookmarkForTests(0)
        try? await Task.sleep(for: .seconds(1))
        log("after bookmark: dir=\(filesForTests.currentDirForTests ?? "nil")")
        await shoot("bookmark-opened")

        // 最近 counts programs that are not everyday ones (§6.4): a few probes during each.
        func run(_ command: String) async {
            guard let s = centerForTests.followed else { return }
            _ = s.typeInTerminal(command, pressReturn: true)
            for _ in 0..<3 { try? await Task.sleep(for: .seconds(1)); s.probeActivity() }
            try? await Task.sleep(for: .seconds(2))
        }
        func scores() -> String {
            let now = Date()
            return store.recentDirectories(now: now).filter { $0.host == local }
                .map { "\(($0.path as NSString).lastPathComponent)=\(String(format: "%.2f", $0.score(at: now)))" }.joined(separator: " ")
        }
        log("before: \(scores())")
        try? "sleep 3\n".write(toFile: home + "/projects/shop-web/src/build.sh", atomically: true, encoding: .utf8)
        await run("cd ~/projects/shop-web/src && bash build.sh")
        log("after bash build.sh in src: \(scores())")
        await run("cd ~ && nice -n 5 caffeinate -t 3")
        log("after nice caffeinate at home: \(scores())")
        await run("cd ~/Downloads && ls && sleep 3")
        log("after ls and sleep in Downloads: \(scores())")

        let before = p.collapsedForTests
        p.toggleForTests(recent: false)
        log("collapsed=\(p.collapsedForTests)")
        await shoot("bookmarks-collapsed")
        p.toggleForTests(recent: false)
        log("restored collapse: \(p.collapsedForTests == before)")

        let tabs = centerForTests.sessions.count
        if let i = p.recentTitlesForTests.firstIndex(where: { $0.hasSuffix("/projects/shop-web") }) { p.clickRecentForTests(i) }
        try? await Task.sleep(for: .seconds(1))
        log("after recent: dir=\(filesForTests.currentDirForTests ?? "nil") tabs \(tabs)->\(centerForTests.sessions.count)")
        await shoot("recent-opened")
        try? "".write(toFile: out + "/done", atomically: true, encoding: .utf8)
        log("done")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest swipe -demo YES -demoHome <dir> [-selfTestOut <dir>]`: two-finger swipes
    /// between tabs (§13), with synthetic trackpad scroll events (phases and times set, one every
    /// 10 ms) fed to the window's scroll handler; a screenshot half way through one when
    /// -selfTestOut is given. Logs; quits after. Never activates the app.
    func selfTestSwipe() async {
        func log(_ s: String) { appLog.info("SELFTEST swipe: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let primary = NSScreen.screens.first else { log("needs -demo"); NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 60, y: primary.frame.height - 40 - 600, width: 1000, height: 600), display: true)
        w.level = .floating
        w.orderFrontRegardless()
        for (i, cmd) in ["echo FIRST TAB", "echo SECOND TAB", "echo THIRD TAB"].enumerated() {
            let s = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1.2))
            _ = s.typeInTerminal("clear; " + cmd + " \(i)", pressReturn: true)
        }
        try? await Task.sleep(for: .seconds(1))
        guard let g = centerForTests.groupsForTests.first else { NSApp.terminate(nil); return }
        func index() -> Int { g.sessions.firstIndex { $0.id == g.activeID } ?? -1 }
        let terminal = g.view.convert(NSPoint(x: g.view.bounds.midX, y: g.view.bounds.midY), to: nil)
        let files = filesForTests.view.convert(NSPoint(x: filesForTests.view.bounds.midX, y: 300), to: nil)
        var clock = ProcessInfo.processInfo.systemUptime

        /// CG scroll phases: began 1, changed 2, ended 4; momentum: begin 1, continue 2, end 3.
        /// `dx`, `dy`: the fingers' movement (right positive). Synthetic events are not flagged
        /// as inverted, i.e. natural scrolling off, where the deltas run against the fingers.
        func event(_ phase: Int64, momentum: Int64 = 0, dx: Int32, dy: Int32) -> NSEvent? {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -dy, wheel2: -dx, wheel3: 0) else { return nil }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            clock += 0.01
            cg.timestamp = CGEventTimestamp(clock * 1e9)
            return NSEvent(cgEvent: cg)
        }
        /// A gesture, then time for the slide to finish; returns how many events were let through.
        func gesture(_ moves: [(Int32, Int32)], at p: NSPoint, momentum: Int = 3, beforeLift: (() async -> Void)? = nil) async -> Int {
            var delivered = 0
            for (i, m) in moves.enumerated() {
                if let e = event(i == 0 ? 1 : 2, dx: m.0, dy: m.1), handleScroll(e, at: p) { delivered += 1 }
            }
            if let beforeLift { await beforeLift() }
            if let e = event(4, dx: 0, dy: 0), handleScroll(e, at: p) { delivered += 1 }
            for k in 0..<momentum {
                if let e = event(0, momentum: k == 0 ? 1 : 2, dx: 6, dy: 0), handleScroll(e, at: p) { delivered += 1 }
            }
            try? await Task.sleep(for: .milliseconds(500))
            return delivered
        }
        let fast = Array(repeating: (Int32(30), Int32(0)), count: 12)            // 360 pt, quickly
        let start = index()
        var a = await gesture(fast, at: terminal)
        log("swipe right on the terminal: tab \(start) -> \(index()), delivered \(a) of \(fast.count + 4)")
        a = await gesture(Array(repeating: (0, -12), count: 10), at: terminal)
        log("vertical scroll: tab stays \(index()), delivered \(a) of 14")
        a = await gesture(Array(repeating: (0, -10), count: 3) + Array(repeating: (-20, 0), count: 8), at: terminal)
        log("vertical then sideways: tab stays \(index()), delivered \(a) of 15")
        a = await gesture(Array(repeating: (-30, 0), count: 12), at: files)
        log("swipe on the files panel: tab stays \(index()), delivered \(a) of 16")
        // Short and slow (a pause before lifting): back to the same tab.
        _ = await gesture(Array(repeating: (8, 0), count: 6), at: terminal) { clock += 0.3 }
        log("short slow swipe: tab stays \(index())")
        // A short flick goes through.
        _ = await gesture(Array(repeating: (-12, 0), count: 5), at: terminal)
        log("short flick to the left: -> \(index())")
        _ = await gesture(fast, at: terminal)
        _ = await gesture(fast, at: terminal)
        log("at the first tab after two more: \(index())")
        _ = await gesture(fast, at: terminal)
        log("past the first tab: stays \(index())")
        // Half way, held: what it looks like.
        let out = UserDefaults.standard.string(forKey: "selfTestOut")
        _ = await gesture(Array(repeating: (-25, 0), count: 14), at: terminal) {
            let cur = g.active
            log("held half way: current offset=\(Int(cur?.view.frame.minX ?? 0)) neighbours shown=\(g.sessions.filter { !$0.view.isHidden }.count)")
            guard let out else { return }
            let fm = FileManager.default
            try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
            try? await Task.sleep(for: .milliseconds(400))
            let r = w.frame
            try? "n=1\nname=swipe-half\nmode=rect\nwid=\(w.windowNumber)\nrect=\(Int(r.minX)),\(Int(primary.frame.height - r.maxY)),\(Int(r.width)),\(Int(r.height))\n"
                .write(toFile: out + "/scene.tmp", atomically: true, encoding: .utf8)
            try? fm.moveItem(atPath: out + "/scene.tmp", toPath: out + "/scene.env")
            for _ in 0..<300 where !fm.fileExists(atPath: out + "/ack-1") { try? await Task.sleep(for: .milliseconds(100)) }
            try? fm.removeItem(atPath: out + "/scene.env")
            clock += 0.3                                            // held: no flick
        }
        log("after the held swipe (350 pt of \(Int(g.view.content.bounds.width))): -> \(index()), offsets back to \(g.sessions.map { Int($0.view.frame.minX) }), visible \(g.sessions.filter { !$0.view.isHidden }.count)")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest longcmd -demo YES -demoHome <dir>`: commands ending while carTerm is not the
    /// active app (§13 长命令结束通知). Never activates the app, so every tab is out of sight.
    /// Notifications are logged, not shown. Quits after.
    func selfTestLongCommand() async {
        func log(_ s: String) { appLog.info("SELFTEST longcmd: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window else { log("needs -demo"); NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        let store = AppContext.shared.settings
        let saved = store.preferences
        var p = saved
        p.notifyLongCommands = true
        p.longCommandSeconds = 2
        store.preferences = p
        log("app active=\(NSApp.isActive)")

        // 1. A local zsh (carTerm's integration: OSC 133 marks with exit code and duration).
        centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2.5))
        guard let a = centerForTests.followed else { NSApp.terminate(nil); return }
        log("tab seen=\(a.isSeen)")
        // The demo shell starts without carTerm's integration (env -i): load it, as a real
        // local zsh does (HostPTY: ZDOTDIR first, the user's restored from GHOSTTY_ZSH_ZDOTDIR).
        let integration = (Bundle.main.resourcePath ?? "") + "/ghostty/shell-integration/zsh"
        _ = a.typeInTerminal("exec env GHOSTTY_ZSH_ZDOTDIR=\"$ZDOTDIR\" ZDOTDIR='\(integration)' zsh -i", pressReturn: true)
        try? await Task.sleep(for: .seconds(2))
        _ = a.typeInTerminal("true", pressReturn: true)
        try? await Task.sleep(for: .seconds(1))
        log("marks after true: lastCommand=\(String(describing: a.lastCommand))")
        let typed = a.typeInTerminal("sleep 4; false", pressReturn: true)
        try? await Task.sleep(for: .seconds(6))
        log("typed=\(typed) lastCommand=\(String(describing: a.lastCommand)) screen=\((a.surfaceForTests?.visibleTextForTests ?? "").suffix(200).replacingOccurrences(of: "\n", with: "⏎"))")
        _ = a.typeInTerminal("sleep 1", pressReturn: true)          // below the threshold: nothing
        try? await Task.sleep(for: .seconds(3))

        // 2. No marks (bash without integration): samples see the program end.
        centerForTests.openTab(nil, remoteCommand: "/bin/bash --norc --noprofile", title: "bash")
        try? await Task.sleep(for: .seconds(2.5))
        guard let b = centerForTests.followed, b !== a else { NSApp.terminate(nil); return }
        _ = b.typeInTerminal("sudo -n true 2>/dev/null; sleep 7", pressReturn: true)
        try? await Task.sleep(for: .seconds(14))
        log("done")
        store.preferences = saved
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest clickrules -demo YES -demoHome <dir> -selfTestNoOpen YES -selfTestEditor /bin/cat
    /// [-selfTestRemote <alias> -selfTestRemoteDir <its folder, on this Mac>]`: ⌘-click on
    /// files goes by the rules for suffixes (§13 ⌘ 点击路径). Opening is recorded, not done.
    func selfTestClickRules() async {
        func log(_ s: String) { appLog.info("SELFTEST clickrules: \(s, privacy: .public)") }
        guard DemoMode.isOn, let home = DemoMode.home, UserDefaults.standard.bool(forKey: "selfTestNoOpen"), let w = window else { log("needs -demo, -selfTestNoOpen"); NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        func round(_ tab: SessionViewController, _ dir: String, _ cd: String) async {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (name, d) in ["README.md": Data("# hi\n".utf8), "main.c": Data("int x;\n".utf8), "shot.png": Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]),
                              "报告.pdf": Data("%PDF-1.4".utf8), "a.zip": Data([0x50, 0x4B, 3, 4, 0]), "tool": Data([0xCF, 0xFA, 0xED, 0xFE, 0])] {
                try? d.write(to: URL(fileURLWithPath: dir + "/" + name))
            }
            guard let surface = tab.surfaceForTests else { return log("no terminal") }
            _ = tab.typeInTerminal("cd \(cd) && clear && printf 'see README.md:3 and\\n main.c:1: error\\n shot.png\\n 报告.pdf\\n a.zip\\n tool\\n'", pressReturn: true)
            try? await Task.sleep(for: .seconds(2))
            func click(_ needle: String) async {
                FileOpener.openedForTests = []
                let before = Set(centerForTests.sessions.map(\.id))
                guard let (y, text) = (0..<surface.rowMetrics.rows).lazy.map({ ($0, surface.visibleRow($0)) }).first(where: { $1.contains(needle) && !$1.contains("printf") }),
                      let r = text.range(of: needle) else { return log("\(needle): not on screen") }
                let col = text[..<r.lowerBound].reduce(0) { $0 + ($1.unicodeScalars.first!.value >= 0x2E80 ? 2 : 1) }
                let p = surface.view.convert(surface.pointForTests(row: y, column: col + 1), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSEvent.mouseEvent(with: type, location: p, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(w.sendEvent)
                }
                try? await Task.sleep(for: .seconds(tab.isLocal ? 1 : 2))
                let new = centerForTests.sessions.first { !before.contains($0.id) }
                log("  \(needle) -> app \(FileOpener.openedForTests.map { $0.replacingOccurrences(of: home, with: "~").replacingOccurrences(of: NSHomeDirectory(), with: "(real home)") }), editor \(new?.editingFile.map { ($0 as NSString).lastPathComponent } ?? "-"), panel \(filesForTests.selectedPathsForTests.map { ($0 as NSString).lastPathComponent })")
                if let new { centerForTests.closeTab(new.id) }
                centerForTests.select(tab.id)
                try? await Task.sleep(for: .milliseconds(300))
            }
            func rules(_ r: [OpenRule]) { var p = AppContext.shared.settings.preferences; p.openRules = r; AppContext.shared.updatePreferences(p) }
            rules([])
            log("\(tab.displayName), no rules")
            for n in ["README.md", "main.c", "shot.png", "报告", "a.zip", "tool"] { await click(n) }
            let code = "/Applications/Visual Studio Code.app"
            rules([OpenRule(suffix: "md", action: .defaultApp, syncBack: true), OpenRule(suffix: "c", action: .app(FileManager.default.fileExists(atPath: code) ? code : "/System/Applications/TextEdit.app")),
                   OpenRule(suffix: "zip", action: .defaultApp), OpenRule(suffix: "png", action: .editor)])
            log("\(tab.displayName), md, c, zip in apps, png in the editor")
            for n in ["README.md", "main.c", "shot.png", "a.zip"] { await click(n) }
            if tab.isLocal {
                FileOpener.openedForTests = []
                openOnThisMac(ClickedPath(path: dir + "/README.md", isDirectory: false, isBinary: false))
                log("the dock's shell: \(FileOpener.openedForTests.count)")
            }
            filesForTests.openedForTests = []
            filesForTests.navigate(to: tab.isLocal ? dir : cd)
            try? await Task.sleep(for: .seconds(1.5))
            for n in filesForTests.outlineRoots where n.name == "README.md" { filesForTests.openForTests(n.path) }
            try? await Task.sleep(for: .seconds(1.5))
            log("  double click in the panel -> \(filesForTests.openedForTests.map { ($0 as NSString).lastPathComponent })")
        }
        centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        if let t = centerForTests.active { await round(t, home + "/clicks", "~/clicks") }
        if let name = UserDefaults.standard.string(forKey: "selfTestRemote"), let dir = UserDefaults.standard.string(forKey: "selfTestRemoteDir"), let t = AppContext.shared.target(for: name) {
            let tab = centerForTests.openTab(t)
            for _ in 0..<50 where tab.isConnected != true { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(2))
            await round(tab, dir, dir)
        }
        log("done")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest cmdclick -demo YES -demoHome <dir>`: ⌘-click on paths and URLs in terminal
    /// output (§13 ⌘ 点击路径), with mouse events sent through the window. Never activates
    /// the app; URLs are logged, not opened. Quits after.
    func selfTestCommandClick() async {
        func log(_ s: String) { appLog.info("SELFTEST cmdclick: \(s, privacy: .public)") }
        guard DemoMode.isOn, let home = DemoMode.home, let w = window else { log("needs -demo"); NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        let fm = FileManager.default
        let proj = home + "/proj"
        try? fm.createDirectory(atPath: proj + "/src", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: proj + "/docs", withIntermediateDirectories: true)
        try? (1...60).map { "line \($0)" }.joined(separator: "\n").write(toFile: proj + "/src/main.c", atomically: true, encoding: .utf8)
        try? Data([0, 1, 2, 0xff, 0, 7]).write(to: URL(fileURLWithPath: proj + "/img.bin"))
        centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2.5))
        guard let a = centerForTests.followed, let surface = a.surfaceForTests else { NSApp.terminate(nil); return }
        _ = a.typeInTerminal("cd ~/proj && clear && printf 'src/main.c:42:5: error: x\\n  see docs here\\n错误：img.bin 不对\\nhttps://example.com/x?a=1\\n'", pressReturn: true)
        try? await Task.sleep(for: .seconds(1.5))
        func find(_ needle: String) -> (row: Int, column: Int)? {
            for y in 0..<surface.rowMetrics.rows {
                let text = surface.visibleRow(y)
                guard let r = text.range(of: needle), !text.contains("printf") else { continue }
                return (y, text[..<r.lowerBound].reduce(0) { $0 + ($1.unicodeScalars.first!.value >= 0x2E80 ? 2 : 1) })
            }
            return nil
        }
        func click(_ needle: String, offset: Int = 1) async {
            guard let (row, col) = find(needle) else { log("\(needle): not on screen"); return }
            let p = surface.view.convert(surface.pointForTests(row: row, column: col + offset), to: nil)
            let t = ProcessInfo.processInfo.systemUptime
            for (type, dt) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.05)] {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: .command, timestamp: t + dt,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    w.sendEvent(e)
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        let tabs = centerForTests.sessions.count
        await click("main.c")
        let editor = centerForTests.sessions.last
        log("main.c:42 -> tabs \(tabs) -> \(centerForTests.sessions.count), editing=\(editor?.editingFile ?? "-") command ends with 42: \(editor?.remoteCommandOverride?.hasSuffix(" 42") == true)")
        if let editor, editor !== a { centerForTests.closeTab(editor.id) }
        centerForTests.select(a.id)
        try? await Task.sleep(for: .seconds(1))
        await click("docs")
        log("docs -> files panel shown=\(!filesForTests.view.isHidden) dir=\(filesForTests.currentDirForTests ?? "-")")
        await click("img.bin")
        log("img.bin -> dir=\(filesForTests.currentDirForTests ?? "-") selected=\(filesForTests.selectedPathsForTests)")
        await click("example")
        await click("error")                                   // not a path: nothing
        log("tabs at the end: \(centerForTests.sessions.count)")

        // A program that has the mouse, as Claude Code and tmux do: the click is carTerm's.
        let long = proj + "/" + String(repeating: "long", count: 30)
        try? fm.createDirectory(atPath: long, withIntermediateDirectories: true)
        let cut = surface.gridSizeForTests.split(separator: "x").first.flatMap { Int($0) } ?? 80
        let one = String(long.prefix(cut - 2)), two = String(long.dropFirst(cut - 2))
        let script = "#!/bin/sh\nprintf '\\033[?1049h\\033[?1002h\\033[?1006h\\033[H写在docs/里了\\r\\nno/such.txt\\r\\n\(one)\\r\\n  \(two)x\\r\\n'\nhead -1 > seen1\nhead -1 > seen2\n"
        try? script.replacingOccurrences(of: two + "x", with: two).write(toFile: proj + "/grab.sh", atomically: true, encoding: .utf8)
        _ = a.typeInTerminal("clear; sh grab.sh", pressReturn: true)
        try? await Task.sleep(for: .seconds(1))
        log("captured: \(a.isMouseCaptured)")
        await click("docs")
        log("captured docs -> dir=\(filesForTests.currentDirForTests ?? "-")")
        await click("such")
        log("captured missing -> not found shown=\(a.notFoundShownForTests)")
        // ⌘ held over a path: underlined, with the notice below still up.
        if let (row, col) = find("such"), let dir = UserDefaults.standard.string(forKey: "selfTestControlDir") {
            let p = surface.view.convert(surface.pointForTests(row: row, column: col), to: nil)
            if let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { surface.view.mouseMoved(with: e) }
            try? await Task.sleep(for: .milliseconds(200))
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "hover \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !fm.fileExists(atPath: dir + "/tmux-ack-hover") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        if !two.isEmpty { await click(String(two.prefix(8))); log("wrapped -> \(filesForTests.currentDirForTests == long)") }
        func reported(_ f: String) -> String { ((try? String(contentsOfFile: proj + "/" + f, encoding: .utf8)) ?? "no file").debugDescription }
        surface.typeText("", pressReturn: true)
        try? await Task.sleep(for: .seconds(0.5))
        log("program got from the ⌘-clicks: \(reported("seen1"))")
        if let (row, col) = find("such") {
            let p = surface.view.convert(surface.pointForTests(row: row, column: col), to: nil)
            for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    // To the view: a window that is not key keeps a plain click to itself.
                    switch type {
                    case .mouseMoved: surface.view.mouseMoved(with: e)
                    case .leftMouseDown: surface.view.mouseDown(with: e)
                    default: surface.view.mouseUp(with: e)
                    }
                }
            }
            try? await Task.sleep(for: .seconds(0.5))
            surface.typeText("", pressReturn: true)           // ends grab.sh
            try? await Task.sleep(for: .seconds(0.5))
            log("program got from a plain click: \(reported("seen2"))")
        }

        // tmux in the tab (its own server, gone at the end), the pane in another directory.
        if let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first(where: fm.isExecutableFile) {
            _ = a.typeInTerminal("printf '\\033[?1002l\\033[?1049l'; cd /; env -u TMUX \(tmux) -L carterm-cmdclick -f /dev/null new -c '\(proj)' 'printf \"src/main.c here\"; exec cat' \\; set mouse on", pressReturn: true)
            try? await Task.sleep(for: .seconds(1.5))
            log("tmux captured: \(a.isMouseCaptured), tab directory \(a.currentDirectory ?? "-")")
            await click("main.c")
            log("tmux main.c -> editing=\(centerForTests.sessions.last?.editingFile ?? "-")")
            _ = await TimedProcess.run(tmux, ["-L", "carterm-cmdclick", "kill-server"], timeout: 3)
        }
        NSApp.terminate(nil)
    }
}

extension AppDelegate {
    /// `-selfTest restore -selfTestRestorePhase save|check -demo YES -demoHome <dir>` (§13 恢复
    /// 窗口和标签). save: splits, tabs in different folders and an editor tab, then quit (which
    /// saves). check: what the launch reopened. Demo settings only; never activates the app.
    func selfTestRestore() async {
        func log(_ s: String) { appLog.info("SELFTEST restore: \(s, privacy: .public)") }
        guard DemoMode.isOn, let home = DemoMode.home, let wc = windowControllers.last else { log("needs -demo"); NSApp.terminate(nil); return }
        wc.window?.orderFrontRegardless()
        let c = wc.centerForTests
        func describe() -> String {
            c.groupsForTests.enumerated().map { gi, g in
                "group \(gi): " + g.sessions.map { s in
                    let dir = (s.editingFile ?? s.currentDirectory ?? "?").replacingOccurrences(of: home, with: "~")
                    return (s.id == g.activeID ? "*" : "") + (s.isLocal ? "local" : s.displayName) + (s.editingFile != nil ? " edit " : " ") + dir
                }.joined(separator: ", ")
            }.joined(separator: " | ")
        }
        let phase = UserDefaults.standard.string(forKey: "selfTestRestorePhase") ?? ""
        if phase == "save" {
            let fm = FileManager.default
            for d in ["proj/src", "proj/docs"] { try? fm.createDirectory(atPath: home + "/" + d, withIntermediateDirectories: true) }
            try? "hello\n".write(toFile: home + "/proj/notes.txt", atomically: true, encoding: .utf8)
            if c.sessions.isEmpty { c.openTab(nil) }
            try? await Task.sleep(for: .seconds(2))
            guard let a = c.followed else { NSApp.terminate(nil); return }
            _ = a.typeInTerminal("cd ~/proj/src", pressReturn: true)
            c.split(a.id, .right)
            try? await Task.sleep(for: .seconds(2))
            if let b = c.followed, b !== a { _ = b.typeInTerminal("cd ~/proj/docs", pressReturn: true) }
            let cc = c.openTab(nil)
            try? await Task.sleep(for: .seconds(2))
            _ = cc.typeInTerminal("cd /tmp", pressReturn: true)
            c.select(a.id)
            let file = home + "/proj/notes.txt"
            c.openTab(nil, remoteCommand: RemoteEditor.localCommand(for: file), title: "✎ notes.txt", editing: file)
            // The new editor's terminal takes the keyboard when it starts; choose after that.
            try? await Task.sleep(for: .seconds(2))
            c.select(cc.id)
            try? await Task.sleep(for: .seconds(1))
            log("before quit: \(describe())")
            log("layout: \(String(describing: wc.savedWindow?.layout)) saved focus=\(wc.savedWindow?.focused ?? -1) focused group=\(c.groupsForTests.firstIndex { $0 === c.focusedGroupForTests } ?? -1)")
        } else {
            try? await Task.sleep(for: .seconds(3))
            log("windows=\(windowControllers.count) after launch: \(describe())")
            log("layout: \(String(describing: wc.savedWindow?.layout)) focused group=\(c.groupsForTests.firstIndex { $0 === c.focusedGroupForTests } ?? -1)")
            AppContext.shared.settings.savedWorkspace = nil
        }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest palette -demo YES -demoHome <dir> -selfTestOut <dir>` (§13 命令面板): what
    /// typing finds, running a pick, and screenshots (scene.env / ack-N). Never activates the app.
    func selfTestPalette() async {
        func log(_ s: String) { appLog.info("SELFTEST palette: \(s, privacy: .public)") }
        guard DemoMode.isOn, let home = DemoMode.home, let out = UserDefaults.standard.string(forKey: "selfTestOut"),
              let w = window, let primary = NSScreen.screens.first else { log("needs -demo and -selfTestOut"); NSApp.terminate(nil); return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        w.setFrame(NSRect(x: 60, y: primary.frame.height - 40 - 700, width: 1100, height: 700), display: true)
        w.level = .floating
        w.orderFrontRegardless()
        var n = 0
        func shoot(_ name: String) async {
            n += 1
            try? await Task.sleep(for: .milliseconds(600))
            let r = w.frame
            let rect = "\(Int(r.minX)),\(Int(primary.frame.height - r.maxY)),\(Int(r.width)),\(Int(r.height))"
            try? "n=\(n)\nname=\(name)\nmode=rect\nwid=\(w.windowNumber)\nrect=\(rect)\n".write(toFile: out + "/scene.tmp", atomically: true, encoding: .utf8)
            try? fm.moveItem(atPath: out + "/scene.tmp", toPath: out + "/scene.env")
            for _ in 0..<300 where !fm.fileExists(atPath: out + "/ack-\(n)") { try? await Task.sleep(for: .milliseconds(100)) }
            try? fm.removeItem(atPath: out + "/scene.env")
        }
        let store = AppContext.shared.settings
        try? fm.createDirectory(atPath: home + "/projects/shop-web", withIntermediateDirectories: true)
        store.addBookmark(home + "/projects/shop-web", name: "网店前端", for: SettingsStore.localBookmarksKey)
        store.recordVisit(host: "web-02", path: "/srv/shop/releases")
        centerForTests.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        let p = CommandPalette.shared
        p.show(in: self)
        func top(_ q: String, _ k: Int = 4) -> String {
            p.typeForTests(q)
            let s = p.shownForTests
            return "\"\(q)\" -> \(s.count): " + s.prefix(k).map { "\($0.kind)/\($0.title)\($0.detail.isEmpty ? "" : " [\($0.detail)]")" }.joined(separator: ", ")
        }
        log(top("", 6))
        await shoot("palette-empty")
        for q in ["xjbq", "分屏", "wjmb", "gpu", "磁盘", "shop", "拷贝", "查找", "zzzz"] { log(top(q)) }
        p.typeForTests("wjmb")
        await shoot("palette-pinyin")
        let tabs = centerForTests.sessions.count
        log(top("xyfp", 2))
        p.runSelectedForTests()
        try? await Task.sleep(for: .seconds(2))
        log("ran 向右分屏: tabs \(tabs) -> \(centerForTests.sessions.count), groups=\(centerForTests.groupsForTests.count), shown=\(p.isShown)")
        p.show(in: self)
        log("again, empty query (recent first): " + top("", 3))
        p.close()
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest hscroll -demo YES -demoHome <dir>`: what a program in the terminal receives
    /// from a horizontal (and a vertical) trackpad scroll, with tab swiping on (§13): at a plain
    /// prompt, in the alternate screen, and with mouse reporting on (with "horizontal swipes to
    /// programs that use the mouse" off, then on). Logs; quits after.
    func selfTestHorizontalScroll() async {
        func log(_ s: String) { appLog.info("SELFTEST hscroll: \(s, privacy: .public)") }
        guard DemoMode.isOn, let home = DemoMode.home, let w = window else { log("needs -demo"); NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        let store = AppContext.shared.settings
        let script = home + "/readmouse.py"
        try? """
        import os, sys, select, termios, tty, time
        mode, out = sys.argv[1], sys.argv[2]
        fd = 0
        old = termios.tcgetattr(fd)
        tty.setraw(fd)
        on = {"plain": "", "alt": "\\x1b[?1049h", "mouse": "\\x1b[?1049h\\x1b[?1000h\\x1b[?1006h"}[mode]
        sys.stdout.write(on); sys.stdout.flush()
        open(out + ".ready", "w").close()
        data, end = b"", time.time() + 4
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], 0.1)
            if r: data += os.read(fd, 1024)
        sys.stdout.write("\\x1b[?1000l\\x1b[?1006l\\x1b[?1049l"); sys.stdout.flush()
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
        open(out, "w").write(repr(data))
        """.write(toFile: script, atomically: true, encoding: .utf8)
        // The middle of three tabs: a swipe either way has somewhere to go, so "changed" means it swiped.
        centerForTests.openTab(nil)
        centerForTests.openTab(nil)
        guard let s = centerForTests.followed, let surface = s.surfaceForTests else { NSApp.terminate(nil); return }
        centerForTests.openTab(nil)
        centerForTests.select(s.id)
        try? await Task.sleep(for: .seconds(2))
        let p = surface.view.convert(NSPoint(x: surface.view.bounds.midX, y: surface.view.bounds.midY), to: nil)
        var clock = ProcessInfo.processInfo.systemUptime
        func scroll(dx: Int32, dy: Int32) {
            for (i, ph) in [Int64(1), 2, 2, 2, 2, 4].enumerated() {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                       wheel1: i == 5 ? 0 : dy, wheel2: i == 5 ? 0 : dx, wheel3: 0) else { continue }
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: ph)
                clock += 0.01
                cg.timestamp = CGEventTimestamp(clock * 1e9)
                cg.location = CGPoint(x: w.frame.minX + p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - (w.frame.minY + p.y))
                if let e = NSEvent(cgEvent: cg) {
                    if handleScroll(e, at: p) { surface.view.scrollWheel(with: e) }
                }
            }
        }
        for (mode, toProgram) in [("plain", false), ("alt", false), ("mouse", false), ("mouse", true)] {
            centerForTests.select(s.id)
            try? await Task.sleep(for: .milliseconds(400))
            var prefs = store.preferences
            prefs.horizontalScrollToMouseApps = toProgram
            store.preferences = prefs
            let out = home + "/hscroll-\(mode).txt"
            try? FileManager.default.removeItem(atPath: out)
            _ = s.typeInTerminal("python3 '\(script)' \(mode) '\(out)'", pressReturn: true)
            for _ in 0..<40 where !FileManager.default.fileExists(atPath: out + ".ready") { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(300))
            // Where the mouse is: libghostty reports nothing for a pointer outside the terminal.
            if let m = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: clock,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                surface.view.mouseMoved(with: m)
            }
            let captured = surface.isMouseCaptured
            let tabs = centerForTests.focusedGroupForTests?.sessions.count ?? 0
            scroll(dx: -30, dy: 0)                       // horizontal
            try? await Task.sleep(for: .milliseconds(600))
            let switched = centerForTests.followed !== s
            centerForTests.select(s.id)
            try? await Task.sleep(for: .milliseconds(300))
            scroll(dx: 0, dy: -30)                       // vertical, to compare
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: out) { try? await Task.sleep(for: .milliseconds(100)) }
            let got = (try? String(contentsOfFile: out, encoding: .utf8)) ?? "nothing"
            log("\(mode)\(toProgram ? " (horizontal to mouse apps on)" : ""): mouse reporting on=\(captured), \(tabs) tabs, tab \(switched ? "changed" : "kept"), received \(got.replacingOccurrences(of: "\\x1b", with: "ESC").prefix(400))")
            try? FileManager.default.removeItem(atPath: out + ".ready")
        }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest tmux -selfTestRemote <alias> -selfTestTmuxSocket <name> -selfTestControlDir <dir>`:
    /// tmux integration (§15) against a tmux server of its own on the host (`-L <name>`; the
    /// caller creates the session `cartermtest` with shells that keep no history, and kills
    /// the server afterwards). Attaches, types, checks size, queries, directory reports, a
    /// second window, a lost connection and its reconnect, then detaches. Logs; quits after.
    func selfTestTmux() async {
        func log(_ s: String) { appLog.info("SELFTEST tmux: \(s, privacy: .public)") }
        func screen(_ s: SessionViewController) -> [String] {
            (s.surfaceForTests?.visibleTextForTests ?? "").split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        func wait(_ what: String, _ secs: Double, _ ok: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(secs)
            while Date() < end { if ok() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            log("TIMEOUT waiting for \(what)"); return false
        }
        /// Lets the caller capture the window: writes its rectangle, waits for the answer.
        func scene(_ name: String) async {
            guard let dir = UserDefaults.standard.string(forKey: "selfTestControlDir"), let w = window else { return }
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard let alias = UserDefaults.standard.string(forKey: "selfTestRemote"), let t = AppContext.shared.target(for: alias),
              let w = window else { log("needs -selfTestRemote"); NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        let c = centerForTests
        let before = c.sessions.count
        /// A tmux command on the test server, from outside the control channel.
        func ask(_ args: String) async -> String {
            let r = await ProcessSSHRunner().run(SSHCommandLine.execArguments(t, controlPath: AppContext.shared.controlPath,
                command: "\(Self.tmuxBinary) -L \(Self.tmuxSocket ?? "") \(args)"))
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        attachTmux(session: "cartermtest", on: t)
        guard await wait("attach", 25, { c.tmuxSessions.first?.state == .attached && (c.tmuxSessions.first?.windowCount ?? 0) >= 1 }),
              let tm = c.tmuxSessions.first, let tab = tm.allTabs.first else {
            log("not attached; tabs: \(c.sessions.map { "\($0.tabTitle) [\($0.barMessageForTests ?? "-")]" })")
            NSApp.terminate(nil); return
        }
        try? await Task.sleep(for: .seconds(1.5))
        log("attached: session \(tm.sessionName), windows \(tm.windowCount), tabs \(before) -> \(c.sessions.count), gateway off the strip=\(tm.isBuried), active is the tmux tab=\(c.active === tab), filter=\(tm.policyForTests == .tmux33 ? "tmux 3.3" : tm.policyForTests == .tmux38 ? "tmux 3.8" : "everything")")
        log("per-window sizes sent: \(tm.windowSizesForTests.isEmpty ? "none" : tm.windowSizesForTests)")
        log("size: client \(tm.clientSizeForTests), pane \(tab.tmuxPaneSizeForTests), terminal grid \(tab.surfaceForTests?.gridSizeForTests ?? "-")")
        log("status bar: \(c.statusForTests.leftTextForTests)")

        _ = tab.typeInTerminal("echo hello-$TERM-$((6*7)); stty size")
        _ = await wait("echo", 8) { screen(tab).contains { $0.hasPrefix("hello-") } }
        log("typed: \(screen(tab).filter { $0.hasPrefix("hello-") || $0.range(of: #"^\d+ \d+$"#, options: .regularExpression) != nil })")

        // Queries: tmux answers DA1 itself; the terminal must not answer a second time.
        _ = tab.typeInTerminal("clear; printf '\\033[c'; sleep 1; echo; echo Q1-done")
        _ = await wait("query 1", 8) { screen(tab).contains("Q1-done") }
        try? await Task.sleep(for: .milliseconds(500))
        log("after DA1 (one answer expected, tmux's ?1;2c): \(screen(tab))")
        // tmux 3.3a does not answer DECRQM 2026; the terminal does.
        _ = tab.typeInTerminal("clear; printf '\\033[?2026$p'; sleep 1; echo; echo Q2-done")
        _ = await wait("query 2", 8) { screen(tab).contains("Q2-done") }
        try? await Task.sleep(for: .milliseconds(500))
        log("after DECRQM 2026 (the terminal's answer expected): \(screen(tab))")
        _ = tab.typeInTerminal("clear; printf 'wide: 中文 \\033[38;2;255;120;0mtruecolor\\033[0m\\n'")
        try? await Task.sleep(for: .milliseconds(800))
        log("unicode and colour: \(screen(tab).filter { $0.hasPrefix("wide") })")
        // The background colour a program is told (OSC 11): on tmux 3.3 the terminal answers,
        // on 3.8 tmux does, with what this client reported for the pane. One answer either way.
        _ = tab.typeInTerminal("clear; printf '\\033]11;?\\033\\\\'; sleep 1; echo; echo Q3-done")
        _ = await wait("query 3", 8) { screen(tab).contains("Q3-done") }
        try? await Task.sleep(for: .milliseconds(500))
        let bg = Palette.current.terminalBackground.usingColorSpace(.sRGB)
        log("after OSC 11 ? (the terminal background is \(bg.map { String(format: "%02x%02x%02x", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255)) } ?? "?")): \(screen(tab))")
        _ = tab.typeInTerminal("clear")

        // Directory report (subscription).
        _ = tab.typeInTerminal("cd /tmp")
        _ = await wait("pwd /tmp", 8) { tab.currentDirectory == "/tmp" }
        _ = await wait("files panel /tmp", 6) { self.filesForTests.currentDirForTests == "/tmp" }
        log("after cd /tmp: tab directory \(tab.currentDirectory ?? "-"), files panel \(filesForTests.currentDirForTests ?? "-")")

        // History for the reconnect below.
        _ = tab.typeInTerminal("clear; seq 1 300; printf '\\033[1m\\033[32mgreen-bold\\033[0m plain\\n'; echo marker-before-loss")
        _ = await wait("seq", 8) { screen(tab).contains("marker-before-loss") }
        await scene("attached")

        // A second window: ⌘T in a tmux tab.
        c.newTabForCurrentHost()
        _ = await wait("second window", 8) { tm.windowCount == 2 }
        try? await Task.sleep(for: .seconds(1))
        let second = tm.allTabs.last
        log("new window: windows \(tm.windowCount), tabs \(c.sessions.count), the new tab is active=\(c.active === second && second !== tab), titles \(c.sessions.map(\.tabTitle)), its screen \(second.map { screen($0) } ?? [])")
        _ = second?.typeInTerminal("echo second-window")
        _ = await wait("second echo", 8) { second.map { screen($0).contains("second-window") } ?? false }
        log("second window typed: \(second.map { screen($0).suffix(2) } ?? [])")

        // Two of the session's tabs side by side in split areas of different widths: with a
        // size per window (tmux after 3.3) each fills its own area; on 3.3 both get the smaller.
        if let second, let home = c.group(containing: tab.id) {
            c.moveToNewGroupForTests(second.id, widerBy: -160)
            try? await Task.sleep(for: .seconds(1))
            c.select(tab.id)
            try? await Task.sleep(for: .seconds(1))
            c.select(second.id)
            try? await Task.sleep(for: .seconds(1.2))
            func fills(_ x: SessionViewController) -> String {
                guard let p = x.tmuxActive else { return "-" }
                return "\(p.tmuxPaneSizeForTests) in \(Int(x.view.bounds.width)) pt, pane view \(Int(p.view.frame.width)) pt"
            }
            log("two areas: first tab \(fills(tab)); second tab \(fills(second)); tmux windows \(await ask("list-windows -t cartermtest -F '#{window_id}=#{window_width}x#{window_height}'").replacingOccurrences(of: "\n", with: " ")); sent \(tm.windowSizesForTests.isEmpty ? "one size for the client, \(tm.clientSizeForTests)" : tm.windowSizesForTests)")
            await scene("areas")
            c.moveForTests(second.id, into: home)
            try? await Task.sleep(for: .seconds(1.2))
            log("back in one area: groups \(c.groupsForTests.count), first tab \(fills(tab)), second tab \(fills(second))")
        }
        // tmux's current window follows the tab in front (§15.11).
        if let second {
            c.select(tab.id)
            try? await Task.sleep(for: .milliseconds(700))
            let a = await ask("display-message -p -t cartermtest '#{window_id}'")
            c.select(second.id)
            try? await Task.sleep(for: .milliseconds(700))
            let b = await ask("display-message -p -t cartermtest '#{window_id}'")
            log("current window follows the tab: first tab in front -> \(a) (its window @\(tab.tmuxWindow?.window ?? -1)), second -> \(b) (@\(second.tmuxWindow?.window ?? -1))")
        }
        // What a restart would reopen: the session once, by name, where its first tab is.
        let savedGroup = c.savedState(frame: nil)?.groups.first
        let saved = savedGroup?.tabs ?? []
        func entryName(_ t: SavedTab) -> String { "\(t.host ?? "this Mac")\(t.tmux.map { " tmux:\($0)" } ?? "")" }
        log("saved for the next launch: \(saved.map(entryName)); the selected one (the session's second tab is in front): \(savedGroup.flatMap { g in g.tabs.indices.contains(g.active) ? entryName(g.tabs[g.active]) : nil } ?? "-")")

        // Closing one of two tabs puts that window away; nothing ends on the server.
        if let second {
            c.requestCloseTab(second.id)
            _ = await wait("one tab put away", 6) { tm.windowCount == 1 && tm.hiddenCount == 1 }
            let onServer = await TmuxLaunch.sessions(on: t, controlPath: AppContext.shared.controlPath, socket: Self.tmuxSocket, binary: Self.tmuxBinary)
            log("closed one of two tabs: shown \(tm.windowCount), put away \(tm.hiddenCount), tabs \(c.sessions.count), still attached=\(tm.state == .attached), on the server \(onServer.map { "\($0.name): \($0.windows) windows" })")
            tm.showHidden()
            _ = await wait("shown again", 6) { tm.windowCount == 2 && tm.hiddenCount == 0 }
            try? await Task.sleep(for: .seconds(1))
            log("shown again: windows \(tm.windowCount), tabs \(c.sessions.count), its screen \(tm.allTabs.last.map { screen($0).suffix(2) } ?? [])")
        }
        let reshown = tm.allTabs.last

        // Panes (§15.10). Someone splits the window from another client: both panes show.
        func remote(_ command: String) async {
            _ = await ProcessSSHRunner().run(SSHCommandLine.execArguments(t, controlPath: AppContext.shared.controlPath,
                command: "\(Self.tmuxBinary) -L \(Self.tmuxSocket ?? "") \(command)"))
        }
        func panes() -> String {
            tab.tmuxPanes.sorted { $0.key < $1.key }.map { id, p in
                "%\(id) \(p.tmuxPaneSizeForTests) grid \(p.surfaceForTests?.gridSizeForTests ?? "-") at \(Int(p.view.frame.minX)),\(Int(p.view.frame.minY)) \(Int(p.view.frame.width))x\(Int(p.view.frame.height))\(id == tab.tmuxPane ? " active" : "")"
            }.joined(separator: " | ")
        }
        func settled(_ n: Int) -> Bool { tab.tmuxPanes.count == n && tab.tmuxPanes.values.allSatisfy(\.tmuxGridMatches) }
        c.select(tab.id)
        let firstPane = tab.tmuxPane ?? 0
        // A prompt the shell marks (OSC 133 A), as the shell integration's does: libghostty
        // clears such a prompt when the terminal is resized, counting on the shell to redraw.
        _ = tab.typeInTerminal("PS1='\\[\\e]133;A\\a\\]marked-prompt\\$ \\[\\e]133;B\\a\\]'")
        _ = await wait("marked prompt", 6) { screen(tab).last?.hasPrefix("marked-prompt$") == true }
        log("one pane: \(panes()), tab area \(Int(tab.view.bounds.width))x\(Int(tab.view.bounds.height)), client \(tm.clientSizeForTests)")
        await remote("split-window -h -t %\(firstPane)")
        _ = await wait("two panes", 8) { settled(2) && tab.tmuxPane != firstPane }
        try? await Task.sleep(for: .seconds(1))
        let secondPane = tab.tmuxPane ?? 0
        log("split elsewhere: \(panes()); lines \(tab.tmuxDividersForTests.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }); client \(tm.clientSizeForTests)")
        _ = tab.typeInTerminal("echo in-the-new-pane; stty size")
        _ = await wait("echo in new pane", 8) { tab.tmuxPanes[secondPane].map { screen($0).contains("in-the-new-pane") } ?? false }
        log("the first pane's prompt after it was narrowed: \(tab.tmuxPanes[firstPane].map { screen($0).suffix(2) } ?? [])")
        log("typing goes to the active pane: \(tab.tmuxPanes[secondPane].map { screen($0).suffix(3) } ?? []); the first pane still shows \(tab.tmuxPanes[firstPane].map { screen($0).suffix(2) } ?? [])")
        // Keys, as events to the pane's terminal (arrow key codes 123 ←, 124 →).
        func press(_ code: UInt16, _ mods: NSEvent.ModifierFlags) {
            guard let v = tab.tmuxActive?.surfaceForTests?.view else { return }
            let arrow = String(UnicodeScalar(code == 123 ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey)!)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let ev = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods.union([.numericPad, .function]), timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, characters: arrow, charactersIgnoringModifiers: arrow,
                                             isARepeat: false, keyCode: code) {
                    if type == .keyDown { v.keyDown(with: ev) } else { v.keyUp(with: ev) }
                }
            }
        }
        _ = tab.typeInTerminal("cd /")
        _ = await wait("pwd /", 6) { tab.currentDirectory == "/" }
        // ⌥⌘← is no longer ours (§13 快捷键): nothing moves.
        press(123, [.command, .option])
        try? await Task.sleep(for: .milliseconds(700))
        log("after ⌥⌘←: active %\(tab.tmuxPane ?? -1) (still the new pane %\(secondPane))")
        // ⌃⌘←: the pane on the left becomes active; the tab's directory follows it.
        press(123, [.command, .control])
        _ = await wait("left pane active", 6) { tab.tmuxPane == firstPane }
        try? await Task.sleep(for: .milliseconds(600))
        // ⌃⇧⌘→ resizes: the left pane grows.
        let widthBefore = tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests ?? "-"
        press(124, [.command, .control, .shift])
        _ = await wait("resized by key", 6) { tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests != widthBefore && settled(2) }
        log("⌃⇧⌘→: left pane \(widthBefore) -> \(tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests ?? "-")")
        log("after ⌃⌘←: active %\(tab.tmuxPane ?? -1) (the first: %\(firstPane)), tab directory \(tab.currentDirectory ?? "-") (the other pane's is /)")
        // ⌘D here: tmux splits the active pane.
        c.split(nil, .down)
        _ = await wait("three panes", 8) { settled(3) }
        try? await Task.sleep(for: .seconds(1))
        let thirdPane = tab.tmuxPane ?? 0
        log("⇧⌘D: \(panes()); tabs \(c.sessions.count), groups \(c.groupsForTests.count)")
        // Dragging the line right of the first pane by five cells.
        let wasSize = tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests ?? "-"
        tm.resizePane(firstPane, .right, 5)
        _ = await wait("resized", 6) { tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests != wasSize && settled(3) }
        log("line dragged 5 cells right: first pane \(wasSize) -> \(tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests ?? "-"); \(panes())")
        // The same through the line's own mouse handling: events built here, sent to the view
        // (the pointer itself is left alone). Six cells to the left on the vertical line.
        if let line = tab.tmuxDividerViewsForTests.first(where: { $0.vertical }) {
            let at = line.convert(NSPoint(x: line.bounds.midX, y: line.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType, dx: CGFloat) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: at.x + dx, y: at.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            let cellWidth = line.cell
            let was = tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests ?? "-"
            if let down = mouse(.leftMouseDown, dx: 0) { line.mouseDown(with: down) }
            for step in 1...6 {
                if let drag = mouse(.leftMouseDragged, dx: -cellWidth * CGFloat(step) - 1) { line.mouseDragged(with: drag) }
                try? await Task.sleep(for: .milliseconds(60))
            }
            if let up = mouse(.leftMouseUp, dx: -cellWidth * 6 - 1) { line.mouseUp(with: up) }
            _ = await wait("dragged", 6) { tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests != was && settled(3) }
            log("mouse drag on the line, 6 cells left: first pane \(was) -> \(tab.tmuxPanes[firstPane]?.tmuxPaneSizeForTests ?? "-")")
        } else {
            log("no vertical line to drag")
        }
        // A click in a pane (its terminal takes the keyboard) makes it tmux's active pane.
        tab.tmuxPanes[secondPane]?.focus()
        _ = await wait("pane focused", 5) { tab.tmuxPane == secondPane }
        try? await Task.sleep(for: .milliseconds(500))
        func tmuxActivePane() async -> String {
            let r = await ProcessSSHRunner().run(SSHCommandLine.execArguments(t, controlPath: AppContext.shared.controlPath,
                command: "\(Self.tmuxBinary) -L \(Self.tmuxSocket ?? "") display-message -p -t @\(tab.tmuxWindow?.window ?? 0) '#{pane_id}'"))
            return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        log("keyboard moved to the right pane: active here %\(tab.tmuxPane ?? -1), in tmux \(await tmuxActivePane()) (expected %\(secondPane))")
        // A command that ran long ends in a pane nobody is looking at (the window is not key
        // in this test): a notification, and clicking it brings that pane to the front.
        if UserDefaults.standard.double(forKey: "selfTestLongSeconds") > 0, let quiet = tab.tmuxPanes[firstPane] {
            let long = UserDefaults.standard.double(forKey: "selfTestLongSeconds") + 1
            tab.tmuxPanes[firstPane]?.focus()
            try? await Task.sleep(for: .milliseconds(400))
            _ = tab.typeInTerminal("printf '\\033]133;C\\007'; sleep \(Int(long)); printf '\\033]133;D;0\\007'; echo long-done")
            tab.tmuxPanes[secondPane]?.focus()
            _ = await wait("long command", long + 8) { screen(quiet).contains("long-done") }
            try? await Task.sleep(for: .milliseconds(600))
            log("a \(Int(long)) s command ended in pane %\(firstPane) while %\(tab.tmuxPane ?? -1) was active: last command \(quiet.lastCommand.map { "exit \($0.exitCode ?? -1), \(Int($0.seconds)) s" } ?? "not reported")")
            (NSApp.delegate as? AppDelegate)?.showSession(quiet.id, activate: false)
            try? await Task.sleep(for: .milliseconds(700))
            log("notification clicked: active pane %\(tab.tmuxPane ?? -1) (the quiet one: %\(firstPane)), tmux says \(await tmuxActivePane())")
        }
        // The active pane changes twice in quick succession (tmux reports one pane, then
        // another, before the first focus event has been handled): it must settle, not
        // bounce between the two.
        tab.tmuxPanes[firstPane]?.focus()
        try? await Task.sleep(for: .milliseconds(500))
        tab.tmuxSetActive(secondPane)
        tab.tmuxSetActive(firstPane)
        tab.tmuxSetActive(secondPane)
        var flips = 0
        var lastSeen = tab.tmuxPane
        for _ in 0..<200 {
            try? await Task.sleep(for: .milliseconds(10))
            if tab.tmuxPane != lastSeen { flips += 1; lastSeen = tab.tmuxPane }
        }
        log("active pane set three times at once: changed \(flips) more times in 2 s, ends on %\(tab.tmuxPane ?? -1) (asked for %\(secondPane))")
        // Two panes clicked one after the other, faster than tmux answers: ends on the second,
        // here and in tmux.
        tab.tmuxPanes[firstPane]?.focus()
        tab.tmuxPanes[secondPane]?.focus()
        flips = 0
        lastSeen = tab.tmuxPane
        for _ in 0..<150 {
            try? await Task.sleep(for: .milliseconds(10))
            if tab.tmuxPane != lastSeen { flips += 1; lastSeen = tab.tmuxPane }
        }
        log("two panes focused in a row: \(flips) changes, ends on %\(tab.tmuxPane ?? -1) (the second: %\(secondPane)), tmux says \(await tmuxActivePane())")
        await scene("split")
        await remote("kill-pane -t %\(thirdPane)")
        _ = await wait("two panes again", 8) { settled(2) }
        log("a pane closed: \(panes())")

        // The connection drops: kill the gateway's ssh. The tabs stay and say so.
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        kill.arguments = ["-KILL", "-f", "ssh .*tmux -L \(Self.tmuxSocket ?? "") -u -CC"]
        try? kill.run(); kill.waitUntilExit()
        _ = await wait("lost", 10) { tm.state == .lost }
        log("after the gateway's ssh was killed: state \(tm.state), tabs \(c.sessions.count), bars \(tm.allTabs.map { $0.barMessageForTests ?? "-" }), status bar: \(c.statusForTests.leftTextForTests)")
        await scene("lost")
        tab.reconnect()
        _ = await wait("reattach", 25) { tm.state == .attached && tab.barMessageForTests == nil }
        try? await Task.sleep(for: .seconds(2))
        c.select(tab.id)
        try? await Task.sleep(for: .seconds(1))
        log("after reconnect: state \(tm.state), tabs \(c.sessions.count), bars \(tm.allTabs.map { $0.barMessageForTests ?? "-" })")
        log("after reconnect both panes are back: \(panes())")
        log("the other pane's screen: \(tab.tmuxPanes[secondPane].map { screen($0).suffix(3) } ?? [])")
        await remote("kill-pane -t %\(secondPane)")
        _ = await wait("one pane", 8) { settled(1) }
        try? await Task.sleep(for: .milliseconds(800))
        log("back to one pane: \(panes()), client \(tm.clientSizeForTests)")
        log("first tab's screen came back: \(screen(tab).suffix(4)), scrollback rows \(tab.tmuxPanes[firstPane]?.scrollTotalForTests ?? 0)")
        // The rebuilt screen carries colour sequences: they must be colours, not text.
        log("coloured line after the rebuild: \(screen(tab).filter { $0.contains("green-bold") }) (literal sequences: \(screen(tab).contains { $0.contains("[1m") || $0.contains("[32m") || $0.contains("[0m") }))")
        _ = tab.typeInTerminal("echo after-reconnect")
        _ = await wait("echo after reconnect", 8) { screen(tab).contains("after-reconnect") }
        log("typing after reconnect: \(screen(tab).suffix(2))")
        await scene("reconnected")

        // The second window's shell exits: its tab goes, the session stays.
        if let second = reshown, second !== tab {
            _ = second.typeInTerminal("exit")
            _ = await wait("second window closed", 8) { tm.windowCount == 1 }
            log("after exit in the second window: windows \(tm.windowCount), tabs \(c.sessions.count)")
        }

        /// The tab that ran tmux is back at the host's shell after a detach (carTerm's own
        /// command ends in a login shell): still connected, usable; `exit` then closes it.
        /// The shell is the author's own: it is told to keep no history first.
        func shellAfterDetach(_ gate: SessionViewController?, _ what: String) async {
            guard let gate, c.sessions.contains(where: { $0 === gate }) else { log("\(what): the tab that ran tmux did not come back; tabs \(c.sessions.map(\.tabTitle))"); return }
            let wasFront = c.active === gate
            c.select(gate.id)
            try? await Task.sleep(for: .seconds(1.2))
            _ = gate.typeInTerminal(" unset HISTFILE")
            _ = gate.typeInTerminal(" echo back-at-$((40+2))-shell")
            _ = await wait("shell after detach", 8) { screen(gate).contains("back-at-42-shell") }
            log("\(what): the tab that ran tmux is back on the strip, connected=\(gate.isRunning) (\(gate.stateText)), bar \(gate.barMessageForTests ?? "-"), it took the keyboard=\(wasFront), its shell answers=\(screen(gate).contains("back-at-42-shell"))")
            _ = gate.typeInTerminal(" exit")
            _ = await wait("tab closed after exit", 8) { !c.sessions.contains { $0 === gate } }
        }
        // Closing the last tmux tab detaches; the session stays on the server, and the tab
        // that attached is back at the host's shell.
        let firstGate = tm.gateway
        c.requestCloseTab(tab.id)
        _ = await wait("detached", 10) { c.tmuxSessions.isEmpty }
        try? await Task.sleep(for: .seconds(1))
        log("after closing the tab: tmux sessions here \(c.tmuxSessions.count), tabs \(c.sessions.count) (before the test: \(before))")
        await shellAfterDetach(firstGate, "attached from the menu, tmux tab closed")
        log("after exit in that shell: tabs \(c.sessions.count) (before the test: \(before))")
        let left = await TmuxLaunch.sessions(on: t, controlPath: AppContext.shared.controlPath, socket: Self.tmuxSocket, binary: Self.tmuxBinary)
        log("still on the server: \(left.map { "\($0.name) (\($0.windows) windows, attached \($0.attached))" })")

        // A restart: the saved tab attaches again and the session's windows come back.
        if let again = c.openSavedForTests(SavedTab(host: alias, tmux: "cartermtest")) {
            _ = await wait("reattach from a saved tab", 25) { c.tmuxSessions.first?.state == .attached && (c.tmuxSessions.first?.windowCount ?? 0) >= 1 }
            try? await Task.sleep(for: .seconds(1.5))
            if let tm3 = c.tmuxSessions.first, let tab3 = tm3.allTabs.first {
                log("reopened from a saved tab: attached to \(tm3.sessionName), windows \(tm3.windowCount), its tab is in front=\(c.active === tab3), the opening tab is off the strip=\(!c.sessions.contains { $0 === again }), screen \(screen(tab3).suffix(2))")
                c.requestCloseTab(tab3.id)
                _ = await wait("detached again", 10) { c.tmuxSessions.isEmpty }
                try? await Task.sleep(for: .milliseconds(800))
                await shellAfterDetach(again, "reopened from a saved tab, tmux tab closed")
            } else {
                log("reopened from a saved tab: not attached")
            }
        }

        // The same while the user is on another tab (a session reopened at launch in the
        // background): its tabs appear, the tab in front stays in front.
        if let front = c.sessions.first, let again = c.openSavedForTests(SavedTab(host: alias, tmux: "cartermtest")) {
            c.select(front.id)
            _ = await wait("reattach in the background", 25) { c.tmuxSessions.first?.state == .attached && (c.tmuxSessions.first?.windowCount ?? 0) >= 1 }
            try? await Task.sleep(for: .seconds(1.5))
            if let tm4 = c.tmuxSessions.first {
                log("reopened in the background: tabs \(c.sessions.count), the tab in front is still the one chosen=\(c.active === front), the opening tab is off the strip=\(!c.sessions.contains { $0 === again })")
                // The author's case: the keyboard is in another tab, the tmux tab is closed from
                // the tab strip.
                if let tab4 = tm4.allTabs.first { c.requestCloseTab(tab4.id) }
                _ = await wait("detached once more", 10) { c.tmuxSessions.isEmpty }
                try? await Task.sleep(for: .milliseconds(800))
                log("tmux tab closed from the strip with another tab in front: the tab in front is still the one chosen=\(c.active === front), tabs \(c.sessions.count)")
                await shellAfterDetach(again, "reopened in the background, tmux tab closed")
            } else {
                log("reopened in the background: not attached")
            }
        }

        // Typed by hand in an ordinary tab: that tab steps aside, and comes back on detach.
        let plain = c.openTab(t, remoteCommand: "env HISTFILE=/dev/null bash --noprofile --norc")
        _ = await wait("plain shell", 20) { plain.isConnected == true && screen(plain).count >= 1 }
        try? await Task.sleep(for: .seconds(1))
        _ = plain.typeInTerminal("\(Self.tmuxBinary) -L \(Self.tmuxSocket ?? "") -u -CC attach -t cartermtest")
        _ = await wait("attach by hand", 15) { c.tmuxSessions.first?.state == .attached && (c.tmuxSessions.first?.windowCount ?? 0) >= 1 }
        try? await Task.sleep(for: .seconds(1))
        if let tm2 = c.tmuxSessions.first, let tab2 = tm2.allTabs.first {
            log("typed tmux -CC: tabs \(c.sessions.count), the typing tab is off the strip=\(!c.sessions.contains { $0 === plain }), tmux tab screen \(screen(tab2).suffix(2))")
            // Closing the last tmux tab: the typing tab must be the next thing shown, with no
            // other tab in between.
            c.requestCloseTab(tab2.id)
            var shown: [String] = []
            for _ in 0..<150 {
                let name = c.active === tab2 ? "tmux tab" : c.active === plain ? "typing tab" : (c.active.map { "other: \($0.tabTitle.prefix(12))" } ?? "none")
                if shown.last != name { shown.append(name) }
                try? await Task.sleep(for: .milliseconds(10))
            }
            log("shown while the last tmux tab closed: \(shown)")
            _ = await wait("back to the shell", 10) { c.tmuxSessions.isEmpty && c.sessions.contains { $0 === plain } }
            try? await Task.sleep(for: .milliseconds(800))
            log("after detach: tabs \(c.sessions.count), the typing tab is back=\(c.sessions.contains { $0 === plain }), active=\(c.active === plain), its screen \(screen(plain).suffix(3))")
            _ = plain.typeInTerminal("echo shell-again")
            _ = await wait("shell echo", 8) { screen(plain).contains("shell-again") }
            log("the shell still works: \(screen(plain).contains("shell-again"))")
        } else {
            log("typed tmux -CC: not attached; screen \(screen(plain).suffix(3))")
        }
        // The same with the keyboard in another tab: the tmux tab is closed from the tab
        // strip while it is in the background. Detaching must leave the typing tab at its
        // shell, connected, and the tab in front in front.
        if let front = c.sessions.first(where: { $0 !== plain }) {
            c.select(plain.id)
            try? await Task.sleep(for: .milliseconds(500))
            _ = plain.typeInTerminal("\(Self.tmuxBinary) -L \(Self.tmuxSocket ?? "") -u -CC attach -t cartermtest")
            _ = await wait("attach by hand again", 15) { c.tmuxSessions.first?.state == .attached && (c.tmuxSessions.first?.windowCount ?? 0) >= 1 }
            try? await Task.sleep(for: .seconds(1))
            if let tm5 = c.tmuxSessions.first, let tab5 = tm5.allTabs.first {
                c.select(front.id)
                try? await Task.sleep(for: .milliseconds(600))
                c.requestCloseTab(tab5.id)
                _ = await wait("detached in the background", 10) { c.tmuxSessions.isEmpty }
                try? await Task.sleep(for: .seconds(1.5))
                log("tmux tab closed while another tab was in front: tabs \(c.sessions.map(\.tabTitle)), the typing tab is back=\(c.sessions.contains { $0 === plain }), still connected=\(plain.isRunning) (\(plain.stateText)), bar \(plain.barMessageForTests ?? "-"), the tab in front is still the one chosen=\(c.active === front)")
                if c.sessions.contains(where: { $0 === plain }) {
                    c.select(plain.id)
                    _ = plain.typeInTerminal("echo shell-after-background-detach")
                    _ = await wait("shell echo 2", 8) { screen(plain).contains("shell-after-background-detach") }
                    log("its shell works: \(screen(plain).contains("shell-after-background-detach")), screen \(screen(plain).suffix(3))")
                }
            } else {
                log("second hand-typed attach failed; screen \(screen(plain).suffix(3))")
            }
        }
        _ = plain.typeInTerminal("exit")
        try? await Task.sleep(for: .seconds(1))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest sessionGear -demo YES -demoHome <dir>`: over the list of machines the gear
    /// opens carTerm's settings, whatever is selected, and the one plus has a machine and a
    /// service to add (§23.15). Quits after.
    func selfTestSessionGear() async {
        func log(_ s: String) { appLog.info("SELFTEST sessionGear: \(s, privacy: .public)") }
        guard let w = window else { NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        // As wide as it is in use: else its buttons are folded away.
        w.setContentSize(NSSize(width: 1240, height: 720))
        setZoom(nil)
        if sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
        try? await Task.sleep(for: .milliseconds(700))
        let sp = sessionsForTests, buttons = sp.header.buttons.arrangedSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        log("buttons: \(buttons.map { $0.toolTip ?? "?" })")
        let host = sp.shownForTests.firstIndex { AppContext.shared.target(for: $0) != nil && !$0.hasPrefix("docker:") }
        for row in [nil, host] {
            sp.tableForTests.deselectAll(nil)
            if let row { sp.tableForTests.selectRowIndexes([row], byExtendingSelection: false) }
            buttons.last?.performClick(nil)
            try? await Task.sleep(for: .milliseconds(700))
            let other = NSApp.windows.first { $0.isVisible && $0 !== w && !($0 is NSPanel) }
            log("\(row.map { sp.shownForTests[$0] } ?? "nothing") selected: \(w.attachedSheet.map { _ in "a sheet" } ?? other?.title ?? "nothing opened")")
            other?.close()
        }
        func lines(_ m: NSMenu) -> [String] { m.items.map { $0.isSeparatorItem ? "|" : $0.title + ($0.submenu.map { " " + lines($0).description } ?? "") } }
        log("the plus: \(lines(sp.addMenu()))")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// The manual's pictures of the settings: the sheet of open-with rules by itself, as it is
    /// larger than what it hangs from, and the shortcuts with a command selected.
    func settingsScenes(at top: NSPoint, take: (String, NSWindow) async -> Void) async {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        app.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(800))
        guard let prefs = app.preferencesForTests, let pw = prefs.window else { return }
        DemoMode.looksActive(pw)
        pw.level = .floating
        pw.setFrameTopLeftPoint(top)
        prefs.select(.files)
        OpenRulesEditor.present(in: pw)
        try? await Task.sleep(for: .milliseconds(800))
        if let sheet = pw.attachedSheet { await take("settings-open-rules", sheet); pw.endSheet(sheet) }
        prefs.select(.keys)
        try? await Task.sleep(for: .milliseconds(600))
        if let e = ShortcutCenter.shared.entries.first(where: { $0.title == L("新建本机终端") }) { prefs.shortcuts.selectForTests(e.id) }
        try? await Task.sleep(for: .milliseconds(600))
        await take("settings-shortcuts", pw)
        pw.close()
    }

    /// `-selfTest settingsPictures -selfTestPictures <dir>`: those two by themselves, drawn by
    /// the window server for the app: no container, no permission to record the screen.
    func selfTestSettingsPictures() async {
        guard let screen = NSScreen.screens.first else { NSApp.terminate(nil); return }
        await settingsScenes(at: NSPoint(x: 180, y: screen.frame.height - 60)) { _ = await DebugDesignTests.picture($1, $0) }
        NSApp.terminate(nil)
    }

    /// `-selfTest settingsTabs -demo YES -demoHome <dir> -selfTestControlDir <dir>`: the
    /// settings window's pages (§16.1), each captured from outside, and custom shortcuts
    /// (§16.2): a menu command and a terminal action get new keys, a conflict is resolved,
    /// the keys act, and everything goes back to the defaults. Quits after.
    func selfTestSettingsTabs() async {
        func log(_ s: String) { appLog.info("SELFTEST settingsTabs: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let app = NSApp.delegate as? AppDelegate else { log("needs -demo"); NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        func scene(_ name: String, _ win: NSWindow) async {
            if UserDefaults.standard.string(forKey: "selfTestPictures") != nil { await DebugDesignTests.picture(win, name); return }
            guard let dir = UserDefaults.standard.string(forKey: "selfTestControlDir") else { return }
            let f = win.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        app.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(700))
        guard let prefs = app.preferencesForTests, let pw = prefs.window else { log("no settings window"); NSApp.terminate(nil); return }
        pw.level = .floating
        pw.setFrameTopLeftPoint(NSPoint(x: 140, y: (NSScreen.screens.first?.frame.height ?? 900) - 70))
        pw.appearance = NSApp.appearance
        for p in SettingsPage.allCases {
            prefs.select(p)
            try? await Task.sleep(for: .milliseconds(400))
            log("page \(p.rawValue): window title “\(pw.title)”, \(Int(pw.frame.width))x\(Int(pw.frame.height)), to find \(prefs.pagesForTests.entriesForTests(p).count)")
            await scene("page-\(p.rawValue)", pw)
        }
        // The search (§16.1): what it finds, and where it leads.
        for q in ["tmux", "rsync", "web", "通知", "theme", "xyzzy"] {       // l10n: ignore
            prefs.pagesForTests.searchForTests(q)
            log("search “\(q)”: \(prefs.pagesForTests.foundForTests.prefix(8))")
            if q == "tmux" { await scene("search", pw) }
        }
        prefs.pagesForTests.searchForTests("rsync")
        prefs.pagesForTests.openFoundForTests(0)
        try? await Task.sleep(for: .milliseconds(150))
        log("opened: page \(prefs.pageForTests.rawValue)")
        await scene("found", pw)
        prefs.pagesForTests.searchForTests("")
        // A machine's settings on their page (§23.11): changed, put back, kept.
        let machines = prefs.machines
        for p in MachineForm.Page.allCases {
            MachineSettings.present("nas", page: p)
            try? await Task.sleep(for: .milliseconds(300))
            log("nas, \(p): \(MachineSettings.currentForTests?.stateForTests ?? "nothing")")
            await scene("machine-\(p)", pw)
        }
        MachineSettings.present("nas", page: .connection)
        machines.formForTests?.setFieldsForTests(jump: "db-prod")
        log("changed: \(machines.formForTests?.stateForTests ?? "-")")
        prefs.select(.look)
        try? await Task.sleep(for: .milliseconds(500))
        log("on to another page: still \(prefs.pageForTests.rawValue), asks “\((pw.attachedSheet?.contentView).map { v in DebugDesignTests.views(NSTextField.self, in: v).map(\.stringValue).filter { !$0.isEmpty }.joined(separator: " / ") } ?? "nothing")”")
        if let s = pw.attachedSheet { await scene("machine-asks", pw); pw.endSheet(s, returnCode: .alertSecondButtonReturn) }
        try? await Task.sleep(for: .milliseconds(300))
        machines.formForTests?.cancelForTests()
        log("put back: \(machines.formForTests?.stateForTests ?? "-")")
        if UserDefaults.standard.bool(forKey: "selfTestPagesOnly") { NSApp.terminate(nil); return }

        // Shortcuts.
        let center = ShortcutCenter.shared
        let pane = prefs.shortcuts
        prefs.select(.keys)
        try? await Task.sleep(for: .milliseconds(500))
        let rows = pane.rowTitlesForTests
        log("shortcut rows: \(rows.count) (\(rows.filter { $0.hasPrefix("[") }.joined(separator: " ")))")
        log("a few: \(rows.filter { $0.contains("底部面板") || $0.contains("窗格或区域") || $0.contains("tmux 会话") || $0.contains("上一条命令") }.prefix(8))")
        func item(_ id: String) -> String {
            guard let e = center.entries.first(where: { $0.id == id }) else { return "?" }
            return center.combo(for: e)?.display ?? "—"
        }
        func conf() -> [String] {
            let path = NSHomeDirectory() + "/Library/Application Support/carTerm/ghostty.conf"
            return ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { $0.hasPrefix("keybind") }
        }
        /// The menu item carrying a key, if any.
        func owner(_ ch: String, code: UInt16, _ mods: NSEvent.ModifierFlags) -> String {
            for top in NSApp.mainMenu?.items ?? [] {
                for item in top.submenu?.items ?? [] where !item.keyEquivalent.isEmpty {
                    if item.keyEquivalent == ch, item.keyEquivalentModifierMask == mods { return "menu “\(item.title)”" }
                }
            }
            return "nobody"
        }
        let leftArrow = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        /// A key press given to the focused terminal, as when it has the keyboard: libghostty
        /// acts on it if it has a binding for it.
        func press(_ ch: String, code: UInt16, _ mods: NSEvent.ModifierFlags) async {
            guard let v = centerForTests.active?.surfaceForTests?.view else { return }
            let flags = code >= 123 && code <= 126 ? mods.union([.numericPad, .function]) : mods
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let ev = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                             isARepeat: false, keyCode: code) {
                    if type == .keyDown { v.keyDown(with: ev) } else { v.keyUp(with: ev) }
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        // Two split areas, the keyboard in the right one: "move left" has somewhere to go.
        if centerForTests.sessions.isEmpty { openLocal() }
        try? await Task.sleep(for: .seconds(1.5))
        centerForTests.split(nil, .right)
        try? await Task.sleep(for: .seconds(1.5))
        let groups = centerForTests.groupsForTests
        func focusRight() async {
            if let id = groups.last?.active?.id { centerForTests.select(id) }
            try? await Task.sleep(for: .milliseconds(400))
        }
        func focused() -> String { centerForTests.focusedGroupForTests === groups.first ? "left" : "right" }
        await focusRight()
        log("split areas: \(groups.count), tabs \(centerForTests.sessions.count), keyboard in the \(focused()) one, first responder \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "-"), active has a terminal=\(centerForTests.active?.surfaceForTests != nil)")
        func movesLeft(_ mods: NSEvent.ModifierFlags) async -> Bool {
            await focusRight()
            await press(leftArrow, code: 123, mods)
            return focused() == "left"
        }
        func opensTab() async -> Bool {
            await focusRight()
            let n = centerForTests.sessions.count
            await press("t", code: 17, [.command])
            let opened = centerForTests.sessions.count > n
            if opened { centerForTests.closeTab() ; try? await Task.sleep(for: .milliseconds(400)) }
            return opened
        }
        let dock = "menu.toggleBottomDock:", newTab = "menu.newTab:", tmux = "menu.tmuxSessions:", left = "terminal.goto_split:left"
        log("defaults: bottom panel \(item(dock)), new tab \(item(newTab)), tmux sessions \(item(tmux)), move left \(item(left)); keybind lines \(conf().count)")
        log("by default: ⌃⌘B is \(owner("b", code: 11, [.command, .control])); in a terminal ⌘T opens a tab=\(await opensTab()), ⌃⌘← moves left=\(await movesLeft([.command, .control])), ⌥⌘← moves left=\(await movesLeft([.command, .option]))")

        // A menu command gets another key: the old one is nobody's, the new one is the menu's.
        pane.assign(KeyCombo("j", command: true, control: true), to: dock)
        try? await Task.sleep(for: .milliseconds(500))
        log("bottom panel moved to \(item(dock)): ⌃⌘B is \(owner("b", code: 11, [.command, .control])); ⌃⌘J is \(owner("j", code: 38, [.command, .control])); config \(conf().filter { $0.contains("super+ctrl+b") || $0.contains("super+ctrl+j") })")

        // A command without a default gets one; taking another command's key asks first
        // (confirmed here), and that command is left without. ⌘T was the terminal's own
        // binding for a new tab: it has to let go of it.
        pane.assign(KeyCombo("m", command: true, control: true), to: tmux)
        pane.assign(KeyCombo("t", command: true), to: tmux, confirmed: true)
        try? await Task.sleep(for: .milliseconds(500))
        log("tmux sessions takes ⌘T: tmux sessions \(item(tmux)), new tab \(item(newTab)); ⌘T is \(owner("t", code: 17, [.command])); in a terminal ⌘T still opens a tab=\(await opensTab()); config \(conf().filter { $0.contains("super+t=") })")

        // A terminal action: libghostty's own key stays unbound, the chosen one is bound.
        pane.assign(KeyCombo("left", command: true, option: true, shift: true), to: left)
        try? await Task.sleep(for: .milliseconds(500))
        log("move left on \(item(left)): in a terminal ⌥⇧⌘← moves left=\(await movesLeft([.command, .option, .shift])), the old ⌃⌘← moves left=\(await movesLeft([.command, .control])); config \(conf().filter { $0.contains("goto_split:left") || $0.contains("super+alt+left") || $0.contains("super+ctrl+left=") })")
        // A key the terminal uses for something else (⌘K clears the screen) given to a menu command.
        pane.assign(KeyCombo("k", command: true), to: dock, confirmed: true)
        try? await Task.sleep(for: .milliseconds(500))
        log("bottom panel takes ⌘K from 清屏: ⌘K is \(owner("k", code: 40, [.command])); 清屏 is now \(item("terminal.clear_screen"))")
        pane.searchForTests("tmux")
        try? await Task.sleep(for: .milliseconds(300))
        log("search “tmux”: \(pane.rowTitlesForTests)")
        await scene("shortcuts", pw)
        pane.searchForTests("")

        // The recorder itself: key presses posted to the settings window while it records.
        AppContext.shared.updateShortcuts(ShortcutMap())
        func post(_ ch: String, code: UInt16, _ mods: NSEvent.ModifierFlags) async {
            if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: pw.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                         isARepeat: false, keyCode: code) {
                NSApp.postEvent(ev, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        pane.selectForTests(dock)
        pane.recordForTests()
        await post("a", code: 0, [])
        log("recording, plain A pressed: still recording=\(pane.isRecordingForTests), shortcut \(item(dock)), hint “\(pane.hintForTests)”")
        await post("j", code: 38, [.command, .control])
        log("recording, ⌃⌘J pressed: recording=\(pane.isRecordingForTests), shortcut \(item(dock)), ⌃⌘J is \(owner("j", code: 38, [.command, .control]))")
        pane.recordForTests()
        await post("\u{1B}", code: 53, [])
        log("recording, Esc pressed: recording=\(pane.isRecordingForTests), shortcut still \(item(dock))")

        // Everything back.
        AppContext.shared.updateShortcuts(ShortcutMap())
        try? await Task.sleep(for: .milliseconds(500))
        log("restored: bottom panel \(item(dock)), new tab \(item(newTab)), tmux sessions \(item(tmux)), move left \(item(left)); ⌃⌘B is \(owner("b", code: 11, [.command, .control])); in a terminal ⌘T opens a tab=\(await opensTab()), ⌃⌘← moves left=\(await movesLeft([.command, .control])); keybind lines \(conf().count)")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest panelState -selfTestPhase <report|hideAll|filesOnly|zoomTerminal|zoomOverFilesOnly|unzoom|showAll> [-selfTestWithTab YES] -demo YES -demoHome <dir>`:
    /// the side panels and the bottom panel across launches (§13 面板布局). Each run reports
    /// what the window shows right after launch, then (but for `report`) puts the panels in
    /// the named state through the same actions the menu uses, and quits normally. The panel
    /// states live in the app's own defaults: the caller saves and restores them.
    func selfTestPanelState() async {
        func log(_ s: String) { appLog.info("SELFTEST panelState: \(s, privacy: .public)") }
        guard let w = window else { NSApp.terminate(nil); return }
        w.orderFrontRegardless()
        func state() -> String {
            "files \(filesForTests.view.isHidden ? "hidden" : "shown"), sessions \(sessionsForTests.view.isHidden ? "hidden" : "shown"), bottom \(centerForTests.dock.view.isHidden ? "hidden" : "shown"), maximised \(zoomed.map { "\($0)" } ?? "no")"
        }
        let phase = UserDefaults.standard.string(forKey: "selfTestPhase") ?? "report"
        log("at launch (\(phase)): \(state()), tabs \(centerForTests.sessions.count)")
        // With a tab the window is saved and restored (§13 恢复窗口和标签); without one the
        // next launch starts a fresh window.
        if UserDefaults.standard.bool(forKey: "selfTestWithTab"), centerForTests.sessions.isEmpty {
            openLocal()
            try? await Task.sleep(for: .seconds(1))
        }
        func set(files: Bool, sessions: Bool, bottom: Bool) {
            if zoomed != nil { setZoom(nil) }
            if filesForTests.view.isHidden == files { toggleFilesPanel(nil) }
            if sessionsForTests.view.isHidden == sessions { toggleSessionsPanel(nil) }
            if centerForTests.dock.view.isHidden == bottom { toggleBottomDock(nil) }
        }
        switch phase {
        case "hideAll": set(files: false, sessions: false, bottom: false)
        case "filesOnly": set(files: true, sessions: false, bottom: false)
        case "showAll": set(files: true, sessions: true, bottom: true)
        case "zoomTerminal": set(files: true, sessions: true, bottom: true); setZoom(.terminal)
        case "zoomOverFilesOnly": set(files: true, sessions: false, bottom: false); setZoom(.terminal)
        case "unzoom": setZoom(nil)
        default: break
        }
        try? await Task.sleep(for: .milliseconds(600))
        if phase != "report" { log("before quitting (\(phase)): \(state())") }
        NSApp.terminate(nil)
    }
}


extension MainWindowController {
    /// `-selfTest menuKeys`: which menu shortcuts libghostty takes first when a terminal has the
    /// keyboard (technical-design.md §16.2). A key it binds never reaches the menu. Logs; quits.
    func selfTestMenuKeys() async {
        func log(_ s: String) { appLog.info("SELFTEST menuKeys: \(s, privacy: .public)") }
        guard let window else { NSApp.terminate(nil); return }
        window.level = .floating
        window.orderFrontRegardless()
        openLocal()
        try? await Task.sleep(for: .seconds(2))
        guard let tab = centerForTests.active, let surface = tab.surfaceForTests else { log("no local tab"); NSApp.terminate(nil); return }
        tab.focus()
        try? await Task.sleep(for: .milliseconds(300))
        // US layout key codes.
        let codes: [String: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
            "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
            "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
            "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50, "return": 36, "tab": 48, "space": 49, "delete": 51,
            "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126, "f2": 120,
        ]
        let chars: [String: String] = ["return": "\r", "tab": "\t", "space": " ", "delete": "\u{7F}", "escape": "\u{1B}",
                                       "left": "\u{F702}", "right": "\u{F703}", "down": "\u{F701}", "up": "\u{F700}", "f2": "\u{F705}"]
        var caught: [String] = [], free: [String] = [], unknown: [String] = []
        for top in NSApp.mainMenu?.items ?? [] {
            for item in top.submenu?.items ?? [] where !item.keyEquivalent.isEmpty && item.submenu == nil {
                guard let c = ShortcutCenter.combo(key: item.keyEquivalent, mask: item.keyEquivalentModifierMask) else { continue }
                let name = "\(c.display) \(item.title)"
                guard let code = codes[c.key] else { unknown.append(name); continue }
                let base = chars[c.key] ?? c.key
                let typed = c.shift ? (base.count == 1 && base.first!.isLetter ? base.uppercased() : base) : base
                guard let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: ShortcutCenter.mask(c),
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: typed, charactersIgnoringModifiers: base,
                                                isARepeat: false, keyCode: code) else { continue }
                if surface.isBindingForTests(ev) { caught.append(name) } else { free.append(name) }
            }
        }
        // What 设置 ▸ 快捷键 lists, and what the menu bar has that it does not.
        let listed = Set(ShortcutCenter.shared.entries.compactMap { $0.item.map(ObjectIdentifier.init) })
        var missing: [String] = []
        func walk(_ m: NSMenu, _ path: String) {
            for item in m.items where !item.isSeparatorItem {
                if let sub = item.submenu { walk(sub, path + item.title + " ▸ "); continue }
                if !listed.contains(ObjectIdentifier(item)) {
                    let key = ShortcutCenter.combo(key: item.keyEquivalent, mask: item.keyEquivalentModifierMask)?.display ?? "—"
                    missing.append("\(path)\(item.title) [\(key)] \(item.action.map { NSStringFromSelector($0) } ?? "no action")")
                }
            }
        }
        if let main = NSApp.mainMenu { walk(main, "") }
        var byCategory: [String: [String]] = [:], order: [String] = []
        for e in ShortcutCenter.shared.entries {
            if byCategory[e.category] == nil { order.append(e.category) }
            byCategory[e.category, default: []].append("\(e.title)=\(ShortcutCenter.shared.combo(for: e)?.display ?? "—")")
        }
        for c in order { log("listed [\(c)] (\(byCategory[c]!.count)): \(byCategory[c]!.joined(separator: " | "))") }
        log("in the menu bar but not listed (\(missing.count)): \(missing.joined(separator: " | "))")
        log("caught by libghostty (\(caught.count)): \(caught.joined(separator: " | "))")
        log("reach the menu (\(free.count)): \(free.joined(separator: " | "))")
        if !unknown.isEmpty { log("not checked: \(unknown.joined(separator: " | "))") }
        // How an unbind must spell a punctuation key to remove libghostty's default for it:
        // by key name (`comma`) or by the character (`,`). Applied to the engine for this run
        // only, then put back.
        func press(_ key: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags, typed: String? = nil) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: typed ?? key,
                             charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
        }
        let probes: [(label: String, ev: NSEvent?, name: String, char: String)] = [
            ("⌘,", press(",", 43, .command), "super+comma", "super+,"),
            ("⌘=", press("=", 24, .command), "super+equal", "super+="),
            ("⌘-", press("-", 27, .command), "super+minus", "super+-"),
            ("⌘[", press("[", 33, .command), "super+bracket_left", "super+["),
            ("⇧⌘]", press("]", 30, [.command, .shift], typed: "}"), "super+shift+bracket_right", "super+shift+]"),
            ("⌃⌘=", press("=", 24, [.command, .control]), "super+ctrl+equal", "super+ctrl+="),
            ("⇧⌘↑", press("\u{F700}", 126, [.command, .shift]), "super+shift+up", "super+shift+up"),
            ("⌘1", press("1", 18, .command), "super+1", "super+digit_1"),
            ("⌘9", press("9", 25, .command), "super+9", "super+digit_9"),
            ("⌘Home", press("\u{F729}", 115, .command), "super+home", "super+home"),
            ("⌘PageUp", press("\u{F72C}", 116, .command), "super+page_up", "super+page_up"),
        ]
        let base = AppContext.shared.terminalConfig(AppContext.shared.settings.preferences)
        for (label, ev, name, char) in probes {
            guard let ev else { continue }
            let before = surface.isBindingForTests(ev)
            var c = base; c.keybinds = [ "keybind = \(name)=unbind" ] + base.keybinds
            TerminalEngine.shared.apply(config: c)
            let byName = surface.isBindingForTests(ev)
            c = base; c.keybinds = [ "keybind = \(char)=unbind" ] + base.keybinds
            TerminalEngine.shared.apply(config: c)
            let byChar = surface.isBindingForTests(ev)
            c = base; c.keybinds = [ "keybind = \(name)=clear_screen" ] + base.keybinds
            TerminalEngine.shared.apply(config: c)
            let boundByName = surface.isBindingForTests(ev)
            TerminalEngine.shared.apply(config: base)
            log("spelling \(label): bound=\(before); after unbind \(name) bound=\(byName); after unbind \(char) bound=\(byChar); bind \(name) catches it=\(boundByName)")
        }
        TerminalEngine.shared.apply(config: base)
        // A changed menu command on a punctuation key: libghostty lets go of its old key. Only
        // the engine is given the lines; the user's shortcuts are not touched.
        if let prev = ShortcutCenter.shared.entries.first(where: { $0.id == "menu.previousPane:" }), let ev = press("[", 33, .command) {
            var m = ShortcutMap()
            m.set(KeyCombo("j", command: true, control: true), for: prev.id, default: prev.defaultCombo)
            var c = base; c.keybinds = ShortcutConfig.keybindLines(ShortcutCenter.shared.bindings, m)
            TerminalEngine.shared.apply(config: c)
            log("上一个区域 moved to ⌃⌘J: libghostty still takes ⌘[=\(surface.isBindingForTests(ev))")
            TerminalEngine.shared.apply(config: base)
        }

        // ⌘1 (goto_tab:1): which unbind lines free it.
        if let ev = press("1", 18, .command) {
            for set in [["super+1", "super+digit_1"], ["super+physical:one"], ["super+physical:digit_1"], ["super+one"], ["super+1", "super+physical:one"]] {
                var c = base; c.keybinds = set.map { "keybind = \($0)=unbind" } + base.keybinds
                TerminalEngine.shared.apply(config: c)
                log("cmd-1 after unbinding \(set): bound=\(surface.isBindingForTests(ev))")
            }
            TerminalEngine.shared.apply(config: base)
        }

        // The tab and scroll keys are now carTerm's own lines in the config (§16.2 补全): with
        // the defaults they still act, and a moved one lets go of its old key.
        if let one = ShortcutCenter.shared.entries.first(where: { $0.id == "terminal.goto_tab:1" }), let ev = press("1", 18, .command) {
            let second = centerForTests.openTab(nil)
            try? await Task.sleep(for: .seconds(1.5))
            second.focus()
            try? await Task.sleep(for: .milliseconds(300))
            let before = centerForTests.active === second
            _ = window.performKeyEquivalent(with: ev)
            try? await Task.sleep(for: .milliseconds(500))
            log("two tabs, cmd-1 pressed in the second: second in front before=\(before), first in front after=\(centerForTests.active === tab)")
            var m = ShortcutMap()
            m.set(KeyCombo("j", command: true, control: true), for: one.id, default: one.defaultCombo)
            var c = base; c.keybinds = ShortcutConfig.keybindLines(ShortcutCenter.shared.bindings, m)
            TerminalEngine.shared.apply(config: c)
            let moved = press("j", 38, [.command, .control]).map { surface.isBindingForTests($0) } ?? false
            log("goto_tab:1 moved to ⌃⌘J: libghostty still takes ⌘1=\(surface.isBindingForTests(ev)), takes ⌃⌘J=\(moved)")
            TerminalEngine.shared.apply(config: base)
            centerForTests.closeTab(second.id, quietly: true)
            tab.focus()
            try? await Task.sleep(for: .milliseconds(300))
        }

        // Terminal keys that have no menu item: does libghostty bind them by default?
        let extra: [(String, NSEvent?)] = [
            ("⌘1", press("1", 18, .command)), ("⌘8", press("8", 28, .command)), ("⌘9", press("9", 25, .command)),
            ("⌘Home", press("\u{F729}", 115, .command)), ("⌘End", press("\u{F72B}", 119, .command)),
            ("⌘PageUp", press("\u{F72C}", 116, .command)), ("⌘PageDown", press("\u{F72D}", 121, .command)),
            ("⇧PageUp", press("\u{F72C}", 116, .shift)), ("⌘↑", press("\u{F700}", 126, .command)), ("⌘↓", press("\u{F701}", 125, .command)),
            ("⌥⌘↑", press("\u{F700}", 126, [.command, .option])), ("⌘⌫", press("\u{7F}", 51, .command)), ("⌘↩", press("\r", 36, .command)),
        ]
        log("unlisted terminal keys bound by libghostty: \(extra.compactMap { n, e in e.map { surface.isBindingForTests($0) ? n : nil } ?? nil })")
        // The shortcuts page: can its list be scrolled to the 显示 group?
        (NSApp.delegate as? AppDelegate)?.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(600))
        if let prefsWC = (NSApp.delegate as? AppDelegate)?.preferencesForTests {
            prefsWC.select(.keys)
            try? await Task.sleep(for: .milliseconds(600))
            let tv = prefsWC.shortcuts.tableForTests
            let sv = tv.enclosingScrollView
            log("shortcuts list: \(tv.numberOfRows) rows, table height \(Int(tv.frame.height)), visible height \(Int(sv?.contentView.bounds.height ?? 0)), rows visible at once \(tv.rows(in: tv.visibleRect).length), scroller style \(sv?.scrollerStyle == .overlay ? "overlay (hidden until scrolling)" : "legacy (always shown)")")
            prefsWC.window?.close()
        }

        // ⌘, the way AppKit routes it: the window's views first, then the menu.
        tab.focus()
        try? await Task.sleep(for: .milliseconds(300))
        let delegate = NSApp.delegate as? AppDelegate
        let openBefore = delegate?.preferencesForTests?.window?.isVisible == true
        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: ",",
                                     charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43) {
            let terminalFocused = window.firstResponder === surface.view || (window.firstResponder as? NSView)?.isDescendant(of: surface.view) == true
            let byTerminal = window.performKeyEquivalent(with: ev)
            let byMenu = byTerminal ? false : (NSApp.mainMenu?.performKeyEquivalent(with: ev) ?? false)
            try? await Task.sleep(for: .milliseconds(800))
            let pw = delegate?.preferencesForTests?.window
            log("cmd-comma with the terminal focused=\(terminalFocused): taken by the terminal=\(byTerminal) by the menu=\(byMenu); settings open before=\(openBefore) after=\(pw?.isVisible == true)")
            pw?.close()
        }
        centerForTests.closeTab(tab.id)
        try? await Task.sleep(for: .milliseconds(300))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest configEdit -selfTestSSHConfig <file>` (§5.5): a host of the ssh config can be
    /// edited from the sessions panel's row menu, in its file at its `Host` line; the list follows
    /// an edit. Needs `-selfTestEditor` too (e.g. `/usr/bin/vim -u NONE -i NONE -N`): the
    /// user's own editor would run with their vimrc and write their ~/.viminfo, whatever HOME
    /// the app was given (the tab's login resets it).
    func selfTestConfigEdit() async {
        func log(_ s: String) { appLog.info("SELFTEST configEdit: \(s, privacy: .public)") }
        guard let w = window, let config = AppContext.shared.sshConfigPath,
              UserDefaults.standard.string(forKey: "selfTestEditor") != nil else {
            log("needs -selfTestSSHConfig and -selfTestEditor"); NSApp.terminate(nil); return
        }
        w.level = .floating
        w.orderFrontRegardless()
        let sp = sessionsForTests
        let center = centerForTests
        sp.reload()
        try? await Task.sleep(for: .milliseconds(500))
        func menu(_ alias: String) -> String {
            guard let i = sp.shownForTests.firstIndex(of: alias) else { return "\(alias) not in the list" }
            sp.tableForTests.selectRowIndexes([i], byExtendingSelection: false)
            return sp.rowMenuForTests().filter { !$0.hidden }.map { $0.enabled ? $0.title : "(\($0.title))" }.joined(separator: " | ")
        }
        log("list: \(sp.shownForTests.map { Machines.name($0) })")
        log("menu for an included host: \(menu("fake-gw"))")
        log("menu for this Mac: \(menu(Machines.mac))")
        if DemoMode.isOn {      // demo settings are a domain of their own, emptied at each launch
            AppContext.shared.settings.saveHost(SavedHost(name: "fake-saved", hostName: "10.3.3.3"))
            try? await Task.sleep(for: .milliseconds(500))
            log("menu for a connection saved in carTerm: \(menu("fake-saved"))")
        }

        // 在 … 中编辑…: the editor opens the included file at the host's line.
        let tabs = center.sessions.count
        func edit() { if let l = AppContext.shared.configLocation(of: "fake-gw") { editLocal(l.path, line: l.line) } }
        edit()
        try? await Task.sleep(for: .seconds(3))
        guard let ed = center.active, ed.editingFile != nil else { log("no editor tab"); NSApp.terminate(nil); return }
        log("editor tab: \(ed.tabTitle), file \((ed.editingFile! as NSString).lastPathComponent), tabs \(tabs) -> \(center.sessions.count)")
        _ = ed.typeInTerminal(":echo 'cursor-on-line-' . line('.')", pressReturn: true, focus: true)
        try? await Task.sleep(for: .seconds(1))
        let rows = (0..<300).compactMap { ed.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty }
        log("editor shows: \(rows.prefix(2).joined(separator: " ⏎ ")) … \(rows.first { $0.contains("cursor-on-line-") } ?? "no echo; last: \(rows.last ?? "")")")
        // Asked again while it is open: the same tab comes forward.
        center.select(center.sessions.first!.id)
        try? await Task.sleep(for: .milliseconds(300))
        edit()
        try? await Task.sleep(for: .milliseconds(800))
        log("asked again: tabs \(center.sessions.count), the editor in front=\(center.active === ed)")
        _ = ed.typeInTerminal(":q!", pressReturn: true, focus: true)
        try? await Task.sleep(for: .seconds(1.5))
        if center.sessions.contains(where: { $0 === ed }) { center.closeTab(ed.id, quietly: true) }

        // An edit made outside: the list follows when a tab is switched to.
        try? "\nHost fake-new\n  HostName 10.9.9.9\n".appendLine(to: config)
        try? await Task.sleep(for: .milliseconds(1100))      // a new modification second
        let before = sp.shownForTests.contains("fake-new")
        sp.refreshIfConfigChanged()
        try? await Task.sleep(for: .milliseconds(300))
        log("host added to the file: listed before the check=\(before), after=\(sp.shownForTests.contains("fake-new"))")
        NSApp.terminate(nil)
    }
}

private extension String {
    func appendLine(to path: String) throws {
        let h = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(utf8))
    }
}

extension MainWindowController {
    /// `-selfTest triggers -demo YES -demoHome <dir> -selfTestControlDir <dir>` (§17): rules on
    /// a local terminal's output mark the tab, post notifications (logged, not shown), fire on
    /// an unfinished prompt, stay out of full-screen programs and do not slow a flood; the
    /// highlight and the editor sheet are captured from outside. Demo settings only.
    func selfTestTriggers() async {
        func log(_ s: String) { appLog.info("SELFTEST triggers: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let app = NSApp.delegate as? AppDelegate else { log("needs -demo"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String, _ win: NSWindow) async {
            if UserDefaults.standard.string(forKey: "selfTestPictures") != nil { await DebugDesignTests.picture(win, name); return }
            guard let dir = UserDefaults.standard.string(forKey: "selfTestControlDir") else { return }
            let f = win.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        let ctx = AppContext.shared
        log("first launch: \(ctx.triggers.count) example rules, all off=\(ctx.triggers.allSatisfy { !$0.enabled })")
        ctx.updateTriggers([
            Trigger(name: "mark", pattern: "deploy failed", markTab: true),
            Trigger(name: "note", pattern: "build (ok|broken)", ignoreCase: true, notify: .always),
            Trigger(name: "prompt", pattern: "Passphrase:", instant: true, notify: .always),
            Trigger(name: "red", pattern: "disk .* full", foreground: .red),
            Trigger(name: "band", pattern: "job \\d+ failed", background: .yellow),
        ])
        let c = centerForTests
        let a = c.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        let b = c.openTab(nil)
        try? await Task.sleep(for: .seconds(1.5))
        func fired(_ rule: String) -> Int { TriggerLog.shared.entries.filter { $0.rule == rule }.count }
        func screen(_ s: SessionViewController) -> [String] { (0..<60).compactMap { s.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty } }

        // Tab A is behind B. The words are put together by printf, so the command as typed
        // (which the shell echoes, and triggers see like any output) does not match.
        _ = a.typeInTerminal("printf 'deploy fai%s\\n' led; printf 'BUILD %s\\n' ok", pressReturn: true, focus: false)
        _ = await wait(4) { fired("mark") == 1 && fired("note") == 1 }
        log("in a tab behind: mark fired \(fired("mark")), note fired \(fired("note")); the tab is marked=\(a.needsAttention), the tab in front is not=\(!b.needsAttention)")
        log("logged: \(TriggerLog.shared.entries.map { "[\($0.rule)] \($0.line)" })")

        // The quiet time: three more matches at once give one notification's worth.
        _ = a.typeInTerminal("for i in 1 2 3; do printf 'build bro%s\\n' ken; done", pressReturn: true, focus: false)
        _ = await wait(4) { fired("note") == 4 }
        log("three more builds at once: note fired \(fired("note")) in the log (notifications are in the lines above this one, tagged notification)")

        // A prompt that does not end its line.
        let before = fired("prompt")
        _ = a.typeInTerminal("printf 'Passph%s' rase:; sleep 2; echo", pressReturn: true, focus: false)
        let early = await wait(1.2) { fired("prompt") == before + 1 }
        try? await Task.sleep(for: .seconds(2))
        log("unfinished prompt: fired while the line stood open=\(early); after the line ended still once=\(fired("prompt") == before + 1)")

        // A full-screen program's screen is not output.
        let marks = fired("mark")
        _ = a.typeInTerminal("printf '\\033[?1049hdeploy fai%s\\n' led; sleep 1; printf '\\033[?1049l'", pressReturn: true, focus: false)
        try? await Task.sleep(for: .seconds(2))
        log("the same words inside the alternate screen: mark fired \(fired("mark") - marks) more")

        // A flood: with the rules on and off, how long until the shell is back.
        func flood(_ tag: String) async -> Double {
            let start = Date()
            // The marker is put together by the shell: the command as echoed does not hold it.
            _ = a.typeInTerminal("clear; seq 1 400000 | sed 's/$/ deploy ok/'; echo flood-\(tag)-$((6*7))", pressReturn: true, focus: false)
            _ = await wait(90) { screen(a).contains { $0.hasPrefix("flood-\(tag)-42") } }
            return Date().timeIntervalSince(start)
        }
        let rules = ctx.triggers
        ctx.updateTriggers([])
        try? await Task.sleep(for: .milliseconds(300))
        let without = await flood("off")
        ctx.updateTriggers(rules)
        try? await Task.sleep(for: .milliseconds(300))
        let withRules = await flood("on")
        let dropped = TriggerLog.shared.dropped
        log(String(format: "400000 lines: %.1f s without rules, %.1f s with them; lines not matched (backlog full): %d", without, withRules, dropped))
        _ = await wait(20) { a.triggerBacklogForTests == 0 }

        // The highlights, on screen for the capture.
        c.select(a.id)
        try? await Task.sleep(for: .milliseconds(500))
        _ = a.typeInTerminal("clear; printf 'disk sda1 is f%s\\n' ull; printf 'job 42 fai%s in 3s\\n' led; echo 'error: nothing matched here'; ls -l /usr | head -3",
                             pressReturn: true, focus: true)
        try? await Task.sleep(for: .seconds(1.5))
        log("screen for the capture: \(screen(a).suffix(8))")
        await scene("highlight", w)

        // The sheet.
        app.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(700))
        if let prefs = app.preferencesForTests, let pw = prefs.window {
            pw.level = .floating
            pw.setFrameTopLeftPoint(NSPoint(x: 160, y: (NSScreen.screens.first?.frame.height ?? 900) - 60))
            prefs.select(.terminal)
            // Above the test's own (floating) main window.
            pw.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            pw.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            await scene("terminal-page", pw)
            TriggersEditor.present(in: pw)
            try? await Task.sleep(for: .milliseconds(700))
            if let e = TriggersEditor.currentForTests {
                e.selectForTests(1)
                e.setSampleForTests("12:00 Build OK in 3s")
                log("sheet: \(e.rulesForTests.count) rules; sample against “note”: \(e.sampleResultForTests); log shows \(e.logForTests.split(separator: "\n").count) lines")
                e.setScopeForTests(1, ["web-01", "db-prod"])
                log("for: \(e.placesForTests); effective on web-01 \(ctx.style(for: ctx.target(for: "web-01")).triggers.count), on nas \(ctx.style(for: ctx.target(for: "nas")).triggers.count), here \(ctx.style(for: nil).triggers.count)")
                await scene("sheet", pw.frame.union(e.sheetForTests.frame).isEmpty ? pw : e.sheetForTests)
                e.setScopeForTests(2, ["web-01"])
                log("for: \(e.placesForTests); effective on web-01 \(ctx.style(for: ctx.target(for: "web-01")).triggers.count), here \(ctx.style(for: nil).triggers.count)")
                e.setScopeForTests(0, [])
                e.addForTests()
                e.setPatternForTests("(unclosed")
                log("a new rule with a bad pattern: \(e.problemForTests.prefix(60)); rules saved=\(ctx.triggers.count), effective highlight+acting rules unchanged")
                e.setSampleForTests("anything")
                log("its sample result is empty=\(e.sampleResultForTests.isEmpty)")
                e.removeForTests()
                log("removed again: \(ctx.triggers.count) rules")
                e.closeForTests()
            }
            try? await Task.sleep(for: .milliseconds(400))
            pw.close()
        }
        c.closeTab(b.id, quietly: true)
        c.closeTab(a.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(400))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest profiles -demo YES -demoHome <dir> -selfTestControlDir <dir>` (§18): a profile
    /// made in the settings page and given to this Mac changes its open terminals at once —
    /// colours, font size, the timestamp column, the output colouring's palette, the triggers —
    /// and only them; an app-wide configuration change leaves it; removing it puts the default
    /// back. Captured from outside. Demo settings only.
    func selfTestProfiles() async {
        func log(_ s: String) { appLog.info("SELFTEST profiles: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let app = NSApp.delegate as? AppDelegate else { log("needs -demo"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String, _ win: NSWindow) async {
            if UserDefaults.standard.string(forKey: "selfTestPictures") != nil { await DebugDesignTests.picture(win, name); return }
            guard let dir = UserDefaults.standard.string(forKey: "selfTestControlDir") else { return }
            let f = win.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let ctx = AppContext.shared
        let local = SettingsStore.localBookmarksKey
        ctx.updateTriggers([Trigger(name: "default-rule", pattern: "deploy failed", markTab: true)])
        let c = centerForTests
        let a = c.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        guard let surface = a.surfaceForTests else { log("no terminal"); NSApp.terminate(nil); return }
        func show() { _ = a.typeInTerminal("clear; ls -l /usr | head -4; echo error warning ok 42; printf 'deploy fai%s\\n' led", pressReturn: true, focus: false) }
        show()
        try? await Task.sleep(for: .seconds(1.5))
        let grid0 = surface.gridSizeForTests
        log("default profile: grid \(grid0), own style=\(ctx.style(for: nil).profile != nil), fired \(TriggerLog.shared.entries.map(\.rule))")

        // The settings page: a new profile, its look, and this Mac assigned to it.
        app.showPreferences(nil)
        try? await Task.sleep(for: .milliseconds(700))
        guard let prefs = app.preferencesForTests, let pw = prefs.window else { log("no settings window"); NSApp.terminate(nil); return }
        pw.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        pw.setFrameTopLeftPoint(NSPoint(x: 180, y: (NSScreen.screens.first?.frame.height ?? 900) - 60))
        prefs.select(.look)
        pw.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(500))
        await scene("page-default", pw)
        LookSheet.present(nil, in: pw)
        try? await Task.sleep(for: .milliseconds(500))
        guard let sheet = LookSheet.currentForTests else { log("no sheet"); NSApp.terminate(nil); return }
        log("machines offered \(sheet.machinesForTests.titlesForTests.prefix(4))")
        sheet.setForTests(name: "", theme: "solarized-light", size: 16, machines: [local, "web-01"])
        await scene("sheet", pw.attachedSheet ?? pw)
        log("before OK: looks \(ctx.settings.profiles.count), grid \(surface.gridSizeForTests)")
        sheet.okForTests()
        guard let made = ctx.settings.profiles.first else { log("no look made"); NSApp.terminate(nil); return }
        // Its own rules: for these two only; the other is for all but them.
        ctx.updateTriggers([Trigger(name: "default-rule", pattern: "deploy failed", markTab: true, except: [local, "web-01"]),
                            Trigger(name: "own-rule", pattern: "deploy failed", background: .red, markTab: true, only: [local])])
        try? await Task.sleep(for: .seconds(1))
        log("the table: \(prefs.looks.rowsForTests)")
        prefs.looks.selectForTests(0)
        try? await Task.sleep(for: .milliseconds(300))
        await scene("page-look", pw)
        prefs.looks.editForTests()
        try? await Task.sleep(for: .milliseconds(300))
        LookSheet.currentForTests?.cancelForTests()
        pw.orderOut(nil)

        TriggerLog.shared.clearForTests()
        show()
        try? await Task.sleep(for: .seconds(1.5))
        log("this Mac on the profile: grid \(grid0) -> \(surface.gridSizeForTests); fired \(TriggerLog.shared.entries.map(\.rule)); another host still default=\(ctx.style(for: ctx.target(for: "web-02")).profile == nil)")
        await scene("terminal-profile", w)

        // A second tab on the same host gets the profile from the start.
        let b = c.openTab(nil)
        try? await Task.sleep(for: .seconds(1.5))
        log("a new tab on this Mac: grid \(b.surfaceForTests?.gridSizeForTests ?? "-")")
        c.closeTab(b.id, quietly: true)
        // An app-wide configuration change (a shortcut) does not take the look away.
        ctx.updateShortcuts(ctx.settings.shortcuts)
        try? await Task.sleep(for: .seconds(1))
        log("after the app's configuration was applied again: grid \(surface.gridSizeForTests)")
        // The profile edited while in use.
        var all = ctx.settings.profiles
        all[0].fontSize = nil
        ctx.updateProfiles(all)
        try? await Task.sleep(for: .seconds(1))
        log("size back to the default's, theme kept: grid \(surface.gridSizeForTests)")
        await scene("terminal-theme-only", w)
        // Removed: the default again.
        ctx.removeProfile(made.id)
        try? await Task.sleep(for: .seconds(1))
        TriggerLog.shared.clearForTests()
        show()
        try? await Task.sleep(for: .seconds(1.5))
        log("profile removed: grid \(surface.gridSizeForTests), host's assignment cleared=\(ctx.settings.hostSettings(for: local).profile == nil), fired \(TriggerLog.shared.entries.map(\.rule))")
        await scene("terminal-back", w)
        c.closeTab(a.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(400))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest layout -demo YES -demoHome <dir>`: takes the window through the states in
    /// which content used to be squeezed into a panel of no size (§13 面板布局): start-up,
    /// every panel collapsed and shown, each dock page, zooming, tabs and splits coming and
    /// going, a very small window. The runner counts AppKit's constraint complaints of this
    /// process afterwards; this only logs what it did.
    func selfTestLayout() async {
        func log(_ s: String) { appLog.info("SELFTEST layout: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window else { log("needs -demo"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        func pause(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        let c = centerForTests
        let a = c.openTab(nil)
        await pause(1500)
        for _ in 0..<2 {
            toggleFilesPanel(nil); await pause()
            toggleSessionsPanel(nil); await pause()
            toggleBottomDock(nil); await pause()
        }
        for page in [BottomDockViewController.Page.transfers, .localShell, .sender, .history, .forwards] {
            c.showDock(page); await pause()
        }
        c.setDockHidden(true); await pause()
        c.showDock(.sender); await pause()
        for _ in 0..<2 { toggleZoom(nil); await pause() }
        let b = c.openTab(nil); await pause(900)
        let third = c.openTab(nil); await pause(900)
        c.split(nil, .right); await pause(1200)
        c.split(nil, .down); await pause(1200)
        let frame = w.frame
        for size in [NSSize(width: 420, height: 260), NSSize(width: 200, height: 140), frame.size] {
            w.setFrame(NSRect(origin: frame.origin, size: size), display: true); await pause(500)
        }
        for s in c.sessions where s !== a { c.closeTab(s.id, quietly: true); await pause(200) }
        _ = (b, third)
        if !filesForTests.view.isHidden { toggleFilesPanel(nil) }
        if !sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
        c.setDockHidden(true)
        await pause(500)
        // Buttons placed by frame that also carry a size constraint: the two can disagree.
        var odd: [String] = []
        func walk(_ v: NSView, _ path: String) {
            if let b = v as? NSButton, b.translatesAutoresizingMaskIntoConstraints,
               b.constraints.contains(where: { $0.firstAttribute == .height || $0.firstAttribute == .width }) {
                odd.append("\(path) frame \(Int(b.frame.width))x\(Int(b.frame.height)) tip=\(b.toolTip?.prefix(12) ?? "-")")
            }
            for s in v.subviews { walk(s, path + "/" + String(describing: type(of: s))) }
        }
        if let root = w.contentView { walk(root, "") }
        log("frame-placed buttons with size constraints: \(odd)")
        log("done: panels toggled, 5 dock pages, zoom, 5 tabs in 3 groups, window down to 200x140 and back")
        c.closeTab(a.id, quietly: true)
        await pause(300)
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest git -selfTestRepo <dir> -selfTestGit /usr/bin/git -demo YES -demoHome <dir>
    /// -selfTestIgnoreActive YES -selfTestControlDir <dir>` (§19): the files panel on a scratch
    /// repository (made by the runner, with branches, a merge and every kind of change): the
    /// tree's marks, the Git view, a diff and a commit in tabs, what git costs while nothing
    /// changes, and how changes made outside are noticed. Captured from outside.
    /// Rows where two lines of different colours run down the same lane (what the first
    /// version of the history drew when a branch left main): none, if the layout is right.
    static func overlaps(_ rows: [Git.Row]) -> [Int] {
        rows.indices.filter { i in
            let r = rows[i]
            var above: [Int: Int] = [:], below: [Int: Int] = [:]
            var clash = false
            for s in r.segments {
                if let f = s.from { if let c = above[f], c != s.colour { clash = true }; above[f] = s.colour }
                if let t = s.to { if let c = below[t], c != s.colour { clash = true }; below[t] = s.colour }
            }
            return clash
        }
    }

    func selfTestGit() async {
        func log(_ s: String) { appLog.info("SELFTEST git: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let repo = UserDefaults.standard.string(forKey: "selfTestRepo") else { log("needs -demo and -selfTestRepo"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String) async {
            guard let dir = UserDefaults.standard.string(forKey: "selfTestControlDir") else { return }
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        /// git from outside the app, as someone in a terminal would run it; what it printed.
        @discardableResult
        func outside(_ args: String...) -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-c", "user.name=demo", "-c", "user.email=demo@example.com", "-c", "commit.gpgsign=false", "-C", repo] + args
            p.environment = ["HOME": NSTemporaryDirectory(), "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "PATH": "/usr/bin:/bin"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            try? p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self).split(separator: "\n").joined(separator: " | ")
        }
        // Not over the terminal, as in focus mode: there it goes away with the first tab opened,
        // and an unseen Git view does not refresh.
        if zoomed != nil { setZoom(nil) }
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        if !sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
        let c = centerForTests
        let a = c.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        let f = filesForTests
        let git = f.git, pane = f.gitPaneForTests
        f.setFollowForTests(false)
        f.navigate(to: repo)
        _ = await wait(8) { git.state == .ready && git.status != nil }
        try? await Task.sleep(for: .milliseconds(600))
        func mark(_ rel: String, dir: Bool = false) -> String { git.mark(forPanelPath: repo + "/" + rel, isDirectory: dir)?.letter ?? "-" }
        log("in the repository: state \(git.state), branch \(git.status?.branch ?? "-"), button enabled=\(f.gitButtonEnabledForTests), title \(f.headerTitleForTests)")
        log("marks: app.py=\(mark("app.py")) staged.txt=\(mark("staged.txt")) notes.txt=\(mark("notes.txt")) moved.txt=\(mark("moved.txt")) README.md=\(mark("README.md")) src(folder)=\(mark("src", dir: true)) scratch(folder)=\(mark("scratch", dir: true)) docs(folder)=\(mark("docs", dir: true))")
        log("git commands so far (tree only): \(git.commandsRun); history loaded=\(git.commits.count)")
        f.expandForTests(repo + "/src")
        try? await Task.sleep(for: .seconds(1))
        await scene("tree")

        // Nothing changes: the regular check costs no git.
        let idle = git.commandsRun
        try? await Task.sleep(for: .seconds(7))
        log("7 s with nothing changing: \(git.commandsRun - idle) more git commands")

        // The Git view.
        f.toggleGit(nil)
        _ = await wait(8) { !git.commits.isEmpty }
        try? await Task.sleep(for: .milliseconds(600))
        log("git view: title \(f.headerTitleForTests), header “\(pane.headerForTests)”, changes \(pane.changeTextsForTests)")
        log("history: \(zip(git.commits, git.rows).map { "\($0.1.lane):\($0.0.subject.prefix(28))\($0.0.refs.isEmpty ? "" : " \($0.0.refs)")\($0.1.crossed.isEmpty ? "" : " crossing \($0.1.crossed)")" })")
        let headRow = git.commits.firstIndex { $0.refs.contains { $0.hasPrefix("HEAD") } } ?? 0
        log("the branch checked out: row \(headRow) on lane \(git.rows[headRow].lane), colour \(git.rows[headRow].colour); lines over one another: \(Self.overlaps(git.rows))")
        log("row heights (a long subject takes two lines): \(pane.historyRowHeightsForTests); text reaching out of its row: \(pane.clippedRowsForTests)")
        // A narrower and a wider panel: the rows follow the width.
        let wide = f.view.frame.width
        var report: [String] = []
        for w in [200, 420, wide] {
            setFilesPanelWidthForTests(CGFloat(w))
            try? await Task.sleep(for: .milliseconds(500))
            report.append("\(Int(f.view.frame.width)): heights \(pane.historyRowHeightsForTests.prefix(4)), out of row \(pane.clippedRowsForTests)")
            if w == 200 { await scene("narrow") }
            if w == 420 { await scene("wide") }
        }
        log("panel widths: \(report)")
        pane.hoverForTests(history: 2)
        try? await Task.sleep(for: .milliseconds(300))
        log("pointer over the third commit: lit row \(pane.hoveredForTests.map(String.init) ?? "none")")
        await scene("git")
        pane.hoverForTests(history: nil)

        // A file's changes and a commit, each in a tab.
        let tabs = c.sessions.count
        if let i = pane.changeTextsForTests.firstIndex(of: "M app.py") { pane.clickForTests(change: i) }
        _ = await wait(6) { c.sessions.count == tabs + 1 }
        try? await Task.sleep(for: .seconds(2))
        func screen(_ s: SessionViewController) -> [String] { (0..<(s.surfaceForTests?.rowMetrics.rows ?? 40)).compactMap { s.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty } }
        if let d = c.active, d !== a {
            log("diff tab: “\(d.tabTitle)”, shows \(screen(d).filter { $0.hasPrefix("+") || $0.hasPrefix("-") || $0.hasPrefix("@@") }.prefix(5))")
            await scene("diff")
            _ = d.typeInTerminal("q", pressReturn: false, focus: true)
            _ = await wait(5) { c.sessions.count == tabs }
            log("after q: tabs back to \(c.sessions.count == tabs)")
            if c.sessions.count != tabs { c.closeTab(d.id, quietly: true) }
        }
        // A click on a commit: its details beside it; the full diff from there.
        pane.clickForTests(commit: headRow)
        _ = await wait(6) { pane.detailsForTests?.filled == true }
        try? await Task.sleep(for: .milliseconds(500))
        log("popover: \(pane.detailsForTests?.textsForTests.map { $0.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(70) } ?? ["none"]); tabs still \(c.sessions.count == tabs)")
        await scene("popover")
        pane.detailsForTests?.openForTests()
        _ = await wait(6) { c.sessions.count == tabs + 1 }
        try? await Task.sleep(for: .seconds(2))
        log("after the popover's button: popover closed=\(pane.detailsForTests == nil)")
        if let d = c.active, d !== a {
            log("commit tab: “\(d.tabTitle)”, first lines \(screen(d).prefix(3))")
            _ = d.typeInTerminal("q", pressReturn: false, focus: true)
            _ = await wait(5) { c.sessions.count == tabs }
            if c.sessions.count != tabs { c.closeTab(d.id, quietly: true) }
        }
        c.select(a.id)

        // Changes made outside are noticed by the regular check.
        let before = (pane.changeTextsForTests, git.commits.count)
        outside("add", "app.py")
        let staged = await wait(6) { pane.changeTextsForTests.contains("M app.py") && pane.changeTextsForTests != before.0 }
        log("git add outside: noticed=\(staged), changes now \(pane.changeTextsForTests.prefix(4))")
        outside("commit", "-q", "-m", "Made outside")
        let committed = await wait(6) { git.commits.first?.subject == "Made outside" }
        log("git commit outside: noticed=\(committed), history \(before.1) -> \(git.commits.count), top “\(git.commits.first?.subject ?? "-")”")
        // More commits than a first page holds: the rest on request.
        for i in 1...70 { outside("commit", "-q", "--allow-empty", "-m", "Filler \(i)") }
        _ = await wait(8) { git.commits.first?.subject == "Filler 70" }
        let page = git.commits.count
        git.loadMore()
        _ = await wait(6) { git.commits.count > page }
        log("80 commits: first page \(page) with more to come=\(page == GitWatcher.page), after “earlier commits” \(git.commits.count), more left=\(git.hasMore)")

        // A folder inside the repository, and one outside it.
        f.toggleGit(nil)
        f.navigate(to: repo + "/src")
        _ = await wait(5) { git.repo?.prefix == "src/" }
        try? await Task.sleep(for: .milliseconds(800))
        log("in src: prefix “\(git.repo?.prefix ?? "-")”, util.py=\(git.mark(forPanelPath: repo + "/src/util.py", isDirectory: false)?.letter ?? "-"), state \(git.state)")
        f.navigate(to: (repo as NSString).deletingLastPathComponent)
        _ = await wait(5) { git.state == .notARepository }
        log("outside the repository: state \(git.state), button enabled=\(f.gitButtonEnabledForTests), marks none=\(git.marks == nil)")

        // With the marks switched off, browsing runs no git.
        var p = AppContext.shared.settings.preferences
        p.gitMarks = false
        AppContext.shared.updatePreferences(p)
        let off = git.commandsRun
        f.navigate(to: repo)
        try? await Task.sleep(for: .seconds(3))
        log("marks off, back in the repository: \(git.commandsRun - off) git commands, button still usable=\(f.gitButtonEnabledForTests), tree unmarked=\(git.mark(forPanelPath: repo + "/notes.txt", isDirectory: false) == nil)")
        f.toggleGit(nil)
        _ = await wait(6) { !git.commits.isEmpty }
        log("git view opened with marks off: history \(git.commits.count), commands \(git.commandsRun - off)")

        // The operations (§19.8). What git said goes to the log, not onto the window. The
        // repository gets an identity of its own only after a commit was tried without one:
        // nothing here may fall back to the author's name.
        pane.quietForTests = true
        outside("config", "user.useConfigOnly", "true")
        func changes() -> [String] { pane.changeTextsForTests }
        func row(_ text: String) -> Int { changes().firstIndex(of: text) ?? -1 }
        func branch() -> String { git.status?.branch ?? "-" }
        func said() -> String { (pane.lastErrorForTests ?? "nothing").replacingOccurrences(of: "\n", with: " ⏎ ").prefix(230).description }
        try? await Task.sleep(for: .milliseconds(500))
        log("ops, at first: changes \(changes()), buttons \(pane.changeButtonsForTests()), commit line: \(pane.commitStateForTests), arrows “\(pane.arrowsForTests)”")
        pane.hoverForTests(change: row("M src/util.py"))
        try? await Task.sleep(for: .milliseconds(200))
        log("pointer over util.py: buttons \(pane.changeButtonsForTests())")
        await pane.pressForTests(changeRow: row("M src/util.py"))
        log("+ on util.py: changes \(changes()); git status: \(outside("status", "--porcelain"))")
        pane.typeCommitForTests("Tune the util")
        pane.hoverForTests(change: row("U notes.txt"))
        try? await Task.sleep(for: .milliseconds(300))
        log("with a message: \(pane.commitStateForTests)")
        await scene("ops")
        pane.hoverForTests(change: nil)
        await pane.commitForTests()
        log("commit without an identity: git said “\(said())”; \(pane.commitStateForTests)")
        outside("config", "user.name", "demo")
        outside("config", "user.email", "demo@example.com")
        pane.lastErrorForTests = nil
        await pane.commitForTests()
        _ = await wait(4) { git.commits.first?.subject == "Tune the util" }
        log("commit: top “\(git.commits.first?.subject ?? "-")” by \(outside("log", "-1", "--format=%an <%ae>")), git said “\(said())”; \(pane.commitStateForTests); changes \(changes())")
        await pane.pressForTests(changeRow: changes().lastIndex { $0.hasPrefix("[") } ?? -1)
        log("+ on the group: \(changes())")
        await pane.pressForTests(changeRow: 0)
        log("− on the group: \(changes())")

        // Discarding asks first, every time.
        try? "# shop\n\nEdited.\n".write(toFile: repo + "/README.md", atomically: true, encoding: .utf8)
        git.reload()
        _ = await wait(4) { row("M README.md") >= 0 }
        log("menus: of a modified file \(pane.menuTitlesForTests(changeRow: row("M README.md"))), of an untracked one \(pane.menuTitlesForTests(changeRow: row("U notes.txt")))")
        var asked: [String] = []
        pane.confirmForTests = { asked.append($0); return false }
        await pane.chooseLastForTests(changeRow: row("M README.md"))
        log("discard, answered no: asked \(asked), still changed=\(row("M README.md") >= 0)")
        pane.confirmForTests = { asked.append($0); return true }
        await pane.chooseLastForTests(changeRow: row("M README.md"))
        await pane.chooseLastForTests(changeRow: row("U notes.txt"))
        log("discard, answered yes: asked \(asked.suffix(2)), README back=\((try? String(contentsOfFile: repo + "/README.md", encoding: .utf8))?.contains("Edited") == false), notes.txt there=\(FileManager.default.fileExists(atPath: repo + "/notes.txt")), changes \(changes())")
        pane.confirmForTests = nil

        // Branches.
        log("branch menu: \(await pane.branchMenuForTests())")
        await pane.chooseBranchForTests("feature/search")
        _ = await wait(4) { branch() == "feature/search" }
        _ = await wait(4) { git.commits.contains { $0.refs.contains { $0.hasPrefix("HEAD") } } }
        try? await Task.sleep(for: .milliseconds(400))
        let onSearch = git.commits.firstIndex { $0.refs.contains { $0.hasPrefix("HEAD") } }
        log("switched: header “\(pane.headerForTests)”, src/search.py on disk=\(FileManager.default.fileExists(atPath: repo + "/src/search.py")), git said “\(said())”")
        log("its commit is older than \(onSearch ?? -1) others: read \(git.commits.count) to reach it, on lane \(onSearch.map { git.rows[$0].lane } ?? -1), rows in view \(pane.visibleHistoryRowsForTests)")
        await scene("switched")
        try? "print(\"local\")\n".write(toFile: repo + "/app.py", atomically: true, encoding: .utf8)
        await pane.chooseBranchForTests("main")
        log("switch with a local change in the way: git said “\(said())”; still on \(branch())")
        pane.lastErrorForTests = nil
        await pane.performForTests(.discard(["app.py"]))
        await pane.chooseBranchForTests("main")
        log("after taking the change back: on \(branch())")
        await pane.performForTests(.createBranch("topic/new"))
        log("new branch: on \(branch()), menu \(await pane.branchMenuForTests()), git said “\(said())”")
        await pane.performForTests(.createBranch("bad..name"))
        log("a name git refuses: “\(said())”; still on \(branch())")
        pane.lastErrorForTests = nil

        // Push and pull, in a tab, against a bare repository beside this one.
        outside("init", "-q", "--bare", "../remote.git")
        outside("remote", "add", "origin", "../remote.git")
        log("arrows without an upstream: “\(pane.arrowsForTests)”")
        func sync(_ what: Git.Sync, until done: @escaping () -> Bool) async -> [String] {
            let n = c.sessions.count
            pane.syncForTests(what)
            _ = await wait(6) { c.sessions.count == n + 1 }
            guard let t = c.active, t !== a else { return ["no tab"] }
            _ = await wait(12) { done() }
            try? await Task.sleep(for: .seconds(1))
            let shown = ["“\(t.tabTitle)”"] + screen(t).prefix(12)
            if what == .push, branch() == "topic/new", pane.arrowsForTests.contains("(off)") { await scene("push") }
            _ = t.typeInTerminal("", pressReturn: true, focus: true)
            _ = await wait(5) { c.sessions.count == n }
            if c.sessions.count != n { c.closeTab(t.id, quietly: true) }
            return shown
        }
        let pushed = await sync(.push) { outside("ls-remote", "--heads", "origin").contains("topic/new") }
        _ = await wait(5) { git.status?.upstream != nil }
        log("first push: tab \(pushed); upstream now \(git.status?.upstream ?? "none"), arrows “\(pane.arrowsForTests)”")
        outside("commit", "-q", "--allow-empty", "-m", "Ahead")
        _ = await wait(6) { git.status?.ahead == 1 }
        log("a commit ahead: arrows “\(pane.arrowsForTests)”, header “\(pane.headerForTests)”")
        _ = await sync(.push) { outside("log", "-1", "--format=%s", "origin/topic/new") == "Ahead" }
        _ = await wait(5) { git.status?.ahead == 0 }
        log("pushed: arrows “\(pane.arrowsForTests)”")
        outside("reset", "-q", "--hard", "HEAD~1")
        _ = await wait(6) { git.status?.behind == 1 }
        log("one behind: arrows “\(pane.arrowsForTests)”")
        let pulled = await sync(.pull) { outside("log", "-1", "--format=%s") == "Ahead" }
        _ = await wait(5) { git.status?.behind == 0 }
        log("pulled: tab \(pulled.prefix(4)); arrows “\(pane.arrowsForTests)”, top “\(git.commits.first?.subject ?? "-")”")
        c.closeTab(a.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(400))
        NSApp.terminate(nil)
    }

    /// `-selfTest sftpInstall -selfTestSSHFile <ssh config> -selfTestHost <alias>
    /// [-selfTestPassword <pw>]` (§6.5): a host of a test ssh config (`-F`, nothing of the
    /// author's) whose server lacks the SFTP subsystem or `sftp-server`. The panel opens the
    /// channel directly, or offers the install; the install runs in a tab (the password typed
    /// there when asked) and the panel lists the home directory afterwards.
    func selfTestSFTPInstall() async {
        func log(_ s: String) { appLog.info("SELFTEST sftpInstall: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        // Without -selfTestSSHFile: the host as the app names it (~/.ssh/config), read only.
        guard DemoMode.isOn, let w = window, let alias = d.string(forKey: "selfTestHost"),
              let t = try? SSHTarget(alias, options: d.string(forKey: "selfTestSSHFile").map { ["-F", $0] } ?? []) else {
            log("needs -demo and -selfTestHost"); NSApp.terminate(nil); return
        }
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String) async {
            guard let dir = d.string(forKey: "selfTestControlDir") else { return }
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        func screen(_ s: SessionViewController) -> [String] { (0..<40).compactMap { s.surfaceForTests?.visibleRow($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        if !sessionsForTests.view.isHidden { toggleSessionsPanel(nil) }
        let c = centerForTests, f = filesForTests
        let service = AppContext.shared.registry.sftp(for: t)
        let started = Date()
        let tab = c.openTab(t)
        func settled() -> Bool {
            switch service.state {
            case .ready, .noServer, .unavailable: true
            default: false
            }
        }
        _ = await wait(40) { settled() }
        try? await Task.sleep(for: .milliseconds(800))
        func route() -> String { service.route.map { "\($0)" } ?? "none" }
        log("\(alias): \(service.state) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s, route \(route()), plan “\(service.installPlan?.command ?? "none")”, panel follows it=\(f.service === service)")
        log("panel says “\(f.statusTextForTests.replacingOccurrences(of: "\n", with: " ⏎ "))”, install button shown=\(f.installButtonShownForTests)")
        func listHome() async -> String {
            guard let c = try? service.browser(), let home = service.home else { return "no browser" }
            let names = ((try? await c.list(home)) ?? []).map(\.filename).filter { !$0.hasPrefix(".") }.sorted()
            return "home \(home): \(names.prefix(8))"
        }
        await scene("before")
        if service.state == .ready {
            log("ready without installing: \(await listHome())")
        } else if service.state == .noServer, service.installPlan != nil {
            let tabs = c.sessions.count
            var asked: String?
            f.confirmInstallForTests = { asked = $0; return true }
            f.installForTests()
            _ = await wait(10) { c.sessions.count == tabs + 1 }
            guard let install = c.active, install !== tab else { log("no install tab"); NSApp.terminate(nil); return }
            log("confirmation showed “\(asked ?? "-")”; tab “\(install.tabTitle)”")
            if let pw = d.string(forKey: "selfTestPassword") {
                let prompted = await wait(60) { screen(install).contains { $0.lowercased().contains("password") } }
                log("password asked=\(prompted): \(screen(install).last ?? "-")")
                _ = install.typeInTerminal(pw, pressReturn: true, focus: true)
            }
            let ended = await wait(240) { screen(install).contains { $0.contains("完成。") || $0.contains("没有成功") } }
            let shown = screen(install)
            log("install ended=\(ended): first \(shown.prefix(2)), last \(shown.suffix(3))")
            await scene("tab")
            _ = install.typeInTerminal("", pressReturn: true, focus: true)
            _ = await wait(6) { c.sessions.count == tabs }
            if c.sessions.count != tabs { c.closeTab(install.id, quietly: true) }
            c.select(tab.id)
            _ = await wait(30) { service.state == .ready }
            try? await Task.sleep(for: .milliseconds(800))
            log("after the tab closed: \(service.state), route \(route()), \(await listHome()), install button shown=\(f.installButtonShownForTests)")
            await scene("after")
        } else {
            log("nothing to install: \(service.state)")
        }
        c.closeTab(tab.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(600))
        NSApp.terminate(nil)
    }

    /// `-selfTest backgroundLine -selfTestHost <alias>` (§14.3 多行命令): a multi-line command
    /// in the host's background work, as the status bar and the recent list show it. Nothing
    /// runs on the host: the entry is only recorded.
    func selfTestBackgroundLine() async {
        func log(_ s: String) { appLog.info("SELFTEST backgroundLine: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard DemoMode.isOn, let w = window, let alias = d.string(forKey: "selfTestHost"), let t = try? SSHTarget(alias) else {
            log("needs -demo and -selfTestHost"); NSApp.terminate(nil); return
        }
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String) async {
            guard let dir = d.string(forKey: "selfTestControlDir") else { return }
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let c = centerForTests
        let tab = c.openTab(t)
        for _ in 0..<150 where AppContext.shared.registry.connection(for: t).state != .ready { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .seconds(1))
        let command = "cat > /tmp/notes.txt <<'EOF'\nfirst line of the note\nsecond line of the note\nEOF\nwc -l /tmp/notes.txt"
        let id = BackgroundCommands.shared.begin(host: t.value, kind: .command, text: command, cwd: "~")
        try? await Task.sleep(for: .milliseconds(600))
        let b = c.statusForTests.background
        log("running: shown=\(!b.isHidden), title “\(b.attributedTitle.string)”, one line=\(!b.attributedTitle.string.contains("\n")), height \(Int(b.frame.height)) fits \(Int(b.intrinsicContentSize.height))")
        await scene("running")
        BackgroundCommands.shared.finish(id, status: 0, detail: "2 /tmp/notes.txt")
        try? await Task.sleep(for: .milliseconds(400))
        c.showBackgroundHistory(nil)
        try? await Task.sleep(for: .milliseconds(800))
        log("done: title “\(b.attributedTitle.string)”")
        await scene("list")
        c.closeTab(tab.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(600))
        NSApp.terminate(nil)
    }

    /// `-selfTest sudoEdit -selfTestSSHFile <ssh config> -selfTestHost <alias> -selfTestFile <path>
    /// -selfTestPassword <pw>` (§6.4 用 sudo 编辑): the file panel's "用 sudo 编辑" on a
    /// root-owned file of a test server; the password typed in the tab, a line added in the
    /// server's vi and saved. The runner checks the file on the server afterwards.
    func selfTestSudoEdit() async {
        func log(_ s: String) { appLog.info("SELFTEST sudoEdit: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard DemoMode.isOn, let w = window, let cfg = d.string(forKey: "selfTestSSHFile"), let alias = d.string(forKey: "selfTestHost"),
              let path = d.string(forKey: "selfTestFile"), let pw = d.string(forKey: "selfTestPassword"),
              let t = try? SSHTarget(alias, options: ["-F", cfg]) else { log("missing arguments"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String) async {
            guard let dir = d.string(forKey: "selfTestControlDir") else { return }
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        func screen(_ s: SessionViewController) -> [String] { (0..<40).compactMap { s.surfaceForTests?.visibleRow($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        let c = centerForTests
        let tab = c.openTab(t)
        _ = await wait(30) { AppContext.shared.registry.connection(for: t).state == .ready }
        try? await Task.sleep(for: .seconds(1))
        let tabs = c.sessions.count
        editForTests(path, sudo: true)
        _ = await wait(6) { c.sessions.count == tabs + 1 }
        guard let ed = c.active, ed !== tab else { log("no editor tab"); NSApp.terminate(nil); return }
        let asked = await wait(20) { screen(ed).contains { $0.lowercased().contains("password") } }
        log("tab “\(ed.tabTitle)”, password asked=\(asked): \(screen(ed).suffix(2))")
        await scene("password")
        _ = ed.typeInTerminal(pw, pressReturn: true, focus: true)
        // The editor on sudoedit's copy: its name is a temp file, not the path.
        try? await Task.sleep(for: .seconds(2))
        log("editor shows \(screen(ed).suffix(3))")
        await scene("editor")
        _ = ed.typeInTerminal("Goadded with sudoedit by carTerm\u{1B}", pressReturn: false, focus: true)
        try? await Task.sleep(for: .milliseconds(500))
        _ = ed.typeInTerminal(":wq", pressReturn: true, focus: true)
        let closed = await wait(10) { !c.sessions.contains { $0 === ed } }
        log("after :wq: editor tab closed=\(closed)\(closed ? "" : ", shows \(screen(ed).suffix(3))")")
        c.closeTab(tab.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(600))
        NSApp.terminate(nil)
    }

    /// `-selfTest terminalTransfer -selfTestSSHFile <ssh config> -selfTestHost <alias> -selfTestFile <local file>
    /// [-selfTestZmodem 1]` (§6.6): in a server's terminal, in /tmp/ct: `rz` twice (the second
    /// skipped) and `sz` when the server has lrzsz, else `rz` brings the hint; then the
    /// Session menu's upload twice (the second overwrites) and download. The runner compares
    /// the files on the server and in the download folder.
    func selfTestTerminalTransfer() async {
        func log(_ s: String) { appLog.info("SELFTEST terminalTransfer: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard DemoMode.isOn, let w = window, let cfg = d.string(forKey: "selfTestSSHFile"), let alias = d.string(forKey: "selfTestHost"),
              let file = d.string(forKey: "selfTestFile"),
              let t = try? SSHTarget(alias, options: ["-F", cfg]) else { log("missing arguments"); NSApp.terminate(nil); return }
        let zmodem = d.bool(forKey: "selfTestZmodem")
        w.level = .floating
        w.orderFrontRegardless()
        func scene(_ name: String) async {
            guard let dir = d.string(forKey: "selfTestControlDir") else { return }
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "\(name) \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        let up = URL(fileURLWithPath: file)
        // Downloads into a folder of the test's own, never the user's Downloads.
        let dl = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-tt-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)
        let before = AppContext.shared.settings.preferences
        var p = before
        p.downloadDirectory = dl.path
        AppContext.shared.updatePreferences(p)
        TerminalTransfers.refreshDownloads()
        TerminalTransfers.filesForTests = [up]
        TerminalTransfers.overwriteForTests = true
        TerminalTransfers.pathForTests = up.lastPathComponent
        defer {
            TerminalTransfers.filesForTests = nil
            TerminalTransfers.overwriteForTests = nil
            TerminalTransfers.pathForTests = nil
            AppContext.shared.updatePreferences(before)
        }
        let c = centerForTests
        var tab = c.openTab(t)
        _ = await wait(30) { AppContext.shared.registry.connection(for: t).state == .ready }
        try? await Task.sleep(for: .seconds(1.5))
        // -selfTestTmuxSocket <name>: in a pane of tmux integration (session cartermtest on
        // that socket, made by the caller).
        if Self.tmuxSocket != nil {
            attachTmux(session: "cartermtest", on: t)
            guard await wait(25, { c.tmuxSessions.first?.state == .attached }), let pane = c.tmuxSessions.first?.allTabs.first else {
                log("tmux not attached"); NSApp.terminate(nil); return
            }
            tab = pane
            try? await Task.sleep(for: .seconds(1.5))
            log("in a tmux pane: \(tab.tabTitle)")
        }
        func screen() -> [String] {
            (0..<60).compactMap { tab.surfaceForTests?.visibleRow($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        func busy() -> Bool { tab.surfaceForTests?.port.isTakenOver ?? false }
        /// Until no transfer has run for a second (an overwrite starts a second one).
        func run(_ label: String, _ timeout: Double = 60, _ start: () -> Void) async {
            let began = Date()
            start()
            let took = await wait(10) { busy() }
            var quiet = 0
            while quiet < 10, Date().timeIntervalSince(began) < timeout {
                quiet = busy() ? 0 : quiet + 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            log("\(label): took over=\(took), \(String(format: "%.1f", Date().timeIntervalSince(began)))s; screen: \(screen().suffix(4))")
            await scene(label)
        }
        _ = tab.typeInTerminal("mkdir -p /tmp/ct-$USER && cd /tmp/ct-$USER && rm -f ./* && clear", pressReturn: true, focus: true)
        try? await Task.sleep(for: .seconds(1))
        log("downloads go to \(AppContext.shared.downloadsDirectory.path)")
        if zmodem {
            await run("rz") { _ = tab.typeInTerminal("rz", pressReturn: true, focus: true) }
            await run("rz-again") { _ = tab.typeInTerminal("rz", pressReturn: true, focus: true) }
            await run("sz") { _ = tab.typeInTerminal("sz '" + up.lastPathComponent + "'", pressReturn: true, focus: true) }
            await run("sz-missing", 20) { _ = tab.typeInTerminal("sz no-such-file", pressReturn: true, focus: true) }
            _ = tab.typeInTerminal("rm -f ./*", pressReturn: true, focus: true)
            try? await Task.sleep(for: .milliseconds(500))
        } else {
            // Not found whether or not the host has lrzsz.
            _ = tab.typeInTerminal("PATH=/nowhere rz", pressReturn: true, focus: true)
            let hint = await wait(5) { (tab.tmuxActive ?? tab).transferHintShownForTests }
            log("rz not found: hint shown=\(hint)")
            await scene("hint")
        }
        // As the menu does: a tmux window's tab acts in its active pane.
        let pane = tab.tmuxActive ?? tab
        log("menu enabled=\(pane.canTransferThroughTerminal)")
        await run("up") { pane.uploadThroughTerminal() }
        await run("up-again") { pane.uploadThroughTerminal() }
        await run("down") { pane.downloadThroughTerminal() }
        // A full-screen program (the alternate screen for three seconds): no transfer.
        _ = tab.typeInTerminal(#"/bin/sh -c 'printf "\033[?1049h"; sleep 3; printf "\033[?1049l"'"#, pressReturn: true, focus: true)
        let alt = await wait(5) { tab.surfaceForTests?.isAlternateScreen ?? false }
        log("on the alternate screen=\(alt): menu enabled=\(pane.canTransferThroughTerminal)")
        _ = await wait(5) { !(tab.surfaceForTests?.isAlternateScreen ?? true) }
        log("back: menu enabled=\(pane.canTransferThroughTerminal)")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dl.path)) ?? []
        log("downloaded into \(dl.path): \(names.sorted())")
        c.closeTab(tab.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(600))
        NSApp.terminate(nil)
    }

    /// `-selfTest probeCost -selfTestSSHFile <ssh config> -selfTestHost <alias> [-selfTestIdle <s>]`
    /// (§7.1 按需查询): how many remote probes and load queries an idle minute costs, that the
    /// load still shows, and how soon the panel follows a `cd`.
    func selfTestProbeCost() async {
        func log(_ s: String) { appLog.info("SELFTEST probeCost: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard DemoMode.isOn, let w = window, let cfg = d.string(forKey: "selfTestSSHFile"), let alias = d.string(forKey: "selfTestHost"),
              let t = try? SSHTarget(alias, options: ["-F", cfg]) else { log("missing arguments"); NSApp.terminate(nil); return }
        let idle = max(10, d.integer(forKey: "selfTestIdle"))
        w.level = .floating
        w.orderFrontRegardless()
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        let c = centerForTests, f = filesForTests
        f.setFollowForTests(true)
        let tab = c.openTab(t)
        _ = await wait(30) { AppContext.shared.registry.connection(for: t).state == .ready }
        _ = await wait(10) { f.currentDirForTests != nil }
        try? await Task.sleep(for: .seconds(4))
        let p0 = SessionViewController.remoteProbesForTests, l0 = loadQueriesForTests
        try? await Task.sleep(for: .seconds(Double(idle)))
        let probes = SessionViewController.remoteProbesForTests - p0, loads = loadQueriesForTests - l0
        log("idle \(idle) s: \(probes) probes, \(loads) separate load queries; per hour ≈ \((probes + loads) * 3600 / idle) ssh processes; load shown “\(c.statusForTests.loadTextForTests)”")
        // A command: the panel follows shortly after Return, not at the next idle tick.
        let before = f.currentDirForTests ?? "-"
        let typed = ContinuousClock.now
        _ = tab.typeInTerminal("cd /tmp", pressReturn: true, focus: true)
        let followed = await wait(5) { f.currentDirForTests == "/tmp" }
        let ms = (ContinuousClock.now - typed).components
        log("cd /tmp from \(before): followed=\(followed) after \(ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000) ms")
        _ = tab.typeInTerminal("cd", pressReturn: true, focus: true)
        _ = await wait(5) { f.currentDirForTests != "/tmp" }
        let p1 = SessionViewController.remoteProbesForTests
        try? await Task.sleep(for: .seconds(9))
        log("the 9 s after a command: \(SessionViewController.remoteProbesForTests - p1) probes (busy: one a second)")
        c.closeTab(tab.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(600))
        NSApp.terminate(nil)
    }

    /// `-selfTest macServer -selfTestSSHFile <ssh config> -selfTestHost <alias> -selfTestDir <folder there>`
    /// (§7.7): a host that is a Mac. Two tabs' directories, what runs, the load, the ports,
    /// tmux in a tab and carTerm's tmux integration with tmux off the PATH.
    func selfTestMacServer() async {
        func log(_ s: String) { appLog.info("SELFTEST macServer: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard DemoMode.isOn, let w = window, let cfg = d.string(forKey: "selfTestSSHFile"), let alias = d.string(forKey: "selfTestHost"),
              let dir = d.string(forKey: "selfTestDir"),
              let t = try? SSHTarget(alias, options: ["-F", cfg]) else { log("missing arguments"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        func program(_ s: SessionViewController) async -> String {
            guard let p = await s.foregroundProgram() else { return "nil" }
            return "\(p.name) args=\(p.args) atPrompt=\(p.atPrompt) dir=\(p.directory ?? "-")"
        }
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        let c = centerForTests, f = filesForTests
        f.setFollowForTests(true)
        let a = c.openTab(t)
        log("1 connected=\(await wait(20) { a.isConnected == true })")
        let started = ContinuousClock.now
        let home = await wait(10) { a.lastProbeForTests != nil }
        log("2 first probe: \(home) \(a.lastProbeForTests ?? "-") terminal=\(a.remoteTTYForTests ?? "-") after \(ContinuousClock.now - started)")
        _ = a.typeInTerminal("cd '\(dir)'", pressReturn: true, focus: true)
        let t0 = ContinuousClock.now
        log("3 cd: panel followed=\(await wait(5) { f.currentDirForTests == dir }) after \(ContinuousClock.now - t0) at \(f.currentDirForTests ?? "-")")
        log("4 load: “\(c.statusForTests.loadTextForTests)” shown=\(await wait(8) { !c.statusForTests.loadTextForTests.isEmpty }) “\(c.statusForTests.loadTextForTests)”")
        let b = c.openTab(t)
        _ = await wait(10) { b.lastProbeForTests != nil }
        _ = b.typeInTerminal("cd /usr/share", pressReturn: true, focus: true)
        _ = await wait(5) { b.lastProbeForTests == "/usr/share" }
        log("5 second tab: \(b.lastProbeForTests ?? "-") terminal=\(b.remoteTTYForTests ?? "-"); first: \(await program(a))")
        _ = b.typeInTerminal("sleep 30", pressReturn: true, focus: true)
        try? await Task.sleep(for: .milliseconds(700))
        log("6 running: \(await program(b))")
        _ = b.typeInTerminal("\u{3}", pressReturn: false, focus: true)
        try? await Task.sleep(for: .milliseconds(500))
        log("7 stopped: \(await program(b))")
        let rows = (0..<8).compactMap { b.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty }
        log("8 screen of the second tab: \(rows)")
        switch await AppContext.shared.registry.forwards(for: t).listeners() {
        case .success(let l): log("9 ports: \(l.count), test sshd listed=\(l.contains { $0.port == 22322 })")
        case .failure(let e): log("9 ports failed: \(e)")
        }
        _ = b.typeInTerminal("tmux -f /dev/null new-session -s plain", pressReturn: true, focus: true)
        try? await Task.sleep(for: .seconds(1.5))
        _ = b.typeInTerminal("cd /usr/lib", pressReturn: true, focus: true)
        _ = await wait(6) { b.lastProbeForTests == "/usr/lib" }
        log("10 in tmux: probe=\(b.lastProbeForTests ?? "-") \(await program(b))")
        attachTmux(session: "carterm", on: t)
        let attached = await wait(10) { c.active?.tmuxWindow != nil }
        _ = await wait(4) { c.active?.lastScreenLines(3).isEmpty == false }
        log("11 integration: attached=\(attached) “\(c.active?.tmuxLabel ?? "-")” screen=\(c.active?.lastScreenLines(3) ?? [])")
        let found = await TmuxLaunch.sessions(on: t, controlPath: AppContext.shared.controlPath)
        log("12 sessions: \(found.map(\.name))")
        _ = await ProcessSSHRunner().run(SSHCommandLine.exec(t, controlPath: AppContext.shared.controlPath,
                                                             command: SSHCommandLine.shCommand(SSHCommandLine.findTmux + "; tmux kill-server")))
        try? await Task.sleep(for: .seconds(1))
        NSApp.terminate(nil)
    }

    /// `-selfTest treeColumns` (§6.4 列宽): the tree's columns against the panel's width when
    /// a listing grows a scroller (a mouse connected: scrollers take room), and when the
    /// panel is shown again. Local folders only.
    func selfTestTreeColumns() async {
        func log(_ s: String) { appLog.info("SELFTEST treeColumns: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window else { log("needs -demo"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        let c = centerForTests, f = filesForTests
        let tab = c.openTab(nil)
        try? await Task.sleep(for: .seconds(2))
        f.setFollowForTests(false)
        f.useLegacyScrollerForTests()
        if let width = UserDefaults.standard.object(forKey: "selfTestPanelWidth") as? Double ?? Double(UserDefaults.standard.string(forKey: "selfTestPanelWidth") ?? "") {
            setFilesPanelWidthForTests(CGFloat(width))
            try? await Task.sleep(for: .milliseconds(500))
        }
        for dir in ["/", "/usr/bin", "/", "/usr/lib"] {
            f.navigate(to: dir)
            _ = await wait(5) { f.currentDirForTests == dir }
            try? await Task.sleep(for: .milliseconds(700))
            let fit = f.columnFitForTests
            log("\(dir): visible width \(fit.clip), columns \(fit.shown), last column ends \(fit.overflow) pt \(fit.overflow > 0 ? "PAST the edge" : "inside")")
        }
        // Hidden and shown again.
        toggleFilesPanel(nil)
        try? await Task.sleep(for: .milliseconds(500))
        toggleFilesPanel(nil)
        try? await Task.sleep(for: .milliseconds(800))
        let fit = f.columnFitForTests
        log("panel shown again: visible width \(fit.clip), last column ends \(fit.overflow) pt \(fit.overflow > 0 ? "PAST the edge" : "inside")")
        c.closeTab(tab.id, quietly: true)
        try? await Task.sleep(for: .milliseconds(500))
        NSApp.terminate(nil)
    }

    /// `-selfTest altAddress -selfTestSSHFile <ssh config> -selfTestHost <alias>
    /// -selfTestAlternates "<addresses>"` (§5.12): the host's own address cannot be reached;
    /// the connection takes an alternate, and the file panel works over it.
    func selfTestAltAddress() async {
        func log(_ s: String) { appLog.info("SELFTEST altAddress: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard DemoMode.isOn, let w = window, let cfg = d.string(forKey: "selfTestSSHFile"), let alias = d.string(forKey: "selfTestHost"),
              let alts = d.string(forKey: "selfTestAlternates"), let t = try? SSHTarget(alias, options: ["-F", cfg]) else {
            log("missing arguments"); NSApp.terminate(nil); return
        }
        w.level = .floating
        w.orderFrontRegardless()
        func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return cond()
        }
        let store = AppContext.shared.settings
        let saved = store.hostSettings(for: alias)
        var s = saved
        s.alternates = HostAddress.parseList(alts).addresses.map(\.description)
        store.setHostSettings(s, for: alias)
        if filesForTests.view.isHidden { toggleFilesPanel(nil) }
        let c = centerForTests
        let started = ContinuousClock.now
        let tab = c.openTab(t)
        let ready = await wait(40) { AppContext.shared.registry.connection(for: t).state == .ready }
        let secs = Double((ContinuousClock.now - started).components.seconds) + Double((ContinuousClock.now - started).components.attoseconds) / 1e18
        try? await Task.sleep(for: .milliseconds(800))
        log("connected=\(ready) after \(String(format: "%.1f", secs)) s, candidate \(tab.routeIndexForTests), route \(HostRoutes.route(for: t)?.options ?? []), status bar “\(tab.summary ?? "-")”")
        if !ready {
            let rows = (0..<30).compactMap { tab.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty }
            log("screen of the failed tab: \(rows.suffix(6))")
        }
        let service = AppContext.shared.registry.sftp(for: t)
        _ = await wait(15) { service.state == .ready }
        var listing = "no SFTP: \(service.state)"
        if let b = try? service.browser(), let home = service.home {
            listing = "home \(home): \(((try? await b.list(home)) ?? []).map(\.filename).filter { !$0.hasPrefix(".") }.sorted())"
        }
        log("SFTP over it: \(listing)")
        c.closeTab(tab.id, quietly: true)
        store.setHostSettings(saved, for: alias)
        HostRoutes.set(nil, for: t)
        try? await Task.sleep(for: .milliseconds(600))
        NSApp.terminate(nil)
    }

    /// `-selfTest hostSheet`: the session settings sheet with the alternate addresses field.
    func selfTestHostSheet() async {
        func log(_ s: String) { appLog.info("SELFTEST hostSheet: \(s, privacy: .public)") }
        let d = UserDefaults.standard
        guard DemoMode.isOn, let w = window else { NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        let store = AppContext.shared.settings
        let saved = store.hostSettings(for: "nas")
        var s = saved
        s.alternates = ["192.168.1.20", "100.64.0.5", "nas.example.com:2222"]
        store.setHostSettings(s, for: "nas")
        MachineSettings.present("nas", page: .start)
        try? await Task.sleep(for: .milliseconds(800))
        if let dir = d.string(forKey: "selfTestControlDir") {
            let f = w.frame, h = NSScreen.screens.first?.frame.height ?? 0
            try? "sheet \(Int(f.minX)),\(Int(h - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<60 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-sheet") { try? await Task.sleep(for: .milliseconds(100)) }
        }
        log("settings shown=\(MachineSettings.windowForTests != nil)")
        MachineSettings.endForTests()
        store.setHostSettings(saved, for: "nas")
        try? await Task.sleep(for: .milliseconds(400))
        NSApp.terminate(nil)
    }

    /// `-selfTest agentTabs [-selfTestAgentSSHFile <ssh config> -selfTestProductionHost sftptest-root
    /// [-selfTestTmuxSocket <name>]] -selfTestAgentApproval deny` (§14.7): `CarTerm --mcp` reads and types in the tabs
    /// of this (demo) carTerm: a local shell, with the ssh config also a server's tab, a red
    /// host's, and a tmux pane.
    func selfTestAgentTabs() async {
        func log(_ s: String) { appLog.info("SELFTEST agentTabs: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let exe = Bundle.main.executablePath else { NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        final class Replies: @unchecked Sendable {
            let lock = NSLock(); var got: [Int: String] = [:]
            func add(_ line: String) {
                guard let v = JSONValue.parse(line), let id = v["id"]?.int else { return }
                let text = v["result"]?["content"].flatMap { if case .array(let a) = $0 { return a.first?["text"]?.string } else { return nil } } ?? v.line
                lock.withLock { got[id] = text }
            }
            func reply(_ id: Int) -> String? { lock.withLock { got[id] } }
        }
        let replies = Replies()
        // This app's own socket, never one inherited from a carTerm that launched it.
        var prefs = AppContext.shared.settings.preferences
        prefs.agentEnabled = true
        AppContext.shared.updatePreferences(prefs)
        await AgentService.shared.readyForTests()
        let c = centerForTests
        let own = c.openTab(nil)
        let vars = AgentService.shared.environment(tab: own.id.uuidString.lowercased())
        guard vars[AgentWire.socketVariable] != nil else {
            log("no agent socket of this app; stopping"); NSApp.terminate(nil); return
        }
        var env = ProcessInfo.processInfo.environment
        for k in [AgentWire.socketVariable, AgentWire.tokenVariable, AgentWire.tabVariable] { env[k] = nil }
        for (k, v) in vars { env[k] = v }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["--mcp"]
        p.environment = env
        let input = Pipe(), output = Pipe()
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        try? p.run()
        let reader = Thread {
            let h = output.fileHandleForReading
            var buf = Data()
            while true {
                let d = h.availableData
                if d.isEmpty { break }
                buf.append(d)
                while let nl = buf.firstIndex(of: 10) {
                    replies.add(String(decoding: buf[buf.startIndex..<nl], as: UTF8.self))
                    buf = Data(buf[buf.index(after: nl)...])
                }
            }
        }
        reader.start()
        var last = 0
        func ask(_ method: String, _ params: JSONValue, _ seconds: Double = 30) async -> String {
            last += 1
            let id = last
            let line: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]
            input.fileHandleForWriting.write(Data((line.line + "\n").utf8))
            for _ in 0..<Int(seconds * 20) { if let r = replies.reply(id) { return r }; try? await Task.sleep(for: .milliseconds(50)) }
            return "NO REPLY"
        }
        func call(_ tool: String, _ args: [String: JSONValue]) async -> String {
            await ask("tools/call", ["name": .string(tool), "arguments": .object(args)])
        }
        func client(_ name: String) async { _ = await ask("initialize", ["protocolVersion": "2025-06-18", "clientInfo": ["name": .string(name), "version": "2.1.341"]]) }
        func flat(_ s: String, _ n: Int = 400) -> String { String(s.replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "\t", with: " | ").suffix(n)) }
        func short(_ t: SessionViewController) -> JSONValue { .string(String(t.id.uuidString.lowercased().prefix(8))) }
        /// The name list_tabs gives a tab.
        func named(_ t: SessionViewController) async -> JSONValue {
            let row = (await call("list_tabs", [:])).split(separator: "\n").first { $0.hasPrefix(t.id.uuidString.lowercased().prefix(8)) }
            return .string(row.map { String($0.split(separator: "\t", omittingEmptySubsequences: false)[2]) } ?? "?")
        }
        func send(_ t: SessionViewController, _ text: String, _ keys: [String] = ["enter"], _ more: [String: JSONValue] = [:]) async -> String {
            let tab: [String: JSONValue] = ["id": short(t), "tab_name": await named(t), "text": .string(text), "keys": .array(keys.map { .string($0) })]
            return await call("send_to_tab", tab.merging(more) { $1 })
        }
        func tail(_ r: String) -> String { flat(r.components(separatedBy: "--- what it shows ---\n").last ?? r, 200) }
        await client("claude-code")

        let t = c.openTab(nil)
        c.select(own.id)      // what is read and typed in is a tab in the background
        try? await Task.sleep(for: .seconds(1.5))
        log("list_tabs: \(flat(await call("list_tabs", [:]), 900))")
        // Two short runs: the local tabs, or (given a server) the remote ones.
        if UserDefaults.standard.string(forKey: "selfTestAgentSSHFile") == nil {
            var began = Date()
            log("typing before reading: \(flat(await send(t, "echo no")))")
            log("read: \(flat(await call("read_tab", ["id": short(t)])))")
            log("wrong name: \(flat(await call("send_to_tab", ["id": short(t), "tab_name": "生产机", "text": "echo no"])))")
            log("two lines: \(flat(await send(t, "echo a\necho b")))")
            log("own tab: \(flat(await send(own, "echo no")))")
            log("typed: \(tail(await send(t, "echo hi-$((6*7)) 中文")))")
            began = Date()
            let finished = await send(t, "sleep 3; echo fini''shed", ["enter"], ["wait_seconds": 20, "wait_for": "prompt"])
            log("waited for the prompt \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(tail(finished)); says \(finished.contains("the shell prompt is back"))")
            log("cat: \(tail(await send(t, "cat -v")))")
            log("keys: \(tail(await send(t, "abc", ["up", "escape", "shift+tab", "ctrl+b", "enter"])))")
            log("⌃C: \(tail(await send(t, "", ["ctrl+c"])))")
            _ = t.typeInTerminal("cat", focus: false)
            try? await Task.sleep(for: .seconds(0.7))
            log("another program since: \(flat(await send(t, "echo no")))")
            _ = await call("read_tab", ["id": short(t)])
            log("after reading again: \(tail(await send(t, "", ["ctrl+d"])))")
            _ = await send(t, "seq 1 200000", ["enter"], ["wait_seconds": 20, "wait_for": "prompt"])
            began = Date()
            let long = await call("read_tab", ["id": short(t), "lines": 500])
            let body = (long.components(separatedBy: "--- what it shows ---\n").last ?? "").split(separator: "\n")
            let took = Date().timeIntervalSince(began)
            let hold = Date(); _ = t.recentText(lines: 500); let main = Date().timeIntervalSince(hold)
            log("500 lines of history: \(body.count) lines, \(body.first ?? "") … \(body.suffix(2).joined(separator: " ⏎ ")), answered in \(Int(took * 1000)) ms, main thread held \(Int(main * 1000)) ms")
            t.runBinding("scroll_to_top")
            try? await Task.sleep(for: .seconds(0.3))
            log("scrolled to the top, it reads the end: \(tail(await call("read_tab", ["id": short(t), "lines": 3])))")
            t.runBinding("scroll_to_bottom")
            log("full screen: \(tail(await send(t, #"printf '\033[?1049h\033[Hfull'; sleep 2; printf '\033[?1049l'"#, ["enter"], ["wait_seconds": 1]))))")
            try? await Task.sleep(for: .seconds(2))
            _ = await call("read_tab", ["id": short(t)])
            await client("codex")
            log("another client, refused in the window: \(flat(await send(t, "echo no")))")
            await client("claude-code")
            // Waiting when read, something else on the screen since.
            _ = await call("read_tab", ["id": short(t), "wait_seconds": 8])
            _ = t.typeInTerminal("echo meanwhile", focus: false)
            try? await Task.sleep(for: .seconds(0.7))
            log("another screen since: \(flat(await send(t, "echo no")))")
            _ = await call("read_tab", ["id": short(t)])
        }
        log("the user still sees the first tab=\(c.active === own)")

        if let cfg = UserDefaults.standard.string(forKey: "selfTestAgentSSHFile"),
           let demo = AppContext.shared.target(for: "sftptest-demo"), let root = AppContext.shared.target(for: "sftptest-root") {
            var began = Date()
            // `ssh` typed in the local tab, to the red host.
            _ = await call("read_tab", ["id": short(t)])
            log("ssh to the red host: \(tail(await send(t, "ssh -F \(cfg) -tt sftptest-root", ["enter"], ["wait_seconds": 3])))")
            log("typing there: \(flat(await send(t, "echo no")))")
            _ = t.typeInTerminal("exit", focus: false)
            let r = c.openTab(root), d = c.openTab(demo)
            c.select(own.id)
            for _ in 0..<150 where r.isConnected != true || d.isConnected != true { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1.5))
            log("list_tabs: \(flat(await call("list_tabs", [:]), 1200))")
            log("red: \(tail(await call("read_tab", ["id": short(r)]))) / \(flat(await send(r, "echo no")))")
            _ = await call("read_tab", ["id": short(d)])
            began = Date()
            let e = await send(d, "sleep 4; echo fini''shed", ["enter"], ["wait_seconds": 20, "wait_for": "prompt"])
            log("server, waited for the prompt \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(tail(e)); says \(e.contains("the shell prompt is back"))")
            if Self.tmuxSocket != nil {
                attachTmux(session: "cartermtest", on: demo)
                for _ in 0..<200 where c.tmuxSessions.first?.state != .attached { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1.5))
                if let x = c.tmuxSessions.first?.allTabs.first {
                    log("tmux: \(flat(await call("read_tab", ["id": short(x)])))")
                    began = Date()
                    let e = await send(x, "sleep 3; echo tm''ux", ["enter"], ["wait_seconds": 20, "wait_for": "prompt"])
                    log("tmux, waited \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(tail(e)); says \(e.contains("the shell prompt is back"))")
                } else { log("tmux not attached") }
            }
        }
        p.terminate()
        try? await Task.sleep(for: .milliseconds(300))
        NSApp.terminate(nil)
    }

    /// `-selfTest mcpFixes -selfTestAgentSSHFile <ssh config>` (§14.5a): `CarTerm --mcp` started
    /// from here with a local tab's environment, driven over stdio against the test server:
    /// login PATH, calls side by side, a call cancelled, a file of another user edited.
    func selfTestMCPFixes() async {
        func log(_ s: String) { appLog.info("SELFTEST mcpFixes: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let exe = Bundle.main.executablePath else { NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        final class Replies: @unchecked Sendable {
            let lock = NSLock(); var got: [Int: (Date, String)] = [:]
            func add(_ line: String) {
                guard let v = JSONValue.parse(line), let id = v["id"]?.int else { return }
                let text = v["result"]?["content"].flatMap { if case .array(let a) = $0 { return a.first?["text"]?.string } else { return nil } } ?? v.line
                lock.withLock { got[id] = (Date(), text) }
            }
            func reply(_ id: Int) -> (Date, String)? { lock.withLock { got[id] } }
        }
        let replies = Replies()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["--mcp"]
        // This app's own socket, never one inherited from a carTerm that launched it. Demo
        // mode keeps the agent socket off; this test turns it on for its run.
        var prefs = AppContext.shared.settings.preferences
        prefs.agentEnabled = true
        AppContext.shared.updatePreferences(prefs)
        await AgentService.shared.readyForTests()
        let own = AgentService.shared.environment(tab: "selftest")
        guard own[AgentWire.socketVariable] != nil else {
            log("no agent socket of this app (\(own)); stopping"); NSApp.terminate(nil); return
        }
        var env = ProcessInfo.processInfo.environment
        for k in [AgentWire.socketVariable, AgentWire.tokenVariable, AgentWire.tabVariable] { env[k] = nil }
        for (k, v) in own { env[k] = v }
        p.environment = env
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try? p.run()
        let reader = Thread {
            let h = output.fileHandleForReading
            var buf = Data()
            while true {
                let d = h.availableData
                if d.isEmpty { break }
                buf.append(d)
                while let nl = buf.firstIndex(of: 10) {
                    replies.add(String(decoding: buf[buf.startIndex..<nl], as: UTF8.self))
                    buf = Data(buf[buf.index(after: nl)...])
                }
            }
        }
        reader.start()
        func send(_ obj: JSONValue) { input.fileHandleForWriting.write(Data((obj.line + "\n").utf8)) }
        func call(_ id: Int, _ tool: String, _ args: [String: JSONValue]) {
            send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": "tools/call",
                  "params": ["name": .string(tool), "arguments": .object(args)]])
        }
        func wait(_ id: Int, _ seconds: Double) async -> (Date, String)? {
            for _ in 0..<Int(seconds * 10) { if let r = replies.reply(id) { return r }; try? await Task.sleep(for: .milliseconds(100)) }
            return replies.reply(id)
        }
        send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "selftest", "version": "1"]]])
        _ = await wait(1, 5)
        send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let list = await wait(2, 5)?.1 ?? ""
        log("hosts the tools know: \(AppContext.shared.hostAliases().prefix(6)); key=\(UserDefaults.standard.string(forKey: "selfTestAgentSSHFile") ?? "nil")")
        log("tools/list: host argument says “list_hosts gives it”=\(list.contains("list_hosts gives it")), run_command mentions login shell=\(list.contains("as a login shell"))")
        // 1. A login shell, whatever the user's (demo's is fish).
        for (i, host) in ["sftptest-root", "sftptest-demo"].enumerated() {
            call(10 + i, "run_command", ["host": .string(host), "command": #"echo "PATH=$PATH"; echo "shell=$0"; [ -n "$BASH_VERSION" ] && echo bash"#])
            log("\(host): \((await wait(10 + i, 40))?.1.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "no reply")")
        }
        // 2. Side by side.
        let t0 = Date()
        call(20, "run_command", ["host": "sftptest-root", "command": "date +%s; sleep 3; date +%s"])
        call(21, "run_command", ["host": "sftptest-root", "command": "date +%s; sleep 3; date +%s"])
        let a = await wait(20, 15), b = await wait(21, 15)
        log("two 3 s calls sent together: answered after \(String(format: "%.1f", (a?.0 ?? t0).timeIntervalSince(t0))) s and \(String(format: "%.1f", (b?.0 ?? t0).timeIntervalSince(t0))) s")
        // 3. Cancelled: no answer, stopped on the host, the next call not held up.
        call(30, "run_command", ["host": "sftptest-root", "command": "sleep 30; echo late"])
        try? await Task.sleep(for: .seconds(1.5))
        send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 30, "reason": "selftest"]])
        let t1 = Date()
        call(31, "run_command", ["host": "sftptest-root", "command": #"sleep 1; echo "left: $(ps -o args | grep -c '[s]leep 30')""#])
        let after = await wait(31, 15)
        log("after cancelling: next call answered in \(String(format: "%.1f", (after?.0 ?? t1).timeIntervalSince(t1))) s: \(after?.1.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "-"); answer for the cancelled one: \(replies.reply(30) == nil ? "none" : "SENT")")
        let last = BackgroundCommands.shared.entries.first { $0.text.hasPrefix("sleep 30") }
        log("background list: “sleep 30” cancelled=\(last?.cancelled ?? false), running=\(last?.running ?? true)")
        // 3b. A timeout stops it on the host as well.
        call(32, "run_command", ["host": "sftptest-root", "command": "sleep 40; echo late", "timeout_seconds": 2])
        let to = await wait(32, 15)
        call(33, "run_command", ["host": "sftptest-root", "command": #"sleep 1; echo "left: $(ps -o args | grep -c '[s]leep 40')""#])
        log("timeout: \(to?.1.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(80) ?? "no reply"); then on the host \((await wait(33, 15))?.1.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "-")")
        // 4. Another user's file, writable through the group, in a directory that is not.
        call(40, "read_file", ["host": "sftptest-demo", "path": "/srv/site/conf.txt"])
        _ = await wait(40, 15)
        call(41, "edit_file", ["host": "sftptest-demo", "path": "/srv/site/conf.txt", "old_string": "listen 80", "new_string": "listen 8080"])
        log("edit_file: \((await wait(41, 15))?.1 ?? "no reply")")
        call(42, "run_command", ["host": "sftptest-demo", "command": "stat -c '%U:%G %a %h' /srv/site/conf.txt; cat /srv/site/conf.txt; ls -A /srv/site | tr '\\n' ' '"])
        log("after the edit: \((await wait(42, 15))?.1.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "no reply")")
        input.fileHandleForWriting.closeFile()
        try? await Task.sleep(for: .milliseconds(500))
        if p.isRunning { p.terminate() }
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest perf -demo YES -demoHome <dir>`: how quick and how light the app is on this
    /// Mac — a new local tab until its prompt, a key until its echo, floods of output (time,
    /// the longest the main thread was held, memory), a busy redraw like an agent's spinner,
    /// and idle CPU. Logs whether Swift code was optimised (a plain Debug build is not).
    func selfTestPerf() async {
        func log(_ s: String) { appLog.info("SELFTEST perf: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window else { log("needs -demo"); NSApp.terminate(nil); return }
        // Behind the other windows, but drawn: floods of text are nothing to have in one's face.
        TerminalEngine.coveredWindowsDrawForTests = true
        w.orderBack(nil)
        func footprint() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
        func cpu() -> Double {
            var u = rusage(); getrusage(RUSAGE_SELF, &u)
            return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        }
        func screen(_ s: SessionViewController) -> [String] { (0..<80).compactMap { s.surfaceForTests?.visibleRow($0) }.filter { !$0.isEmpty } }
        func wait(_ seconds: Double, step: Double = 0.002, _ cond: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if cond() { return true }; try? await Task.sleep(for: .seconds(step)) }
            return cond()
        }
        /// The longest gap between main-thread turns while `body` runs (a 4 ms heartbeat).
        func stalls(_ body: () async -> Void) async -> (max: Double, over50: Int) {
            var last = Date(), worst = 0.0, over = 0, on = true
            let beat = Task { @MainActor in
                while on {
                    try? await Task.sleep(for: .milliseconds(4))
                    let now = Date(), gap = now.timeIntervalSince(last) * 1000
                    worst = max(worst, gap); if gap > 50 { over += 1 }
                    last = now
                }
            }
            await body()
            on = false; _ = await beat.value
            return (worst, over)
        }
        func ms(_ x: Double) -> String { String(format: "%.0f ms", x * 1000) }
        log("optimised Swift=\(!_isDebugAssertConfiguration()); footprint at start \(String(format: "%.0f", footprint())) MB")

        let c = centerForTests
        let ctx = AppContext.shared
        // 1. New tabs until the prompt.
        var opens: [Double] = []
        var tabs: [SessionViewController] = []
        for _ in 0..<3 {
            let t0 = Date()
            let t = c.openTab(nil)
            tabs.append(t)
            _ = await wait(10) { screen(t).contains { $0.contains("demo@macbook") } }
            opens.append(Date().timeIntervalSince(t0))
            try? await Task.sleep(for: .milliseconds(400))
        }
        log("new local tab until its prompt: \(opens.map(ms).joined(separator: ", ")) (demo zshrc: a prompt line only)")
        let a = tabs[0]
        c.select(a.id)
        try? await Task.sleep(for: .milliseconds(500))

        // 2. A key until its echo is in the terminal (not until it is on the glass).
        _ = a.typeInTerminal("clear", pressReturn: true, focus: false)
        try? await Task.sleep(for: .milliseconds(500))
        _ = a.typeInTerminal(": ", pressReturn: false, focus: false)
        try? await Task.sleep(for: .milliseconds(300))
        var echoes: [Double] = []
        var typed = ""
        for ch in "abcdefghijklmnopqrstuvwxy" {
            typed.append(ch)
            let want = ": " + typed
            let t0 = Date()
            _ = a.typeInTerminal(String(ch), pressReturn: false, focus: false)
            _ = await wait(2, step: 0.0005) { screen(a).contains { $0.hasSuffix(want) } }
            echoes.append(Date().timeIntervalSince(t0))
            try? await Task.sleep(for: .milliseconds(60))
        }
        _ = a.typeInTerminal("", pressReturn: true, focus: false)
        let sorted = echoes.sorted()
        log(String(format: "key to echo in the terminal (local zsh, 25 keys): median %.1f ms, worst %.1f ms", sorted[sorted.count / 2] * 1000, sorted.last! * 1000))

        // 3. Floods: until the shell is back, the main thread meanwhile, memory after.
        var n = 0
        func flood(_ label: String, _ command: String) async {
            n += 1
            let marker = "flood\(n)-"
            let before = footprint()
            var took = 0.0
            let st = await stalls {
                let t0 = Date()
                _ = a.typeInTerminal("clear; \(command); echo \(marker)$((6*7))", pressReturn: true, focus: false)
                _ = await wait(180, step: 0.01) { screen(a).contains { $0.hasPrefix("\(marker)42") } }
                took = Date().timeIntervalSince(t0)
            }
            try? await Task.sleep(for: .milliseconds(500))
            log(String(format: "%@: %.2f s; main thread held at most %.0f ms (%d gaps over 50 ms); footprint %.0f → %.0f MB",
                       label, took, st.max, st.over50, before, footprint()))
        }
        func prefs(_ change: (inout AppPreferences) -> Void) async {
            var p = ctx.settings.preferences; change(&p); ctx.updatePreferences(p)
            try? await Task.sleep(for: .milliseconds(500))
        }
        await prefs { $0.outputHighlighting = true; $0.showLineGutter = false }
        // Small enough to keep the test window up well under a minute (the author's screen).
        await flood("seq 1 200000 (1.3 MB), colouring on (default)", "seq 1 200000")
        await prefs { $0.outputHighlighting = false }
        await flood("seq 1 200000, colouring off", "seq 1 200000")
        await prefs { $0.outputHighlighting = true; $0.showLineGutter = true }
        await flood("seq 1 200000, colouring and the timestamp column on", "seq 1 200000")
        await prefs { $0.showLineGutter = false }
        await flood("find /usr/share -ls | head -30000 (paths, dates, sizes; colouring on)", "find /usr/share -ls 2>/dev/null | head -30000")
        await flood("3 MB of base64 (76-column lines; colouring on)", "head -c 2250000 /dev/zero | base64 -b 76")
        await flood("seq 1 200000 again (memory should not climb)", "seq 1 200000")

        // 4. A redraw like an agent's: 15 coloured lines rewritten ten times a second, 10 s.
        _ = a.typeInTerminal("clear", pressReturn: true, focus: false)
        try? await Task.sleep(for: .milliseconds(500))
        let redraw = #"printf '\n%.0s' {1..15}; for i in {1..50}; do printf '\033[15A'; for j in {1..15}; do printf '\033[2K\033[3%dm  line %d  frame %d  ✻ Thinking… (esc to interrupt)\033[0m\n' $((j%7+1)) $j $i; done; sleep 0.1; done; echo spin-$((6*7))"#
        let c0 = cpu()
        var spinTook = 0.0
        let st = await stalls {
            let t0 = Date()
            _ = a.typeInTerminal(redraw, pressReturn: true, focus: false)
            _ = await wait(15, step: 0.05) { screen(a).contains { $0.hasPrefix("spin-42") } }
            spinTook = Date().timeIntervalSince(t0)
        }
        log(String(format: "agent-like redraw (15 lines at 10 Hz) for %.1f s: app CPU %.1f%%, main thread held at most %.0f ms", spinTook, (cpu() - c0) / spinTook * 100, st.max))

        // 5. Idle: three tabs at their prompts, the window on screen.
        _ = a.typeInTerminal("clear", pressReturn: true, focus: false)
        try? await Task.sleep(for: .seconds(2))
        let i0 = cpu()
        try? await Task.sleep(for: .seconds(8))
        log(String(format: "idle 8 s, 3 local tabs, window shown: app CPU %.2f%%; footprint %.0f MB", (cpu() - i0) / 8 * 100, footprint()))

        // 6. Tabs closed: how much comes back.
        for t in tabs.dropFirst() { c.closeTab(t.id, quietly: true) }
        try? await Task.sleep(for: .seconds(2))
        log(String(format: "after closing 2 of the tabs: footprint %.0f MB", footprint()))
        c.closeTab(a.id, quietly: true)
        try? await Task.sleep(for: .seconds(2))
        log(String(format: "after closing the flooded one too: footprint %.0f MB", footprint()))
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest agentConnect -demo YES -demoHome <dir> -selfTestAgentSSHFile <ssh_config>`
    /// (§14): an agent's run_command on a host without a usable tab — never connected; its
    /// tab closed and the master gone since (ControlPersist ran out); its tab still open but
    /// the connection dropped. Each call is given at most 15 s here.
    func selfTestAgentConnect() async {
        func log(_ s: String) { appLog.info("SELFTEST agentConnect: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window, let app = NSApp.delegate as? AppDelegate,
              let t = AppContext.shared.target(for: "sftptest-root") else { log("needs -demo and the test hosts"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        var prefs = AppContext.shared.settings.preferences
        prefs.agentEnabled = true
        prefs.closeTabOnCleanExit = true
        AppContext.shared.updatePreferences(prefs)
        func tabs() -> [SessionViewController] { app.allSessions.filter { $0.target == t } }
        func state() -> String { "\(AppContext.shared.registry.connection(for: t).state)" }
        func front() -> String { centerForTests.active.map { $0.target?.value ?? "a local tab" } ?? "none" }
        func ask(_ label: String, host: String = "sftptest-root") async {
            let t0 = Date()
            // At most 15 s here; the call itself may go on waiting (a task group would wait for it).
            final class Box { var reply: String? }
            let box = Box()
            Task {
                do { box.reply = try await AgentService.shared.does("way", ["host": .string(host)])["reach"]?.list?.isEmpty == false ? "connected" : "?" } catch {
                    let no = error as? AgentService.No
                    box.reply = "failed: " + (no.map { "\($0.why) \($0.more)" } ?? "\(error)").replacingOccurrences(of: "\n", with: " ⏎ ").prefix(300)
                }
            }
            for _ in 0..<150 where box.reply == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let text = box.reply ?? "no answer within 15 s"
            guard host == "sftptest-root" else {
                log(String(format: "%@: %@ after %.1f s; the tab in front: %@", label, text, Date().timeIntervalSince(t0), front()))
                return
            }
            let took = Date().timeIntervalSince(t0)
            // The file panel's SFTP follows the connection back.
            let sftp = AppContext.shared.registry.sftp(for: t)
            for _ in 0..<50 where sftp.state != .ready { try? await Task.sleep(for: .milliseconds(100)) }
            log(String(format: "%@: %@ after %.1f s; tabs for the host %d (ended %d); state %@; SFTP %@; the tab in front: %@", label, text, took,
                       tabs().count, tabs().filter { $0.ended != nil }.count, state(), "\(sftp.state)", front()))
        }
        func dropMaster() async {
            guard let inv = SSHCommandLine.closeMaster(t, controlPath: AppContext.shared.controlPath) else { return }
            let r = await TimedProcess.run(inv.executable, inv.arguments, timeout: 5)
            log("master closed from outside (as ControlPersist does): \(r.status == 0 ? "ok" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if centerForTests.sessions.isEmpty { centerForTests.openTab(nil) }
        try? await Task.sleep(for: .seconds(1))
        log("before: tabs for the host \(tabs().count); state \(state()); the tab in front: \(front())")
        // 1. Never connected, no tab.
        await ask("1 never connected")
        // 2. The tab closed, then the master gone.
        for s in tabs() { centerForTests.closeTab(s.id, quietly: true) }
        try? await Task.sleep(for: .seconds(1.5))
        log("tab closed: state \(state())")
        await dropMaster()
        try? await Task.sleep(for: .seconds(1))
        await ask("2 tab closed, master gone")
        // 3. The tab open, its connection dropped (the tab stays, showing it ended).
        if tabs().filter({ $0.ended == nil }).isEmpty { centerForTests.openTab(t) }
        // Until the master really answers (not the state: that may be stale).
        let conn = AppContext.shared.registry.connection(for: t)
        for _ in 0..<100 { if await conn.checkOnce() { break }; try? await Task.sleep(for: .milliseconds(100)) }
        log("tab open and connected: tabs \(tabs().count); state \(state())")
        await dropMaster()
        for _ in 0..<50 where !tabs().contains(where: { $0.ended != nil }) { try? await Task.sleep(for: .milliseconds(100)) }
        log("connection dropped: tabs \(tabs().count), ended \(tabs().filter { $0.ended != nil }.count); state \(state())")
        await ask("3 tab open, connection dropped")
        // The tab in front again a local one: the next connections must leave it there.
        if let local = centerForTests.sessions.first(where: { $0.target == nil }) { centerForTests.select(local.id) }
        try? await Task.sleep(for: .milliseconds(500))
        await ask("4 nothing listens there", host: "sftptest-down")
        await ask("5 asks for a password", host: "sftptest-pw")
        NSApp.terminate(nil)
    }

    /// Light/dark reports (§4.10): a program left mode 2031 on and the shell is back at its
    /// prompt, then the theme changes; then a program in front asks and subscribes.
    func selfTestSchemeReports() async {
        func log(_ s: String) { appLog.info("SELFTEST schemeReports: \(s, privacy: .public)") }
        guard DemoMode.isOn, let w = window else { log("needs -demo"); NSApp.terminate(nil); return }
        w.level = .floating
        w.orderFrontRegardless()
        if centerForTests.sessions.isEmpty { centerForTests.openTab(nil) }
        try? await Task.sleep(for: .seconds(1.5))
        guard let tab = centerForTests.active, tab.target == nil, let term = tab.surfaceForTests else {
            log("no local tab"); NSApp.terminate(nil); return
        }
        let base = AppContext.shared.terminalConfig(AppContext.shared.settings.preferences)
        var dark = base, light = base
        dark.theme = TerminalTheme.resolved("solarized-dark", dark: true)
        light.theme = TerminalTheme.resolved("solarized-light", dark: false)
        func screen() -> String { tab.lastScreenLines(12).joined(separator: " ⏎ ") }
        func count(_ needle: String) -> Int { screen().components(separatedBy: needle).count - 1 }
        func pause() async { try? await Task.sleep(for: .milliseconds(700)) }

        term.typeText("clear; printf '\\033[?2031h'", pressReturn: true)
        try? await Task.sleep(for: .seconds(1))
        TerminalEngine.shared.apply(config: dark); await pause()
        TerminalEngine.shared.apply(config: light); await pause()
        TerminalEngine.shared.apply(config: light); await pause()
        log("1 shell at its prompt, subscription left on, theme dark then light then unchanged: \(count("997")) report(s) on screen: \(screen().suffix(160))")

        // Past carTerm's 2-second window: printf is the shell's own, so the shell is in front.
        try? await Task.sleep(for: .seconds(2))
        term.typeText("clear; stty -echo -icanon; printf '\\033[?996n'; cat -uv", pressReturn: true)
        try? await Task.sleep(for: .seconds(1))
        log("2 a program asks while light: answers \(count("^[[?997;2n")) light, \(count("^[[?997;1n")) dark")
        TerminalEngine.shared.apply(config: dark); await pause()
        let afterDark = (count("^[[?997;1n"), count("^[[?997;2n"))
        TerminalEngine.shared.apply(config: dark); await pause()
        log("3 subscribed program, theme to dark: \(afterDark.0) dark, \(afterDark.1) light in all; same config again: \(count("^[[?997;1n") - afterDark.0) more")
        TerminalEngine.shared.apply(config: base)
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest tabCommands -selfTestCommands <file>`: a local tab for each line of the file,
    /// which it runs; ends when every `<n>.done` stands next to the file or after 75 s, and
    /// logs what each tab then shows. For trying a real program against a real terminal.
    func selfTestTabCommands() async {
        func log(_ s: String) { appLog.info("SELFTEST tabCommands: \(s, privacy: .public)") }
        guard let file = UserDefaults.standard.string(forKey: "selfTestCommands"),
              let text = try? String(contentsOfFile: file, encoding: .utf8) else { log("no commands"); NSApp.terminate(nil); return }
        let lines = text.split(separator: "\n").map(String.init)
        for l in lines {
            openLocal()
            try? await Task.sleep(for: .seconds(1.5))
            if centerForTests.active?.typeInTerminal(l) != true { log("not typed: \(l)") }
        }
        let dir = URL(fileURLWithPath: file).deletingLastPathComponent()
        let end = Date().addingTimeInterval(75)
        var said: [UUID: String] = [:]
        while Date() < end, !(1...lines.count).allSatisfy({ FileManager.default.fileExists(atPath: dir.appendingPathComponent("\($0).done").path) }) {
            for s in centerForTests.sessions {
                let now = (s.programStatus?.state?.rawValue ?? "-") + (s.programStatus?.line.map { " (\($0))" } ?? "")
                if said.updateValue(now, forKey: s.id) ?? "-" != now { log("status of \(s.tmuxLabel ?? s.displayName): \(now)") }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        for (i, s) in centerForTests.sessions.enumerated() {
            log("tab \(i + 1): \((s.surfaceForTests?.visibleTextForTests ?? "").suffix(700))")
        }
        log("done")
        NSApp.terminate(nil)
    }
}

extension MainWindowController {
    /// `-selfTest programStatus -selfTestControlDir <dir>` (§5.9): local tabs whose programs
    /// report with OSC 7501; what the tabs show, when it goes, and carTerm's own answer.
    func selfTestProgramStatus() async {
        func log(_ s: String) { appLog.info("SELFTEST programStatus: \(s, privacy: .public)") }
        guard let w = window, let dir = UserDefaults.standard.string(forKey: "selfTestControlDir"),
              let screen = w.screen ?? NSScreen.main else { NSApp.terminate(nil); return }
        w.setFrame(NSRect(x: 80, y: screen.frame.height - 80 - 420, width: 1300, height: 420), display: true)
        w.level = .floating
        w.orderFrontRegardless()
        func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func scene(_ name: String) async {
            w.displayIfNeeded()
            await pause(0.4)
            // By window number: a window manager may have put the test window out of sight.
            try? "\(name) window:\(w.windowNumber)".write(toFile: dir + "/tmux-scene", atomically: true, encoding: .utf8)
            for _ in 0..<40 where !FileManager.default.fileExists(atPath: dir + "/tmux-ack-\(name)") { await pause(0.1) }
        }
        func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
        let c = centerForTests
        // A program that says one thing and stays; ⌃C ends it without taking that back.
        let says: [(String, String)] = [
            ("blocked", "state=blocked:kind=permission:app=claude-code:msg=" + b64("approve Bash: touch 新文件.txt")),
            ("working", "state=working"), ("40%", "state=working:progress=40"),
            ("done", "state=done:msg=" + b64("3 files changed")), ("error", "state=error"), ("idle", "state=idle"),
        ]
        var tabs: [SessionViewController] = []
        for (name, pairs) in says {
            let t = c.openTab(nil)
            tabs.append(t)
            await pause(0.7)
            _ = t.typeInTerminal("printf '\\e]2;\(name)\\a'; sleep 1; printf '\\e]7501;\(pairs)\\e\\\\'; sleep 100")
        }
        let last = c.openTab(nil)
        await pause(1)
        _ = last.typeInTerminal("stty -echo -icanon; printf '\\e]7501;?\\e\\\\\\e[c'; cat -v")
        await pause(1.2)
        func states() -> String { tabs.map { "\($0.programStatus?.state?.rawValue ?? "-")" }.joined(separator: " ") }
        log("in the background: \(states())")
        log("tooltip: \(tabs[0].programStatus?.line ?? "-")")
        let text = last.surfaceForTests?.visibleTextForTests ?? ""
        log("answer to the query, then to CSI c: \(text.split(separator: "\n").last { $0.contains("7501;?:") || $0.contains("[?") }.map(String.init) ?? "none")")
        await scene("dark")
        let dark = Palette.currentTheme
        Palette.update(theme: .carTermLight)
        c.refresh()
        await scene("light")
        Palette.update(theme: dark)
        c.refresh()
        for (i, name) in [(3, "done"), (4, "error"), (0, "blocked")] {
            c.select(tabs[i].id)
            await pause(0.4)
            log("\(name) looked at: \(states())")
        }
        // Killed: ⌃C, back at the prompt (the demo shell sends no marks: the samples notice).
        for i in [0, 1] {
            c.select(tabs[i].id)
            await pause(1.5)
            tabs[i].surfaceForTests?.typeText("\u{3}", pressReturn: false)
            await pause(3)
            log("⌃C in \(says[i].0): \(states())")
        }
        log("done")
        NSApp.terminate(nil)
    }
}
#endif
