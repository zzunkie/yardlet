import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
private final class PasskeyPage: BrowserAgentCDP {
    var eventLog: [(method: String, params: JSONValue)] = []
    var mainFrameID: String?
    var sent: [(method: String, params: [String: JSONValue])] = []
    var refused: Set<String> = []
    var origin = "http://localhost:4173"
    var onSend: [String: @MainActor () -> Void] = [:]
    private var made = 0

    var methods: [String] { sent.map(\.method) }

    func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        sent.append((method, params))
        defer { onSend[method]?() }
        if refused.contains(method) { throw BrowserDevToolsError.notSent(method) }
        switch method {
        case "WebAuthn.addVirtualAuthenticator":
            made += 1
            return .object(["authenticatorId": .string("made-\(made)")])
        case "Page.getFrameTree":
            return .object(["frameTree": .object(["frame": .object([
                "id": .string("main"), "loaderId": .string("first"), "url": .string(origin + "/"), "securityOrigin": .string(origin)
            ])])])
        default:
            return .object([:])
        }
    }

    func tell(_ method: String, key: String, count: Int64, by authenticator: String = "made-1") {
        eventLog.append((method, .object([
            "authenticatorId": .string(authenticator),
            "credential": .object([
                "credentialId": .string("Y3JlZA=="), "rpId": .string("localhost"), "userHandle": .string("dXNlcg=="),
                "userName": .string("ada"), "privateKey": .string(key), "signCount": .integer(count)
            ])
        ])))
    }
}

@MainActor
final class WindowsPasskeyTests: XCTestCase {
    private let address = "http://localhost:4173/"
    private let key = "bWFkZS11cC1wcml2YXRlLWtleQ=="
    private let page = PasskeyPage()
    private var asked: [String] = []

