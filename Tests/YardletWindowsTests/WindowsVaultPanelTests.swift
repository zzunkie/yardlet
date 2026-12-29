import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsVaultPanelTests: XCTestCase {
    private let site = "https://example.com"

    private func offer(_ username: String = "ada@example.com", updates: VaultItem? = nil) -> BrowserVaultSaveOffer {
        BrowserVaultSaveOffer(origin: site, site: "example.com", username: username, password: "made up", updates: updates)
    }

    func testAnAcceptedOfferIsSavedForItsSite() async {
        let panel = FakePanel(store: CountingStore())
        panel.vaultOffer = offer()
        await panel.acceptVaultOffer()
        XCTAssertNil(panel.vaultOffer)
        XCTAssertEqual(panel.vault.items.map(\.username), ["ada@example.com"])
        XCTAssertEqual(panel.vault.items.map(\.sites), [["example.com"]])
        XCTAssertEqual(panel.said, [])
    }

    func testAnOfferThatIsNoLongerShownDoesNothing() async {
        let panel = FakePanel(store: CountingStore())
        panel.vaultOffer = offer()
        await panel.acceptVaultOffer(offer("grace@example.com"))
        XCTAssertNotNil(panel.vaultOffer)
        XCTAssertEqual(panel.vault.items, [])
    }

    func testARefusedConfirmationKeepsTheOffer() async {
        let store = CountingStore()
        store.refuses = true
        let panel = FakePanel(store: store)
        panel.vaultOffer = offer()
        await panel.acceptVaultOffer()
        XCTAssertEqual(panel.vaultOffer, offer())
        XCTAssertEqual(panel.said.count, 1)
        store.refuses = false
        await panel.acceptVaultOffer()
        XCTAssertNil(panel.vaultOffer)
        XCTAssertEqual(panel.vault.items.count, 1)
    }

    func testARefusedConfirmationKeepsTheCodeOffer() async throws {
        let store = CountingStore(), code = try XCTUnwrap(OneTimeCodeSecret(setupText: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"))
        store.refuses = true
        let panel = FakePanel(store: store)
        panel.vaultSetupOffer = BrowserVaultSetupOffer(
            origin: site, site: "example.com", page: site + "/", setups: [OneTimeCodeSetup(secret: code, issuer: "", account: "ada")],
            unsupported: 0, target: nil, choices: [], ask: nil)
        await panel.acceptSetupOffer()
        XCTAssertNotNil(panel.vaultSetupOffer)
        XCTAssertEqual(panel.said.count, 1)
        store.refuses = false
        await panel.acceptSetupOffer()
        XCTAssertNil(panel.vaultSetupOffer)
        XCTAssertEqual(panel.vault.items.map(\.hasOneTimeCode), [true])
    }

    func testAClosedVaultIsNotReadForAPagesQuestion() async throws {
        let store = CountingStore(), panel = FakePanel(store: store)
        try await panel.vault.save(VaultItem(name: "Example", sites: ["example.com"], username: "ada@example.com"),
                                   secret: VaultSecret(password: "made up"))
        let open = await panel.vault.update(forUnnamed: "made up", origin: site, fields: [])
        XCTAssertTrue(open.holdsIt)
        store.close()
        let closed = await panel.vault.update(forUnnamed: "made up", origin: site, fields: [])
        XCTAssertFalse(closed.holdsIt)
        XCTAssertEqual(closed.item?.username, "ada@example.com")
        XCTAssertEqual(store.reads, 0)
    }

    func testARefusedImportAsksOnce() async throws {
        let store = CountingStore(), panel = FakePanel(store: store)
        let codes = try ["GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"].map {
            OneTimeCodeSetup(secret: try XCTUnwrap(OneTimeCodeSecret(setupText: $0)), issuer: "Example", account: $0)
        }
        let first = await panel.vault.importOneTimeCodes([codes[0]])
        XCTAssertEqual(first, 1)
        store.close()
        store.refuses = true
        panel.vaultSetupOffer = BrowserVaultSetupOffer(origin: site, site: nil, page: site + "/", setups: codes, unsupported: 0,
                                                       target: nil, choices: [], ask: nil)
        await panel.acceptSetupOffer()
        XCTAssertNotNil(panel.vaultSetupOffer)
        XCTAssertEqual(store.reads, 1)
        store.refuses = false
        await panel.acceptSetupOffer()
        XCTAssertNil(panel.vaultSetupOffer)
        XCTAssertEqual(panel.vault.items.count, 2)
    }

    func testAnotherPageTakesTheOffersAway() {
        let panel = FakePanel(store: CountingStore()), item = VaultItem(name: "Example", sites: ["example.com"], username: "ada")
        let page = site + "/sign-in"
        panel.vaultOffer = offer()
        panel.vaultCodeOffer = BrowserVaultCodeOffer(origin: site, page: page, items: [item])
        panel.vaultPasswordOffer = BrowserVaultPasswordOffer(origin: site, page: page)
        panel.vaultSignInOffer = BrowserVaultSignInOffer(origin: site, page: page, step: .password, items: [item])
        panel.vaultLinkOffer = BrowserVaultLinkOffer(item: item, site: "example.com")
        panel.forgetVaultOffers(awayFrom: page)
        XCTAssertEqual(BrowserPanelVaultBars(panel).kinds, ["save", "code", "new password", "sign-in", "link"])
        panel.forgetVaultOffers(awayFrom: site + "/home")
        XCTAssertEqual(BrowserPanelVaultBars(panel).kinds, ["save", "link"])
        panel.forgetVaultOffers(awayFrom: "https://example.org/")
        XCTAssertEqual(BrowserPanelVaultBars(panel).kinds, ["save"])
    }

    func testAnotherSiteClosesTheListOfSavedSignIns() {
        let panel = FakePanel(store: CountingStore())
        panel.vaultPickerOrigin = site
        panel.isVaultPickerShown = true
        panel.forgetVaultOffers(awayFrom: site + "/home")
        XCTAssertTrue(panel.isVaultPickerShown)
        panel.forgetVaultOffers(awayFrom: "https://example.org/")
        XCTAssertFalse(panel.isVaultPickerShown)
        XCTAssertEqual(panel.vaultPickerOrigin, site)
    }

    func testTheKeyShowsOnlyOverAPageAndWithItems() async throws {
        let panel = FakePanel(store: CountingStore())
        XCTAssertFalse(panel.showsVaultKey(for: site, in: panel.vault))
        try await panel.vault.save(VaultItem(name: "Example", sites: ["example.org"], username: "ada"),
                                   secret: VaultSecret(password: "made up"))
        XCTAssertTrue(panel.showsVaultKey(for: site, in: panel.vault))
        XCTAssertFalse(panel.showsVaultKey(for: "about:blank", in: panel.vault))
        XCTAssertFalse(panel.showsVaultKey(for: nil, in: panel.vault))
        panel.showsStartPage = true
        XCTAssertFalse(panel.showsVaultKey(for: site, in: panel.vault))
    }

    func testThePageMenuFillsASignInAfterThePickerShowedCodes() {
        let panel = FakePanel(store: CountingStore())
        let item = VaultItem(name: "Example", sites: ["example.com"], username: "ada", hasPasskey: true)
        panel.vaultPickerKind = .code
        panel.fillForPerson(item)
        XCTAssertEqual(panel.passkeys, [])
        panel.vaultPickerKind = .code
        panel.fillFromMenu(item, on: site + "/sign-in")
        XCTAssertEqual(panel.passkeys, [item.id])
    }

    func testAMenuEntryKeepsItsAmpersands() {
        let offer = WebPageMenu.Offer(place: .last, title: "Smith & Sons")
        XCTAssertEqual(offer.label, "Smith && Sons")
        XCTAssertEqual(offer.title, "Smith & Sons")
    }

#if DEBUG
    func testTestItemsComeFromAFile() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "yardlet-items-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let words = """
            {"items": [
              {"name": "One", "sites": ["http://127.0.0.1:8131"], "username": "ada@example.test", "password": "made up"},
              {"name": "Two", "sites": [], "setupKey": "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"}
            ]}
            """
        try Data(words.utf8).write(to: file)
        let vault = FakePanel(store: CountingStore()).vault
        let saved = await (try WindowsVaultQAItems(file: file)).save(in: vault)
        XCTAssertEqual(saved, 2)
        XCTAssertEqual(vault.items(for: "http://127.0.0.1:8131").map(\.username), ["ada@example.test"])
        XCTAssertEqual(vault.items.first { $0.name == "Two" }?.hasOneTimeCode, true)
    }
#endif
}

private final class CountingStore: VaultSecretStoring, @unchecked Sendable {
    struct Refused: Error {}

    private let lock = NSLock()
    private var secrets: [UUID: VaultSecret] = [:]
    private var isOpen = true
    private var counted = 0
    private var refusing = false

    var reads: Int { lock.withLock { counted } }
    var isClosed: Bool { lock.withLock { !isOpen } }
    var refuses: Bool {
        get { lock.withLock { refusing } }
        set {
            lock.withLock {
                refusing = newValue
                if newValue { isOpen = false }
            }
        }
    }

    func close() {
        lock.withLock {
            isOpen = false
            counted = 0
        }
    }

    private func opened<T>(_ work: () -> T) throws -> T {
        try lock.withLock {
            if !isOpen {
                counted += 1
                guard !refusing else { throw Refused() }
                isOpen = true
            }
            return work()
        }
    }

    func unlock() throws { try opened {} }
    func load(_ id: UUID) throws -> VaultSecret? { try opened { secrets[id] } }
    func save(_ secret: VaultSecret, for id: UUID) throws { try opened { secrets[id] = secret } }
    func delete(_ id: UUID) throws { lock.withLock { secrets[id] = nil } }
    func deleteAll() throws { lock.withLock { secrets = [:] } }
    func loadWallet() throws -> VaultWallet? { nil }
    func saveWallet(_ wallet: VaultWallet?) throws {}
    func loadShowsCredentials() throws -> Bool { false }
    func saveShowsCredentials(_ shows: Bool) throws {}
}

@MainActor
private final class FakePanel: BrowserVaultPanel {
    let session = UUID()
    let vault: VaultCenter
    var tab: BrowserTab?
    var showsStartPage = false
    var isWalletOffered = false
    var said: [String] = []
    var passkeys: [UUID] = []

    var vaultOffer: BrowserVaultSaveOffer?
    var vaultCodeOffer: BrowserVaultCodeOffer?
    var vaultSetupOffer: BrowserVaultSetupOffer?
    var vaultPasswordOffer: BrowserVaultPasswordOffer?
    var vaultSignInOffer: BrowserVaultSignInOffer?
    var vaultLinkOffer: BrowserVaultLinkOffer?
    var vaultDraft: BrowserVaultDraft?
    var isVaultPickerShown = false
    var vaultPickerKind: VaultPickerKind?
    var vaultPickerQuery = ""
    var vaultPickerOrigin: String?
    var isVaultFilling = false
    var focusedPasswordPage: String?
    var offeredPasswordPages: Set<String> = []
    var dismissedSignInPages: Set<String> = []
    var dismissedSetups: Set<Data> = []
    var madePassword: BrowserVaultMadePassword?
    var signInStep: BrowserVaultSignInStep?
    var signInPageAccount: BrowserVaultPageAccount?
    var isScanningForCodes = false
    var vaultWatch: (tab: BrowserTabID, token: UUID)?
    var vaultFillObserver: (any NSObjectProtocol)?
    var vaultIndicatorTask: Task<Void, Never>?
    var isMakingPasskey = false
    var passkeyTask: Task<Void, Never>?
    var passkeySignInTask: Task<Void, Never>?
    let passkeySignIn = VaultPersonPasskeySignIn()

    init(store: CountingStore) {
        vault = VaultCenter(environment: VaultCenter.Environment(
            secrets: store, repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac, isAllowedBuild: true,
            defaults: UserDefaults(suiteName: "yardlet-vault-panel-tests") ?? .yardlet, isClosed: { store.isClosed }))
    }

    func showVaultNotice(_ text: String, for duration: Duration) { said.append(text) }
    func closeNotice() {}
    func noteVaultValues(_ values: [String?]) {}
    func copyVaultValue(_ value: String) -> Bool { true }
    func signInWithPasskey(_ item: VaultItem) { passkeys.append(item.id) }
    func walletSaid(_ fields: [String: String], on tab: BrowserTab) {}
    nonisolated static func codeSetups(inPicture png: Data) async -> (setups: [OneTimeCodeSetup], unsupported: Int) { ([], 0) }
}
