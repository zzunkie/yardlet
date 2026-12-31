import Crypto
import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsWalletTests: XCTestCase {
    private let number = "4242424242424242"
    private var card: VaultCard { VaultCard(name: "Dana Example", number: number, expiryMonth: 4, expiryYear: 2031) }
    private var address: VaultAddress {
        VaultAddress(name: "Dana Example", street: "12 Example Street\nFloor 3", city: "Springfield", postalCode: "01234")
    }

    private func center(_ secrets: any VaultSecretStoring, confirm: @escaping @MainActor (String) async -> Bool = { _ in false },
                        isClosed: @escaping @Sendable () -> Bool = { false },
                        holdsWallet: @escaping @Sendable () -> Bool = { false }) throws -> VaultCenter {
        let suite = "yardlet-wallet-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return VaultCenter(environment: VaultCenter.Environment(
            secrets: secrets, repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac, isAllowedBuild: true,
            confirm: confirm, defaults: defaults, isClosed: isClosed, holdsWallet: holdsWallet))
    }

    private func wait(for words: String, file: StaticString = #filePath, line: UInt = #line,
                      _ isReady: () -> Bool) async throws {
        for _ in 0..<500 {
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out: \(words)", file: file, line: line)
    }

    func testAKoreanNameWithoutASpaceIsSplitIntoItsTwoParts() {
        for (name, given, family) in [("홍길동", "길동", "홍"), ("남궁민수", "민수", "남궁"), ("남궁", "궁", "남"), ("김 민준", "민준", "김"),
                                      ("길동 홍", "길동", "홍"), ("황보 관", "황보", "관"),
                                      ("Dana Example", "Dana", "Example"), ("Dana", "Dana", ""), ("王小明", "王小明", ""),
                                      ("홍", "홍", "")] {
            let values = VaultAddress(name: name, street: "12 Example Street", city: "Springfield").values
            XCTAssertEqual(values["given-name"] ?? "", given, name)
            XCTAssertEqual(values["family-name"] ?? "", family, name)
        }
        func saved(_ given: String, _ family: String) -> String? {
            VaultAddress(values: ["given-name": given, "family-name": family, "street-address": "1 Example Street",
                                  "address-level2": "Seoul"])?.name
        }
        XCTAssertEqual(saved("길동", "홍"), "홍길동")
        XCTAssertEqual(saved("민수", "남궁"), "남궁민수")
        XCTAssertEqual(saved("Dana", "Example"), "Dana Example")
        XCTAssertEqual(saved("小明", "王"), "小明 王")
        XCTAssertEqual(saved("길동", ""), "길동")
        let earlier = VaultAddress(name: "길동 홍", street: "1 Example Street", postalCode: "01234")
        XCTAssertTrue(earlier.isSame(as: VaultAddress(name: "홍길동", street: "1 Example Street", postalCode: "01234")))
        XCTAssertFalse(earlier.isSame(as: VaultAddress(name: "김길동", street: "1 Example Street", postalCode: "01234")))
    }

    func testAnAddressSavedWithAPagesNumbersIsOfferedItsWords() throws {
        var saved = address
        saved.region = "13"
        saved.country = "KR"
        var sent = address
        sent.region = "Tokyo"
        sent.country = "Japan"
        let offer = try XCTUnwrap(BrowserWalletSaveOffer(saving: sent, in: VaultWallet(addresses: [saved])))
        XCTAssertTrue(offer.updates)
        XCTAssertEqual(offer.address?.id, saved.id)
        XCTAssertEqual([offer.address?.region, offer.address?.country], ["Tokyo", "KR"])
        XCTAssertEqual(offer.question, L10n.format("Update the saved address %@?", saved.summary))
        sent.region = "27"
        XCTAssertNil(BrowserWalletSaveOffer(saving: sent, in: VaultWallet(addresses: [saved])))
        sent.region = ""
        XCTAssertNil(BrowserWalletSaveOffer(saving: sent, in: VaultWallet(addresses: [saved])))
        saved.region = "Osaka"
        sent.region = "Tokyo"
        XCTAssertNil(BrowserWalletSaveOffer(saving: sent, in: VaultWallet(addresses: [saved])))
    }

    func testACardIsSavedOnlyWithANumberAndADateThatCanBe() async throws {
        var draft = VaultCardDraft(nil)
        XCTAssertEqual(draft.title, L10n.string("New card"))
        XCTAssertNil(draft.card)
        XCTAssertFalse(draft.isNumberWrong)
        draft.number = "4242 4242 4242 4243"
        draft.month = "4"
        draft.year = "31"
        XCTAssertTrue(draft.isNumberWrong)
        XCTAssertNil(draft.card)
        draft.number = "4242 4242 4242 4242"
        draft.name = " Dana Example "
        XCTAssertFalse(draft.isNumberWrong)
        let card = try XCTUnwrap(draft.card)
        XCTAssertEqual([card.name, card.number, card.expiry], ["Dana Example", number, "04/31"])
        XCTAssertEqual(card.expiryYear, 2031)
        for (month, year) in [("0", "31"), ("13", "31"), ("", "31"), ("4", ""), ("4", "203"), ("4", "1999"), ("4", "2100"), ("x", "31")] {
            draft.month = month
            draft.year = year
            XCTAssertNil(draft.card, "\(month)/\(year)")
            let isBeingTyped = ["0/31", "/31", "4/", "4/203"].contains("\(month)/\(year)")
            XCTAssertEqual(draft.isExpiryWrong, !isBeingTyped, "\(month)/\(year)")
        }
        draft.month = " 04 "
        draft.year = " 2031 "
        XCTAssertNotNil(draft.card)
        XCTAssertFalse(draft.isExpiryWrong)
    }

    func testEditingACardNeverShowsItsNumberAndKeepsItWhenNothingIsTyped() async throws {
        let vault = try center(InMemoryVaultSecretStore(wallet: VaultWallet(cards: [card])))
        await vault.loadWallet()
        let saved = try XCTUnwrap(vault.wallet.cards.first)
        var draft = VaultCardDraft(saved)
        XCTAssertEqual(draft.number, "")
        XCTAssertEqual(draft.title, saved.label)
        XCTAssertEqual([draft.name, draft.month, draft.year], ["Dana Example", "04", "2031"])
        draft.nickname = "Work"
        try await draft.save(in: vault)
        XCTAssertEqual(vault.wallet.cards.map(\.number), [number])
        XCTAssertEqual(vault.wallet.cards.map(\.id), [saved.id])
        XCTAssertEqual(vault.wallet.cards.first?.label, "Work •••• 4242")
        XCTAssertEqual(vault.wallet.cards.first?.detail, L10n.format("Expires %@", "04/31") + " · Dana Example")
    }

    func testAnAddressNeedsAStreet() async throws {
        let vault = try center(InMemoryVaultSecretStore())
        var draft = VaultAddressDraft(nil)
        XCTAssertEqual(draft.title, L10n.string("New address"))
        draft.address.name = "Dana Example"
        draft.address.street = " \n"
        XCTAssertFalse(draft.canSave)
        try await draft.save(in: vault)
        XCTAssertTrue(vault.wallet.isEmpty)
        draft.address.street = "12 Example Street"
        try await draft.save(in: vault)
        let saved = try XCTUnwrap(vault.wallet.addresses.first)
        XCTAssertEqual([saved.title, saved.detail], ["Dana Example", "12 Example Street"])
        draft = VaultAddressDraft(saved)
        XCTAssertEqual(draft.title, L10n.string("Address"))
        draft.address.name = ""
        try await draft.save(in: vault)
        XCTAssertEqual(vault.wallet.addresses.map(\.id), [saved.id])
        XCTAssertEqual(vault.wallet.addresses.map(\.title), ["12 Example Street"])
        XCTAssertEqual(vault.wallet.addresses.map(\.detail), [""])
    }

    func testAFormThatWasSentTellsACardOrAnAddress() {
        let sent = BrowserWalletSaveOffer.sentCard(["number": number, "month": "4", "year": "31", "name": " Dana Example "])
        XCTAssertEqual(sent?.expiry, "04/31")
        XCTAssertEqual(sent?.name, "Dana Example")
        XCTAssertNil(BrowserWalletSaveOffer.sentCard(["number": "4242424242424243", "month": "4", "year": "31"]))
        XCTAssertNil(BrowserWalletSaveOffer.sentCard(["number": number, "month": "13", "year": "31"]))
        XCTAssertNil(BrowserWalletSaveOffer.sentCard(["number": number, "month": "4"]))
        let values = #"{"given-name":"Dana","family-name":"Example","address-line1":"12 Example Street","postal-code":"01234"}"#
        XCTAssertEqual(BrowserWalletSaveOffer.sentAddress(["values": values])?.name, "Dana Example")
        XCTAssertNil(BrowserWalletSaveOffer.sentAddress(["values": #"{"name":"Dana"}"#]))
        XCTAssertNil(BrowserWalletSaveOffer.sentAddress(["values": "not json"]))
        XCTAssertNil(BrowserWalletSaveOffer.sentAddress([:]))
    }

    func testOnlyWhatIsNewIsOfferedForSaving() throws {
        let wallet = VaultWallet(addresses: [address], cards: [card])
        XCTAssertNil(BrowserWalletSaveOffer(saving: card, in: wallet))
        XCTAssertNil(BrowserWalletSaveOffer(saving: address, in: wallet))
        var unnamed = card
        unnamed.name = ""
        XCTAssertNil(BrowserWalletSaveOffer(saving: unnamed, in: wallet))
        unnamed.expiryYear = 2034
        let update = try XCTUnwrap(BrowserWalletSaveOffer(saving: unnamed, in: wallet))
        XCTAssertTrue(update.updates)
        XCTAssertEqual(update.card?.id, wallet.cards[0].id)
        XCTAssertEqual(update.card?.name, "Dana Example")
        XCTAssertEqual(update.question, L10n.format("Update the saved card %@?", card.label))
        let new = try XCTUnwrap(BrowserWalletSaveOffer(saving: card, in: VaultWallet()))
        XCTAssertFalse(new.updates)
        XCTAssertEqual(new.question, L10n.format("Save the card %@?", card.label))
        XCTAssertFalse(new.question.contains(number))
        XCTAssertNil(new.compared(with: wallet))
        XCTAssertEqual(BrowserWalletSaveOffer(saving: address, in: VaultWallet())?.question,
                       L10n.format("Save the address %@?", address.summary))
    }

    func testTheBarNamesTheOnlyEntryAndAsksWhichOfSeveral() {
        let offer = BrowserWalletFillOffer(which: .card, page: "https://shop.example/pay")
        var wallet = VaultWallet(addresses: [address], cards: [card])
        XCTAssertEqual(offer.question(offer.labels(in: wallet)), L10n.format("Fill the card %@?", card.label))
        wallet.cards.append(VaultCard(number: "5555555555554444", expiryMonth: 1, expiryYear: 2030))
        XCTAssertEqual(offer.question(offer.labels(in: wallet)), L10n.string("Fill a saved card?"))
        let other = BrowserWalletFillOffer(which: .address, page: "https://shop.example/pay")
        XCTAssertEqual(other.question(other.labels(in: wallet)), L10n.format("Fill the address %@?", address.summary))
    }

    func testACardGoesOnlyToTheDocumentTheBrowserNamesAndOnlyOnceConfirmed() async throws {
        let page = WalletCDP()
        var asked: [String] = [], confirms = false, noted: [String] = [], guarded: [String] = []
        let vault = try center(InMemoryVaultSecretStore(wallet: VaultWallet(cards: [card])), confirm: { reason in
            asked.append(reason)
            return confirms
        })
        let fills = BrowserVaultFills(), wallet = BrowserWalletPage(devTools: page, fills: fills) { guarded += $0 }
        let refused = await wallet.fill(card, in: vault, on: page.address) { noted += $0 }
        XCTAssertEqual(refused, .stopped)
        XCTAssertEqual(asked, [L10n.format("fill the card %@", card.label)])
        XCTAssertFalse(page.methods.contains("Runtime.callFunctionOn"))
        XCTAssertEqual(noted + guarded, [])

        confirms = true
        let filled = await wallet.fill(card, in: vault, on: page.address) { noted += $0 }
        XCTAssertEqual(filled, .filled)
        XCTAssertTrue(noted.contains(number))
        XCTAssertTrue(guarded.contains(number))
        XCTAssertTrue(guarded.allSatisfy { $0.count >= 12 })
        XCTAssertEqual(fills.documents, ["loader-1"])
        let world = try XCTUnwrap(page.sent.last { $0.method == "Page.createIsolatedWorld" })
        XCTAssertEqual(world.params["frameId"]?.stringValue, "main")
        XCTAssertEqual(world.params["worldName"]?.stringValue, BrowserAgentTools.vaultWorldName)
        let call = try XCTUnwrap(page.sent.last { $0.method == "Runtime.callFunctionOn" })
        XCTAssertEqual(call.params["executionContextId"]?.integerValue, 7)
        let arguments = try XCTUnwrap(call.params["arguments"]?.arrayValue)
        XCTAssertEqual(arguments.first?["value"]?["cc-number"]?.stringValue, number)
        XCTAssertNil(arguments.first?["value"]?["cc-csc"])
        XCTAssertEqual(arguments.last?["value"]?.stringValue, "https://shop.example")

        page.kinds = []
        let nothing = await wallet.fill(card, in: vault, on: page.address) { _ in }
        XCTAssertEqual(nothing, .nothing)
        XCTAssertEqual(fills.fills.count, 1)
    }

    func testAPageWithAnUntrustedCertificateGetsNoCardAndSaysWhy() async throws {
        let page = WalletCDP()
        page.certificateError = "net::ERR_CERT_AUTHORITY_INVALID"
        let vault = try center(InMemoryVaultSecretStore(wallet: VaultWallet(addresses: [address], cards: [card])), confirm: { _ in
            XCTFail("a card asked")
            return true
        })
        let wallet = BrowserWalletPage(devTools: page, fills: BrowserVaultFills()) { _ in XCTFail("guarded") }
        let filledCard = await wallet.fill(card, in: vault, on: page.address) { _ in XCTFail("noted") }
        let filledAddress = await wallet.fill(address, in: vault, on: page.address)
        XCTAssertEqual(filledCard, .untrusted)
        XCTAssertEqual(filledAddress, .untrusted)
        XCTAssertNotNil(filledCard.words)
        XCTAssertFalse(page.methods.contains("Runtime.callFunctionOn"))
    }

    func testAPageThatChangedWhileThePersonConfirmedGetsNothing() async throws {
        let page = WalletCDP()
        let vault = try center(InMemoryVaultSecretStore(wallet: VaultWallet(cards: [card])), confirm: { _ in
            page.loader = "loader-2"
            return true
        })
        let fills = BrowserVaultFills(), wallet = BrowserWalletPage(devTools: page, fills: fills) { _ in }
        let outcome = await wallet.fill(card, in: vault, on: page.address) { _ in }
        XCTAssertEqual(outcome, .nothing)
        XCTAssertFalse(page.methods.contains("Runtime.callFunctionOn"))
        XCTAssertEqual(fills.fills, [])
    }

    func testAnOfferFillsOnlyThePageItWasMadeFor() async throws {
        let page = WalletCDP()
        let vault = try center(InMemoryVaultSecretStore(wallet: VaultWallet(addresses: [address], cards: [card])), confirm: { _ in
            XCTFail("a card asked for another page")
            return true
        })
        let wallet = BrowserWalletPage(devTools: page, fills: BrowserVaultFills()) { _ in XCTFail("guarded") }
        let offered = page.address
        page.address = "https://other.example/pay"
        let anotherAddress = await wallet.fill(address, in: vault, on: offered)
        let anotherCard = await wallet.fill(card, in: vault, on: offered) { _ in XCTFail("noted") }
        XCTAssertEqual(anotherAddress, .stopped)
        XCTAssertEqual(anotherCard, .stopped)
        XCTAssertFalse(page.methods.contains("Runtime.callFunctionOn"))

        page.address = offered
        let offers = WindowsWalletOffers(vault: vault) { _ in }
        offers.adopt(wallet)
        await offers.fill(address: address)
        XCTAssertFalse(page.methods.contains("Runtime.callFunctionOn"))
        XCTAssertTrue(offers.take(["kind": "walletFocus", "which": "address", "page": offered]))
        try await wait(for: "the offer") { offers.fillOffer != nil }
        await offers.fill(address: address)
        XCTAssertTrue(page.methods.contains("Runtime.callFunctionOn"))
    }

    func testAnAddressNeedsNoConfirmationAndTurnedOffFillsNothing() async throws {
        let page = WalletCDP()
        let vault = try center(InMemoryVaultSecretStore(), confirm: { _ in
            XCTFail("an address asked")
            return false
        })
        let fills = BrowserVaultFills(), wallet = BrowserWalletPage(devTools: page, fills: fills) { _ in XCTFail("guarded") }
        let filled = await wallet.fill(address, in: vault, on: page.address)
        XCTAssertEqual(filled, .filled)
        XCTAssertEqual(fills.fills, [])
        page.sent = []
        vault.isWalletEnabled = false
        let off = await wallet.fill(address, in: vault, on: page.address)
        XCTAssertEqual(off, .stopped)
        XCTAssertEqual(page.methods, [])
    }

    func testAFocusedFieldOffersWhatIsSavedUntilItIsDismissed() async throws {
        let page = WalletCDP(), vault = try center(InMemoryVaultSecretStore(wallet: VaultWallet(cards: [card])))
        let offers = WindowsWalletOffers(vault: vault) { _ in }
        var made = 0
        offers.willOfferFill = { made += 1 }
        offers.adopt(BrowserWalletPage(devTools: page, fills: BrowserVaultFills()) { _ in })
        let focus = ["kind": "walletFocus", "which": "card", "page": page.address]
        XCTAssertFalse(offers.take(["kind": "signIn"]))
        XCTAssertTrue(offers.take(["kind": "walletFocus", "which": "address", "page": page.address]))
        XCTAssertTrue(offers.take(["kind": "walletFocus", "which": "card", "page": "https://other.example/pay"]))
        XCTAssertTrue(offers.take(focus))
        try await wait(for: "the offer") { offers.fillOffer != nil }
        XCTAssertEqual(offers.fillOffer, BrowserWalletFillOffer(which: .card, page: page.address))
        XCTAssertEqual(offers.cards.map(\.number), [number])
        XCTAssertEqual(offers.addresses, [])
        XCTAssertEqual(offers.question, L10n.format("Fill the card %@?", card.label))
        XCTAssertEqual(made, 1)
        offers.pageMoved(to: page.address)
        XCTAssertNotNil(offers.fillOffer)
        offers.dismissFill()
        XCTAssertNil(offers.fillOffer)
        XCTAssertTrue(offers.take(focus))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(offers.fillOffer)

        page.address = "https://shop.example/again"
        XCTAssertTrue(offers.take(["kind": "walletFocus", "which": "card", "page": page.address]))
        try await wait(for: "the offer on another page") { offers.fillOffer != nil }
        offers.pageMoved(to: "https://shop.example/done")
        XCTAssertNil(offers.fillOffer)
    }

    func testASentCardIsSavedOnlyWhenThePersonSaysSo() async throws {
        let secrets = InMemoryVaultSecretStore(), vault = try center(secrets)
        var noted: [String] = []
        let offers = WindowsWalletOffers(vault: vault) { noted += $0 }
        offers.adopt(BrowserWalletPage(devTools: WalletCDP(), fills: BrowserVaultFills()) { _ in })
        let sent = ["kind": "card", "number": number, "month": "4", "year": "31", "name": "Dana Example"]
        XCTAssertTrue(offers.take(sent))
        try await wait(for: "the offer") { offers.saveOffer != nil }
        XCTAssertTrue(noted.contains(number))
        XCTAssertNil(try secrets.loadWallet())
        offers.dismissSave()
        XCTAssertNil(offers.saveOffer)
        XCTAssertNil(try secrets.loadWallet())
        XCTAssertTrue(offers.take(sent))
        try await wait(for: "the second offer") { offers.saveOffer != nil }
        await offers.acceptSave()
        XCTAssertNil(offers.saveOffer)
        XCTAssertEqual(try secrets.loadWallet()?.cards.map(\.number), [number])
        XCTAssertTrue(offers.take(sent))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(offers.saveOffer)

        vault.isWalletEnabled = false
        noted = []
        var other = sent
        other["number"] = "5555555555554444"
        XCTAssertTrue(offers.take(other))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(offers.saveOffer)
        XCTAssertEqual(noted, [])
    }

    func testALockedWalletIsNotOpenedByAPage() async throws {
        let keys = WalletKeys(), directory = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-wallet-\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try WindowsVaultSecretStore(directory: directory, keys: keys).saveWallet(VaultWallet(cards: [card]))
        let store = WindowsVaultSecretStore(directory: directory, keys: keys)
        let vault = try center(store, isClosed: { !store.isOpen }, holdsWallet: { store.holdsWallet })
        let page = WalletCDP(), offers = WindowsWalletOffers(vault: vault) { _ in }
        offers.adopt(BrowserWalletPage(devTools: page, fills: BrowserVaultFills()) { _ in })
        keys.asked = 0
        XCTAssertTrue(vault.isWalletLocked)
        XCTAssertTrue(offers.take(["kind": "walletFocus", "which": "card", "page": page.address]))
        XCTAssertTrue(offers.take(["kind": "card", "number": number, "month": "4", "year": "31", "name": "Dana Example"]))
        try await wait(for: "both offers") { offers.fillOffer != nil && offers.saveOffer != nil }
        XCTAssertEqual(offers.question, L10n.string("Saved addresses and cards are locked"))
        XCTAssertEqual(offers.cards, [])
        XCTAssertEqual(keys.asked, 0)

        keys.refuses = true
        var told: [String] = []
        offers.tell = { told.append($0) }
        await offers.acceptSave()
        XCTAssertNotNil(offers.saveOffer)
        XCTAssertEqual(told, [WindowsVaultSecretStore.Failure.notConfirmed.localizedDescription])
        XCTAssertTrue(vault.isWalletLocked)

        keys.refuses = false
        offers.unlock()
        try await wait(for: "the opened wallet") { !offers.isLocked && offers.saveOffer == nil }
        XCTAssertEqual(offers.cards.map(\.number), [number])
        XCTAssertEqual(offers.question, L10n.format("Fill the card %@?", card.label))
        XCTAssertEqual(vault.wallet.cards.count, 1)
    }

    func testTheLockedBarStaysWhenThePasswordsAreOpenedBeforeTheWalletIsRead() async throws {
        let keys = WalletKeys(), directory = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-wallet-\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try WindowsVaultSecretStore(directory: directory, keys: keys).saveWallet(VaultWallet(cards: [card]))
        let store = WindowsVaultSecretStore(directory: directory, keys: keys)
        let vault = try center(store, isClosed: { !store.isOpen }, holdsWallet: { store.holdsWallet })
        let page = WalletCDP(), offers = WindowsWalletOffers(vault: vault) { _ in }
        offers.adopt(BrowserWalletPage(devTools: page, fills: BrowserVaultFills()) { _ in })
        XCTAssertTrue(offers.take(["kind": "walletFocus", "which": "card", "page": page.address]))
        try await wait(for: "the locked offer") { offers.fillOffer != nil }
        XCTAssertTrue(offers.isLocked)
        try await vault.open()
        await vault.secretsOpened()
        try await wait(for: "the read wallet") { vault.isWalletRead }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(offers.fillOffer)
        XCTAssertEqual(offers.question, L10n.format("Fill the card %@?", card.label))
    }

    func testACardOfferedWhileLockedIsComparedOnceTheWalletIsOpen() async throws {
        let keys = WalletKeys(), directory = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-wallet-\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try WindowsVaultSecretStore(directory: directory, keys: keys).saveWallet(VaultWallet(cards: [card]))
        let store = WindowsVaultSecretStore(directory: directory, keys: keys)
        let vault = try center(store, isClosed: { !store.isOpen }, holdsWallet: { store.holdsWallet })
        let offers = WindowsWalletOffers(vault: vault) { _ in }
        offers.adopt(BrowserWalletPage(devTools: WalletCDP(), fills: BrowserVaultFills()) { _ in })
        XCTAssertTrue(offers.take(["kind": "card", "number": number, "month": "9", "year": "35", "name": "Dana Example"]))
        try await wait(for: "the offer") { offers.saveOffer != nil }
        await offers.acceptSave()
        XCTAssertNil(offers.saveOffer)
        XCTAssertEqual(vault.wallet.cards.map(\.expiry), ["09/35"])
        XCTAssertEqual(try store.loadWallet()?.cards.map(\.expiry), ["09/35"])
    }

    func testAWalletOfAnotherKeyIsNotTakenForAnEmptyOne() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-wallet-\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try WindowsVaultSecretStore(directory: directory, keys: WalletKeys()).saveWallet(VaultWallet(cards: [card]))
        let store = WindowsVaultSecretStore(directory: directory, keys: WalletKeys())
        let vault = try center(store, isClosed: { !store.isOpen }, holdsWallet: { store.holdsWallet })
        do {
            try await vault.openWallet()
            XCTFail("opened")
        } catch {
            XCTAssertEqual(error as? VaultRefusal, VaultRefusal(message: HostWords.walletUnreadable))
        }
        do {
            try await vault.saveAddress(address)
            XCTFail("saved over what can't be read")
        } catch {}
        XCTAssertTrue(store.holdsWallet)
        XCTAssertTrue(vault.isWalletLocked)

        try await vault.deleteWallet()
        XCTAssertFalse(store.holdsWallet)
        XCTAssertFalse(vault.isWalletLocked)
        try await vault.saveAddress(address)
        XCTAssertTrue(store.isOpen)
        XCTAssertEqual(try store.loadWallet()?.addresses.map(\.place), [address.place])
    }

    func testAnEntryThatChangedMeanwhileIsNotSavedOver() async throws {
        let vault = try center(InMemoryVaultSecretStore()), address = self.address, card = self.card
        try await vault.saveAddress(address)
        try await vault.saveCard(card)
        var addressDraft = VaultAddressDraft(address), cardDraft = VaultCardDraft(card)
        addressDraft.address.city = "Shelbyville"
        cardDraft.nickname = "Travel"
        var moved = address, renewed = card
        moved.phone = "555 0100"
        renewed.expiryYear += 1
        try await vault.saveAddress(moved, openedAs: address)
        try await vault.saveCard(renewed, openedAs: card)
        for isDeleted in [false, true] {
            if isDeleted {
                try await vault.deleteWalletEntry(address.id)
                try await vault.deleteWalletEntry(card.id)
            }
            for save in [addressDraft.save, cardDraft.save] {
                do {
                    try await save(vault)
                    XCTFail("saved over what another window wrote")
                } catch {
                    XCTAssertEqual(error as? VaultRefusal, VaultRefusal.changedElsewhere)
                }
            }
            let wallet = try await vault.readWallet()
            XCTAssertEqual(wallet.addresses, isDeleted ? [] : [moved])
            XCTAssertEqual(wallet.cards, isDeleted ? [] : [renewed])
        }
    }

    func testTheSettingHasAnEffectOnWindows() {
        XCTAssertEqual(YardletSettingCatalog.withoutEffectHere, [YardletSetting.agentCodeMode.id])
        XCTAssertNotNil(YardletSettingCatalog.setting("addresses_and_cards"))
    }
}

@MainActor
private final class WalletCDP: BrowserAgentCDP {
    var address = "https://shop.example/pay"
    var loader = "loader-1"
    var kinds = ["cc-number", "cc-exp"]
    var sent: [(method: String, params: [String: JSONValue])] = []
    var mainFrameID: String?
    var eventLog: [(method: String, params: JSONValue)] = []
    var certificateError: String?
    var methods: [String] { sent.map(\.method) }

    func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        sent.append((method, params))
        switch method {
        case "Page.getFrameTree":
            return .object(["frameTree": .object(["frame": .object([
                "id": .string("main"), "loaderId": .string(loader), "url": .string(address),
                "securityOrigin": .string("https://shop.example")
            ])])])
        case "Security.enable":
            let state: [String: JSONValue] = certificateError.map { ["certificateNetworkError": .string($0)] } ?? [:]
            eventLog.append((VaultPageCertificate.event,
                             .object(["visibleSecurityState": .object(["certificateSecurityState": .object(state)])])))
            return .object([:])
        case "Page.createIsolatedWorld": return .object(["executionContextId": .integer(7)])
        case "Runtime.callFunctionOn":
            return .object(["result": .object(["value": .object(["kinds": .array(kinds.map(JSONValue.string))])])])
        default: return .object([:])
        }
    }
}

private final class WalletKeys: WindowsVaultKeySource, @unchecked Sendable {
    var asked = 0
    var refuses = false
    private let key = SymmetricKey(size: .bits256)

    func answer(to challenge: Data, creating: Bool) throws -> Data {
        asked += 1
        guard !refuses else { throw WindowsVaultSecretStore.Failure.notConfirmed }
        return Data(HMAC<SHA256>.authenticationCode(for: challenge, using: key))
    }

    func forget() throws {}
}