    private func center(confirms: Bool = true) -> VaultCenter {
        let vault = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac, isAllowedBuild: true,
            confirm: { [weak self] reason in
                self?.asked.append(reason)
                return confirms
            }, defaults: UserDefaults(suiteName: "yardlet-passkey-tests") ?? .yardlet))
        return vault
    }

    private func saved(in vault: VaultCenter) async throws -> VaultItem {
        try await vault.save(VaultItem(name: "Example", sites: ["http://localhost:4173"], username: "ada", policy: .always),
                             secret: VaultSecret(passkey: VaultPasskey(
                                 credentialID: "Y3JlZA==", relyingPartyID: "localhost", userHandle: "dXNlcg==", privateKey: key,
                                 signCount: 1)))
        return try XCTUnwrap(vault.items.first)
    }

    func testAnAuthenticatorThatWasNotMadeLeavesWindowsItsOwnPasskeys() async {
        page.refused = ["WebAuthn.addVirtualAuthenticator"]
        let made = try? await VaultPasskeyAuthenticator.attach(page, timeout: .seconds(1))
        XCTAssertNil(made)
        XCTAssertEqual(page.methods.last, "WebAuthn.disable")
    }

    func testOneAuthenticatorLeavingDoesNotTakeAnotherAlong() async throws {
        let first = try await VaultPasskeyAuthenticator.attach(page, timeout: .seconds(1))
        let second = try await VaultPasskeyAuthenticator.attach(page, timeout: .seconds(1))
        await VaultPasskeyAuthenticator.detach(page, first, timeout: .seconds(1))
        XCTAssertFalse(page.methods.contains("WebAuthn.disable"))
        page.refused = ["WebAuthn.removeVirtualAuthenticator"]
        await VaultPasskeyAuthenticator.detach(page, second, timeout: .seconds(1))
        XCTAssertEqual(page.methods.filter { $0 == "WebAuthn.disable" }.count, 1)
    }

    func testAReleasedPageHoldsNoAuthenticatorAnyMore() async throws {
        _ = try await VaultPasskeyAuthenticator.attach(page, timeout: .seconds(1))
        VaultPasskeyAuthenticator.forget(page)
        let next = try await VaultPasskeyAuthenticator.attach(page, timeout: .seconds(1))
        await VaultPasskeyAuthenticator.detach(page, next, timeout: .seconds(1))
        XCTAssertEqual(page.methods.last, "WebAuthn.disable")
    }

    func testANewPasskeyGoesIntoTheVaultAndItsKeyOntoTheMask() async throws {
        let vault = center()
        var noted: [String] = []
        page.onSend["WebAuthn.addVirtualAuthenticator"] = { [page, key] in
            Task { @MainActor in page.tell("WebAuthn.credentialAdded", key: key, count: 1) }
        }
        let outcome = await VaultPasskeyEnrollment.enroll(on: page, pageAddress: address, vault: vault, noteKey: { noted.append($0) })
        XCTAssertEqual(outcome, .saved(itemName: "localhost"))
        XCTAssertEqual(noted, [key])
        let item = try XCTUnwrap(vault.items.first)
        XCTAssertTrue(item.hasPasskey)
        XCTAssertEqual(item.username, "ada")
        let kept = await vault.secret(of: item.id)?.passkey?.privateKey
        XCTAssertEqual(kept, key)
        XCTAssertEqual(page.methods.last, "WebAuthn.disable")
    }

    func testAPasskeyMadeRightBeforeThePageLeftIsStillSaved() async {
        let vault = center()
        var hasLeft = false
        page.onSend["WebAuthn.addVirtualAuthenticator"] = { [page, key] in
            Task { @MainActor in
                page.tell("WebAuthn.credentialAdded", key: key, count: 1)
                hasLeft = true
            }
        }
        let outcome = await VaultPasskeyEnrollment.enroll(on: page, pageAddress: address, vault: vault) { hasLeft }
        XCTAssertEqual(outcome, .saved(itemName: "localhost"))
        XCTAssertTrue(vault.items.first?.hasPasskey == true)
    }

    func testAnotherAuthenticatorsAnswerLeavesThisPasskeyArmed() async throws {
        let vault = center(), item = try await saved(in: vault)
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil })
        tools.vault = vault
        let agentPage = BrowserAgentPage(cdp: page, tabID: 4)
        _ = try await tools.armPasskey(itemName: nil, on: agentPage, sessionID: UUID())
        page.tell("WebAuthn.credentialAsserted", key: key, count: 9, by: "made-2")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNotNil(agentPage.armedPasskey)
        let count = await vault.secret(of: item.id)?.passkey?.signCount
        XCTAssertEqual(count, 1)
        await tools.disarmPasskey(on: agentPage)
    }

    func testAVaultSwitchedOffWhileThePasskeyGoesInTakesItOutAgain() async throws {
        let vault = center()
        _ = try await saved(in: vault)
        defer { vault.isEnabled = true }
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil })
        tools.vault = vault
        page.onSend["WebAuthn.addCredential"] = { vault.isEnabled = false }
        let agentPage = BrowserAgentPage(cdp: page, tabID: 4)
        _ = try await tools.armPasskey(itemName: nil, on: agentPage, sessionID: UUID())
        for _ in 0..<100 where page.methods.last != "WebAuthn.disable" { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(agentPage.armedPasskey)
        XCTAssertEqual(page.methods.last, "WebAuthn.disable")
    }

    func testAStoppedEnrollmentSavesNothingAndDetaches() async {
        let vault = center()
        let outcome = await VaultPasskeyEnrollment.enroll(on: page, pageAddress: address, vault: vault) { true }
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertTrue(vault.items.isEmpty)
        XCTAssertEqual(page.methods.last, "WebAuthn.disable")
    }

    func testAnAgentsPasskeySignsOnceAndItsKeyStaysAway() async throws {
        let vault = center(), item = try await saved(in: vault)
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil })
        tools.vault = vault
        let agentPage = BrowserAgentPage(cdp: page, tabID: 4)
        let result = try await tools.armPasskey(itemName: nil, on: agentPage, sessionID: UUID())
        let words = result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
        XCTAssertTrue(words.contains("Example"))
        XCTAssertFalse(words.contains(key))
        XCTAssertFalse(tools.vaultScrub.scrub("a \(key) b").contains(key))
        XCTAssertNotNil(agentPage.armedPasskey)
        page.tell("WebAuthn.credentialAsserted", key: key, count: 2)
        for _ in 0..<100 where page.methods.last != "WebAuthn.disable" { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(page.methods.last, "WebAuthn.disable")
        XCTAssertNil(agentPage.armedPasskey)
        let count = await vault.secret(of: item.id)?.passkey?.signCount
        XCTAssertEqual(count, 2)
    }

    func testAPasskeyTheBrowserRefusesIsNotLeftBehind() async throws {
        let vault = center()
        _ = try await saved(in: vault)
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil })
        tools.vault = vault
        page.refused = ["WebAuthn.addCredential"]
        let agentPage = BrowserAgentPage(cdp: page, tabID: 4)
        do {
            _ = try await tools.armPasskey(itemName: nil, on: agentPage, sessionID: UUID())
            XCTFail("a refused passkey was armed")
        } catch {
            XCTAssertFalse("\(error)\(error.localizedDescription)".contains(key))
        }
        XCTAssertNil(agentPage.armedPasskey)
        XCTAssertEqual(page.methods.last, "WebAuthn.disable")
    }

    func testOpeningTheVaultIsTheAnswerToThePasskeysQuestion() async throws {
        let vault = center(confirms: false), item = try await saved(in: vault)
        guard case .unavailable = await vault.passkeyForPerson(item, origin: page.origin) else { return XCTFail("not asked") }
        XCTAssertEqual(asked.count, 1)
        guard case .passkey = await vault.passkeyForPerson(item, origin: page.origin, isConfirmed: true) else {
            return XCTFail("asked twice")
        }
        guard case .otherSite = await vault.passkeyForPerson(item, origin: "http://example.test", isConfirmed: true) else {
            return XCTFail("a passkey went to an insecure page")
        }
        XCTAssertEqual(asked.count, 1)
    }

    func testAPasskeyIsMadeOnlyWhileTheSiteAndTheVaultStay() {
        func isSame(_ now: String?, _ start: String) -> Bool {
            BrowserPanelPasskeyRule.isSameSite(now, as: start, suffixes: .bundled)
        }
        XCTAssertTrue(isSame("https://account.example.com/security", "https://www.example.com/"))
        XCTAssertFalse(isSame("https://example.org/", "https://www.example.com/"))
        XCTAssertFalse(isSame("http://www.example.com/", "https://www.example.com/"))
        XCTAssertFalse(isSame(nil, "https://www.example.com/"))
        XCTAssertTrue(isSame(address + "account", address))
        XCTAssertFalse(isSame("http://localhost:9999/", address))
        XCTAssertTrue(BrowserPanelPasskeyRule.keeps(isVaultOn: true, hasItem: true, isCrashed: false, isSameSite: true))
        XCTAssertFalse(BrowserPanelPasskeyRule.keeps(isVaultOn: false, hasItem: true, isCrashed: false, isSameSite: true))
        XCTAssertFalse(BrowserPanelPasskeyRule.keeps(isVaultOn: true, hasItem: false, isCrashed: false, isSameSite: true))
        XCTAssertFalse(BrowserPanelPasskeyRule.keeps(isVaultOn: true, hasItem: true, isCrashed: true, isSameSite: true))
    }

    func testAPageThatDidNotDetachIsAskedAgain() {
        var passkeys = WebPagePasskeys()
        XCTAssertNil(passkeys.answered("WebAuthn.disable", succeeded: false))
        XCTAssertFalse(passkeys.owesDetach)
        _ = passkeys.answered("WebAuthn.enable", succeeded: true)
        XCTAssertEqual(passkeys.answered("WebAuthn.addVirtualAuthenticator", succeeded: true), "passkey authenticator attached")
        XCTAssertEqual(passkeys.answered("WebAuthn.disable", succeeded: false), "passkey authenticator not detached")
        XCTAssertTrue(passkeys.owesDetach)
        XCTAssertEqual(passkeys.answered("WebAuthn.disable", succeeded: true), "passkey authenticator detached")
        XCTAssertFalse(passkeys.owesDetach)
        _ = passkeys.answered("WebAuthn.enable", succeeded: true)
        _ = passkeys.answered("WebAuthn.disable", succeeded: false)
        _ = passkeys.answered("WebAuthn.enable", succeeded: true)
        XCTAssertFalse(passkeys.owesDetach)
    }
}
