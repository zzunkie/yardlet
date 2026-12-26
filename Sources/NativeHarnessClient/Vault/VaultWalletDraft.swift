import Foundation

struct VaultAddressDraft {
    let original: VaultAddress?
    var address: VaultAddress

    init(_ address: VaultAddress?) {
        original = address
        self.address = address ?? VaultAddress()
    }

    var title: String { L10n.string(original == nil ? "New address" : "Address") }

    func isWritten(over start: VaultAddressDraft) -> Bool { address != start.address }

    var canSave: Bool { !address.street.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    @MainActor
    func save(in vault: VaultCenter) async throws {
        guard canSave else { return }
        try await vault.saveAddress(address)
    }
}

struct VaultCardDraft {
    let original: VaultCard?
    var name: String
    var number = ""
    var month: String
    var year: String
    var nickname: String

    init(_ card: VaultCard?) {
        original = card
        name = card?.name ?? ""
        month = card.map { String(format: "%02d", $0.expiryMonth) } ?? ""
        year = card.map { String($0.expiryYear) } ?? ""
        nickname = card?.nickname ?? ""
    }

    var title: String { original?.label ?? L10n.string("New card") }

    func isWritten(over start: VaultCardDraft) -> Bool {
        [name, number, month, year, nickname] != [start.name, start.number, start.month, start.year, start.nickname]
    }

    var isNumberWrong: Bool { !number.isEmpty && !VaultCard.isCardNumber(number) }

    var card: VaultCard? {
        let digits = number.isEmpty ? original?.number ?? "" : VaultCard.digits(number)
        guard VaultCard.isCardNumber(digits),
              let month = Int(month.trimmingCharacters(in: .whitespaces)), (1...12).contains(month),
              let year = Int(year.trimmingCharacters(in: .whitespaces)),
              (0...99).contains(year) || (2000...2099).contains(year) else { return nil }
        var card = VaultCard(name: name.trimmingCharacters(in: .whitespaces), number: digits, expiryMonth: month,
                             expiryYear: year, nickname: nickname.trimmingCharacters(in: .whitespaces))
        card.id = original?.id ?? card.id
        return card
    }

    @MainActor
    func save(in vault: VaultCenter) async throws {
        guard let card else { return }
        try await vault.saveCard(card)
    }
}

extension VaultAddress {
    var title: String { name.isEmpty ? place : name }
    var detail: String { name.isEmpty ? "" : place }
}

extension VaultCard {
    var detail: String {
        [L10n.format("Expires %@", expiry), name].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
