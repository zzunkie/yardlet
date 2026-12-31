import Crypto
import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

private typealias UUID = Foundation.UUID

final class WindowsVaultTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "yardlet-vault-\(UUID().uuidString)",
                                                                    directoryHint: .isDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.nativePath)) ?? []).sorted()
    }

    func testSitesMayBeSeparatedByTheCommasOfOtherKeyboards() {
        var draft = VaultItemDraft(nil)
        draft.sitesText = "example.com，example.org、 example.net,example.com"
        XCTAssertEqual(draft.sites(suffixes: .bundled), ["example.com", "example.org", "example.net"])
    }

    @MainActor
    func testHidingKeysShowsWhatIsKeptAndWhyItWasNotChanged() async throws {
        let store = VisibilityStore(), suite = "yardlet-hiding-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var confirms = false
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: store, repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac, isAllowedBuild: true,
            confirm: { _ in confirms }, defaults: defaults))
        let declined = await center.setHidesCredentials(false)
        XCTAssertNotNil(declined)
        XCTAssertTrue(center.hidesCredentials)
        confirms = true
        store.refuses = true
        let unsaved = await center.setHidesCredentials(false)
        XCTAssertNotNil(unsaved)
        XCTAssertTrue(center.hidesCredentials)
        store.refuses = false
        let shown = await center.setHidesCredentials(false)
        XCTAssertNil(shown)
        XCTAssertFalse(center.hidesCredentials)
        store.refuses = true
        let kept = await center.setHidesCredentials(true)
        XCTAssertNotNil(kept)
        XCTAssertFalse(center.hidesCredentials, "The next start would show them")
        store.isUnreadable = true
        _ = await center.setHidesCredentials(true)
        XCTAssertTrue(center.hidesCredentials, "What can't be read stays hidden")
        store.isUnreadable = false
        _ = await center.setHidesCredentials(true)
        XCTAssertTrue(center.hidesCredentials, "A failure never shows what was hidden")
        store.refuses = false
        let hidden = await center.setHidesCredentials(true)
        XCTAssertNil(hidden)
        XCTAssertTrue(center.hidesCredentials)
    }

    func testSecretsComeBackOnlyWithTheSameKey() throws {
        let keys = FakeKeys(), id = UUID()
        let store = WindowsVaultSecretStore(directory: directory, keys: keys)
        XCTAssertFalse(store.isOpen)
        XCTAssertNil(try store.load(id))
        XCTAssertEqual(keys.asked, [])
        try store.save(VaultSecret(password: "correct horse"), for: id)
        XCTAssertEqual(keys.asked, [true])
        XCTAssertTrue(store.isOpen)
        XCTAssertEqual(try store.load(id)?.password, "correct horse")
        XCTAssertEqual(keys.asked, [true])
        XCTAssertEqual(names(), ["\(id.uuidString).sealed", "key.json"])
        for name in names() {
            let data = try Data(contentsOf: directory.appending(path: name))
            XCTAssertNil(data.range(of: Data("correct horse".utf8)))
        }

        let later = WindowsVaultSecretStore(directory: directory, keys: keys)
        XCTAssertEqual(try later.load(id)?.password, "correct horse")
        XCTAssertEqual(keys.asked, [true, false])

        let other = WindowsVaultSecretStore(directory: directory, keys: FakeKeys())
        XCTAssertThrowsError(try other.load(id)) { XCTAssertEqual($0 as? WindowsVaultSecretStore.Failure, .otherKey) }
        XCTAssertThrowsError(try other.save(VaultSecret(password: "new"), for: UUID()))
        XCTAssertFalse(other.isOpen)
    }

    func testARefusedConfirmationKeepsTheStoreClosed() throws {
        let keys = FakeKeys(), id = UUID()
        try WindowsVaultSecretStore(directory: directory, keys: keys).save(VaultSecret(password: "one"), for: id)
        keys.refuses = true
        let store = WindowsVaultSecretStore(directory: directory, keys: keys)
        XCTAssertThrowsError(try store.load(id)) { XCTAssertEqual($0 as? WindowsVaultSecretStore.Failure, .notConfirmed) }
        XCTAssertFalse(store.isOpen)
        keys.refuses = false
        XCTAssertEqual(try store.load(id)?.password, "one")
    }

    func testOneSecretCannotStandInForAnother() throws {
        let store = WindowsVaultSecretStore(directory: directory, keys: FakeKeys()), first = UUID(), second = UUID()
        try store.save(VaultSecret(password: "first"), for: first)
        try store.save(VaultSecret(password: "second"), for: second)
        let from = directory.appending(path: "\(first.uuidString).sealed"), to = directory.appending(path: "\(second.uuidString).sealed")
        try Data(contentsOf: from).write(to: to)
        XCTAssertEqual(try store.load(first)?.password, "first")
        XCTAssertThrowsError(try store.load(second)) { XCTAssertEqual($0 as? WindowsVaultSecretStore.Failure, .damaged) }
    }

    func testALostKeyFileIsNotAnEmptyVault() throws {
        let store = WindowsVaultSecretStore(directory: directory, keys: FakeKeys()), id = UUID()
        try store.save(VaultSecret(password: "kept"), for: id)
        try FileManager.default.removeItem(at: directory.appending(path: "key.json"))
        let later = WindowsVaultSecretStore(directory: directory, keys: FakeKeys())
        XCTAssertThrowsError(try later.load(id)) { XCTAssertEqual($0 as? WindowsVaultSecretStore.Failure, .otherKey) }
        XCTAssertThrowsError(try later.save(VaultSecret(password: "new"), for: UUID()))
        XCTAssertFalse(names().contains("key.json"))
        try later.deleteAll()
        XCTAssertEqual(names(), [])
        try later.save(VaultSecret(password: "new"), for: id)
        XCTAssertEqual(try later.load(id)?.password, "new")
    }

    func testAResetHelloStartsOverOnceNoSignInIsLeft() throws {
        let id = UUID(), wallet = VaultWallet(addresses: [VaultAddress(name: "Dana")]), before = FakeKeys()
        let first = WindowsVaultSecretStore(directory: directory, keys: before)
        try first.save(VaultSecret(password: "old"), for: id)
        try first.saveWallet(wallet)
        try first.saveShowsCredentials(true)
        for isGone in [true, false] {
            let keys = FakeKeys()
            keys.isGone = isGone
            let later = WindowsVaultSecretStore(directory: directory, keys: keys)
            XCTAssertThrowsError(try later.save(VaultSecret(password: "new"), for: UUID())) {
                XCTAssertEqual($0 as? WindowsVaultSecretStore.Failure, .otherKey)
            }
            XCTAssertEqual(names(), ["\(id.uuidString).sealed", "key.json", "shows-credentials.sealed", "wallet.sealed"])
        }

        try first.delete(id)
        let keys = FakeKeys()
        keys.isGone = true
        keys.refusesNew = true
        let later = WindowsVaultSecretStore(directory: directory, keys: keys)
        XCTAssertThrowsError(try later.save(VaultSecret(password: "new"), for: id)) {
            XCTAssertEqual($0 as? WindowsVaultSecretStore.Failure, .notConfirmed)
        }
        XCTAssertEqual(names(), ["key.json", "shows-credentials.sealed", "wallet.sealed"])
        XCTAssertEqual(try WindowsVaultSecretStore(directory: directory, keys: before).loadWallet(), wallet)
        keys.refusesNew = false
        try later.save(VaultSecret(password: "new"), for: id)
        XCTAssertEqual(names(), ["\(id.uuidString).sealed", "key.json"])
        XCTAssertFalse(try later.loadShowsCredentials())
        let reopened = WindowsVaultSecretStore(directory: directory, keys: keys)
        XCTAssertEqual(try reopened.load(id)?.password, "new")
    }

    private func hold(_ name: String) throws -> HANDLE {
        let handle = directory.appending(path: name).nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        let held = try XCTUnwrap(handle)
        XCTAssertNotEqual(held, INVALID_HANDLE_VALUE)
        return held
    }

    func testAFileHeldByAnotherProgramIsNotAMissingOne() throws {
        let keys = FakeKeys(), store = WindowsVaultSecretStore(directory: directory, keys: keys), id = UUID()
        let wallet = VaultWallet(addresses: [VaultAddress(name: "Dana")])
        try store.saveWallet(wallet)
        let heldWallet = try hold("wallet.sealed")
        XCTAssertTrue(store.holdsWallet)
        XCTAssertThrowsError(try store.loadWallet())
        XCTAssertThrowsError(try store.saveWallet(nil))
        CloseHandle(heldWallet)
        XCTAssertEqual(try store.loadWallet(), wallet)

        let heldKey = try hold("key.json"), later = WindowsVaultSecretStore(directory: directory, keys: keys)
        keys.asked = []
        XCTAssertThrowsError(try later.save(VaultSecret(password: "new"), for: id))
        XCTAssertEqual(keys.asked, [])
        CloseHandle(heldKey)
        XCTAssertEqual(try later.loadWallet(), wallet)
        XCTAssertEqual(names(), ["key.json", "wallet.sealed"])
    }

    @MainActor
    func testDeletingAllPasswordsKeepsTheWalletWithoutAskingAgain() async throws {
        let keys = FakeKeys(), secrets = WindowsVaultSecretStore(directory: directory, keys: keys)
        let item = VaultItem(name: "Example", sites: ["example.com"], username: "dana")
        let wallet = VaultWallet(addresses: [VaultAddress(name: "Dana")])
        try secrets.save(VaultSecret(password: "swordfish"), for: item.id)
        try secrets.saveWallet(wallet)
        let opened = WindowsVaultSecretStore(directory: directory, keys: keys)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: opened, repository: InMemoryVaultRepository(items: [item]), hmac: WindowsVault.hmac, isAllowedBuild: true,
            defaults: defaults, isClosed: { !opened.isOpen }))
        keys.refuses = true
        do {
            _ = try await center.clear()
            XCTFail("deleted without Windows Hello")
        } catch {
            XCTAssertEqual(error as? WindowsVaultSecretStore.Failure, .notConfirmed)
        }
        XCTAssertEqual(center.items.count, 1)
        XCTAssertEqual(names(), ["\(item.id.uuidString).sealed", "key.json", "wallet.sealed"])

        keys.refuses = false
        keys.refusesNew = true
        keys.asked = []
        _ = try await center.clear()
        XCTAssertEqual(keys.asked, [false])
        XCTAssertTrue(center.items.isEmpty)
        XCTAssertEqual(names(), ["key.json", "wallet.sealed"])
        XCTAssertEqual(try WindowsVaultSecretStore(directory: directory, keys: keys).loadWallet(), wallet)
        try opened.deleteAll()
        XCTAssertEqual(names(), [])
    }

    @MainActor
    func testSignInsMissingFromTheListCanStillBeDeletedAfterAHelloReset() async throws {
        try WindowsVaultSecretStore(directory: directory, keys: FakeKeys()).save(VaultSecret(password: "old"), for: UUID())
        let secrets = WindowsVaultSecretStore(directory: directory, keys: FakeKeys())
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: secrets, repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac, isAllowedBuild: true,
            defaults: defaults, isClosed: { !secrets.isOpen }, holdsSignIns: { (try? secrets.holdsSignIns()) == true }))
        let item = VaultItem(name: "Example", sites: ["example.com"], username: "dana")
        do {
            try await center.save(item, secret: VaultSecret(password: "new"))
            XCTFail("saved beside a sign-in of another key")
        } catch {
            XCTAssertEqual(error as? WindowsVaultSecretStore.Failure, .otherKey)
        }
        XCTAssertTrue(center.holdsUnlistedSignIns)
        _ = try await center.clear()
        XCTAssertFalse(center.holdsUnlistedSignIns)
        try await center.save(item, secret: VaultSecret(password: "new"))
        let password = await center.secret(of: item.id)?.password
        XCTAssertEqual(password, "new")
    }

    @MainActor
    func testWindowsHelloSetUpLaterTurnsTheVaultOn() async throws {
        let hello = Hello(), defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac,
            isAllowedBuild: false, checkBuild: { await hello.answer() }, defaults: defaults))
        await center.checkAgain()
        let before = await hello.asked
        XCTAssertEqual(before, 0)
        await center.prepare()
        XCTAssertFalse(center.isAllowedBuild)
        await center.checkAgain()
        XCTAssertFalse(center.isAllowedBuild)
        await hello.setUp()
        await center.prepare()
        XCTAssertFalse(center.isAllowedBuild)
        await center.checkAgain()
        XCTAssertTrue(center.isAllowedBuild)
        await center.checkAgain()
        let asked = await hello.asked
        XCTAssertEqual(asked, 3)
    }

    func testShowingKeysIsRememberedButNotBelievedWhileClosed() throws {
        let keys = FakeKeys(), store = WindowsVaultSecretStore(directory: directory, keys: keys)
        try store.saveShowsCredentials(true)
        XCTAssertTrue(try store.loadShowsCredentials())
        let later = WindowsVaultSecretStore(directory: directory, keys: keys)
        keys.asked = []
        XCTAssertFalse(try later.loadShowsCredentials())
        XCTAssertEqual(keys.asked, [])
        try later.save(VaultSecret(password: "opens"), for: UUID())
        XCTAssertTrue(try later.loadShowsCredentials())
        try later.deleteAll()
        XCTAssertTrue(try later.loadShowsCredentials())
        try later.saveShowsCredentials(false)
        XCTAssertFalse(try later.loadShowsCredentials())
        try Data("true".utf8).write(to: directory.appending(path: "shows-credentials.sealed"))
        XCTAssertThrowsError(try later.loadShowsCredentials())
    }

    func testTheHeldKeyIsNotInMemoryAsItIs() throws {
        let key = SymmetricKey(size: .bits256), held = try WindowsHeldKey(key)
        let plain = key.withUnsafeBytes { Data($0) }
        XCTAssertEqual(try held.key().withUnsafeBytes { Data($0) }, plain)
        let kept = try XCTUnwrap(Mirror(reflecting: held).children.first { $0.label == "bytes" }?.value as? [UInt8])
        XCTAssertNotEqual(Data(kept), plain)
    }

    @MainActor
    func testTheCenterOpensTheStoreOnceForAnAgent() async throws {
        let keys = FakeKeys(), secrets = WindowsVaultSecretStore(directory: directory, keys: keys)
        let item = VaultItem(name: "Example", sites: ["example.com"], username: "dana")
        try secrets.save(VaultSecret(password: "swordfish"), for: item.id)
        let closed = WindowsVaultSecretStore(directory: directory, keys: keys)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        var saved = item
        saved.hasPassword = true
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: closed, repository: InMemoryVaultRepository(items: [saved]), hmac: WindowsVault.hmac, isAllowedBuild: true,
            defaults: defaults, isClosed: { !closed.isOpen }))
        var notes: [String] = []
        center.notify = { title, _, _ in notes.append(title) }
        XCTAssertTrue(center.isClosed)
        keys.asked = []
        let request = VaultFillRequest(sessionID: UUID(), itemName: nil, kind: .login, origin: "https://example.com")
        for _ in 0..<2 {
            guard case let .success(grant) = await center.authorize(request) else { return XCTFail("refused") }
            XCTAssertEqual(grant.password, "swordfish")
        }
        XCTAssertEqual(keys.asked, [false])
        XCTAssertEqual(notes.count, 1)
        XCTAssertFalse(center.isClosed)
    }

    @MainActor
    func testOpeningTheVaultIsTheAnswerToWhatThePersonAskedFor() async throws {
        let keys = FakeKeys(), item = VaultItem(name: "Example", sites: ["example.com"], username: "dana")
        try WindowsVaultSecretStore(directory: directory, keys: keys).save(VaultSecret(password: "swordfish"), for: item.id)
        let closed = WindowsVaultSecretStore(directory: directory, keys: keys), reasons = Reasons()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        var saved = item
        saved.hasPassword = true
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: closed, repository: InMemoryVaultRepository(items: [saved]), hmac: WindowsVault.hmac, isAllowedBuild: true,
            confirm: { reason in
                reasons.asked.append(reason)
                return true
            }, defaults: defaults, isClosed: { !closed.isOpen }))
        keys.asked = []
        keys.refuses = true
        let refused = await center.passwordForCopy(of: item.id)
        XCTAssertNil(refused)
        XCTAssertTrue(center.isClosed)
        keys.refuses = false
        let first = await center.passwordForCopy(of: item.id)
        XCTAssertEqual(first, "swordfish")
        XCTAssertEqual(keys.asked, [false, false])
        XCTAssertEqual(reasons.asked, [])
        let second = await center.passwordForCopy(of: item.id)
        XCTAssertEqual(second, "swordfish")
        XCTAssertEqual(reasons.asked.count, 1)
        XCTAssertEqual(keys.asked.count, 2)
    }

    @MainActor
    func testAPageWithATwoFactorSetupTellsThePersonBeforeWindowsHelloAsks() async throws {
        let keys = FakeKeys(), item = VaultItem(name: "Example", sites: ["example.com"], username: "dana")
        try WindowsVaultSecretStore(directory: directory, keys: keys).save(VaultSecret(password: "one"), for: item.id)
        let closed = WindowsVaultSecretStore(directory: directory, keys: keys)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        var saved = item
        saved.hasOneTimeCode = true
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: closed, repository: InMemoryVaultRepository(items: [saved]), hmac: WindowsVault.hmac, isAllowedBuild: true,
            defaults: defaults, isClosed: { !closed.isOpen }))
        var notes: [Int] = []
        center.notify = { _, _, _ in notes.append(keys.asked.count) }
        keys.asked = []
        await center.openForCodes(on: "https://example.org", sessionID: UUID())
        XCTAssertEqual(keys.asked, [])
        await center.openForCodes(on: "https://example.com", sessionID: UUID())
        await center.openForCodes(on: "https://example.com", sessionID: UUID())
        XCTAssertEqual(keys.asked, [false])
        XCTAssertEqual(notes, [0])
    }

    @MainActor
    func testAnAgentIsToldAtOnceThatNobodyCanConfirmWhileThePCIsLocked() async throws {
        let keys = FakeKeys(), reasons = Reasons(), place = Place()
        let always = VaultItem(name: "Always", sites: ["example.com"], username: "dana", policy: .always)
        let everyTime = VaultItem(name: "Every time", sites: ["example.net"], username: "dana", policy: .everyTime)
        let sealed = WindowsVaultSecretStore(directory: directory, keys: keys)
        for item in [always, everyTime] { try sealed.save(VaultSecret(password: "swordfish"), for: item.id) }
        let secrets = WindowsVaultSecretStore(directory: directory, keys: keys)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yardlet-vault-\(UUID().uuidString)"))
        let saved = [always, everyTime].map { item in
            var item = item
            (item.hasPassword, item.hasOneTimeCode) = (true, true)
            return item
        }
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: secrets, repository: InMemoryVaultRepository(items: saved), hmac: WindowsVault.hmac, isAllowedBuild: true,
            confirm: { reason in
                reasons.asked.append(reason)
                return true
            }, defaults: defaults, isClosed: { !secrets.isOpen }, cannotAsk: { place.isLocked }))
        var notes = 0
        center.notify = { _, _, _ in notes += 1 }
        keys.asked = []
        func fill(_ host: String, afterAgentScript: Bool = false) async -> Result<VaultFillGrant, VaultRefusal> {
            await center.authorize(VaultFillRequest(sessionID: UUID(), itemName: nil, kind: .login, origin: "https://\(host)",
                                                    afterAgentScript: afterAgentScript))
        }
        func expectsNobody(_ refusal: VaultRefusal?, _ words: String, line: UInt = #line) {
            XCTAssertEqual(refusal?.failure.retry, .later, line: line)
            XCTAssertTrue(refusal?.message.contains(words) == true, refusal?.message ?? "not refused", line: line)
            XCTAssertTrue(refusal?.message.contains("browser_handoff") == true, line: line)
        }
        let newPassword = VaultFillRequest(sessionID: UUID(), itemName: nil, kind: .newPassword, origin: "https://example.org")

        place.isLocked = true
        expectsNobody(await fill("example.com").refusal, "“Always”")
        expectsNobody(await fill("example.net").refusal, "“Every time”")
        expectsNobody(await center.authorizeNewPassword(newPassword, username: "dana").refusal, "example.org")
        await center.openForCodes(on: "https://example.com", sessionID: UUID())
        let setup = VaultFillRequest(sessionID: UUID(), itemName: nil, kind: .oneTimeCode, origin: "https://example.org")
        expectsNobody(center.refusalToKeepASetup(setup), "example.org")
        let scripted = await fill("example.com", afterAgentScript: true).refusal
        XCTAssertFalse(scripted?.message.contains("browser_navigate") == true, "a reload doesn't open a closed vault")
        XCTAssertEqual(keys.asked, [])
        XCTAssertEqual(reasons.asked, [])
        XCTAssertEqual(notes, 0)

        place.isLocked = false
        let first = try await fill("example.com").get()
        XCTAssertEqual(first.password, "swordfish")
        XCTAssertEqual(keys.asked, [false])

        place.isLocked = true
        let away = try await fill("example.com").get()
        XCTAssertEqual(away.password, "swordfish", "an open vault fills what is set to Always while the person is away")
        let made = try await center.authorizeNewPassword(newPassword, username: "dana").get()
        XCTAssertEqual(made, .always)
        XCTAssertNil(center.refusalToKeepASetup(setup), "a paired device can answer, and an open vault asks nothing more")
        let afterScript = await fill("example.com", afterAgentScript: true).refusal
        expectsNobody(afterScript, "“Always”")
        XCTAssertTrue(afterScript?.message.contains("browser_navigate") == true, "without scripts it is filled at once")
        expectsNobody(await fill("example.net").refusal, "“Every time”")
        XCTAssertEqual(reasons.asked, [])
    }

    func testOneTimeCodesMatchThePublishedExamples() {
        let key = Data("12345678901234567890".utf8), date = Date(timeIntervalSince1970: 59)
        let sha1 = OneTimeCodeSecret(key: key, digits: 8, period: 30, algorithm: .sha1)
        XCTAssertEqual(OneTimeCode.code(for: sha1, at: date, hmac: WindowsVault.hmac), "94287082")
        let sha256 = OneTimeCodeSecret(key: Data("12345678901234567890123456789012".utf8), digits: 8, algorithm: .sha256)
        XCTAssertEqual(OneTimeCode.code(for: sha256, at: date, hmac: WindowsVault.hmac), "46119246")
    }
}

