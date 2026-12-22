import AppKit

enum PasswordAction {
    case reply(LoginReply)
    case reconnect(Credential)
}

extension Catalog {
    /// Only metadata goes into the picker. The selected password is resolved after the user confirms.
    func passwordChoices(user: String, linked: UUID?, allowSwitch: Bool) -> [Credential] {
        guard !isLocked else { return [] }
        return data.credentials.filter { credential in
            let login = credential.login
            return credential.id != linked && [.password, .automatic].contains(login.method)
                && login.remember && secrets[credential.id] != nil
                && (login.user.isEmpty || login.user == user || allowSwitch)
        }
    }

    func passwordAction(_ choice: Credential, user: String, linked: UUID?, allowSwitch: Bool) -> PasswordAction? {
        guard passwordChoices(user: user, linked: linked, allowSwitch: allowSwitch).contains(choice) else { return nil }
        if !choice.login.user.isEmpty && choice.login.user != user { return .reconnect(choice) }
        guard let password = secrets[choice.id] else { return nil }
        return .reply(LoginReply(value: password))
    }
}

/// The regular secure input remains the default. The picker never puts a stored password in a text field.
final class PasswordChoiceView: NSView {
    let picker = NSPopUpButton()
    private let field: NSTextField
    private let detail = NSTextField(labelWithString: "")
    private let choices: [Credential]
    private let user: String
    private weak var alert: NSAlert?
    private var remember: NSControl.StateValue = .off

    var selected: Credential? {
        let index = picker.indexOfSelectedItem - 1
        return choices.indices.contains(index) ? choices[index] : nil
    }

    init(alert: NSAlert, field: NSTextField, user: String, choices: [Credential]) {
        self.field = field
        self.user = user
        self.choices = choices
        self.alert = alert
        let width = field.frame.width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 64))
        picker.frame = NSRect(x: -2, y: 36, width: width + 4, height: 26)
        picker.setAccessibilityLabel(L("公共凭据", "Shared credentials"))
        picker.autoenablesItems = false
        picker.addItem(withTitle: L("手动输入密码", "Enter password manually"))
        for choice in choices {
            // addItem(withTitle:) deduplicates titles. Keep entries aligned even when names repeat.
            let title = choice.name + " · " + (choice.login.user.nilIfEmpty ?? user)
            picker.menu?.addItem(withTitle: title, action: nil, keyEquivalent: "")
        }
        picker.selectItem(at: 0)
        picker.target = self
        picker.action = #selector(changed)
        detail.frame = NSRect(x: 0, y: 3, width: width, height: 20)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        detail.isHidden = true
        addSubview(picker)
        addSubview(detail)
        addSubview(field)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc func changed() {
        guard let alert else { return }
        let usingSaved = selected != nil
        let checkbox = alert.showsSuppressionButton ? alert.suppressionButton : nil
        if usingSaved && !field.isHidden {
            remember = checkbox?.state ?? .off
            field.stringValue = ""
        }
        checkbox?.isEnabled = !usingSaved
        checkbox?.state = usingSaved ? .off : remember
        field.isHidden = usingSaved
        detail.isHidden = !usingSaved
        let account = selected?.login.user.nilIfEmpty ?? user
        let switching = account != user
        alert.buttons.first?.title = switching ? L("重新连接", "Reconnect") : L("确定", "OK")
        detail.stringValue =
            switching
            ? L("仅本次改用 \(account) 重新连接", "Reconnect as \(account) for this login only")
            : L("仅用于本次登录，会话设置保持不变", "Use once and keep the session settings unchanged")
        if !usingSaved { window?.makeFirstResponder(field) }
    }
}
