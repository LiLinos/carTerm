import AppKit
import SSHControl

/// 密码, in the settings of a machine (technical-design.md §5.4). What is typed
/// goes to the keychain when the sheet is saved; the one kept there is never shown.
@MainActor
final class PasswordRow: NSStackView {
    let field = NSSecureTextField()
    private let delete = NSButton(title: L("删除"), target: nil, action: nil)
    private let name: String?
    private let hadOne: Bool
    private var deletes = false

    /// `name`: the connection as it is called now; nil for a new one.
    init(name: String?, width: CGFloat) {
        self.name = name
        hadOne = name.map(AppContext.shared.passwords.names().contains) ?? false
        super.init(frame: .zero)
        setViews([field, delete], in: .leading)
        widthAnchor.constraint(equalToConstant: width).isActive = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.toolTip = L("存进登录钥匙串，连接时自动填上")
        delete.target = self
        delete.action = #selector(deleteTapped)
        update()
    }

    required init(coder: NSCoder) { fatalError("not supported") }

    /// Only connections that stay in the list can have one.
    var isEnabled = true { didSet { update() } }

    var isChanged: Bool { deletes || !field.stringValue.isEmpty }

    @objc private func deleteTapped() {
        deletes = true
        field.stringValue = ""
        update()
        window?.makeFirstResponder(field)
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    private func update() {
        field.isEnabled = isEnabled
        delete.isHidden = !hadOne || deletes
        field.placeholderString = !isEnabled ? L("加到机器列表才能存密码")
            : deletes ? L("保存后删除") : hadOne ? L("已存，留空则不变") : L("留空则连接时再问")
    }

    /// As left in the row, for the connection now called `newName`.
    func save(as newName: String) throws(PasswordStore.Problem) {
        guard isEnabled else { return }
        let store = AppContext.shared.passwords
        if !field.stringValue.isEmpty {
            try store.save(field.stringValue, for: newName)
            if hadOne, let name, name != newName { store.remove(name) }
        } else if hadOne, let name {
            if deletes { store.remove(name) } else { try store.rename(name, to: newName) }
        }
    }
}
