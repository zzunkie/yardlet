import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class WalletDialogFrame {
    private static let width: Double = 432
    let form = StackPanel()
    var canSave: @MainActor () -> Bool = { false }
    private let dialog = ContentDialog()
    private lazy var leaving = DialogLeaving(dialog)
    private let deleting = Border()
    private var keepButton: Button?
    private let fields = ContentControl()
    private let problem = ConnectorSetupParts.problem()
    private var isBusy = false
    private var typing: [@MainActor () -> Void] = []

    init() {
        form.spacing = 10
        form.padding = Thickness(left: 0, top: 0, right: 14, bottom: 2)
        fields.horizontalContentAlignment = .stretch
        fields.horizontalAlignment = .stretch
        fields.isTabStop = false
        fields.content = form
    }

    @discardableResult
    func text(_ title: String, _ value: String, in field: TextBox = TextBox(), takesKeyboard: Bool = false,
              write: @escaping @MainActor (String) -> Void) -> TextBox {
        follow(field, title, value, write: write)
        form.children.append(PasswordItemDialog.line(title, field))
        if takesKeyboard { field.loaded.addHandler { sender, _ in _ = try? (sender as? TextBox)?.focus(.programmatic) } }
        return field
    }

    func follow(_ field: TextBox, _ title: String, _ value: String, write: @escaping @MainActor (String) -> Void) {
        field.text = value
        try? AutomationProperties.setName(field, title)
        take { write(field.text) }
        field.textChanged.addHandler { [weak self] sender, _ in
            guard let words = (sender as? TextBox)?.text else { return }
            write(words)
            self?.changed()
        }
    }

    func take(_ typed: @escaping @MainActor () -> Void) { typing.append(typed) }

    func takeTyped() {
        for take in typing { take() }
    }

    func open(_ title: String, over owner: FrameworkElement, named name: String? = nil,
              isWritten: @escaping @MainActor () -> Bool,
              save: @escaping @MainActor () async throws -> Void,
              delete: (@MainActor () async throws -> Void)?, closed: @escaping @MainActor () -> Void) {
        guard let root = owner.xamlRoot else { return }
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.maxHeight = max(220, Double(root.size.height) - 300)
        scroller.content = fields
        let content = ConnectorSetupParts.scrolling(scroller, above: [deleting, problem])
        content.width = ContentDialog.width(Self.width, over: root)
        _ = dialog.resources?.insert("ContentDialogMaxWidth", Self.width + 80)
        dialog.title = title
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Save")
        ConnectorSetupParts.show(deleting, when: false)
        if let delete {
            dialog.secondaryButtonText = L10n.string("Delete…")
            deleting.child = question(deleting: name ?? title, delete)
        }
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.place(over: root)
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            if self?.leaving.discards() == true { return }
            args?.cancel = true
            guard let self else { return }
            self.takeTyped()
            self.changed()
            guard self.dialog.isPrimaryButtonEnabled else { return }
            self.submit(save)
        }
        dialog.secondaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.askToDelete()
        }
        leaving.hasTyped = { [weak self] in
            self?.takeTyped()
            return isWritten()
        }
        leaving.goBack = { [weak self] in self?.changed() }
        dialog.closing.addHandler { [weak self] _, args in
            guard let self else { return }
            if self.isBusy || !self.leaving.mayClose() { args?.cancel = true }
        }
        changed()
        Task {
            _ = try? await dialog.showAsync()?.get()
            closed()
        }
    }

    func deletion(of entry: UUID?, in vault: VaultCenter) -> (@MainActor () async throws -> Void)? {
        guard let entry else { return nil }
        return { try await vault.deleteWalletEntry(entry) }
    }

    private func question(deleting title: String, _ delete: @escaping @MainActor () async throws -> Void) -> Border {
        let words = SettingsGroup.text(L10n.format("Delete “%@”?", title), isTitle: true)
        words.verticalAlignment = .center
        let confirm = SettingsGroup.button(L10n.string("Delete")) { [weak self] in self?.submit(delete) }
        let keep = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in
            guard let self else { return }
            KeptKeyboard.handOn(from: self.deleting, to: KeptKeyboard.controls(in: self.form).first)
            ConnectorSetupParts.show(self.deleting, when: false)
        }
        keepButton = keep
        return SettingsGroup([ConnectorSetupParts.ending(words, [confirm, keep])]).view
    }

    private func askToDelete() {
        guard !isBusy else { return }
        ConnectorSetupParts.show(deleting, when: true)
        try? deleting.updateLayout()
        _ = try? keepButton?.focus(.programmatic)
    }

    func noteCopied(_ isCopied: Bool) {
        if isCopied { return LocalRefusals.shared.clear(.copying) }
        WindowsBeep.refuse()
        ConnectorSetupParts.tell(ConversationStyle.notCopied, in: problem)
    }

    func changed() {
        if !leaving.isAsking { dialog.isPrimaryButtonEnabled = !isBusy && canSave() }
        dialog.isSecondaryButtonEnabled = !isBusy
        if fields.isEnabled == isBusy { fields.isEnabled = !isBusy }
    }

    private func submit(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        ConnectorSetupParts.show(nil, in: problem)
        changed()
        Task {
            var failure: String?
            do {
                try await work()
            } catch {
                failure = error.localizedDescription
            }
            isBusy = false
            if let failure {
                ConnectorSetupParts.tell(failure, in: problem)
                changed()
            } else {
                leaving.finish()
            }
        }
    }
}

