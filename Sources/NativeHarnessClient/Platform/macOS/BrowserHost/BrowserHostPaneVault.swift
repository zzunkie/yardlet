import AppKit
import Foundation

extension BrowserHostPaneController {
    var vault: VaultCenter { preparedVault ?? MacAgentToolService.shared.vault }

    func prepareVault() async {
        guard preparedVault == nil else { return }
        if let vault = vaultIfPrepared() {
            preparedVault = vault
        } else {
            let vault = await vaultOncePrepared()
            if preparedVault == nil { preparedVault = vault }
        }
    }

    func adoptVault(_ tab: BrowserTab, in view: BrowserHostView) {
        if preparedVault == nil, let vault = vaultIfPrepared() { preparedVault = vault }
        guard preparedVault != nil else {
            vaultAdoptionWhenPrepared?.cancel()
            vaultAdoptionWhenPrepared = Task { [weak self, weak tab, weak view] in
                await self?.prepareVault()
                guard !Task.isCancelled, let self, let tab, let view, self.tab === tab else { return }
                self.vaultAdoptionWhenPrepared = nil
                self.adoptVault(tab, in: view)
            }
            return
        }
        vaultAdoptionWhenPrepared?.cancel()
        vaultAdoptionWhenPrepared = nil
        view.contextMenuItems = { [weak self] menu in self?.contextMenuItems(for: menu) ?? BrowserPanelMenuItems() }
        watchVault(tab)
    }

    func releaseVault(_ tab: BrowserTab, owns: Bool = true) {
        leaveVaultPage(of: tab, owns: owns)
        walletFillOffer = nil
        walletSaveOffer = nil
        dismissedWalletPages = []
        leavePasskeys()
        view?.contextMenuItems = nil
    }

    func vaultPageMoved(to address: String) {
        passkeySignIn.pageMoved(to: address)
        forgetVaultOffers(awayFrom: address)
        if let offer = walletFillOffer, offer.page != address { walletFillOffer = nil }
    }

    var isWalletOffered: Bool { walletFillOffer != nil }

    func noteVaultValues(_ values: [String?]) { MacAgentToolService.shared.broker.noteVaultValues(values) }

    func copyVaultValue(_ value: String) -> Bool {
        VaultClipboard.copy(value, to: vaultPasteboard)
        return true
    }

    nonisolated static func codeSetups(inPicture png: Data) async -> (setups: [OneTimeCodeSetup], unsupported: Int) {
        OneTimeCodeSetup.setups(in: VaultQRCodeReader.messages(in: png))
    }

    func walletSaid(_ fields: [String: String], on tab: BrowserTab) {
        switch fields["kind"] {
        case "walletFocus": walletFieldFocused(on: tab, page: fields["page"] ?? "", which: fields["which"] ?? "")
        case "card": cardSent(fields, on: tab)
        case "address": addressSent(fields, on: tab)
        default: break
        }
    }

