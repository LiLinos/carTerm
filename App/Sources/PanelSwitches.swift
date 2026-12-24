import AppKit

/// Buttons that show and hide the panels, at the same place in the window's top row whatever
/// is shown (technical-design.md §13 窗口顶上一行): the files panel's beside the traffic
/// lights, the others' and the maximise button in the upper right corner. Lit: shown.
@MainActor
final class PanelSwitches: SolidView {
    private let buttons: [NSButton]
    private var lit: [Bool]
    /// Sets them apart from a panel's own buttons to their left.
    private let divider = SolidView()
    var showsDivider = false { didSet { divider.isHidden = !showsDivider } }
    private static let size = NSSize(width: 24, height: 22)

    init(_ items: [(symbol: String, tip: String, action: Selector)], target: AnyObject) {
        buttons = items.map { PanelHeader.iconButton($0.symbol, $0.tip, target: target, action: $0.action, size: Self.size) }
        lit = items.map { _ in false }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size.width * CGFloat(items.count), height: Self.size.height))
        color = { _ in .clear }
        divider.color = { $0.text.withAlphaComponent(0.16) }
        divider.frame = NSRect(x: -6, y: 5, width: 1, height: 12)
        divider.isHidden = true
        for (i, b) in buttons.enumerated() {
            addSubview(b)
            b.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.size.width * CGFloat(i)).isActive = true
            b.topAnchor.constraint(equalTo: topAnchor).isActive = true
        }
        addSubview(divider)
        clipsToBounds = false
        paletteChanged()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func set(_ on: [Bool]) {
        guard on != lit else { return }
        lit = on
        paletteChanged()
    }

    func change(_ i: Int, symbol: String, tip: String) {
        guard buttons[i].toolTip != tip else { return }
        buttons[i].image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        buttons[i].toolTip = tip
    }

    func contains(_ windowPoint: NSPoint) -> Bool { bounds.contains(convert(windowPoint, from: nil)) }

    override func paletteChanged() {
        super.paletteChanged()
        let p = Palette.current
        for (b, on) in zip(buttons, lit) { b.contentTintColor = on ? p.accent : p.secondaryText }
    }

    #if DEBUG
    var litForTests: [Bool] { lit }
    var buttonsForTests: [NSButton] { buttons }
    #endif
}
