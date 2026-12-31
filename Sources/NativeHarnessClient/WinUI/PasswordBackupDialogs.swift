import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class PasswordRecoveryKeyDialog {
    static let width: Double = 432
    private let export: VaultCenter.BackupExport
    private let copied = SettingsGroup.text("")
    private var place = NewPlace()
    private var isCopied = false
    private var isWarned = false

    init(_ export: VaultCenter.BackupExport) {
        self.export = export
    }

    func open(over view: FrameworkElement, root: XamlRoot?, window: UInt64) async {
        let dialog = AccountDialogs.dialog(title: L10n.string("Save the recovery key"), in: view)
        dialog.place(over: root)
        ConnectorSetupParts.show(copied, when: false)
        let content = ConnectorSetupParts.column(spacing: 14, [
            AccountDialogs.words(L10n.string("The backup opens only with this key, and Yardlet does not keep it. Save it now, somewhere other than the backup file.")),
            keyBox(),
            SettingsGroup.text(export.summary),
            copied
        ])
        content.width = ContentDialog.width(Self.width, over: root)
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Copy")
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .primary
        dialog.primaryButtonClick.addHandler { [weak self] sender, args in
            args?.cancel = true
            guard let self, self.place.takesPress, self.copy() else { return }
            self.isCopied = true
            self.place.appear()
            sender?.defaultButton = .close
            Self.focusDone(in: sender)
        }
        dialog.opened.addHandler { [weak self] _, _ in self?.place.appear() }
        dialog.closing.addHandler { [weak self] _, args in
            if self?.mayClose() == false { args?.cancel = true }
        }
        WindowsVaultFiles.hidesFromCapture(window, true)
        _ = await PasswordParts.answer(to: dialog)
        WindowsVaultFiles.hidesFromCapture(window, false)
    }

    private static func focusDone(in dialog: ContentDialog?) {
        guard let dialog, WindowKeyboard.mayMove(in: dialog) else { return }
        _ = try? (DialogScale.part("CloseButton", of: dialog, depth: 12) as? Button)?.focus(.programmatic)
    }

    private func mayClose() -> Bool {
        guard place.takesPress else { return false }
        guard !isCopied, !isWarned else { return true }
        isWarned = true
        place.appear()
        ConnectorSetupParts.tell(
            L10n.string("You have not copied the key. Without it nobody can open the backup. To close anyway, press Done again."),
            in: copied)
        return false
    }

    private func keyBox() -> Border {
        let key = ConversationStyle.text(export.recoveryKey, size: 17, selectable: false)
        key.fontWeight = UWP.FontWeight(weight: 500)
        key.fontFamily = ConversationStyle.codeFont()
        key.horizontalAlignment = .center
        key.horizontalTextAlignment = .center
        try? AutomationProperties.setAccessibilityView(key, .raw)
        try? AutomationProperties.setName(key, L10n.string("Recovery key"))
        let box = ConnectorSetupParts.card([key])
        box.background = WindowsTheme.subtleFill.brush
        box.cornerRadius = ConversationStyle.corners(8)
        box.padding = Thickness(left: 12, top: 14, right: 12, bottom: 14)
        return box
    }

    private func copy() -> Bool {
        guard WindowsPasswordClipboard.copy(export.recoveryKey) else {
            WindowsBeep.refuse()
            ConnectorSetupParts.tell(ConversationStyle.notCopied, in: copied)
            return false
        }
        let words = L10n.string("Copied. It will be cleared from the clipboard in 90 seconds.")
        ConnectorSetupParts.show(words, in: copied)
        ScreenReader.say(words, from: copied)
        return true
    }
}

@MainActor
final class PasswordBackupKeyDialog {
    private let fileName: String
    private let restore: @MainActor (String) async throws -> VaultCenter.BackupRestore
    private let key = PasswordBox()
    private let problem = ConnectorSetupParts.problem()
    private let ring = ConnectorSetupParts.ring()
    private var dialog: ContentDialog?
    private var isBusy = false
    private var restored: VaultCenter.BackupRestore?

    init(fileName: String, restore: @escaping @MainActor (String) async throws -> VaultCenter.BackupRestore) {
        self.fileName = fileName
        self.restore = restore
    }

    func open(over view: FrameworkElement, window: UInt64) async -> VaultCenter.BackupRestore? {
        let dialog = AccountDialogs.dialog(title: L10n.format("Import “%@”", fileName), in: view)
        self.dialog = dialog
        key.fontFamily = ConversationStyle.codeFont()
        try? AutomationProperties.setName(key, L10n.string("Recovery key"))
        key.passwordChanged.addHandler { [weak self] _, _ in self?.enableButtons() }
        ConnectorSetupParts.show(ring, when: false)
        let content = ConnectorSetupParts.column(spacing: 10, [
            AccountDialogs.words(L10n.string("Enter the recovery key Yardlet showed when it made this backup.")),
            key, problem, ring
        ])
        content.width = ContentDialog.width(PasswordRecoveryKeyDialog.width, over: view.xamlRoot)
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Import")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.submit()
        }
        dialog.closing.addHandler { [weak self] _, args in
            if self?.isBusy == true { args?.cancel = true }
        }
        enableButtons()
        WindowsVaultFiles.hidesFromCapture(window, true)
        _ = await PasswordParts.answer(to: dialog, while: { view.isLoaded })
        WindowsVaultFiles.hidesFromCapture(window, false)
        self.dialog = nil
        return restored
    }

    private func enableButtons() {
        dialog?.isPrimaryButtonEnabled = !isBusy && VaultBackup.normalized(key.password) != nil
    }

    private func submit() {
        guard !isBusy, VaultBackup.normalized(key.password) != nil else { return }
        mark(busy: true)
        ConnectorSetupParts.show(nil, in: problem)
        Task {
            var refusal: String?
            do {
                restored = try await restore(key.password)
            } catch {
                refusal = error.localizedDescription
            }
            mark(busy: false)
            if restored != nil {
                try? dialog?.hide()
            } else {
                takeKeyboard()
                if let refusal { ConnectorSetupParts.tell(refusal, in: problem) }
            }
        }
    }

    private func takeKeyboard() {
        guard WindowKeyboard.mayMove(in: key, later: { [weak self] in self?.takeKeyboard() }) else { return }
        _ = try? key.focus(.programmatic)
    }

    private func mark(busy: Bool) {
        isBusy = busy
        key.isEnabled = !busy
        ConnectorSetupParts.show(ring, when: busy)
        enableButtons()
    }
}