    private func walletFieldFocused(on tab: BrowserTab, page: String, which: String) {
        guard vault.offersWallet, let which = BrowserWalletFillOffer.Which(rawValue: which), walletFillOffer == nil,
              !dismissedWalletPages.contains(page) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let wallet = await self.vault.loadWallet()
            guard which == .card ? !wallet.cards.isEmpty : !wallet.addresses.isEmpty,
                  await VaultPageScripts.shows(page, tab.devTools), self.tab === tab, self.vault.offersWallet,
                  self.walletFillOffer == nil, !self.dismissedWalletPages.contains(page) else { return }
            self.vaultSignInOffer = nil
            self.walletFillOffer = BrowserWalletFillOffer(which: which, page: page)
        }
    }

    func dismissWalletFillOffer() {
        guard let offer = walletFillOffer else { return }
        walletFillOffer = nil
        dismissedWalletPages.insert(offer.page)
    }

    private func cardSent(_ fields: [String: String], on tab: BrowserTab) {
        guard vault.offersWallet, let card = BrowserWalletSaveOffer.sentCard(fields) else { return }
        MacAgentToolService.shared.broker.noteVaultValues(card.spellings)
        Task {
            let wallet = await vault.loadWallet()
            guard self.tab === tab, vault.offersWallet, let offer = BrowserWalletSaveOffer(saving: card, in: wallet) else { return }
            walletSaveOffer = offer
        }
    }

    private func addressSent(_ fields: [String: String], on tab: BrowserTab) {
        guard vault.offersWallet, let address = BrowserWalletSaveOffer.sentAddress(fields) else { return }
        Task {
            let wallet = await vault.loadWallet()
            guard self.tab === tab, vault.offersWallet,
                  let offer = BrowserWalletSaveOffer(saving: address, in: wallet) else { return }
            walletSaveOffer = offer
        }
    }

    func acceptWalletOffer(_ presented: BrowserWalletSaveOffer? = nil) async {
        guard let offer = walletSaveOffer, presented == nil || presented == offer else { return }
        walletSaveOffer = nil
        do {
            try await offer.save(in: vault)
        } catch {
            showVaultNotice(error.localizedDescription)
        }
    }

    func fillWallet(address: VaultAddress) {
        fillPage { await $0.fill(address, in: $1, on: $2) }
    }

    func fillWallet(card: VaultCard) {
        fillPage { page, vault, address in
            await page.fill(card, in: vault, on: address) { MacAgentToolService.shared.broker.noteVaultValues($0) }
        }
    }

    private func fillPage(_ fill: @escaping @MainActor (BrowserWalletPage, VaultCenter, String) async -> BrowserWalletPage.Fill) {
        let offer = walletFillOffer
        walletFillOffer = nil
        guard let tab, let offer, vault.offersWallet else { return }
        let page = BrowserWalletPage(tab)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let words = await fill(page, self.vault, offer.page).words { self.showVaultNotice(words) }
        }
    }

    func contextMenuItems(for menu: BrowserContextMenu) -> BrowserPanelMenuItems {
        var items = pageMenuItems(for: menu)
        items.trailing = vaultMenuItems(on: menu) + loginImportMenuItems()
        let point = BrowserPoint(x: menu.x, y: menu.y)
        items.last = [BrowserPanelMenuItem(L10n.string("Inspect Element")) { [weak self] in self?.openDevTools(inspecting: point) }]
        return items
    }

    private func vaultMenuItems(on menu: BrowserContextMenu?) -> [BrowserPanelMenuItem] {
        guard vault.isAllowedBuild, vault.isEnabled, let address = tab?.currentURL else { return [] }
        var items: [BrowserPanelMenuItem] = []
        if VaultSite.suggestion(for: address, suffixes: vault.suffixes) != nil {
            if focusedPasswordPage != nil || (menu?.isEditable == true && view?.isPasswordFieldFocused == true) {
                items.append(BrowserPanelMenuItem(L10n.string("Use Strong Password")) { [weak self] in self?.useStrongPassword() })
            }
            let saved = vault.pickerItems(for: VaultSite.origin(of: address), matching: "", kind: .signIn).here
            if !saved.isEmpty {
                items.append(BrowserPanelMenuItem(L10n.string("Fill Saved Sign-In"), children: saved.prefix(10).flatMap { item in
                    let fill = BrowserPanelMenuItem(item.accountTitle) { [weak self] in self?.fillFromMenu(item, on: address) }
                    guard item.hasPasskeyBesidePassword else { return [fill] }
                    return [fill, BrowserPanelMenuItem(item.passkeyTitle) { [weak self] in self?.usePasskeyForPerson(item) }]
                }))
            }
            items.append(BrowserPanelMenuItem(L10n.string("Add to Password Manager…")) { [weak self] in self?.startVaultDraft() })
            if !isMakingPasskey {
                items.append(BrowserPanelMenuItem(L10n.string("Make a Yardlet Passkey")) { [weak self] in self?.makeVaultPasskey() })
            }
        }
        items.append(BrowserPanelMenuItem(L10n.string("Add Two-Factor Code from QR Code")) { [weak self] in
            self?.scanForCodes(asked: true)
        })
        return items
    }

#if DEBUG
    var pageMenuItemsForQA: [BrowserPanelMenuItem] { vaultMenuItems(on: nil) + loginImportMenuItems() }
#endif
}
