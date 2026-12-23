import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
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
