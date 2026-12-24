import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsConnectorSetupTests: XCTestCase {
    private struct Unreachable: ConnectorHTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
    }

    private func center(_ records: [ConnectorRecord] = [], googleClient: String? = nil,
                        microsoftApp: MicrosoftOAuth.App? = nil) -> ConnectorCenter {
        ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(records: records, googleAppClientID: googleClient, microsoftApp: microsoftApp),
            credentials: InMemoryConnectorCredentialStore(), http: Unreachable(), userAgent: nil,
            sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1"))
    }

    private func record(_ service: LocalConnectorService, account: String?, status: ConnectorRecord.Status,
                        clientID: String? = nil) throws -> ConnectorRecord {
        var record = ConnectorRecord(name: service.name, slug: service.slugBase,
                                     serverURL: try XCTUnwrap(URL(string: "https://example.com/\(service.rawValue)")),
                                     authorization: .oauth, status: status, presetID: service.presetID, localService: service,
                                     account: account)
        record.googleOAuthClientID = clientID
        return record
    }

    func testAnAnalyticsPropertyIsNamedByPlainDigits() async throws {
        let session = OAuthAPISession(id: UUID(), credentials: InMemoryConnectorCredentialStore(), http: Unreachable(),
                                      now: { Date() })
        let google = GoogleREST(base: try XCTUnwrap(URL(string: "https://example.invalid/v1beta")), session: session)
        let runner = GoogleAnalyticsToolRunner(admin: google, data: google)
        for id in ["１２３", "properties/٣", "½", ""] {
            let result = try await runner.call(GoogleAnalyticsToolCatalog.getPropertyDetails, .object(["property_id": .string(id)]))
            XCTAssertTrue(result.isError, id)
        }
    }

    func testAnAppStoreConnectKeySignsOnWindows() throws {
        let key = P256.Signing.PrivateKey()
        let signer = AppStoreConnectSigner()
        XCTAssertTrue(signer.isPrivateKey(key.pemRepresentation))
        XCTAssertFalse(signer.isPrivateKey("-----BEGIN PRIVATE KEY-----\nnot a key\n"))
        let message = Data("header.payload".utf8)
        let signature = try signer.sign(message, withPrivateKey: key.pemRepresentation)
        XCTAssertEqual(signature.count, 64)
        XCTAssertTrue(key.publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: signature), for: message))
    }

    func testAKeyFileThatIsGoneIsNamedAsSuch() async {
        let file = FileManager.default.temporaryDirectory.appending(path: "AuthKey_\(UUID().uuidString).p8")
        do {
            try await center().connectAppStoreConnect(keyFile: file, keyID: "2X9R4HXF34", issuerID: nil)
            XCTFail("A missing file can't connect")
        } catch {
            XCTAssertEqual(error as? ConnectorSetupProblem, .unreadableKeyFile)
        }
    }

    func testTheFormForAHostSendsOnlyWhatItsSignInUses() throws {
        var form = RemoteConnectorForm()
        XCTAssertFalse(form.canConnect(existingID: nil))
        form.selectedID = RemoteConnectorForm.customID
        form.address = " https://mcp.example.com/mcp "
        XCTAssertTrue(form.canConnect(existingID: nil) && form.mayOpenBrowser)
        form.auth = .token
        XCTAssertFalse(form.canConnect(existingID: nil))
        form.token = "secret\n"
        form.clientID = "left from another choice"
        XCTAssertTrue(form.canConnect(existingID: nil))
        XCTAssertFalse(form.mayOpenBrowser)
        let draft = try XCTUnwrap(form.draft(existingID: nil))
        XCTAssertEqual(draft.serverURL, "https://mcp.example.com/mcp")
        XCTAssertEqual(draft.token, "secret")
        XCTAssertNil(draft.presetID)
        XCTAssertNil(draft.clientID)
        form.clearCredentials()
        XCTAssertNil(form.draft(existingID: "kept"))
        XCTAssertTrue(form.canConnect(existingID: "kept"))
        form.address = "https://user:word@mcp.example.com"
        form.token = "secret"
        XCTAssertFalse(form.canConnect(existingID: nil))
    }

    func testTheFormForAHostLeavesOutWhatIsSetUpThere() {
        let offered = RemoteConnectorForm.presets(matching: "")
        XCTAssertTrue(offered.contains { $0.signIn == .googleAccount } && offered.contains { $0.id == "github" })
        XCTAssertFalse(offered.contains { [.macPermission, .localApp, .mailPassword, .appStoreConnectKey].contains($0.signIn) })
        var google = RemoteConnectorForm(presetID: "gmail")
        XCTAssertTrue(google.canConnect(existingID: nil) && google.showsClient && google.offersPersonalMode)
        google.clientSecret = "secret"
        XCTAssertFalse(google.canConnect(existingID: nil))
    }

    func testAHostsConnectorOffersOnlyWhatTheHostListed() throws {
        let center = center()
        let id = UUID(), program = UUID()
        var linear = RemoteConnectorInfo(id: id.uuidString, name: "Linear", slug: "linear", status: "connected",
                                         authorization: "oauth")
        linear.actions = [RemoteConnectorAction.disconnect.rawValue, RemoteConnectorAction.remove.rawValue]
        var notes = RemoteConnectorInfo(id: program.uuidString, name: "Notes", slug: "notes", status: "connected",
                                        authorization: "none")
        notes.programSummary = "notes"
        center.applyRemoteConnectors([linear, notes], cannotRead: false, xcodeDescription: nil)
        let records = Dictionary(uniqueKeysWithValues: center.connectors.map { ($0.id, $0) })
        let first = try XCTUnwrap(records[id]), second = try XCTUnwrap(records[program])
        XCTAssertEqual(ConnectorSettingsProjection.remoteMenu(first, in: center, canReconnect: true),
                       [.reconnect, .disconnect, .remove])
        XCTAssertEqual(ConnectorSettingsProjection.remoteMenu(first, in: center, canReconnect: false), [.disconnect, .remove])
        XCTAssertEqual(ConnectorSettingsProjection.remoteMenu(second, in: center, canReconnect: true), [])
        XCTAssertFalse(ConnectorSettingsProjection.signsInRemotely(second))
    }

    func testStepsKeepWhichOnesWereOpened() {
        let opened = ConnectorSetupProgress.marked(.slackCreate, in: "")
        XCTAssertEqual(ConnectorSetupProgress.decode(opened), [.slackCreate])
        XCTAssertEqual(ConnectorSetupProgress.marked(.slackCreate, in: opened), opened)
        XCTAssertEqual(ConnectorSetupProgress.decode(ConnectorSetupProgress.toggled(.zoomCreate, in: opened)),
                       [.slackCreate, .zoomCreate])
        XCTAssertEqual(ConnectorSetupProgress.toggled(.slackCreate, in: opened), "")
        XCTAssertEqual(ConnectorSetupProgress.decode("slackCreate,gone"), [.slackCreate])
    }

    func testAGoogleAccountWithoutAClientAsksForOne() throws {
        let center = center([try record(.gmail, account: "a@example.com", status: .signInRequired)])
        let row = ServiceAccountRow(try XCTUnwrap(center.accounts(.google).first), in: center)
        XCTAssertEqual(row.action, .reconnect)
        XCTAssertTrue(row.needsClient)
        XCTAssertFalse(row.canReconnect)
        XCTAssertEqual(row.chips.filter(\.isOn).map(\.service), [.gmail])
        XCTAssertEqual(row.chips.filter(\.canPress).map(\.service), [.gmail], "The others wait for a client")
    }

    func testAnAccountWithItsClientOffersEveryService() throws {
        let client = "123-abc.apps.googleusercontent.com"
        let center = center([try record(.gmail, account: "a@example.com", status: .connected, clientID: client)])
        let row = ServiceAccountRow(try XCTUnwrap(center.accounts(.google).first), in: center)
        XCTAssertNil(row.action)
        XCTAssertNil(row.busyWord)
        XCTAssertTrue(row.canReconnect)
        XCTAssertEqual(row.chips.filter(\.canPress).count, LocalConnectorService.google.count)
    }

    func testAMicrosoftAccountNotSignedInYetOffersToConnect() throws {
        let app = MicrosoftOAuth.App(clientID: "11111111-2222-3333-4444-555555555555", tenant: nil)
        let center = center([try record(.outlookMail, account: nil, status: .signInRequired)], microsoftApp: app)
        let row = ServiceAccountRow(try XCTUnwrap(center.accounts(.microsoft).first), in: center)
        XCTAssertEqual(row.action, .connect)
        XCTAssertFalse(row.needsClient)
        XCTAssertEqual(row.title, L10n.string("Not signed in yet"))
        XCTAssertEqual(row.name, L10n.string("Microsoft account"))
    }

    func testEveryServiceWithStepsHasAPage() throws {
        for id in ["gmail", "google-ads", "outlook-mail", "microsoft-teams", "slack", "zoom-meetings", "app-store-connect",
                   "imap-mail"] {
            XCTAssertTrue(ConnectorAddDialog.hasPage(try XCTUnwrap(ConnectorPreset.preset(id: id))), id)
        }
        for id in ["github", "browserbase"] {
            XCTAssertFalse(ConnectorAddDialog.hasPage(try XCTUnwrap(ConnectorPreset.preset(id: id))), id)
        }
    }

    func testTheWordsNameThisComputerAndNotAKeychain() {
        let words = [AppStoreConnectWords.intro, AppStoreConnectWords.connecting, AppStoreConnectWords.trashAdvice]
            + ConnectorSetupAssistant.zoom(opened: [], products: [], clientEntered: false, connected: false).steps.compactMap(\.detail)
        for word in words {
            XCTAssertFalse(word.localizedCaseInsensitiveContains("keychain") || word.contains("키체인"), word)
        }
    }
}