private actor Hello {
    private(set) var asked = 0
    private var isSetUp = false

    func setUp() { isSetUp = true }

    func answer() -> Bool {
        asked += 1
        return isSetUp
    }
}

private extension Result where Failure == VaultRefusal {
    var refusal: VaultRefusal? {
        guard case let .failure(refusal) = self else { return nil }
        return refusal
    }
}

@MainActor
private final class Place {
    var isLocked = false
}

@MainActor
private final class Reasons {
    var asked: [String] = []
}

private final class FakeKeys: WindowsVaultKeySource, @unchecked Sendable {
    var asked: [Bool] = []
    var refuses = false
    var refusesNew = false
    var isGone = false
    private let key = SymmetricKey(size: .bits256)

    func answer(to challenge: Data, creating: Bool) throws -> Data {
        asked.append(creating)
        guard !refuses, !(creating && refusesNew) else { throw WindowsVaultSecretStore.Failure.notConfirmed }
        guard creating || !isGone else { throw WindowsVaultSecretStore.Failure.otherKey }
        isGone = false
        return Data(HMAC<SHA256>.authenticationCode(for: challenge, using: key))
    }

    func forget() throws {}
}

private final class VisibilityStore: VaultSecretStoring, @unchecked Sendable {
    private struct Refused: Error {}
    private let lock = NSLock()
    private var shows = false
    private var isRefusing = false
    private var isHeld = false
    var refuses: Bool {
        get { lock.withLock { isRefusing } }
        set { lock.withLock { isRefusing = newValue } }
    }
    var isUnreadable: Bool {
        get { lock.withLock { isHeld } }
        set { lock.withLock { isHeld = newValue } }
    }

    func load(_ id: UUID) throws -> VaultSecret? { nil }
    func save(_ secret: VaultSecret, for id: UUID) throws {}
    func delete(_ id: UUID) throws {}
    func deleteAll() throws {}
    func loadWallet() throws -> VaultWallet? { nil }
    func saveWallet(_ wallet: VaultWallet?) throws {}

    func loadShowsCredentials() throws -> Bool {
        try lock.withLock {
            guard !isHeld else { throw Refused() }
            return shows
        }
    }

    func saveShowsCredentials(_ shows: Bool) throws {
        try lock.withLock {
            guard !isRefusing else { throw Refused() }
            self.shows = shows
        }
    }
}
