#if DEBUG
import AppKit
import SFTPKit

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
        guard let folder = outlineRoots.first(where: { $0.isDirectory && !$0.isParentLink }) else { log("no folder"); return }

        // Hover: mark several rows hovered (stale state), scroll, count.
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
        log("hover after scroll: hovered rows=\(hovered) row under pointer=\(underPointer) -> \(hovered.isEmpty || hovered == [underPointer] ? "ok" : "STALE")")
        ov.scroll(.zero)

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
    }
}
#endif
