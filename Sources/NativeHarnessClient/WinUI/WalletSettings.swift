import Foundation
import UWP
import WinUI

@MainActor
final class WalletSettings {
    let view = StackPanel()
    private let vault: VaultCenter
    private let log: QAEventLog
    private let switches: CatalogSettingRows
    private let locked: PasswordLockRow
    private let list = Border()
    private let listRow: Border
    private let addAddress = ConversationStyle.compactButton()
    private let addCard = ConversationStyle.compactButton()
    private let deleteAll = ConversationStyle.compactButton()
    private let problem = ConnectorSetupParts.problem()
    private var rows: [UUID: Button] = [:]
    private var drawn: Drawn?
    private var isReading = false
    private var isUnreadable = false

    private struct Drawn: Equatable {
        var wallet: VaultWallet
        var isLocked: Bool
        var isAllowed: Bool
        var isUnreadable: Bool
    }

    init(vault: VaultCenter, log: QAEventLog, source: SettingRowSource) {
        self.vault = vault
        self.log = log
        switches = CatalogSettingRows([.addressesAndCards], log: log, source: source)
        locked = PasswordLockRow(title: L10n.string("Saved addresses and cards are locked"),
                                 isClosed: { vault.isWalletLocked }, open: { try await vault.openWallet() })
        listRow = switches.append(list)
        addAddress.content = L10n.string("Add Address…")
        addCard.content = L10n.string("Add Card…")
        let deletion = L10n.string("Delete All Addresses and Cards…")
        deleteAll.content = ConversationStyle.text(deletion, size: ConversationStyle.captionSize, selectable: false, wraps: false)
        try? AutomationProperties.setName(deleteAll, deletion)
        deleteAll.horizontalAlignment = .left
        addAddress.click.addHandler { [weak self] _, _ in self?.edit(address: nil) }
        addCard.click.addHandler { [weak self] _, _ in self?.edit(card: nil) }
        deleteAll.click.addHandler { [weak self] _, _ in self?.askToDeleteAll() }
        view.children.append(SettingsGroup.groupTitle(L10n.string("Addresses and cards"), isFirst: true))
        view.children.append(ConnectorSetupParts.column([
            switches.view, ConnectorSetupParts.ending(deleteAll, [addAddress, addCard]), problem
        ]))
        refresh()
    }

    var places: [String: FrameworkElement] { switches.places }

    func refresh() {
        switches.refresh()
        read()
        let now = Drawn(wallet: vault.wallet, isLocked: vault.isWalletLocked, isAllowed: vault.isAllowedBuild,
                        isUnreadable: isUnreadable)
        guard now != drawn else { return }
        if drawn?.isAllowed != now.isAllowed {
            for button in [addAddress, addCard, deleteAll] { ConnectorSetupParts.enable(button, now.isAllowed) }
        }
        drawn = now
        ConnectorSetupParts.show(deleteAll, when: !now.wallet.isEmpty || now.isLocked || now.isUnreadable)
        draw(now)
    }

    private func read() {
        guard view.isLoaded, vault.isAllowedBuild, !vault.isWalletLocked, !isReading else { return }
        isReading = true
        Task {
            do {
                try await vault.openWallet()
                isUnreadable = false
            } catch {
                isUnreadable = true
                ConnectorSetupParts.show(error.localizedDescription, in: problem)
            }
            isReading = false
            guard drawn?.isUnreadable != isUnreadable || drawn?.wallet != vault.wallet else { return }
            refresh()
        }
    }

    private func draw(_ now: Drawn) {
        rows = [:]
        list.child = nil
        ConnectorSetupParts.show(listRow, when: now.isLocked || !now.wallet.isEmpty)
        if now.isLocked {
            locked.row.margin = Thickness(left: 0, top: 12, right: 0, bottom: 12)
            list.child = locked.row
            return
        }
        guard !now.wallet.isEmpty else { return }
        let group = PasswordParts.plainGroup()
        for address in now.wallet.addresses {
            let row = row("\u{E80F}", address.title, address.detail) { [weak self] in self?.edit(address: address) }
            rows[address.id] = row
            group.append(row, padding: 0)
        }
        for card in now.wallet.cards {
            let row = row("\u{E8C7}", card.label, card.detail) { [weak self] in self?.edit(card: card) }
            rows[card.id] = row
            group.append(row, padding: 0)
        }
        list.child = group.view
    }

    private func row(_ glyph: String, _ title: String, _ detail: String, open: @escaping @MainActor () -> Void) -> Button {
        PasswordParts.opening(PasswordParts.line(glyph, PasswordParts.words(title, detail: detail), [
            ComposerParts.glyph("\u{E76C}", size: 10, color: WindowsTheme.tertiaryText)
        ]), name: [title, detail].filter { !$0.isEmpty }.joined(separator: ", "), open: open)
    }

    private func edit(address: VaultAddress?) {
        guard view.xamlRoot != nil else { return }
        log.write(address == nil ? "wallet: new address" : "wallet: an address opened")
        WalletAddressDialog(vault: vault, address: address).open(over: view) { [weak self] in
            self?.closed(address?.id, else: self?.addAddress)
        }
    }

    private func edit(card: VaultCard?) {
        guard view.xamlRoot != nil else { return }
        log.write(card == nil ? "wallet: new card" : "wallet: a card opened")
        WalletCardDialog(vault: vault, card: card).open(over: view) { [weak self] in
            self?.closed(card?.id, else: self?.addCard)
        }
    }

    private func closed(_ id: UUID?, else button: Button?) {
        ConnectorSetupParts.show(nil, in: problem)
        refresh()
        try? view.updateLayout()
        if let part = id.flatMap({ rows[$0] }) ?? button { WindowKeyboard.give(to: part) }
    }

    private func askToDeleteAll() {
        AgentParts.confirm(L10n.string("Delete all saved addresses and cards?"), HostWords.walletDeletion,
                           action: L10n.string("Delete All"), over: view) { [weak self] in
            Task { await self?.deleteEverything() }
        }
    }

    private func deleteEverything() async {
        ConnectorSetupParts.show(nil, in: problem)
        ConnectorSetupParts.enable(deleteAll, false)
        defer { ConnectorSetupParts.enable(deleteAll, vault.isAllowedBuild) }
        do {
            try await vault.deleteWallet()
            isUnreadable = false
            log.write("wallet: all deleted")
            refresh()
        } catch {
            ConnectorSetupParts.tell(error.localizedDescription, in: problem)
        }
    }
}
