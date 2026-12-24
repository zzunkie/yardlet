import AppKit
import Foundation

struct BrowserWalletFillOffer: Equatable {
    enum Which: String { case address, card }
    var which: Which
    var page: String
}

struct BrowserWalletSaveOffer: Equatable {
    var address: VaultAddress?
    var card: VaultCard?
    var updates = false
}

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
        passkeyTask?.cancel()
        passkeySignInTask?.cancel()
        passkeySignIn.disarm()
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
        case "address": addressSent(fields["values"] ?? "", on: tab)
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
        guard vault.offersWallet, let number = fields["number"], VaultCard.isCardNumber(number),
              let month = Int(fields["month"] ?? ""), (1...12).contains(month), let year = Int(fields["year"] ?? "") else { return }
        let card = VaultCard(name: (fields["name"] ?? "").trimmingCharacters(in: .whitespaces), number: number,
                             expiryMonth: month, expiryYear: year)
        MacAgentToolService.shared.broker.noteVaultValues(card.spellings)
        Task {
            let wallet = await vault.loadWallet()
            guard self.tab === tab, vault.offersWallet else { return }
            guard var saved = wallet.cards.first(where: { $0.number == card.number }) else {
                walletSaveOffer = BrowserWalletSaveOffer(card: card)
                return
            }
            guard saved.expiryMonth != card.expiryMonth || saved.expiryYear != card.expiryYear
                    || !card.name.isEmpty && saved.name != card.name else { return }
            saved.expiryMonth = card.expiryMonth
            saved.expiryYear = card.expiryYear
            if !card.name.isEmpty { saved.name = card.name }
            walletSaveOffer = BrowserWalletSaveOffer(card: saved, updates: true)
        }
    }

    private func addressSent(_ json: String, on tab: BrowserTab) {
        guard vault.offersWallet, let values = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
              let address = VaultAddress(values: values) else { return }
        Task {
            let wallet = await vault.loadWallet()
            guard self.tab === tab, vault.offersWallet, !wallet.addresses.contains(where: { $0.isSame(as: address) }) else { return }
            walletSaveOffer = BrowserWalletSaveOffer(address: address)
        }
    }

    func acceptWalletOffer(_ presented: BrowserWalletSaveOffer? = nil) async {
        guard let offer = walletSaveOffer, presented == nil || presented == offer else { return }
        walletSaveOffer = nil
        do {
            if let card = offer.card { try await vault.saveCard(card) }
            if let address = offer.address { try await vault.saveAddress(address) }
        } catch {
            showVaultNotice(error.localizedDescription)
        }
    }

    func fillWallet(address: VaultAddress) {
        fillWallet(values: address.values, card: nil)
    }

    func fillWallet(card: VaultCard) {
        fillWallet(values: card.values, card: card)
    }

    private func fillWallet(values: [String: String], card: VaultCard?) {
        walletFillOffer = nil
        guard let tab, vault.offersWallet else { return }
        Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)) else { return }
            if let card {
                guard await self.vault.confirmPerson(L10n.format("fill the card %@", card.label)) else { return }
                MacAgentToolService.shared.broker.noteVaultValues(card.spellings)
                tab.send(.guardFilledValues(tab: tab.id, values: card.spellings.filter { $0.count >= 12 }))
            }
            let kinds = await VaultPageScripts.fillWallet(tab.devTools, frame: frame, fills: tab.vaultFills, values: values,
                                                          secret: card != nil)
            if kinds?.isEmpty != false { self.showVaultNotice(L10n.string("This page has no field to fill.")) }
        }
    }

    func signInWithPasskey(_ item: VaultItem) {
        guard let tab else { return }
        passkeySignIn.disarm()
        passkeySignInTask?.cancel()
        passkeySignInTask = Task { @MainActor [weak self] in
            guard let self, let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)) else { return }
            let passkey: VaultPasskey
            switch await self.vault.passkeyForPerson(item, origin: frame.origin) {
            case .passkey(let found): passkey = found
            case .otherSite:
                return self.showVaultNotice(L10n.format("The passkey in “%@” is not for %@.", item.name, VaultSite.host(of: frame.origin)))
            case .unavailable: return
            }
            guard !Task.isCancelled, self.tab === tab else { return }
            self.passkeySignIn.arm(passkey, origin: frame.origin, on: tab.devTools, window: BrowserAgentTools.passkeyWindow,
                                   currentOrigin: { (try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(10)))?.origin },
                                   isLive: { [weak self] in self?.tab === tab && !tab.isClosed && self?.vault.isEnabled == true },
                                   onArmed: { [weak self] in
                                       self?.vault.noteUsed(item.id)
                                       self?.showVaultNotice(L10n.format(
                                           "Start this page's passkey sign-in: “%@” answers it for the next minute.", item.name),
                                           for: .seconds(60))
                                   },
                                   done: { [weak self] outcome in
                                       switch outcome {
                                       case .used(let count):
                                           if let count { await self?.vault.updatePasskeyCount(of: item.id, to: count) }
                                           if self?.tab === tab { self?.closeNotice() }
                                       case .failed(let message):
                                           if self?.tab === tab { self?.showVaultNotice(message) }
                                       case .stopped, .unused:
                                           break
                                       }
                                   })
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
                items.append(BrowserPanelMenuItem(L10n.string("Fill Saved Sign-In"), children: saved.prefix(10).map { item in
                    BrowserPanelMenuItem(item.accountTitle) { [weak self] in self?.fillFromMenu(item) }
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

    private func makeVaultPasskey() {
        guard let tab, let address = tab.currentURL else { return }
        isMakingPasskey = true
        showVaultNotice(L10n.string("The next passkey this site makes is saved in the password manager."), for: .seconds(120))
        passkeyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await VaultPasskeyEnrollment.enroll(on: tab.devTools, pageAddress: address, vault: self.vault) {
                Task.isCancelled
            }
            self.isMakingPasskey = false
            switch outcome {
            case .saved(let name): self.showVaultNotice(L10n.format("Saved the passkey in “%@”.", name))
            case .timedOut: self.showVaultNotice(L10n.string("No passkey was made, so none was saved."))
            case .failed(let message): self.showVaultNotice(message)
            }
        }
    }
}
