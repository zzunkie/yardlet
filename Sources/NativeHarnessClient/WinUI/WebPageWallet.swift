import Foundation
import UWP
import WinUI

@MainActor
final class WebPageWallet {
    private struct Entry {
        let label: String
        let fill: @MainActor () -> Void
    }

    let view = StackPanel()
    var focusPage: @MainActor () -> Void = {}
    var holdKeyboard: @MainActor () -> Void = {}
    private let vault: VaultCenter
    private let offers: WindowsWalletOffers
    private let log: QAEventLog
    private var hasKeyboard = false
    private var isNarrow = false
    private var turn = 0

    init(vault: VaultCenter, broker: AgentToolBroker, log: QAEventLog) {
        self.vault = vault
        self.log = log
        offers = WindowsWalletOffers(vault: vault) { [weak broker] in broker?.noteVaultValues($0) }
        offers.changed = { [weak self] in self?.draw() }
        view.sizeChanged.addHandler { [weak self] _, args in self?.fit(Double(args?.newSize.width ?? 0)) }
        view.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
    }

    var tell: @MainActor (String) -> Void {
        get { offers.tell }
        set { offers.tell = newValue }
    }

    var willOfferFill: @MainActor () -> Void {
        get { offers.willOfferFill }
        set { offers.willOfferFill = newValue }
    }

    var isOfferingFill: Bool { offers.fillOffer != nil }

    func adopt(_ tab: BrowserTab) {
        turn += 1
        offers.adopt(BrowserWalletPage(tab))
    }

    func release() {
        turn += 1
        offers.release()
    }

    func pageMoved(to address: String) { offers.pageMoved(to: address) }

    func take(_ fields: [String: String]) -> Bool { offers.take(fields) }

    func fill(address: VaultAddress) { act("fill an address") { await $0.fill(address: address) } }

    func fill(card: VaultCard) { act("fill a card") { await $0.fill(card: card) } }

    private func act(_ words: String, _ work: @escaping @MainActor (WindowsWalletOffers) async -> Void) {
        log.write("browser wallet: \(words)")
        let current = turn
        holdKeyboard()
        Task {
            await work(offers)
            if current == turn { focusPage() }
        }
    }

    private func fit(_ width: Double) {
        guard width > 0, isNarrow != (width < BrowserPanelParts.narrowBar) else { return }
        isNarrow.toggle()
        if offers.saveOffer != nil || offers.fillOffer != nil { draw() }
    }

    private func draw() {
        let hadKeyboard = hasKeyboard
        var answer: Button?
        view.children.clear()
        if let offer = offers.saveOffer { view.children.append(saveBar(offer)) }
        if let offer = offers.fillOffer {
            let button = offers.isLocked ? unlockButton() : fillButton()
            answer = button
            view.children.append(fillBar(offer, button))
        }
        if hadKeyboard, let answer {
            try? view.updateLayout()
            _ = try? answer.focus(.programmatic)
        }
        var shown: [String] = []
        if let offer = offers.saveOffer { shown.append(offer.card == nil ? "save address" : "save card") }
        if let offer = offers.fillOffer { shown.append(offers.isLocked ? "unlock" : "fill \(offer.which.rawValue)") }
        log.write("browser wallet: offers \(shown)")
    }

    private func saveBar(_ offer: BrowserWalletSaveOffer) -> Border {
        BrowserPanelParts.bar(Self.glyph(isCard: offer.card != nil), offer.question, isNarrow: isNarrow, actions: [
            ConversationStyle.grayButton(L10n.string(offer.updates ? "Update" : "Save")) { [weak self] in
                self?.act("save") { await $0.acceptSave() }
            },
            BrowserPanelParts.closeButton { [weak self] in self?.act("not saved") { $0.dismissSave() } }
        ])
    }

    private func fillBar(_ offer: BrowserWalletFillOffer, _ button: Button) -> Border {
        BrowserPanelParts.bar(Self.glyph(isCard: offer.which == .card), offers.question, isNarrow: isNarrow, actions: [
            ConversationStyle.grayButton(L10n.string("Not Now")) { [weak self] in
                self?.act("not now") { $0.dismissFill() }
            },
            button
        ])
    }

    private static func glyph(isCard: Bool) -> String { isCard ? "\u{E8C7}" : "\u{E80F}" }

    private func unlockButton() -> Button {
        ConversationStyle.grayButton(L10n.string("Unlock")) { [weak self] in
            self?.log.write("browser wallet: unlock")
            self?.offers.unlock()
        }
    }

    private func fillButton() -> Button {
        var entries: [Entry] = []
        for card in offers.cards { entries.append(Entry(label: card.label) { [weak self] in self?.fill(card: card) }) }
        for address in offers.addresses {
            entries.append(Entry(label: address.summary) { [weak self] in self?.fill(address: address) })
        }
        let title = L10n.string("Fill"), first = entries.first
        guard entries.count > 1 else { return ConversationStyle.grayButton(title) { first?.fill() } }
        let button = ConversationStyle.grayButton(title) {}
        button.content = ConnectorSetupParts.line(spacing: 6, [
            ConversationStyle.prose(title, selectable: false), ComposerParts.glyph("\u{E70D}", size: 9)
        ])
        let menu = MenuFlyout()
        for entry in entries { menu.items.append(ComposerParts.menuItem(entry.label, keys: nil, action: entry.fill)) }
        button.flyout = menu
        return button
    }
}
