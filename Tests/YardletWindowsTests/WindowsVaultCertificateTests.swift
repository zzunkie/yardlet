import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class WindowsVaultCertificateTests: XCTestCase {
    private let page = CertifiedPage()
    private let wait = Duration.milliseconds(200)

    func testTheMarkedOriginIsNoSitesOrigin() {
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
    }

    func testAPageLetThroughInSpiteOfItsCertificateHasNoSite() async throws {
        let trusted = try await VaultPageScripts.mainFrame(page, timeout: wait)
        XCTAssertEqual(trusted.origin, "https://example.com")
        page.state = CertifiedPage.certificate(error: "net::ERR_CERT_AUTHORITY_INVALID")
        let untrusted = try await VaultPageScripts.mainFrame(page, timeout: wait)
        XCTAssertTrue(VaultSite.isUntrusted(untrusted.origin))
        XCTAssertEqual(untrusted.loaderID, "first")
        page.state = CertifiedPage.certificate()
        let again = try await VaultPageScripts.mainFrame(page, timeout: wait)
        XCTAssertEqual(again.origin, "https://example.com", "read anew each time")
    }

    func testAStateThatCannotBeReadIsNotTrusted() async {
        for state in [nil, JSONValue.object(["visibleSecurityState": .object(["securityState": .string("neutral")])])] {
            page.state = state
            let main = try? await VaultPageScripts.mainFrame(page, timeout: wait)
            let frames = try? await VaultPageScripts.frames(page, timeout: wait)
            XCTAssertNil(main)
            XCTAssertNil(frames)
            let shown = try? await VaultPageScripts.shownFrame(page, timeout: wait)
            XCTAssertEqual(shown?.loaderID, "first", "a document that holds a secret is still noted")
            let places = try? await VaultPageScripts.shownPlaces(page, timeout: wait)
            XCTAssertEqual(places?.count, 1, "and its frames are still searched for one")
        }
    }

    func testALocalServerIsNotAskedForItsCertificate() async throws {
        page.state = CertifiedPage.certificate(error: "net::ERR_CERT_AUTHORITY_INVALID")
        for origin in ["https://localhost:3000", "https://127.0.0.1:8443", "https://[::1]:8443", "http://localhost:3000"] {
            page.origin = origin
            let main = try await VaultPageScripts.mainFrame(page, timeout: wait)
            XCTAssertTrue(VaultSite.matches(origin, origin: main.origin), origin)
        }
        XCTAssertFalse(page.methods.contains("Security.enable"))
    }

    func testANavigationWhileReadingReadsTheNewDocument() async throws {
        page.state = CertifiedPage.certificate(error: "net::ERR_CERT_DATE_INVALID")
        page.movesOnce = "https://example.org"
        let main = try await VaultPageScripts.mainFrame(page, timeout: wait)
        XCTAssertEqual(main.loaderID, "second")
        XCTAssertEqual(main.origin, "https://example.org")
    }

    func testFramesOfSuchAPageTakeNoFill() async throws {
        page.child = "https://example.com"
        func fillable() async throws -> [Bool] {
            VaultPageScripts.fillFrames(of: try await VaultPageScripts.frames(page, timeout: wait), sites: ["example.com"]).map(\.isMain)
        }
        let trusted = try await fillable()
        XCTAssertEqual(trusted, [true, false])
        page.state = CertifiedPage.certificate(error: "net::ERR_CERT_AUTHORITY_INVALID")
        let untrusted = try await fillable()
        XCTAssertEqual(untrusted, [true])
        page.state = CertifiedPage.certificate(issues: ["ran-content-with-cert-error"])
        let frames = try await VaultPageScripts.frames(page, timeout: wait)
        XCTAssertEqual(frames.map { VaultSite.isUntrusted($0.origin) }, [false, true])
    }

    func testAnAgentGetsNoPasskeyThereAndIsToldWhy() async throws {
        let suite = "yardlet-certificate-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let passkey = VaultPasskey(credentialID: "Y3JlZA==", relyingPartyID: "example.com", userHandle: "dXNlcg==",
                                   privateKey: "a2V5", signCount: 1)
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil })
        let vault = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac,
            isAllowedBuild: true, confirm: { _ in true }, defaults: defaults))
        try await vault.save(VaultItem(name: "Example", sites: ["example.com"], username: "ada", policy: .always),
                             secret: VaultSecret(passkey: passkey))
        tools.vault = vault
        let tab = BrowserAgentPage(cdp: page, tabID: 4)
        func ask() async -> AgentToolResult {
            await tools.run(VaultToolCatalog.fillCredential, .object(["kind": .string("passkey")]), on: tab, sessionID: UUID())
        }
        page.state = CertifiedPage.certificate(error: "net::ERR_CERT_AUTHORITY_INVALID")
        let untrusted = await ask()
        XCTAssertTrue(untrusted.isError)
        XCTAssertTrue("\(untrusted.content)".contains("is not trusted"), "\(untrusted.content)")
        page.state = nil
        let unread = await ask()
        XCTAssertTrue(unread.isError)
        XCTAssertTrue("\(unread.content)".contains("could not check the page"), "\(unread.content)")
        XCTAssertFalse(page.methods.contains("WebAuthn.addVirtualAuthenticator"))
    }
}

@MainActor
private final class CertifiedPage: BrowserAgentCDP {
    var eventLog: [(method: String, params: JSONValue)] = []
    var mainFrameID: String?
    var origin = "https://example.com"
    var child: String?
    var state: JSONValue? = certificate()
    var movesOnce: String?
    private(set) var methods: [String] = []
    private var loader = "first"

    static func certificate(error: String? = nil, issues: [String] = []) -> JSONValue {
        .object(["visibleSecurityState": .object([
            "certificateSecurityState": .object(error.map { ["certificateNetworkError": .string($0)] } ?? [:]),
            "securityStateIssueIds": .array(issues.map(JSONValue.string))
        ])])
    }

    private func frame(_ id: String, _ origin: String, parent: String? = nil) -> [String: JSONValue] {
        var frame: [String: JSONValue] = ["id": .string(id), "loaderId": .string(loader), "url": .string(origin + "/"),
                                          "securityOrigin": .string(origin)]
        if let parent { frame["parentId"] = .string(parent) }
        return frame
    }

    func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        methods.append(method)
        switch method {
        case "Page.getFrameTree":
            let children = child.map { [JSONValue.object(["frame": .object(frame("child", $0, parent: "main"))])] } ?? []
            return .object(["frameTree": .object(["frame": .object(frame("main", origin)), "childFrames": .array(children)])])
        case "Security.enable":
            if let state { eventLog.append((VaultPageCertificate.event, state)) }
            if let next = movesOnce {
                movesOnce = nil
                (origin, loader, state) = (next, "second", Self.certificate())
                eventLog.append(("Page.frameNavigated", .object(["frame": .object(frame("main", next))])))
            }
            return .object([:])
        default:
            return .object([:])
        }
    }
}
