import Foundation

@MainActor
final class WindowsWalletOffers {
    private let vault: VaultCenter
    private let noteValues: @MainActor ([String]) -> Void
    var changed: @MainActor () -> Void = {}
    var tell: @MainActor (String) -> Void = { _ in }
    var willOfferFill: @MainActor () -> Void = {}
    private(set) var fillOffer: BrowserWalletFillOffer?
    private(set) var saveOffer: BrowserWalletSaveOffer?
    private var page: BrowserWalletPage?
    private var turn = 0
    private var dismissedPages: Set<String> = []
    private var vaultChanges: (any NSObjectProtocol)?

    init(vault: VaultCenter, noteValues: @escaping @MainActor ([String]) -> Void) {
        self.vault = vault
        self.noteValues = noteValues
    }

    var isLocked: Bool { vault.isWalletLocked }

    var cards: [VaultCard] { fillOffer?.which == .card ? vault.wallet.cards : [] }

    var addresses: [VaultAddress] { fillOffer?.which == .address ? vault.wallet.addresses : [] }

    var question: String {
        guard let fillOffer, !isLocked else { return L10n.string("Saved addresses and cards are locked") }
        return fillOffer.question(fillOffer.labels(in: vault.wallet))
    }

    func adopt(_ page: BrowserWalletPage) {
        release()
        self.page = page
        vaultChanges = NotificationCenter.default.addObserver(
            forName: VaultCenter.didChangeNotification, object: vault, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.vaultChanged() }
        }
    }

    func release() {
        turn += 1
        page = nil
        if let vaultChanges { NotificationCenter.default.removeObserver(vaultChanges) }
        vaultChanges = nil
        dismissedPages = []
        offer(fill: nil, save: nil)
    }

    func pageMoved(to address: String) {
        guard let fillOffer, fillOffer.page != address else { return }
        offer(fill: nil, save: saveOffer)
    }

    func take(_ fields: [String: String]) -> Bool {
        switch fields["kind"] {
        case "walletFocus": fieldFocused(BrowserWalletFillOffer.Which(rawValue: fields["which"] ?? ""), on: fields["page"] ?? "")
        case "card":
            guard vault.offersWallet, let card = BrowserWalletSaveOffer.sentCard(fields) else { return true }
            noteValues(card.spellings)
            formSent(whileLocked: BrowserWalletSaveOffer(card: card)) { BrowserWalletSaveOffer(saving: card, in: $0) }
        case "address":
            guard vault.offersWallet, let address = BrowserWalletSaveOffer.sentAddress(fields) else { return true }
            formSent(whileLocked: nil) { BrowserWalletSaveOffer(saving: address, in: $0) }
        default: return false
        }
        return true
    }

    func unlock() {
        Task {
            do {
                try await vault.openWallet()
            } catch {
                tell(error.localizedDescription)
            }
            vaultChanged()
        }
    }

    func dismissFill() {
        guard let fillOffer else { return }
        dismissedPages.insert(fillOffer.page)
        offer(fill: nil, save: saveOffer)
    }

    func dismissSave() {
        offer(fill: fillOffer, save: nil)
    }

    func acceptSave() async {
        guard let offered = saveOffer else { return }
        let turn = turn
        offer(fill: fillOffer, save: nil)
        do {
            try await vault.openWallet()
            try await offered.compared(with: vault.wallet)?.save(in: vault)
        } catch {
            if turn == self.turn, saveOffer == nil { offer(fill: fillOffer, save: offered) }
            tell(error.localizedDescription)
        }
    }

    func fill(address: VaultAddress) async {
        await fill { await $0.fill(address, in: $1, on: $2) }
    }

    func fill(card: VaultCard) async {
        let noteValues = noteValues
        await fill { await $0.fill(card, in: $1, on: $2, noteValues: noteValues) }
    }

    private func fill(_ fill: @MainActor (BrowserWalletPage, VaultCenter, String) async -> BrowserWalletPage.Fill) async {
        guard let page, let offered = fillOffer else { return }
        offer(fill: nil, save: saveOffer)
        let turn = turn
        if await fill(page, vault, offered.page) == .nothing, turn == self.turn {
            tell(L10n.string("This page has no field to fill."))
        }
    }

    private func offer(fill: BrowserWalletFillOffer?, save: BrowserWalletSaveOffer?) {
        guard fill != fillOffer || save != saveOffer else { return }
        fillOffer = fill
        saveOffer = save
        changed()
    }

    private func vaultChanged() {
        guard isLocked || vault.isWalletRead || fillOffer == nil && saveOffer == nil else {
            Task {
                await vault.loadWallet()
                compareOffers()
            }
            return
        }
        compareOffers()
    }

    private func compareOffers() {
        guard vault.offersWallet else { return offer(fill: nil, save: nil) }
        let wallet = vault.wallet, isLocked = isLocked
        let fill = fillOffer.flatMap { isLocked || !$0.labels(in: wallet).isEmpty ? $0 : nil }
        let save = isLocked ? saveOffer : saveOffer?.compared(with: wallet)
        guard fill == fillOffer, save == saveOffer else { return offer(fill: fill, save: save) }
        if fill != nil { changed() }
    }

    private func fieldFocused(_ which: BrowserWalletFillOffer.Which?, on address: String) {
        guard vault.offersWallet, let which, let page, mayOffer(on: address) else { return }
        let turn = turn, offered = BrowserWalletFillOffer(which: which, page: address)
        Task {
            if !isLocked { await vault.loadWallet() }
            guard isLocked || !offered.labels(in: vault.wallet).isEmpty, await page.shows(address),
                  turn == self.turn, vault.offersWallet, mayOffer(on: address) else { return }
            willOfferFill()
            offer(fill: offered, save: saveOffer)
        }
    }

    private func mayOffer(on address: String) -> Bool { fillOffer == nil && !dismissedPages.contains(address) }

    private func formSent(whileLocked locked: BrowserWalletSaveOffer?,
                          offers: @escaping @MainActor (VaultWallet) -> BrowserWalletSaveOffer?) {
        let turn = turn
        Task {
            if !isLocked { await vault.loadWallet() }
            guard turn == self.turn, vault.offersWallet, let offered = isLocked ? locked : offers(vault.wallet) else { return }
            offer(fill: fillOffer, save: offered)
        }
    }
}
