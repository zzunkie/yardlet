import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class PasswordFiles {
    let view: StackPanel
    var onEnd: @MainActor () -> Void = {}
    private(set) var isBusy = false
    private let vault: VaultCenter
    private let log: QAEventLog
    private let windowHandle: @MainActor () -> UInt64
    private let importCodes = ConversationStyle.compactButton()
    private let importFile = ConversationStyle.compactButton()
    private let export = DropDownButton()
    private let ring = ConnectorSetupParts.ring()
    private let buttons = WrappingRow(spacing: 8, alignment: .right)
    private let allButtons: [Control]
    private var shown: [Bool] = []
    private let problem = ConnectorSetupParts.problem()
    private var isAllowed = true
    private var root: XamlRoot?

    init(vault: VaultCenter, log: QAEventLog, windowHandle: @escaping @MainActor () -> UInt64,
         after first: Button, before last: Button) {
        self.vault = vault
        self.log = log
        self.windowHandle = windowHandle
        allButtons = [first, importCodes, importFile, export, last]
        ring.horizontalAlignment = .right
        view = ConnectorSetupParts.column([buttons.view, ring, problem])
        importCodes.content = L10n.string("Import QR Code…")
        importCodes.click.addHandler { [weak self] _, _ in self?.chooseCodes() }
        importFile.content = L10n.string("Import File…")
        importFile.click.addHandler { [weak self] _, _ in self?.chooseFile() }
        export.content = L10n.string("Export")
        PasswordParts.makeCompact(export)
        export.flyout = exportMenu()
        ConnectorSetupParts.show(ring, when: false)
        lineUp()
    }

    private func lineUp() {
        let now = allButtons.map { $0.visibility == .visible }
        guard now != shown else { return }
        shown = now
        buttons.fill(allButtons.filter { $0.visibility == .visible })
    }

    private func exportMenu() -> MenuFlyout {
        let menu = DesignMenus.menu(of: .settingsLook), backup = MenuFlyoutItem(), table = MenuFlyoutItem()
        backup.text = L10n.string("Encrypted Backup…")
        backup.click.addHandler { [weak self] _, _ in self?.exportBackup() }
        table.text = L10n.string("CSV for Another Password Manager…")
        table.click.addHandler { [weak self] _, _ in self?.exportTable() }
        menu.items.append(backup)
        menu.items.append(table)
        return menu
    }

    func show(isAllowed: Bool, hasItems: Bool) {
        self.isAllowed = isAllowed
        ConnectorSetupParts.show(export, when: hasItems)
        lineUp()
        enableButtons()
    }

    private func enableButtons() {
        for button in [importCodes, importFile, export] as [WinUI.Control] {
            PressUnderWay.show(isBusy, on: button)
            guard !isBusy else { continue }
            button.isEnabled = isAllowed
            button.opacity = isAllowed ? 1 : 0.5
        }
    }

    private func run(_ work: @escaping @MainActor (PasswordFiles) async throws -> VaultFileResult?) {
        guard !isBusy, let root = view.xamlRoot else { return }
        self.root = root
        mark(busy: true)
        ConnectorSetupParts.show(nil, in: problem)
        Task {
            var result: VaultFileResult?
            do {
                result = try await work(self)
            } catch {
                ConnectorSetupParts.tell(error.localizedDescription, in: problem)
            }
            mark(busy: false)
            onEnd()
            if let result { await tell(result) }
        }
    }

    private func mark(busy: Bool) {
        isBusy = busy
        ConnectorSetupParts.show(ring, when: busy)
        enableButtons()
    }

    private func tell(_ result: VaultFileResult) async {
        let dialog = AccountDialogs.dialog(title: result.title, in: view)
        dialog.place(over: root)
        if let detail = result.detail {
            let scroller = ScrollViewer()
            scroller.maxHeight = max(200, Double(root?.size.height ?? 0) - 240)
            scroller.horizontalScrollBarVisibility = .disabled
            scroller.verticalScrollBarVisibility = .auto
            scroller.content = AccountDialogs.words(detail)
            dialog.content = scroller
        }
        if result.offersTrash { dialog.primaryButtonText = L10n.string("Move the file to the Recycle Bin") }
        dialog.closeButtonText = L10n.string(result.offersTrash ? "Keep" : "OK")
        dialog.defaultButton = .close
        guard await PasswordParts.answer(to: dialog) == .primary else { return }
        for file in result.files {
            do {
                try await Task.detached(priority: .userInitiated) { try Trash.move(file) }.value
            } catch {
                ConnectorSetupParts.tell(L10n.format("Yardlet couldn't move the file to the Recycle Bin: %@",
                                                     error.localizedDescription), in: problem)
            }
        }
    }

    private func chooseFile() {
        run { files in
            guard let file = await WindowsVaultFiles.chooseImport(window: files.windowHandle()) else { return nil }
            let vault = files.vault, suffixes = vault.suffixes
            let data = try await Task.detached { try Data(contentsOf: file) }.value
            if VaultBackup.isBackup(data) { return await files.restore(data, named: file.lastPathComponent) }
            let table = await Task.detached { VaultCSVImport.table(WindowsVaultFiles.text(data), suffixes: suffixes) }.value
            if !table.entries.isEmpty { try await vault.open() }
            let result = await vault.saveSignIns(table.entries)
            let left = table.leftOut.count
            files.log.write("passwords: imported \(result.saved) sign-ins of \(table.entries.count), \(left) left out")
            return .imported(result, of: table, from: file)
        }
    }

    private func restore(_ data: Data, named name: String) async -> VaultFileResult? {
        let dialog = PasswordBackupKeyDialog(fileName: name) { [vault] key in
            let contents = try await Task.detached { try VaultBackup.open(data, recoveryKey: key) }.value
            try await vault.open()
            return await vault.restoreBackup(contents)
        }
        guard let restored = await dialog.open(over: view, window: windowHandle()) else { return nil }
        log.write("passwords: imported \(restored.count) items from a backup")
        return .restored(restored)
    }

    private func chooseCodes() {
        run { files in
            let pictures = await WindowsVaultFiles.choosePictures(window: files.windowHandle())
            guard !pictures.isEmpty else { return nil }
            var messages: [String] = []
            for picture in pictures { messages += await VaultQRCodeReader.messages(in: picture) }
            let found = OneTimeCodeSetup.setups(in: messages)
            if !found.setups.isEmpty { try await files.vault.open() }
            let count = await files.vault.importOneTimeCodes(found.setups)
            files.log.write("passwords: \(messages.count) QR codes in \(pictures.count) pictures, \(count) saved")
            return .codes(found, saved: count, from: pictures)
        }
    }

    private func exportTable() {
        run { files in
            let isConfirmed = files.vault.isClosed
            try await files.vault.open()
            let export = try await files.vault.exportSignIns(isConfirmed: isConfirmed) {
                let words = L10n.string("Passkeys are not included. Anyone who can open the file can read the passwords in it.")
                guard await files.agrees(L10n.string("Export passwords to a CSV file"), words, action: L10n.string("Export"))
                else { return nil }
                return await files.savePlace(L10n.string("Export"), L10n.string("Yardlet Passwords.csv"))
            }
            guard let export else { return nil }
            files.log.write("passwords: exported \(export.count) sign-ins")
            return .exported(export)
        }
    }

    private func exportBackup() {
        run { files in
            let isConfirmed = files.vault.isClosed
            try await files.vault.open()
            let export = try await files.vault.exportBackup(isConfirmed: isConfirmed) { offersWallet in
                var includesWallet = offersWallet
                let wallet = ConnectorSetupParts.check(L10n.string("Include addresses and cards"), isOn: true) {
                    includesWallet = $0
                }
                let words = L10n.string("The backup is encrypted with a recovery key Yardlet shows next. Passkeys are not included.")
                let name = L10n.string("Yardlet Passwords Backup") + "." + VaultBackup.fileExtension
                guard await files.agrees(L10n.string("Back up passwords to an encrypted file"), words,
                                         option: offersWallet ? wallet : nil, action: L10n.string("Back Up")),
                      let file = await files.savePlace(L10n.string("Back Up"), name) else { return nil }
                return (file, includesWallet)
            }
            guard let export else { return nil }
            files.log.write("passwords: backed up \(export.count) items")
            await PasswordRecoveryKeyDialog(export).open(over: files.view, root: files.root, window: files.windowHandle())
            return nil
        }
    }

    private func savePlace(_ title: String, _ name: String) async -> URL? {
        await WindowsVaultFiles.chooseSavePlace(window: windowHandle(), title: title, name: name)
    }

    private func agrees(_ title: String, _ words: String, option: CheckBox? = nil, action: String) async -> Bool {
        let dialog = AccountDialogs.dialog(title: title, in: view)
        let content = ConnectorSetupParts.column(spacing: 12, [AccountDialogs.words(words)])
        if let option { content.children.append(option) }
        dialog.content = content
        dialog.primaryButtonText = action
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        return await PasswordParts.answer(to: dialog, while: { view.isLoaded }) == .primary
    }
}