@MainActor
final class WalletAddressDialog {
    private let vault: VaultCenter
    private let frame = WalletDialogFrame()
    private var draft: VaultAddressDraft

    init(vault: VaultCenter, address: VaultAddress?) {
        self.vault = vault
        draft = VaultAddressDraft(address)
        frame.canSave = { [weak self] in self?.draft.canSave ?? false }
        field(L10n.string("Name"), \.name, takesKeyboard: true)
        field(L10n.string("Organization"), \.organization)
        let street = TextBox()
        street.acceptsReturn = true
        HeldKeys.repeats(in: street)
        street.textWrapping = .wrap
        street.minHeight = 54
        street.maxHeight = 96
        field(L10n.string("Street"), \.street, in: street)
        field(L10n.string("City"), \.city)
        field(L10n.string("State or province"), \.region)
        field(L10n.string("Postal code"), \.postalCode)
        field(L10n.string("Country"), \.country)
        field(L10n.string("Phone"), \.phone)
        field(L10n.string("Email"), \.email)
    }

    private func field(_ title: String, _ path: WritableKeyPath<VaultAddress, String> & Sendable, in box: TextBox = TextBox(),
                       takesKeyboard: Bool = false) {
        frame.text(title, draft.address[keyPath: path], in: box, takesKeyboard: takesKeyboard) { [weak self] words in
            self?.draft.address[keyPath: path] = words.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        }
    }

    func open(over owner: FrameworkElement, closed: @escaping @MainActor () -> Void) {
        let save: @MainActor () async throws -> Void = { [weak self] in
            guard let self else { return }
            try await draft.save(in: vault)
        }
        frame.takeTyped()
        let start = draft
        let isWritten: @MainActor () -> Bool = { [weak self] in self?.draft.isWritten(over: start) ?? false }
        frame.open(draft.title, over: owner, named: draft.original?.title, isWritten: isWritten, save: save,
                   delete: frame.deletion(of: draft.original?.id, in: vault)) {
            withExtendedLifetime(self) { closed() }
        }
    }
}

@MainActor
final class WalletCardDialog {
    private let vault: VaultCenter
    private let frame = WalletDialogFrame()
    private let numberProblem = ConnectorSetupParts.problem(L10n.string("This isn't a card number."))
    private let expiryProblem = ConnectorSetupParts.problem(L10n.string("Enter the month as 01 to 12 and the year as in 2030."))
    private var number: PasswordEntry?
    private var draft: VaultCardDraft

    init(vault: VaultCenter, card: VaultCard?) {
        self.vault = vault
        draft = VaultCardDraft(card)
        frame.canSave = { [weak self] in self?.draft.card != nil }
        frame.text(L10n.string("Name on card"), draft.name, takesKeyboard: true) { [weak self] in self?.draft.name = $0 }
        let title = L10n.string("Card number")
        let number = PasswordEntry(title, placeholder: card == nil ? "" : L10n.string("Unchanged"),
                                   tells: { [weak frame] in frame?.noteCopied($0) }) { [weak self] in
            self?.typed($0)
        }
        self.number = number
        frame.take { number.typed() }
        ConnectorSetupParts.show(numberProblem, when: false)
        let numberLines = ConnectorSetupParts.column(spacing: 3, [number.view, numberProblem])
        frame.form.children.append(PasswordItemDialog.line(title, numberLines))
        let month = expiry(L10n.string("Month"), "MM", width: 64, draft.month) { [weak self] in
            self?.draft.month = $0
            self?.showExpiryProblem()
        }
        let year = expiry(L10n.string("Year"), "YYYY", width: 84, draft.year) { [weak self] in
            self?.draft.year = $0
            self?.showExpiryProblem()
        }
        ConnectorSetupParts.show(expiryProblem, when: false)
        let dates = ConnectorSetupParts.line(spacing: 6, [month, SettingsGroup.text("/"), year])
        frame.form.children.append(PasswordItemDialog.line(
            L10n.string("Expires"), ConnectorSetupParts.column(spacing: 3, [dates, expiryProblem])))
        frame.text(L10n.string("Nickname"), draft.nickname) { [weak self] in self?.draft.nickname = $0 }
    }

    private func typed(_ number: String) {
        draft.number = number
        ConnectorSetupParts.show(numberProblem, when: draft.isNumberWrong)
        frame.changed()
    }

    private func showExpiryProblem() {
        ConnectorSetupParts.show(expiryProblem, when: draft.isExpiryWrong)
    }

    private func expiry(_ title: String, _ placeholder: String, width: Double, _ value: String,
                        write: @escaping @MainActor (String) -> Void) -> TextBox {
        let field = TextBox()
        field.width = width
        field.placeholderText = placeholder
        frame.follow(field, title, value, write: write)
        return field
    }

    func open(over owner: FrameworkElement, closed: @escaping @MainActor () -> Void) {
        let save: @MainActor () async throws -> Void = { [weak self] in
            guard let self else { return }
            try await draft.save(in: vault)
        }
        frame.takeTyped()
        let start = draft
        let isWritten: @MainActor () -> Bool = { [weak self] in self?.draft.isWritten(over: start) ?? false }
        frame.open(draft.title, over: owner, isWritten: isWritten, save: save,
                   delete: frame.deletion(of: draft.original?.id, in: vault)) {
            withExtendedLifetime(self) { closed() }
        }
    }
}
