import AppKit
import Quartz

/// What an agent shows the user with `open_file` that is to be looked at, not read
/// (technical-design.md §14.9): Quick Look, several files side by side in its one panel. The
/// keyboard stays where it is.
@MainActor
final class AgentPreview: NSObject, QLPreviewPanelDataSource {
    static let shared = AgentPreview()
    private var items: [(key: String, url: URL)] = []

    var isShowing: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible && QLPreviewPanel.shared().dataSource === self
    }

    /// `key`: which file it is; shown again, it takes the place of what was shown before.
    func show(_ url: URL, key: String) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if !isShowing { items = [] }
        items.removeAll { $0.key == key }
        items.append((key, url))
        panel.dataSource = self         // before it is in front: then the files panel leaves it alone
        #if DEBUG
        if Self.staysBackForTests { panel.level = .normal; panel.orderBack(nil) } else { panel.orderFront(nil) }
        #else
        panel.orderFront(nil)
        #endif
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = items.count - 1
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { MainActor.assumeIsolated { items.count } }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let u: URL? = MainActor.assumeIsolated { items.indices.contains(index) ? items[index].url : nil }
        return u as NSURL?
    }

    #if DEBUG
    static var staysBackForTests = false
    var namesForTests: [String] { items.map(\.url.lastPathComponent) }
    #endif
}
