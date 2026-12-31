import AppKit
import Combine
import CoreImage.CIFilterBuiltins
import Foundation
import JavaScriptCore
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class VaultTests: XCTestCase {
    func testUsageHistoryWritesOrderedPrivateSnapshotsOffMain() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = FileVaultRepository(directory: directory) { history in
            XCTAssertFalse(Thread.isMainThread)
            return try FileVaultRepository.encodeHistory(history)
        }
        let uses = (0..<64).map { index in
            VaultUse(at: Date(timeIntervalSince1970: Double(index)), origin: "example.test",
                     kinds: [], outcome: .refused)
        }
        let file = directory.appending(path: "usage.jsonl")
        repository.appendUse(uses[0])
        repository.removeAll()
        XCTAssertTrue(repository.allUses().isEmpty)
        for use in uses.dropFirst() { repository.appendUse(use) }
        let expected = Array(uses.dropFirst())
        XCTAssertEqual(repository.allUses(), expected)
        await StateFileWriter.shared.flushed()
        XCTAssertEqual(FileVaultRepository(directory: directory).allUses(), expected)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        repository.removeAll()
        await StateFileWriter.shared.flushed()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testPreparingPublishesAvailabilityWhileCredentialsAreBeingHidden() async throws {
        let secrets = InMemoryVaultSecretStore()
        try secrets.saveShowsCredentials(true)
        var signing: CheckedContinuation<Bool, Never>?
        let checkBuild: @MainActor @Sendable () async -> Bool = {
            await withCheckedContinuation { signing = $0 }
        }
        let center = VaultCenter(environment: .init(
            secrets: secrets, repository: InMemoryVaultRepository(), hmac: MacVault.hmac,
            isAllowedBuild: false, checkBuild: checkBuild, defaults: .vaultTests()))
        var observedAvailability: [Bool] = []
        let subscription = center.objectWillChange.sink { observedAvailability.append(center.isAllowedBuild) }
        defer { subscription.cancel() }

        let preparing = Task { await center.prepare() }
        try await waitUntil { signing != nil }
        signing?.resume(returning: true)
        await center.setHidesCredentials(true)
        await preparing.value

        XCTAssertEqual(observedAvailability, [false], "Publish availability before changing it")
        XCTAssertTrue(center.isAllowedBuild)
        XCTAssertTrue(center.hidesCredentials)
        XCTAssertFalse(try secrets.loadShowsCredentials())
    }

    func testSecretStoreRunsOffMainAndOverlappingSavesKeepPasswordHistory() async throws {
        final class Store: VaultSecretStoring, @unchecked Sendable {
            let memory = InMemoryVaultSecretStore()
            private let lock = NSLock()
            var started: Bool { lock.withLock { !firstRead } }
            let resume = DispatchSemaphore(value: 0)
            private var firstRead = true

            func load(_ id: UUID) throws -> VaultSecret? {
                XCTAssertFalse(Thread.isMainThread)
                let isFirst = lock.withLock {
                    defer { firstRead = false }
                    return firstRead
                }
                if isFirst {
                    if !Thread.isMainThread { XCTAssertEqual(resume.wait(timeout: .now() + testWaitLimitSeconds), .success) }
                }
                return try memory.load(id)
            }

            func save(_ secret: VaultSecret, for id: UUID) throws {
                XCTAssertFalse(Thread.isMainThread)
                try memory.save(secret, for: id)
            }

            func delete(_ id: UUID) throws { XCTAssertFalse(Thread.isMainThread); try memory.delete(id) }
            func deleteAll() throws { XCTAssertFalse(Thread.isMainThread); try memory.deleteAll() }
            func loadWallet() throws -> VaultWallet? { XCTAssertFalse(Thread.isMainThread); return nil }
            func saveWallet(_ wallet: VaultWallet?) throws { XCTAssertFalse(Thread.isMainThread) }
            func loadShowsCredentials() throws -> Bool { XCTAssertFalse(Thread.isMainThread); return false }
            func saveShowsCredentials(_ shows: Bool) throws { XCTAssertFalse(Thread.isMainThread) }
        }

        let store = Store()
        let center = VaultCenter(environment: .init(
            secrets: store, repository: InMemoryVaultRepository(), hmac: MacVault.hmac,
            isAllowedBuild: true, confirm: { _ in true }, defaults: .vaultTests()))
        await center.prepare()
        await center.setHidesCredentials(false)
        let item = VaultItem(name: "Example", sites: ["example.test"], username: "")
        let first = Task { try await center.save(item, secret: VaultSecret(password: "first")) }
        try await waitUntil { store.started }
        let second = Task {
            store.resume.signal()
            try await center.save(item, secret: VaultSecret(password: "second"))
        }
        try await first.value
        try await second.value
        let saved = await center.secret(of: item.id)
        XCTAssertEqual(saved?.password, "second")
        XCTAssertEqual(saved?.previousPasswords?.map(\.password), ["first"])
        try await center.delete(item.id)
        try await center.clear()
    }

    func testSitesCoverTheirSubdomainsOverHTTPSAndNothingThatOnlyLooksAlike() {
        let suffixes = PublicSuffixList.bundled
        XCTAssertEqual(VaultSite.suggestion(for: "https://www.github.com/login", suffixes: suffixes), "github.com")
        XCTAssertEqual(VaultSite.suggestion(for: "https://accounts.example.co.uk/x", suffixes: suffixes), "example.co.uk")
        XCTAssertEqual(VaultSite.suggestion(for: "https://alice.github.io/", suffixes: suffixes), "alice.github.io")
        XCTAssertNil(VaultSite.normalize("github.io", suffixes: suffixes))
        XCTAssertNil(VaultSite.normalize("com", suffixes: suffixes))
        XCTAssertNil(VaultSite.normalize("http://github.com", suffixes: suffixes))
        XCTAssertEqual(VaultSite.normalize("http://localhost:3000/login", suffixes: suffixes), "http://localhost:3000")

        for page in ["https://github.com", "https://www.github.com", "https://gist.github.com:443"] {
            XCTAssertTrue(VaultSite.matches("github.com", origin: page), page)
        }
        for page in ["http://github.com", "https://github-login.com", "https://evilgithub.com", "https://github.com.evil.io"] {
            XCTAssertFalse(VaultSite.matches("github.com", origin: page), page)
        }
        for page in ["https://github.com", "https://www.github.com:8443", "https://192.168.1.1"] {
            let marked = VaultSite.untrusted(page)
            XCTAssertTrue(VaultSite.isUntrusted(marked), page)
            XCTAssertNil(VaultSite.suggestion(for: marked), page)
            XCTAssertEqual(VaultSite.host(of: marked), VaultSite.host(of: page))
            XCTAssertFalse(VaultPasskeyAuthenticator.isSecure(marked), page)
            for site in ["github.com", "192.168.1.1", page] { XCTAssertFalse(VaultSite.matches(site, origin: marked), page) }
        }
        for page in ["https://localhost:3000", "https://127.0.0.1", "https://[::1]:8443", "http://github.com", ""] {
            XCTAssertFalse(VaultSite.needsCertificate(page), page)
            XCTAssertEqual(VaultSite.untrusted(page), page)
        }
        XCTAssertTrue(VaultSite.matches("http://localhost:3000", origin: "http://localhost:3000"))
        XCTAssertFalse(VaultSite.matches("http://localhost:3000", origin: "http://localhost:3001"))
        XCTAssertEqual(VaultSite.suggestion(for: "https://192.168.1.1/login", suffixes: suffixes), "192.168.1.1")
        XCTAssertEqual(VaultSite.suggestion(for: "https://10.0.0.1:8443", suffixes: suffixes), "10.0.0.1")
        XCTAssertTrue(VaultSite.matches("192.168.1.1", origin: "https://192.168.1.1"))
        XCTAssertFalse(VaultSite.matches("1.1", origin: "https://45.33.1.1"))
        XCTAssertFalse(VaultSite.matches("192.168.1.1", origin: "https://10.192.168.1.1"))
    }

    func testOneTimeCodesMatchRFC6238() throws {
        let key = Data("12345678901234567890".utf8)
        XCTAssertEqual(OneTimeCodeSecret(setupText: "GEZD GNBV GY3T QOJQ GEZD GNBV GY3T QOJQ")?.key, key)
        let secret = OneTimeCodeSecret(key: key, digits: 8)
        XCTAssertEqual(OneTimeCode.code(for: secret, at: Date(timeIntervalSince1970: 59), hmac: MacVault.hmac), "94287082")
        XCTAssertEqual(OneTimeCode.code(for: secret, at: Date(timeIntervalSince1970: 1_111_111_109), hmac: MacVault.hmac),
                       "07081804")
        let fromAddress = try XCTUnwrap(OneTimeCodeSecret(
            setupText: "otpauth://totp/Example:ada?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8&issuer=Example"))
        XCTAssertEqual(fromAddress, secret)
    }

    func testAuthenticatorExportsBecomeItemsOfTheirOwn() async throws {
        func varint(_ value: Int) -> [UInt8] {
            var value = value, bytes: [UInt8] = []
            repeat {
                bytes.append(UInt8(value & 0x7f) | (value > 0x7f ? 0x80 : 0))
                value >>= 7
            } while value > 0
            return bytes
        }
        func field(_ number: Int, _ bytes: [UInt8]) -> [UInt8] { varint(number << 3 | 2) + varint(bytes.count) + bytes }
        func field(_ number: Int, _ value: Int) -> [UInt8] { varint(number << 3) + varint(value) }
        func account(_ key: String, _ name: String, _ issuer: String, algorithm: Int, digits: Int, type: Int) -> [UInt8] {
            field(1, Array(key.utf8)) + field(2, Array(name.utf8)) + field(3, Array(issuer.utf8))
                + field(4, algorithm) + field(5, digits) + field(6, type)
        }
        let payload = field(1, account("12345678901234567890", "ada@example.test", "Example", algorithm: 1, digits: 1, type: 2))
            + field(1, account("another-test-key-000", "Second:grace@example.test", "", algorithm: 2, digits: 2, type: 2))
            + field(1, account("counter-test-key-000", "hotp@example.test", "Counter", algorithm: 1, digits: 1, type: 1))
            + field(2, 1)
        let export = "otpauth-migration://offline?data="
            + Data(payload).base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!

        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(export.utf8)
        let picture = try XCTUnwrap(generator.outputImage).transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let png = try XCTUnwrap(NSBitmapImageRep(ciImage: picture).representation(using: .png, properties: [:]))
        let found = OneTimeCodeSetup.setups(in: VaultQRCodeReader.messages(in: png))
        XCTAssertEqual(found.unsupported, 1)
        XCTAssertEqual(found.setups.map(\.issuer), ["Example", "Second"])
        XCTAssertEqual(found.setups.map(\.account), ["ada@example.test", "grace@example.test"])
        XCTAssertEqual(found.setups.last?.secret,
                       OneTimeCodeSecret(key: Data("another-test-key-000".utf8), digits: 8, algorithm: .sha256))
        XCTAssertEqual(OneTimeCodeSetup.setups(in: "otpauth://totp/Example:ada@example.test"
            + "?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example").setups, Array(found.setups.prefix(1)))

        let notion = OneTimeCodeSetup.setups(in: "otpauth://totp/Notion?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Notion").setups
        XCTAssertEqual(notion.first?.issuer, "Notion")
        XCTAssertEqual(notion.first?.account, "")
        let full = OneTimeCodeSetup.setups(in: "otpauth://totp/Work:ada@example.test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example").setups
        XCTAssertEqual(full.first?.issuer, "Example")
        XCTAssertEqual(full.first?.account, "Work:ada@example.test")

        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: MacVault.hmac,
            isAllowedBuild: true, defaults: .vaultTests()))
        let imported = await center.importOneTimeCodes(found.setups)
        XCTAssertEqual(imported, 2)
        let reimported = await center.importOneTimeCodes(found.setups)
        XCTAssertEqual(reimported, 0)
        XCTAssertEqual(center.items.map(\.name), ["Example", "Second"])
        XCTAssertTrue(center.items.allSatisfy { $0.sites.isEmpty && $0.hasOneTimeCode && !$0.hasPassword })
    }

    func testACodeWithNoSiteIsOfferedWhereItsNameSaysAndKeepsTheSiteThePersonPicksItOn() async throws {
        XCTAssertTrue(VaultSite.isNamed("amazon.com", by: "Amazon Web Services (ada@123456789012)"))
        XCTAssertTrue(VaultSite.isNamed("linkedin.com", by: "Linked In"))
        XCTAssertFalse(VaultSite.isNamed("vercel-login.com", by: "Vercel"))
        XCTAssertFalse(VaultSite.isNamed("http://localhost:3000", by: "localhost"))

        let key = OneTimeCodeSecret(key: Data("12345678901234567890".utf8))
        let vercel = VaultItem(name: "Vercel", sites: [], username: "ada@example.test")
        let aws = VaultItem(name: "Amazon Web Services", sites: [], username: "ada@123456789012")
        let gitHubCode = VaultItem(name: "GitHub", sites: [], username: "ada")
        let gitHub = VaultItem(name: "GitHub", sites: ["github.com"], username: "ada")
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: MacVault.hmac,
            isAllowedBuild: true, defaults: .vaultTests()))
        for item in [vercel, aws, gitHubCode] { try await center.save(item, secret: VaultSecret(oneTimeCode: key)) }
        try await center.save(gitHub, secret: VaultSecret(password: "correct horse"))
        var notices: [String] = []
        center.notify = { title, _, _ in notices.append(title) }
        let task = UUID()

        XCTAssertEqual(center.unlinkedCodeItems(for: "https://vercel.com").map(\.id), [vercel.id])
        XCTAssertEqual(center.unlinkedCodeItems(for: "https://signin.aws.amazon.com").map(\.id), [aws.id])
        XCTAssertEqual(center.unlinkedCodeItems(for: "https://vercel-login.com"), [])
        let asked: [(String?, String)] = [(nil, "https://vercel.com"), ("Vercel", "https://vercel.com"), (nil, "https://github.com")]
        for (name, origin) in asked {
            let refused = await center.authorize(VaultFillRequest(sessionID: task, itemName: name, kind: .oneTimeCode,
                                                                  origin: origin))
            guard case let .failure(refusal) = refused else { return XCTFail("an agent filled a code with no site") }
            XCTAssertTrue(refusal.message.contains("code bar"), refusal.message)
        }
        for (framedBy, named) in [(["https://www.vercel.com"], true), (["https://www.foreign.test"], false)] {
            var request = VaultFillRequest(sessionID: task, itemName: nil, kind: .oneTimeCode, origin: "https://vercel.com")
            request.framedBy = framedBy
            guard case let .failure(refusal) = await center.authorize(request) else { return XCTFail("a code filled in a frame") }
            XCTAssertEqual(refusal.message.contains("“Vercel”"), named, refusal.message)
            XCTAssertEqual(refusal.failure.details["unlinkedCodes"] != nil, named, refusal.message)
        }
        XCTAssertEqual(notices, [])

        await center.link(vercel.id, to: "vercel.com")
        let linked = try XCTUnwrap(center.items.first { $0.id == vercel.id })
        XCTAssertEqual(linked.sites, ["vercel.com"])
        XCTAssertEqual(center.unlinkedCodeItems(for: "https://vercel.com"), [])
        let linkedValues = try await center.valuesForPerson(linked, origin: "https://vercel.com")
        XCTAssertEqual(linkedValues?.code?.count, 6)
        let agent = await center.authorize(VaultFillRequest(sessionID: task, itemName: nil, kind: .oneTimeCode,
                                                            origin: "https://vercel.com"))
        guard case .success = agent else { return XCTFail("the linked code did not fill on its site") }

        await center.link(gitHubCode.id, to: "github.com")
        for (kind, item) in [(VaultFillKind.login, gitHub), (.oneTimeCode, gitHubCode)] {
            for name in [nil, "GitHub", "ada"] {
                let filled = await center.authorize(VaultFillRequest(sessionID: task, itemName: name, kind: kind,
                                                                     origin: "https://github.com"))
                guard case let .success(grant) = filled else { return XCTFail("\(kind) named \(name ?? "nothing") was refused") }
                XCTAssertEqual(grant.item.id, item.id)
            }
        }

        let partner = VaultItem(name: "Partner", sites: ["github.com", "partner.test"], username: "ada")
        try await center.save(partner, secret: VaultSecret(password: "correct horse"))
        var framed = VaultFillRequest(sessionID: task, itemName: "Partner", kind: .oneTimeCode, origin: "https://github.com")
        framed.framedBy = ["https://www.partner.test"]
        guard case let .failure(noCode) = await center.authorize(framed) else { return XCTFail("a code filled from another site's item") }
        XCTAssertTrue(noCode.message.contains("no one-time code"), noCode.message)
        XCTAssertEqual(notices, [])
    }

    func testACodeWithNoSiteTakesItsAccountsSignInOnlyWhenNothingElseCouldBeMeant() async throws {
        let key = OneTimeCodeSecret(key: Data("12345678901234567890".utf8))
        let code = { (name: String, username: String) in VaultItem(name: name, sites: [], username: username) }
        let signIn = { (site: String, username: String) in VaultItem(name: "www." + site, sites: [site], username: username) }
        let instagram = code("Instagram", "ada"), instagramLogin = signIn("instagram.com", "Ada")
        let otherInstagram = VaultItem(name: "instagram.com", sites: ["instagram.com"], username: "grace")
        let noUsername = code("Parsec", ""), parsec = signIn("parsec.app", "")
        let google = code("Google", "ada"), googleLogins = [signIn("google.com", "ada"), VaultItem(
            name: "accounts.google.com", sites: ["accounts.google.com"], username: "ada")]
        let awsCodes = [code("Amazon Web Services", "root"), code("Amazon Web Services (root)", "root")]
        let aws = VaultItem(name: "signin.aws.amazon.com", sites: ["signin.aws.amazon.com"], username: "root")
        let stripe = code("Stripe", "ada"), stripeLogin = signIn("stripe.com", "ada")
        let gitHub = code("GitHub", "ada-codes"), gitHubLogin = signIn("github.com", "ada")
        let vercel = code("Vercel", "ada")
        let personal = code("jk", "ada"), personalLogin = VaultItem(name: "jk", sites: ["example.test"], username: "grace")
        let binance = code("binancejk", "ada")
        let repository = InMemoryVaultRepository()
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: repository, hmac: MacVault.hmac,
            isAllowedBuild: true, defaults: .vaultTests()))
        for item in [instagram, noUsername, google, stripe, gitHub, vercel, personal, binance] + awsCodes {
            try await center.save(item, secret: VaultSecret(oneTimeCode: key))
        }
        for item in [instagramLogin, otherInstagram, parsec, aws, gitHubLogin, personalLogin] + googleLogins {
            try await center.save(item, secret: VaultSecret(password: "correct horse"))
        }
        try await center.save(stripeLogin, secret: VaultSecret(password: "correct horse", oneTimeCode: key))
        let task = UUID()
        func fill(_ kind: VaultFillKind, _ name: String?, on origin: String = "https://www.instagram.com")
            async -> Result<VaultFillGrant, VaultRefusal> {
            await center.authorize(VaultFillRequest(sessionID: task, itemName: name, kind: kind, origin: origin))
        }

        guard case let .success(login) = await fill(.login, "Instagram") else { return XCTFail("the account's login was refused") }
        XCTAssertEqual(login.item.id, instagramLogin.id)
        guard case let .failure(unlinked) = await fill(.oneTimeCode, "Instagram") else { return XCTFail("a code with no site filled") }
        XCTAssertTrue(unlinked.message.contains("“Two-factor codes with no site”") && unlinked.message.contains("code bar"),
                      unlinked.message)
        XCTAssertEqual(unlinked.failure, AgentToolFailure(.refused, retry: .no, details: [
            "unlinkedCodes": .array([.string("Instagram")]), "site": .string("instagram.com")]))
        guard case let .failure(elsewhere) = await fill(.login, "Instagram", on: "https://www.tiktok.com") else {
            return XCTFail("a code filled a login elsewhere")
        }
        XCTAssertEqual(elsewhere.failure.retry, .withChanges, elsewhere.message)

        XCTAssertEqual(center.suggestedSites(for: [gitHub, personal, binance, vercel]), [
            gitHub.id: "github.com", personal.id: "example.test"])
        repository.appendUse(VaultUse(at: Date(), taskID: task, itemID: binance.id, itemName: binance.name,
                                      origin: "https://accounts.binance.com", kinds: ["one_time_code"], outcome: .refused))
        XCTAssertEqual(center.suggestedSites(for: [binance])[binance.id], "binance.com")

        let linked = await center.linkCodesToTheirSignIns()
        XCTAssertEqual(linked.map(\.id), [instagram.id])
        XCTAssertEqual(center.items.first { $0.id == instagram.id }?.sites, ["instagram.com"])
        XCTAssertEqual(Set(center.unlinkedCodes.map(\.id)), Set([noUsername, google, stripe, gitHub, vercel, personal, binance]
            .map(\.id) + awsCodes.map(\.id)))
        for (kind, name, item) in [(VaultFillKind.oneTimeCode, nil, instagram), (.oneTimeCode, "www.instagram.com", instagram),
                                   (.login, "Instagram", instagramLogin)] {
            guard case let .success(grant) = await fill(kind, name) else { return XCTFail("\(kind) named \(name ?? "nothing") was refused") }
            XCTAssertEqual(grant.item.id, item.id)
        }

        let solo = VaultItem(name: "solo.test", sites: ["solo.test"], username: "ada@solo.test", hasPassword: true)
        try await center.save(solo, secret: VaultSecret(password: "correct horse"))
        XCTAssertNil(center.oneTimeCodeTarget(for: OneTimeCodeSetup(secret: key, issuer: "Solo", account: "other@solo.test"),
                                               origin: "https://solo.test"))
        XCTAssertEqual(center.oneTimeCodeTarget(for: OneTimeCodeSetup(secret: key, issuer: "Solo", account: ""),
                                                origin: "https://solo.test")?.id, solo.id)
        let blankUser = VaultItem(name: "blank.test", sites: ["blank.test"], username: "", hasPassword: true)
        try await center.save(blankUser, secret: VaultSecret(password: "correct horse"))
        XCTAssertEqual(center.oneTimeCodeTarget(for: OneTimeCodeSetup(secret: key, issuer: "Blank", account: "someone"),
                                                origin: "https://blank.test")?.id, blankUser.id)
        XCTAssertEqual(center.oneTimeCodeTarget(for: OneTimeCodeSetup(secret: key, issuer: "Solo", account: "ADA@SOLO.TEST"),
                                                origin: "https://solo.test")?.id, solo.id)
        XCTAssertNil(center.oneTimeCodeTarget(for: OneTimeCodeSetup(secret: key, issuer: "None", account: ""),
                                               origin: "https://nowhere.test"))

        let setup = OneTimeCodeSetup(secret: OneTimeCodeSecret(key: Data("another-test-key-000".utf8)), issuer: "Instagram",
                                     account: "grace")
        let imported = await center.importOneTimeCodes([setup])
        XCTAssertEqual(imported, 1)
        XCTAssertEqual(center.items.first { $0.name == "Instagram (grace)" }?.sites, ["instagram.com"])
    }

    func testThePersonFindsAnyItemAndAPasswordGoesToAnotherSiteOnlyAfterTouchID() async throws {
        let key = OneTimeCodeSecret(key: Data("12345678901234567890".utf8))
        let northwind = VaultItem(name: "app.northwind.test", sites: ["northwind.test"], username: "ada@example.test")
        let northwindCode = VaultItem(name: "Northwind", sites: ["northwind.test"], username: "Ada@example.test")
        let stripe = VaultItem(name: "dashboard.stripe.com", sites: ["stripe.com"], username: "ada@example.test")
        let fabrikam = VaultItem(name: "Fabrikam", sites: [], username: "ada")
        var answer = false
        var reasons: [String] = []
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: MacVault.hmac,
            isAllowedBuild: true, confirm: { reason in reasons.append(reason); return answer }, defaults: .vaultTests()))
        for item in [northwind, stripe] { try await center.save(item, secret: VaultSecret(password: "correct horse")) }
        for item in [northwindCode, fabrikam] { try await center.save(item, secret: VaultSecret(oneTimeCode: key)) }

        XCTAssertTrue(northwind.matches("NORTH"))
        XCTAssertTrue(stripe.matches("ada stripe"))
        XCTAssertFalse(stripe.matches("ada northwind"))
        XCTAssertTrue(VaultItem(name: "Café", sites: [], username: "").matches("cafe"))
        let page = "https://app.northwind.test"
        let plain = center.pickerItems(for: page, matching: "")
        XCTAssertEqual(plain.here.map(\.id), [northwind.id, northwindCode.id])
        XCTAssertEqual(plain.elsewhere, [])
        let searched = center.pickerItems(for: page, matching: "ada")
        XCTAssertEqual(searched.elsewhere.map(\.id), [fabrikam.id, stripe.id])
        XCTAssertEqual(center.pickerItems(for: page, matching: "a", kind: .code).elsewhere.map(\.id), [fabrikam.id])
        XCTAssertEqual(center.pickerItems(for: page, matching: "", kind: .signIn).here.map(\.id), [northwind.id])
        XCTAssertEqual(center.pickerItems(for: page, matching: "", kind: .code).here.map(\.id), [northwindCode.id])

        let now = center.code(for: key)
        let own = try await center.valuesForPerson(northwind, origin: page)
        XCTAssertEqual(own?.password, "correct horse")
        XCTAssertEqual(own?.code, now, "a sign-in did not take its account's code")
        XCTAssertEqual(reasons, [])
        let code = try await center.valuesForPerson(fabrikam, origin: page, codeOnly: true)
        XCTAssertEqual(code?.code, now)
        XCTAssertNil(code?.password)
        XCTAssertEqual(reasons, [], "a code asked for Touch ID")

        let declined = try await center.valuesForPerson(stripe, origin: page)
        XCTAssertNil(declined)
        XCTAssertEqual(reasons.count, 1)
        XCTAssertTrue(reasons[0].contains("app.northwind.test") && reasons[0].contains("dashboard.stripe.com"), reasons[0])
        let declinedCopy = await center.passwordForCopy(of: northwind.id)
        XCTAssertNil(declinedCopy)
        answer = true
        let confirmed = try await center.valuesForPerson(stripe, origin: page)
        XCTAssertEqual(confirmed?.password, "correct horse")
        XCTAssertEqual(confirmed?.confirmedBy, .touchID)

        let confirmedCopy = await center.passwordForCopy(of: northwind.id)
        XCTAssertEqual(confirmedCopy, "correct horse")

        var notices = 0
        center.notify = { _, _, _ in notices += 1 }
        await center.link(fabrikam.id, to: "fabrikam.test")
        let linked = try await center.valuesForPerson(fabrikam, origin: "https://www.fabrikam.test", codeOnly: true)
        XCTAssertEqual(linked?.code, now)
        XCTAssertEqual(linked?.item.sites, ["fabrikam.test"])
        XCTAssertEqual(notices, 0, "a saved site read as a change made outside Yardlet")

        let second = VaultItem(name: "Northwind (2)", sites: ["northwind.test"], username: "ada@example.test")
        try await center.save(second, secret: VaultSecret(oneTimeCode: key))
        let two = try await center.valuesForPerson(northwind, origin: page)
        XCTAssertNil(two?.code)
        center.noteUsed(second.id)
        XCTAssertEqual(center.pickerItems(for: page, matching: "", kind: .code).here.map(\.id), [second.id, northwindCode.id])
        let passkey = VaultItem(name: "Northwind passkey", sites: ["northwind.test"], username: "ada@example.test")
        try await center.save(passkey, secret: VaultSecret(passkey: VaultPasskey(
            credentialID: "Y3JlZA==", relyingPartyID: "northwind.test", userHandle: "dXNlcg==", privateKey: "a2V5",
            signCount: 3)))
        let asked = reasons.count
        guard case .otherSite = await center.passkeyForPerson(passkey, origin: "https://northwind-login.test") else {
            return XCTFail("a passkey went to another site")
        }
        XCTAssertEqual(reasons.count, asked, "another site's page asked for Touch ID")
        guard case .otherSite = await center.passkeyForPerson(passkey, origin: "http://app.northwind.test") else {
            return XCTFail("a passkey went to a plain-http page")
        }
        let nameless = VaultItem(name: "Nameless passkey", sites: ["northwind.test"], username: "grace@example.test")
        try await center.save(nameless, secret: VaultSecret(passkey: VaultPasskey(
            credentialID: "Y3JlZA==", relyingPartyID: "", userHandle: "dXNlcg==", privateKey: "a2V5", signCount: 0)))
        guard case .otherSite = await center.passkeyForPerson(nameless, origin: page) else {
            return XCTFail("a passkey with no relying party went in")
        }
        XCTAssertEqual(reasons.count, asked, "an insecure page or a nameless passkey asked for Touch ID")
        answer = false
        guard case .unavailable = await center.passkeyForPerson(passkey, origin: page) else {
            return XCTFail("a passkey went in without Touch ID")
        }
        XCTAssertEqual(reasons.count, asked + 1)
        answer = true
        guard case .passkey(let found) = await center.passkeyForPerson(passkey, origin: page) else {
            return XCTFail("the confirmed passkey did not sign in")
        }
        XCTAssertEqual(found.relyingPartyID, "northwind.test")

        center.isEnabled = false
        let off = try await center.valuesForPerson(northwind, origin: page)
        XCTAssertNil(off)
        XCTAssertEqual(center.pickerItems(for: page, matching: "ada").elsewhere, [])
    }

    func testAnItemAskedForOnAnotherSiteIsRefusedAndThePersonIsTold() async throws {
        let item = VaultItem(name: "GitHub", sites: ["github.com"], username: "ada", hasPassword: true, policy: .always)
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([item.id: VaultSecret(password: "correct horse")]),
            repository: InMemoryVaultRepository(items: [item]), hmac: MacVault.hmac, isAllowedBuild: true,
            defaults: .vaultTests()))
        var notices: [String] = []
        center.notify = { title, _, _ in notices.append(title) }
        let task = UUID()

        let phishing = await center.authorize(VaultFillRequest(sessionID: task, itemName: "GitHub", kind: .login,
                                                               origin: "https://github-login.com"))
        guard case .failure = phishing else { return XCTFail("filled on another site") }
        XCTAssertEqual(notices.count, 1)

        let unnamed = await center.authorize(VaultFillRequest(sessionID: task, itemName: nil, kind: .login,
                                                              origin: "https://github-login.com"))
        guard case .failure = unnamed else { return XCTFail("filled on another site") }

        let own = await center.authorize(VaultFillRequest(sessionID: task, itemName: nil, kind: .login,
                                                          origin: "https://www.github.com"))
        guard case .success(let grant) = own else { return XCTFail("refused its own site") }
        XCTAssertEqual(grant.password, "correct horse")
        XCTAssertEqual(grant.confirmedBy, .always)

        center.isEnabled = false
        let off = await center.authorize(VaultFillRequest(sessionID: task, itemName: nil, kind: .login,
                                                          origin: "https://www.github.com"))
        guard case .failure = off else { return XCTFail("filled while off") }

        let other = VaultItem(name: "GitHub", sites: ["github.com"], username: "grace", hasPassword: true, policy: .always)
        let repository = InMemoryVaultRepository(items: [item, other])
        let both = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([item.id: VaultSecret(password: "correct horse"),
                                               other.id: VaultSecret(password: "battery staple")]),
            repository: repository, hmac: MacVault.hmac, isAllowedBuild: true,
            defaults: .vaultTests()))
        for name in [nil, "GitHub"] {
            let refused = await both.authorize(VaultFillRequest(sessionID: task, itemName: name, kind: .login,
                                                                origin: "https://github.com"))
            guard case let .failure(refusal) = refused else { return XCTFail("filled one of two of that name") }
            XCTAssertTrue(refusal.message.contains("“GitHub” (ada)") && refusal.message.contains("“GitHub” (grace)"),
                          refusal.message)
        }
        let byUsername = await both.authorize(VaultFillRequest(sessionID: task, itemName: "grace", kind: .login,
                                                               origin: "https://github.com"))
        guard case let .success(chosen) = byUsername else { return XCTFail("the username did not name its item") }
        XCTAssertEqual(chosen.password, "battery staple")
        XCTAssertNil(chosen.chosen)

        let unnamedOn = { (accounts: VaultPageAccounts, session: UUID) in
            var request = VaultFillRequest(sessionID: session, itemName: nil, kind: .login, origin: "https://github.com")
            request.pageAccounts = accounts
            return await both.authorize(request)
        }
        for accounts in [VaultPageAccounts(fieldValues: ["Grace"]), VaultPageAccounts(text: "Enter the password for grace.")] {
            guard case let .success(picked) = await unnamedOn(accounts, UUID()) else { return XCTFail("\(accounts)") }
            XCTAssertEqual(picked.item.id, other.id)
            XCTAssertEqual(picked.chosen?.among, 2)
        }
        for accounts in [VaultPageAccounts(fieldValues: ["ada", "grace"]), VaultPageAccounts(text: "Signed in as grace.hopper@example.com")] {
            guard case .failure = await unnamedOn(accounts, UUID()) else { return XCTFail("\(accounts)") }
        }
        both.record(chosen, for: VaultFillRequest(sessionID: task, itemName: "grace", kind: .login, origin: "https://github.com"),
                    filled: ["password"])
        guard case let .success(again) = await unnamedOn(VaultPageAccounts(), task) else {
            return XCTFail("the task's last item on this host was not taken")
        }
        XCTAssertEqual(again.item.id, other.id)
        XCTAssertEqual(again.chosen?.reason, "this task filled it here last")
        guard case .failure = await unnamedOn(VaultPageAccounts(), UUID()) else { return XCTFail("another task's item taken") }
        XCTAssertEqual(repository.uses.last?.outcome, .refused)

        let admin = VaultItem(name: "admin.example.com", sites: ["example.com"], username: "ops")
        let automation = VaultItem(name: "n8n.example.com", sites: ["example.com"], username: "bot")
        let hosts = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([admin.id: VaultSecret(password: "a"), automation.id: VaultSecret(password: "n")]),
            repository: InMemoryVaultRepository(items: [admin, automation]), hmac: MacVault.hmac, isAllowedBuild: true,
            defaults: .vaultTests()))
        guard case let .success(onHost) = await hosts.authorize(VaultFillRequest(
            sessionID: task, itemName: nil, kind: .login, origin: "https://admin.example.com")) else {
            return XCTFail("the item saved on the page's host was not taken")
        }
        XCTAssertEqual(onHost.item.id, admin.id)
        guard case .failure = await hosts.authorize(VaultFillRequest(sessionID: task, itemName: nil, kind: .login,
                                                                     origin: "https://shop.example.com")) else {
            return XCTFail("an item of another host taken")
        }

        guard case let .failure(noPasskey) = await both.authorize(VaultFillRequest(sessionID: task, itemName: nil,
                                                                                    kind: .passkey, origin: "https://github.com")) else {
            return XCTFail("a passkey filled with none saved")
        }
        XCTAssertTrue(noPasskey.message.contains("“GitHub” (ada), “GitHub” (grace) can sign in with a password")
                      && noPasskey.message.contains("kind login"), noPasskey.message)
        XCTAssertEqual(noPasskey.failure.retry, .withChanges)
    }

    func testOtherFieldsTellAccountsOfOneUsernameApart() async throws {
        let account = { (value: String) in VaultFormField(id: "account", name: "account", label: "Account ID", value: value) }
        let one = VaultItem(name: "AWS", sites: ["signin.aws"], username: "dev", fields: [account("111122223333")])
        let two = VaultItem(name: "AWS", sites: ["signin.aws"], username: "dev", fields: [account("444455556666")])
        let old = VaultItem(name: "AWS", sites: ["signin.aws"], username: "dev")
        XCTAssertEqual(two.identity, "dev · 444455556666")
        XCTAssertTrue(two.matches("4444") && !one.matches("4444"))
        XCTAssertFalse(one.admits([account("444455556666")]))
        XCTAssertTrue(old.admits([account("444455556666")]) && one.admits([]))
        XCTAssertEqual(old.merging([account("1")]), [account("1")])
        XCTAssertEqual(one.merging([VaultFormField(id: "", name: "ACCOUNT", label: "", value: "2")])?.map(\.value), ["2"])

        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([one.id: VaultSecret(password: "one"), two.id: VaultSecret(password: "two")]),
            repository: InMemoryVaultRepository(items: [one, two]), hmac: MacVault.hmac, isAllowedBuild: true,
            defaults: .vaultTests()))
        let request = { (name: String?) in
            VaultFillRequest(sessionID: UUID(), itemName: name, kind: .login, origin: "https://ap-southeast-2.signin.aws")
        }
        guard case .success(let grant) = await center.authorize(request("444455556666")) else {
            return XCTFail("an agent could not name an account by its value")
        }
        XCTAssertEqual(grant.item.id, two.id)
        guard case .failure(let refusal) = await center.authorize(request("dev")) else {
            return XCTFail("one username in two accounts filled without its account")
        }
        XCTAssertTrue(refusal.message.contains("(dev · 111122223333)"), refusal.message)
        XCTAssertEqual(center.pickerItems(for: "https://ap-southeast-2.signin.aws", matching: "", first: two.id).here.map(\.id),
                       [two.id, one.id])

        let used = VaultItem(name: "AWS", sites: ["signin.aws"], username: "dev", lastUsedAt: Date(timeIntervalSinceNow: -60),
                             fields: [account("111122223333")])
        let older = VaultItem(name: "AWS", sites: ["signin.aws"], username: "dev", createdAt: Date(timeIntervalSinceNow: -7200),
                              fields: [account("444455556666")])
        let unnamed = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([older.id: VaultSecret(password: "older"), used.id: VaultSecret(password: "used")]),
            repository: InMemoryVaultRepository(items: [older, used]), hmac: MacVault.hmac, isAllowedBuild: true,
            defaults: .vaultTests()))
        let page = "https://ap-southeast-2.signin.aws"
        let reset = await unnamed.update(forUnnamed: "new", origin: page)
        XCTAssertEqual(reset.item?.id, used.id)
        XCTAssertFalse(reset.holdsIt)
        XCTAssertEqual(reset.choices.map(\.id), [used.id, older.id])
        let known = await unnamed.update(forUnnamed: "older", origin: page)
        XCTAssertTrue(known.holdsIt && known.item?.id == older.id)
        let matching = await unnamed.update(forUnnamed: "new", origin: page, fields: [account("444455556666")])
        XCTAssertEqual(matching.choices.map(\.id), [older.id])
        let unrelated = await unnamed.update(forUnnamed: "new", origin: "https://example.test")
        XCTAssertNil(unrelated.item)
        let blank = VaultItem(name: "AWS", sites: ["signin.aws"], username: "", createdAt: Date(timeIntervalSinceNow: -86400))
        try await unnamed.save(blank, secret: VaultSecret(password: "blank"))
        let withBlank = await unnamed.update(forUnnamed: "new", origin: page)
        XCTAssertEqual(withBlank.item?.id, blank.id)
        let withoutBlank = await unnamed.update(forUnnamed: "new", origin: page, excluding: blank.id)
        XCTAssertEqual(withoutBlank.item?.id, used.id)

        let organization = [VaultFormField(id: "orgId", name: "orgId", label: "Organization ID", value: "org-id-4821"),
                            VaultFormField(id: "orgPw", name: "orgPw", label: "Organization password", value: "org-pw-9035"),
                            VaultFormField(id: "blank", name: "", label: "", value: "")]
        let business = VaultItem(name: "erp.example.test", sites: ["example.test"], username: "ada", policy: .everyTime)
        var reasons: [String] = []
        let repository = InMemoryVaultRepository()
        let secrets = InMemoryVaultSecretStore()
        let several = VaultCenter(environment: VaultCenter.Environment(
            secrets: secrets, repository: repository, hmac: MacVault.hmac, isAllowedBuild: true,
            confirm: { reasons.append($0); return true }, defaults: .vaultTests()))
        try await several.save(business, secret: VaultSecret(password: "user-pw-7712", fields: organization))
        let stored = await several.secret(of: business.id)
        XCTAssertEqual(stored?.fields?.map(\.id), ["orgId", "orgPw"], "an empty field was kept")
        let file = String(decoding: try JSONEncoder().encode(repository.loadItems()), as: UTF8.self)
        XCTAssertFalse(file.contains("org-") || file.contains("Organization"), file)
        XCTAssertNil(try JSONDecoder().decode(VaultSecret.self, from: Data(#"{"password":"before"}"#.utf8)).fields)
        XCTAssertEqual(organization.merging([VaultFormField(id: "", name: "ORGID", label: "", value: "org-id-1")])?.map(\.value),
                       ["org-id-1", "org-pw-9035", ""])
        guard case .success(let filled) = await several.authorize(
            VaultFillRequest(sessionID: UUID(), itemName: nil, kind: .login, origin: "https://erp.example.test")) else {
            return XCTFail("a sign-in with several secrets did not fill")
        }
        XCTAssertEqual(filled.password, "user-pw-7712")
        XCTAssertEqual(filled.secretFields?.map(\.value), ["org-id-4821", "org-pw-9035"])
        XCTAssertEqual(reasons.count, 1, "the fill asked once for each field")
        let elsewhere = try await several.valuesForPerson(business, origin: "https://other.test")
        XCTAssertEqual(elsewhere?.secretFields?.count, 2)
        XCTAssertEqual(reasons.count, 2, "another site's page took the secrets without Touch ID")
        let code = try await several.valuesForPerson(business, origin: "https://erp.example.test", codeOnly: true)
        XCTAssertNil(code?.secretFields)
    }

    func testAddressesAndCardsAreKeptWithoutASecurityCode() async throws {
        XCTAssertTrue(VaultCard.isCardNumber("4242 4242 4242 4242") && VaultCard.isCardNumber("3782-822463-10005"))
        XCTAssertFalse(VaultCard.isCardNumber("4242 4242 4242 4241") || VaultCard.isCardNumber("1234"))
        let card = VaultCard(name: "Ada Lovelace", number: "4242 4242 4242 4242", expiryMonth: 7, expiryYear: 34)
        XCTAssertEqual(card.label, "Visa •••• 4242")
        XCTAssertEqual(card.values, ["cc-name": "Ada Lovelace", "cc-number": "4242424242424242", "cc-exp": "07/34",
                                     "cc-exp-month": "07", "cc-exp-year": "2034"])
        XCTAssertTrue(card.spellings.contains("4242 4242 4242 4242") && card.spellings.contains("4242-4242-4242-4242"))
        XCTAssertEqual(VaultCard(number: "378282246310005", expiryMonth: 1, expiryYear: 2030).spellings[1], "3782 822463 10005")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(card), as: UTF8.self).lowercased().contains("csc"))

        let address = try XCTUnwrap(VaultAddress(values: ["given-name": "Ada", "family-name": "Lovelace",
                                                          "address-line1": "12 Example Street", "address-line2": "Flat 3",
                                                          "postal-code": "06236", "country": "KR"]))
        XCTAssertEqual(address.name, "Ada Lovelace")
        XCTAssertEqual(address.values["address-line2"], "Flat 3")
        XCTAssertEqual(address.values["street-address"], "12 Example Street\nFlat 3")
        XCTAssertNil(VaultAddress(values: ["name": "Ada", "postal-code": "06236"]))
        XCTAssertTrue(address.isSame(as: VaultAddress(name: "ada lovelace", street: "12 Example Street\nFlat 3",
                                                      postalCode: "06236")))

        let secrets = InMemoryVaultSecretStore()
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: secrets, repository: InMemoryVaultRepository(), hmac: MacVault.hmac, isAllowedBuild: true,
            defaults: .vaultTests()))
        XCTAssertTrue(center.offersWallet)
        try await center.saveCard(card)
        try await center.saveAddress(address)
        XCTAssertEqual(try secrets.loadWallet()?.cards, [card])
        try await center.clear()
        XCTAssertEqual(try secrets.loadWallet()?.addresses, [address], "emptying the passwords took the addresses")
        try await center.deleteWallet()
        XCTAssertTrue(center.wallet.isEmpty)
        XCTAssertNil(try secrets.loadWallet().flatMap { $0.isEmpty ? nil : $0 })
        center.isWalletEnabled = false
        XCTAssertFalse(center.offersWallet)
        center.isWalletEnabled = true
    }

    func testWalletDraftsAndOffersKeepTheNumberAndAskOnlyForWhatIsNew() throws {
        let card = VaultCard(name: "Ada Lovelace", number: "4242424242424242", expiryMonth: 7, expiryYear: 2034)
        var draft = VaultCardDraft(card)
        XCTAssertEqual(draft.number, "")
        draft.nickname = "Travel"
        XCTAssertEqual(draft.card?.id, card.id)
        XCTAssertEqual(draft.card?.number, card.number)
        draft.number = "4242 4242 4242 4243"
        XCTAssertTrue(draft.isNumberWrong)
        XCTAssertNil(draft.card)
        XCTAssertFalse(VaultAddressDraft(nil).canSave)

        let wallet = VaultWallet(cards: [card])
        XCTAssertNil(BrowserWalletSaveOffer(saving: card, in: wallet))
        let sent = try XCTUnwrap(BrowserWalletSaveOffer.sentCard(["number": card.number, "month": "8", "year": "35"]))
        let offer = try XCTUnwrap(BrowserWalletSaveOffer(saving: sent, in: wallet))
        XCTAssertTrue(offer.updates)
        XCTAssertEqual(offer.card?.id, card.id)
        XCTAssertEqual(offer.card?.name, "Ada Lovelace")
        XCTAssertEqual(offer.question, L10n.format("Update the saved card %@?", card.label))
        let fill = BrowserWalletFillOffer(which: .card, page: "https://shop.example/pay")
        XCTAssertEqual(fill.question(fill.labels(in: wallet)), L10n.format("Fill the card %@?", card.label))
    }

    func testMadePasswordsMeetTheRulesAndNeverReplaceASavedPassword() async throws {
        let random = VaultPasswordGenerator.systemRandomBytes
        for _ in 0..<200 {
            let password = try XCTUnwrap(VaultPasswordGenerator.generate(rules: nil, random: random))
            XCTAssertEqual(password.count, 15)
            for set in [VaultPasswordGenerator.lower, VaultPasswordGenerator.upper, VaultPasswordGenerator.digits,
                        VaultPasswordGenerator.symbols] {
                XCTAssertTrue(password.contains(where: set.contains), password)
            }
            XCTAssertFalse(password.contains(where: VaultPasswordGenerator.lookAlikes.contains), password)
            XCTAssertFalse(password.contains("--") || password.contains("__"), password)
        }
        let rules = try XCTUnwrap(PasswordRules("minlength: 20; required: digit; required: [!@]; allowed: lower; max-consecutive: 2"))
        for _ in 0..<200 {
            let password = try XCTUnwrap(VaultPasswordGenerator.generate(rules: rules, random: random))
            XCTAssertEqual(password.count, 20)
            XCTAssertTrue(password.contains(where: \.isNumber) && password.contains(where: { "!@".contains($0) }), password)
            XCTAssertTrue(password.allSatisfy { $0.isLowercase || $0.isNumber || "!@".contains($0) }, password)
        }
        XCTAssertEqual(VaultPasswordGenerator.generate(rules: nil, fieldMaxLength: 8, random: random)?.count, 8)
        let longest = VaultPasswordGenerator.maximumLength
        XCTAssertEqual(VaultPasswordGenerator.generate(rules: nil, fieldMinLength: .max, random: random)?.count, longest)
        XCTAssertEqual(VaultPasswordGenerator.generate(rules: PasswordRules("minlength: 999999999"), random: random)?.count, longest)
        XCTAssertNil(PasswordRules("not a rule"))
        XCTAssertNil(VaultPasswordGenerator.generate(rules: nil, random: { _ in nil }))

        let bytes: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0, 0, 0, 5] + Array(repeating: 0, count: 248)
        var draw = UnbiasedDraw(random: { count in Array(bytes.prefix(count)) })
        XCTAssertEqual(draw.index(below: 3), 2)

        let saved = VaultItem(name: "GitHub", sites: ["github.com"], username: "ada")
        let repository = InMemoryVaultRepository(items: [saved])
        let center = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([saved.id: VaultSecret(password: "correct horse")]),
            repository: repository, hmac: MacVault.hmac, isAllowedBuild: true, defaults: .vaultTests()))
        let beside = try await center.presaveMadePassword("made-1", origin: "https://github.com", username: "ada")
        XCTAssertEqual(beside.username, "")
        let original = await center.secret(of: saved.id)
        XCTAssertEqual(original?.password, "correct horse")
        let again = try await center.presaveMadePassword("made-2", origin: "https://github.com", username: "ada", into: beside.id)
        XCTAssertEqual(again.id, beside.id)
        XCTAssertEqual(center.items.count, 2)
        let generated = await center.secret(of: beside.id)
        XCTAssertEqual(generated?.previousPasswords?.map(\.password), ["made-1"])

        let stored = await center.secret(of: saved.id)
        var updated = try XCTUnwrap(stored)
        updated.password = "made-2"
        try await center.save(saved, secret: updated)
        let replaced = await center.secret(of: saved.id)
        XCTAssertEqual(replaced?.previousPasswords?.map(\.password), ["correct horse"])

        let request = { (name: String?, framedBy: [String]) in
            var request = VaultFillRequest(sessionID: UUID(), itemName: name, kind: .newPassword, origin: "https://github.com")
            request.framedBy = framedBy
            return request
        }
        let sameUser = await center.authorizeNewPassword(request(nil, []), username: "ada")
        let sameName = await center.authorizeNewPassword(request("GitHub", []), username: "")
        let newAccount = await center.authorizeNewPassword(request(nil, []), username: "grace")
        guard case .failure = sameUser, case .failure = sameName, case .success(.always) = newAccount else {
            return XCTFail("an agent's new password went over a saved one, or not into a new account")
        }
        let sameSite = await center.authorizeNewPassword(request(nil, ["https://www.github.com"]), username: "grace")
        let foreignPage = await center.authorizeNewPassword(request(nil, ["https://www.example.com"]), username: "grace")
        guard case .success = sameSite, case .failure = foreignPage else {
            return XCTFail("a new password in a frame went by another rule than the frame's site around it")
        }

        async let firstDelete: Void = center.deleteMadePassword(beside.id, origin: "https://github.com", "The page took nothing.")
        async let secondDelete: Void = center.deleteMadePassword(beside.id, origin: "https://github.com", "The page took nothing.")
        _ = try await (firstDelete, secondDelete)
        XCTAssertEqual(repository.uses.filter { $0.itemID == beside.id }.map(\.outcome), [.saved, .saved, .deleted])
        XCTAssertFalse(repository.uses.contains { use in ["made-1", "made-2"].contains { (use.reason ?? "").contains($0) } })
        XCTAssertTrue(center.uses(of: beside.id).isEmpty)

        let cdp = ScriptedCDP()
        cdp.responders["Page.getFrameTree"] = { _ in
            .object(["frameTree": .object(["frame": .object(["id": .string("F"), "loaderId": .string("L"),
                                                             "securityOrigin": .string("https://github.com")])])])
        }
        let frame = VaultFillFrame(frame: VaultFrame(id: "F", parentID: nil, loaderID: "L", origin: "https://github.com",
                                                     url: "https://github.com/", session: nil), framedBy: [], pageLoaderID: "L")
        let answers: [(JSONValue?, VaultPageScripts.NewPasswordFill, Int)] = [
            (ScriptedCDP.value(.object(["kinds": .array([.string("new_password")])])), .filled, 1),
            (ScriptedCDP.value(.object(["error": .string("moved")])), .nothing, 0),
            (nil, .unanswered, 1)
        ]
        for (answer, expected, recorded) in answers {
            cdp.responders["Runtime.callFunctionOn"] = { _ in
                guard let answer else { throw BrowserDevToolsError.timedOut("Runtime.callFunctionOn") }
                return answer
            }
            let fills = BrowserVaultFills()
            let result = await VaultPageScripts.fillNewPassword(cdp, frame: frame, fills: fills, into: "field", password: "made-3")
            XCTAssertEqual(result, expected)
            XCTAssertEqual(fills.fills.count, recorded, "\(expected)")
        }
    }

    func testAnItemsFileThisBuildCannotReadIsKeptAsideAndAFailedSaveIsTold() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-vault-file-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let failures = StateFileFailures.shared
        failures.isOn = true
        defer {
            failures.isOn = false
            failures.reset()
        }
        let folder = root.appending(path: "vault", directoryHint: .isDirectory)
        let file = folder.appending(path: "items.json")
        let repository = FileVaultRepository(directory: folder)
        let created = Date(timeIntervalSince1970: 1_792_000_000)
        let saved = VaultItem(name: "GitHub", sites: ["github.com"], username: "ada", policy: .everyTime, createdAt: created)
        repository.saveItems([saved])
        XCTAssertEqual(repository.loadItems(), [saved])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)

        let later = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"everyTime\"", with: "\"onlyAtNight\"")
        try Data(later.utf8).write(to: file)
        XCTAssertTrue(repository.loadItems().isEmpty)
        XCTAssertTrue(repository.loadItems().isEmpty)
        repository.saveItems([VaultItem(name: "Vercel", sites: [], username: "ada@example.test", createdAt: created)])
        XCTAssertEqual(repository.loadItems().map(\.name), ["Vercel"])
        let aside = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("items-unreadable-") }
        XCTAssertEqual(aside.count, 1, "Kept once, however often it was read")
        XCTAssertEqual(try String(contentsOf: folder.appending(path: try XCTUnwrap(aside.first)), encoding: .utf8), later)
        try await waitUntil { failures.partlyUnreadable.contains(file) }
        XCTAssertEqual(failures.notice?.contains("/vault/items.json"), true)

        let blocker = root.appending(path: "blocked")
        try Data().write(to: blocker)
        let blocked = FileVaultRepository(directory: blocker.appending(path: "vault", directoryHint: .isDirectory))
        let blockedFile = blocker.appending(path: "vault/items.json")
        blocked.saveItems([saved])
        try await waitUntil { failures.unsaved.contains(blockedFile) }
        XCTAssertEqual(failures.notice?.contains("blocked/vault/items.json"), true)
        try FileManager.default.removeItem(at: blocker)
        blocked.saveItems([saved])
        try await waitUntil { !failures.unsaved.contains(blockedFile) }
        XCTAssertEqual(blocked.loadItems(), [saved])
    }

    @MainActor
    func testThePersonsPasskeyIsArmedOnlyForTheConfirmedPageAndOneAtATime() async {
        let passkey = VaultPasskey(credentialID: "Y3JlZA==", relyingPartyID: "northwind.test", userHandle: "dXNlcg==",
                                   privateKey: "a2V5", signCount: 3)
        let cdp = ScriptedCDP()
        var made = 0
        cdp.responders["WebAuthn.addVirtualAuthenticator"] = { _ in
            made += 1
            return .object(["authenticatorId": .string("auth-\(made)")])
        }
        let signIn = VaultPersonPasskeySignIn()
        var outcomes: [VaultPersonPasskeySignIn.Outcome] = []
        var armed = 0
        func arm(currentOrigin: String) {
            signIn.arm(passkey, origin: "https://app.northwind.test", on: cdp, window: .seconds(30), timeout: .seconds(1),
                       currentOrigin: { currentOrigin }, isLive: { true }, onArmed: { armed += 1 },
                       done: { outcomes.append($0) })
        }

        arm(currentOrigin: "https://evil.test")
        await signIn.settled()
        XCTAssertEqual(outcomes, [.stopped])
        XCTAssertFalse(cdp.methods.contains("WebAuthn.addVirtualAuthenticator"))

        arm(currentOrigin: "https://app.northwind.test/sign-in")
        while armed < 1 { await Task.yield() }
        signIn.pageMoved(to: "https://app.northwind.test/next")
        XCTAssertNotNil(signIn.origin)
        signIn.pageMoved(to: "https://elsewhere.test/")
        await signIn.settled()
        XCTAssertNil(signIn.origin)
        XCTAssertEqual(outcomes.last, .stopped)
        XCTAssertEqual(cdp.params(of: "WebAuthn.removeVirtualAuthenticator").last?["authenticatorId"], .string("auth-1"))

        cdp.sent = []
        arm(currentOrigin: "https://app.northwind.test")
        while armed < 2 { await Task.yield() }
        arm(currentOrigin: "https://app.northwind.test")
        while armed < 3 { await Task.yield() }
        let methods = cdp.methods
        let removed = methods.firstIndex(of: "WebAuthn.removeVirtualAuthenticator") ?? .max
        let disabled = methods.firstIndex(of: "WebAuthn.disable") ?? .max
        let secondMade = methods.lastIndex(of: "WebAuthn.addVirtualAuthenticator") ?? -1
        XCTAssertLessThan(removed, secondMade, "\(methods)")
        XCTAssertLessThan(disabled, secondMade, "\(methods)")
        signIn.disarm()
        await signIn.settled()
        XCTAssertEqual(cdp.params(of: "WebAuthn.removeVirtualAuthenticator").last?["authenticatorId"], .string("auth-3"))
    }

    @MainActor
    func testAnAuthenticatorLeavesTheBrowsersOwnPasskeysOnlyWhenNoneIsAttached() async throws {
        let cdp = ScriptedCDP()
        var made = 0
        cdp.responders["WebAuthn.addVirtualAuthenticator"] = { _ in
            made += 1
            return made == 3 ? .object([:]) : .object(["authenticatorId": .string("auth-\(made)")])
        }
        let first = try await VaultPasskeyAuthenticator.attach(cdp, timeout: .seconds(1))
        let second = try await VaultPasskeyAuthenticator.attach(cdp, timeout: .seconds(1))
        await VaultPasskeyAuthenticator.detach(cdp, first, timeout: .seconds(1))
        XCTAssertFalse(cdp.methods.contains("WebAuthn.disable"))
        await VaultPasskeyAuthenticator.detach(cdp, second, timeout: .seconds(1))
        XCTAssertEqual(cdp.methods.last, "WebAuthn.disable")
        cdp.sent = []
        let third = try? await VaultPasskeyAuthenticator.attach(cdp, timeout: .seconds(1))
        XCTAssertNil(third)
        XCTAssertEqual(cdp.methods.last, "WebAuthn.disable")
    }

    func testAnAddressChoosesOnlyTheCountryItNames() throws {
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail(error?.toString() ?? "JS exception") }
        context.evaluateScript(VaultPageScripts.walletFieldTests + "\n" + VaultPageScripts.walletChoices + """

            function pick(kind, wanted, pairs, languages) {
              const options = pairs.map(p => ({ value: p[0], text: p[1] }));
              const option = options[walletOption(kind, wanted, options, languages || ['en-US'])];
              return option ? option.value : 'none';
            }
            const world = [['', 'Select'], ['ES', 'Spain'], ['OM', 'Oman'], ['NA', 'Namibia'], ['CN', 'China'],
              ['GB', 'United Kingdom of Great Britain'], ['US', 'United States of America'],
              ['UM', 'United States Minor Outlying Islands'], ['KR', 'Korea, Republic of']];
            """)
        for (script, expected) in [
            ("pick('country', 'United States', world)", "US"), ("pick('country', 'United Kingdom', world)", "GB"),
            ("pick('country', 'Ghana', [['NA', '나미비아'], ['GH', '가나']], ['ko'])", "GH"),
            ("pick('country', 'KR', [['1', 'Spain'], ['2', 'South Korea']])", "2"),
            ("pick('country', 'Niger', [['1', 'Nigeria']])", "none"),
            ("pick('country', '223', [['223', 'Uruguay']])", "none"),
            ("pick('country', 'Korea', [['1', 'Korea (North)'], ['2', 'South Korea']])", "none"),
            ("pick('country', 'United States', [['1', 'United States (US)'], ['2', 'United Kingdom']])", "1"),
            ("pick('address-level1', 'Gyeonggi', [['1', 'Gangwon-do'], ['2', 'Gyeonggi-do']])", "2"),
            ("pick('address-level1', 'California', [['IA', 'IA'], ['CA', 'CA']])", "none"),
            ("pick('address-level1', 'MO', [['1', 'Montana'], ['2', 'Missouri']])", "none"),
            ("pick('address-level1', '서울', [['11', '서울특별시'], ['26', '부산광역시']])", "11"),
            ("pick('cc-exp-month', '07', [['6', '6월'], ['7', '7월']])", "7"),
            ("pick('cc-exp-month', '07', [['0', 'January'], ['6', 'July'], ['7', 'August']])", "6"),
            ("pick('cc-exp-month', '07', [['0', 'Month'], ['6', 'June'], ['7', 'July'], ['12', 'December']])", "7"),
            ("pick('cc-exp-year', '2031', [['30', '30'], ['31', '31']])", "31"),
            ("walletExpiry('12/34', '2034', 7, 'MM / YY')", "12 / 34"),
            ("walletExpiry('12/34', '2034', 7, 'MM/YYYY')", "12/2034"),
            ("walletExpiry('12/34', '2034', 7, '')", "12/2034"), ("walletExpiry('12/34', '2034', 4, 'MM / YY')", "1234"),
            ("walletExpiry('12/34', '2034', 5, '')", "12/34"),
            ("walletParts('378282246310005', [4, 4, 4, 4]).join('-')", "3782-8224-6310-005"),
            ("String(walletParts('4242424242424242', [4]))", "null")
        ] {
            XCTAssertEqual(context.evaluateScript(script)?.toString(), expected, script)
        }
    }

    func testBestUsernameFieldExtraction() async throws {
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, ex in XCTFail(ex?.toString() ?? "JS exception") }

        context.evaluateScript("""
            function Element() {}
            Element.prototype.checkVisibility = function() { return true; };
            function HTMLInputElement() {}
            HTMLInputElement.prototype = Object.create(Element.prototype);
            HTMLInputElement.prototype.constructor = HTMLInputElement;
            function HTMLSelectElement() {}
            HTMLSelectElement.prototype = Object.create(Element.prototype);
            function HTMLTextAreaElement() {}
            HTMLTextAreaElement.prototype = Object.create(Element.prototype);
            var document = {
              querySelectorAll: () => [],
              getElementById: () => null,
              body: { innerText: '' },
              documentElement: {}
            };
            var window = { __yardletWasPassword: { has: () => false, add: () => {}, delete: () => false } };
            var getComputedStyle = () => ({ visibility: 'visible', display: 'block', opacity: '1' });
            function makeInput(props) {
              var el = Object.create(HTMLInputElement.prototype);
              el.type = props.type || 'text';
              el.name = props.name || '';
              el.id = props.id || '';
              el.value = props.value || '';
              el.placeholder = props.placeholder || '';
              el.disabled = false;
              el.readOnly = false;
              el.inputMode = props.inputMode || '';
              el.maxLength = props.maxLength || -1;
              el.minLength = props.minLength || -1;
              el.form = null;
              el.labels = [];
              el.getAttribute = function(a) {
                if (a === 'autocomplete') return props.autocomplete || '';
                if (a === 'aria-label') return props.ariaLabel || '';
                if (a === 'aria-labelledby') return '';
                if (a === 'role') return props.role || '';
                if (a === 'name') return el.name;
                if (a === 'passwordrules') return '';
                return null;
              };
              el.getBoundingClientRect = function() {
                return props.hidden ? { width: 0, height: 0 } : { width: 200, height: 30, top: 0, left: 0, bottom: 30, right: 200 };
              };
              el.closest = function() { return null; };
              el.isConnected = true;
              el.parentElement = null;
              el.textContent = '';
              return el;
            }
            """)

        let scripts = VaultPageScripts.newPasswordTests
            + "\n" + VaultPageScripts.usernameExtractionHelper

        context.evaluateScript(scripts)
        XCTAssertNil(context.exception, "Loading scripts: \(context.exception?.toString() ?? "")")

        context.evaluateScript("""
            function testForm(inputs) {
              var fields = inputs.map(makeInput);
              var passIdx = -1;
              for (var i = fields.length - 1; i >= 0; i--) {
                if (fields[i].type === 'password') { passIdx = i; break; }
              }
              var result = bestUsernameField(fields, passIdx);
              return result ? result.name : null;
            }
            """)
        XCTAssertNil(context.exception, "testForm helper: \(context.exception?.toString() ?? "")")

        let test = { (inputs: [[String: Any]], expected: String?, label: String) in
            let arr = context.objectForKeyedSubscript("testForm")
            let result = arr?.call(withArguments: [inputs])
            if let expected {
                XCTAssertEqual(result?.toString(), expected, label)
            } else {
                XCTAssertTrue(result?.isNull == true || result?.toString() == "null"
                    || result?.isUndefined == true, "\(label): expected null, got \(result?.toString() ?? "?")")
            }
        }

        test([["type": "email", "name": "email", "value": "ada@test.com"],
              ["type": "password", "name": "pw", "value": "pass"]], "email", "email login")

        test([["type": "text", "name": "user", "autocomplete": "email", "value": "ada@test.com"],
              ["type": "password", "name": "pw", "value": "pass"]], "user", "autocomplete email login")

        test([["type": "text", "name": "accountName", "value": "ada"],
              ["type": "password", "name": "pw", "value": "pass"]], "accountName", "account name login")

        test([["type": "email", "name": "email", "value": "ada@test.com"],
              ["type": "text", "name": "full_name", "autocomplete": "name", "value": "Ada"],
              ["type": "tel", "name": "phone", "autocomplete": "tel", "value": "010-0000-0000"],
              ["type": "text", "name": "otp_code", "autocomplete": "one-time-code", "value": "123456"],
              ["type": "password", "name": "pw", "value": "pass"]], "email", "sign-up email over otp and phone")

        test([["type": "email", "name": "email_field", "ariaLabel": "이메일", "value": "ada@test.com"],
              ["type": "text", "name": "name_field", "autocomplete": "name", "ariaLabel": "이름", "value": "에이다"],
              ["type": "tel", "name": "phone_field", "autocomplete": "tel", "ariaLabel": "휴대폰", "value": "010-0000-0000"],
              ["type": "text", "name": "code_field", "ariaLabel": "인증번호", "value": "998877"],
              ["type": "password", "name": "pw", "value": "pass"]], "email_field", "Korean sign-up")

        test([["type": "text", "name": "nickname", "value": "nicky"],
              ["type": "email", "name": "email", "value": "ada@test.com"],
              ["type": "password", "name": "pw", "value": "pass"]], "email", "email preferred over nickname")

        test([["type": "search", "name": "search", "value": "find something", "role": "searchbox"],
              ["type": "text", "name": "verification_code", "autocomplete": "one-time-code", "value": "123456"],
              ["type": "password", "name": "pw", "value": "newpass"]], nil, "password reset skips search and otp")

        test([["type": "hidden", "name": "saved_user", "autocomplete": "username", "value": "ada@test.com", "hidden": true],
              ["type": "password", "name": "pw", "value": "pass"]], "saved_user", "hidden autocomplete=username")

        test([["type": "text", "name": "login_field", "value": "ada"],
              ["type": "password", "name": "pw", "value": "pass"]], "login_field", "single text field fallback")
    }
}

extension UserDefaults {
    static func vaultTests() -> UserDefaults {
        UserDefaults(suiteName: testDefaultsSuite("yardlet.vault.tests"))!
    }
}
