import AppKit
import SessionCore

/// One two-finger swipe across a tab group (technical-design.md §13 双指左右滑动切换标签): the
/// current tab's content moves with the fingers and the neighbour on that side comes in beside
/// it, live; past the first or last tab the content only gives a little. When the fingers lift
/// it slides on to the neighbour or back.
@MainActor
final class TabSwipe {
    let group: TabGroup
    let current: SessionViewController
    private let left: SessionViewController?
    private let right: SessionViewController?
    /// The neighbour shown, and on which side (-1 left, +1 right).
    private weak var shown: SessionViewController?
    private var side: CGFloat = 0
    private var offset: CGFloat = 0
    private var done: ((Bool) -> Void)?
    private var through = false
    /// The seam between the two tabs, so the eye sees where one ends (same colour as split dividers).
    private let seam = NSView()

    init?(group: TabGroup) {
        guard let c = group.active, let i = group.sessions.firstIndex(where: { $0 === c }) else { return nil }
        self.group = group
        current = c
        left = i > 0 ? group.sessions[i - 1] : nil
        right = i + 1 < group.sessions.count ? group.sessions[i + 1] : nil
    }

    var width: CGFloat { group.view.content.bounds.width }

    /// The fingers have travelled `total` (right positive) since the swipe began.
    func move(_ total: Double) {
        let neighbour = total > 0 ? left : total < 0 ? right : nil
        if neighbour !== shown {
            if let s = shown { s.setSwipeVisible(false); group.setOffset(0, for: s) }
            neighbour?.setSwipeVisible(true)
            shown = neighbour
            side = total > 0 ? -1 : 1
        }
        let w = Double(width)
        offset = CGFloat(neighbour == nil ? SwipeRecognizer.rubberBand(total) : min(max(total, -w), w))
        place(offset)
        group.view.content.layoutSubtreeIfNeeded()
    }

    private func place(_ x: CGFloat) {
        group.setOffset(x, for: current)
        if let n = shown { group.setOffset(x + side * width, for: n) }
        // The seam: the current tab's edge on the side the neighbour comes from.
        let content = group.view.content
        if seam.superview !== content {
            seam.wantsLayer = true
            seam.layer?.backgroundColor = Palette.current.separator.cgColor
            content.addSubview(seam, positioned: .above, relativeTo: nil)
        }
        let line = max(SeparatorLine.hairline(content.window), 1)
        let edge = side < 0 ? x : x + width
        seam.isHidden = shown == nil
        let f = NSRect(x: edge - line / 2, y: 0, width: line, height: content.bounds.height)
        if NSAnimationContext.current.allowsImplicitAnimation { seam.animator().frame = f } else { seam.frame = f }
    }

    /// Slides on to the neighbour (`step` -1 left, +1 right) when there is one on that side, else
    /// back; `completion(true)` once it has gone through, for the caller to select the tab.
    func finish(_ step: Int, completion: @escaping (Bool) -> Void) {
        let target = step < 0 ? left : step > 0 ? right : nil
        through = target != nil && target === shown
        let end: CGFloat = through ? -side * width : 0
        done = completion
        let duration = min(0.25, max(0.12, Double(abs(end - offset) / max(width, 1)) * 0.35))
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            self.offset = end
            self.place(end)
            self.group.view.content.layoutSubtreeIfNeeded()
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.complete() }
        })
    }

    /// Ends the slide at once (another swipe starts before it finished).
    func complete() {
        guard let d = done else { return }
        done = nil
        d(through)
        // The selected tab shows itself; the other one is hidden by the selection (through)
        // or here (back). Both sit in place again.
        if !through { shown?.setSwipeVisible(false) }
        group.setOffset(0, for: current)
        if let n = shown { group.setOffset(0, for: n) }
        seam.removeFromSuperview()
    }
}
