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

extension BrowserWalletFillOffer {
    func labels(in wallet: VaultWallet) -> [String] {
        which == .card ? wallet.cards.map(\.label) : wallet.addresses.map(\.summary)
    }

    func question(_ labels: [String]) -> String {
        guard labels.count == 1 else {
            return L10n.string(which == .card ? "Fill a saved card?" : "Fill a saved address?")
        }
        return L10n.format(which == .card ? "Fill the card %@?" : "Fill the address %@?", labels[0])
    }
}

extension BrowserWalletSaveOffer {
    init?(saving card: VaultCard, in wallet: VaultWallet) {
        guard var saved = wallet.cards.first(where: { $0.number == card.number }) else {
            self.init(card: card)
            return
        }
        guard saved.expiryMonth != card.expiryMonth || saved.expiryYear != card.expiryYear
                || !card.name.isEmpty && saved.name != card.name else { return nil }
        saved.expiryMonth = card.expiryMonth
        saved.expiryYear = card.expiryYear
        if !card.name.isEmpty { saved.name = card.name }
        self.init(card: saved, updates: true)
    }

    init?(saving address: VaultAddress, in wallet: VaultWallet) {
        guard var saved = wallet.addresses.first(where: { $0.isSame(as: address) }) else {
            self.init(address: address)
            return
        }
        func isBetter(_ sent: String, than kept: String) -> Bool {
            !kept.isEmpty && kept.allSatisfy(\.isNumber) && !sent.isEmpty && !sent.allSatisfy(\.isNumber)
        }
        let hasRegion = isBetter(address.region, than: saved.region), hasCountry = isBetter(address.country, than: saved.country)
        guard hasRegion || hasCountry else { return nil }
        if hasRegion { saved.region = address.region }
        if hasCountry { saved.country = address.country }
        self.init(address: saved, updates: true)
    }

    func compared(with wallet: VaultWallet) -> BrowserWalletSaveOffer? {
        if let card { return BrowserWalletSaveOffer(saving: card, in: wallet) }
        return address.flatMap { BrowserWalletSaveOffer(saving: $0, in: wallet) }
    }

    var question: String {
        if let card { return L10n.format(updates ? "Update the saved card %@?" : "Save the card %@?", card.label) }
        return L10n.format(updates ? "Update the saved address %@?" : "Save the address %@?", address?.summary ?? "")
    }

    @MainActor
    func save(in vault: VaultCenter) async throws {
        if let card { try await vault.saveCard(card) }
        if let address { try await vault.saveAddress(address) }
    }

    static func sentCard(_ fields: [String: String]) -> VaultCard? {
        guard let number = fields["number"], VaultCard.isCardNumber(number),
              let month = Int(fields["month"] ?? ""), (1...12).contains(month), let year = Int(fields["year"] ?? "") else {
            return nil
        }
        return VaultCard(name: (fields["name"] ?? "").trimmingCharacters(in: .whitespaces), number: number,
                         expiryMonth: month, expiryYear: year)
    }

    static func sentAddress(_ fields: [String: String]) -> VaultAddress? {
        (try? JSONDecoder().decode([String: String].self, from: Data((fields["values"] ?? "").utf8)))
            .flatMap(VaultAddress.init(values:))
    }
}

@MainActor
struct BrowserWalletPage {
    enum Fill {
        case filled, nothing, stopped, untrusted

        @MainActor var words: String? {
            switch self {
            case .nothing: L10n.string("This page has no field to fill.")
            case .untrusted: L10n.string("This page's certificate isn't trusted, so the password manager doesn't work on it.")
            case .filled, .stopped: nil
            }
        }
    }

    let devTools: any BrowserAgentCDP
    let fills: BrowserVaultFills
    let guardValues: @MainActor ([String]) -> Void

    func shows(_ address: String) async -> Bool { await VaultPageScripts.shows(address, devTools) }

    func fill(_ address: VaultAddress, in vault: VaultCenter, on page: String) async -> Fill {
        guard vault.offersWallet, let frame = await mainFrame(), await shows(page) else { return .stopped }
        guard !VaultSite.isUntrusted(frame.origin) else { return .untrusted }
        return await fill(address.values, into: frame, isSecret: false)
    }

    func fill(_ card: VaultCard, in vault: VaultCenter, on page: String,
              noteValues: @MainActor ([String]) -> Void) async -> Fill {
        guard vault.offersWallet, let frame = await mainFrame(), await shows(page) else { return .stopped }
        guard !VaultSite.isUntrusted(frame.origin) else { return .untrusted }
        guard await vault.confirmPerson(L10n.format("fill the card %@", card.label)), vault.offersWallet else { return .stopped }
        noteValues(card.spellings)
        guardValues(card.spellings.filter { $0.count >= 12 })
        return await fill(card.values, into: frame, isSecret: true)
    }

    private func mainFrame() async -> (id: String, loaderID: String, origin: String)? {
        try? await VaultPageScripts.mainFrame(devTools, timeout: .seconds(10))
    }

    private func fill(_ values: [String: String], into frame: (id: String, loaderID: String, origin: String),
                      isSecret: Bool) async -> Fill {
        let kinds = await VaultPageScripts.fillWallet(devTools, frame: frame, fills: fills, values: values, secret: isSecret)
        return kinds?.isEmpty == false ? .filled : .nothing
    }
}

extension BrowserWalletPage {
    init(_ tab: BrowserTab) {
        self.init(devTools: tab.devTools, fills: tab.vaultFills) { [weak tab] values in
            guard let tab else { return }
            tab.send(.guardFilledValues(tab: tab.id, values: values))
        }
    }
}
