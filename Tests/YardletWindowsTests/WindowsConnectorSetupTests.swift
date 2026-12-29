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

    private struct SignedInAgent: OAuthUserAgent {
        struct Loopback: OAuthLoopbackReceiving {
            let redirectURI = URL(filePath: "/callback")
            let state: String

            func callback() async throws -> URL {
                try XCTUnwrap(URL(string: "http://127.0.0.1/callback?code=abc&state=\(state)"))
            }

            func stop() {}
        }

        func startLoopback(port: UInt16?, state: String) async throws -> any OAuthLoopbackReceiving { Loopback(state: state) }
        func open(_ url: URL) async -> Bool { true }
        func confirm(_ confirmation: ConnectorSignInConfirmation) async -> Bool { true }
    }

    private actor SlowServer: ConnectorHTTPTransport {
        private(set) var asked = 0

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            asked += 1
            try? await Task.sleep(for: .seconds(30))
            throw URLError(Task.isCancelled ? .cancelled : .timedOut)
        }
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

    func testARefusalAfterItsPageWasLeftIsStillTold() {
        let late = ConnectorLateWords()
        late.tell("dana@example.org", "refused")
        late.tell("Zoom", "refused")
        late.tell("dana@example.org", "refused")
        XCTAssertEqual(late.words, "Zoom: refused\ndana@example.org: refused")
        late.withdraw("Zoom", "refused")
        XCTAssertEqual(late.words, "dana@example.org: refused")
        late.clear()
        XCTAssertNil(late.words)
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

    func testAnAccountWhoseSignInEndedStaysListedAndAsksNothingOfTheNetwork() async throws {
        var outlook = try record(.outlookMail, account: "dana@example.com", status: .signInRequired)
        outlook.toolsUpdatedAt = Date()
        var plans = try record(.outlookCalendar, account: "dana@example.com", status: .signInRequired)
        plans.toolsUpdatedAt = Date()
        var google = try record(.googleCalendar, account: "kim@example.com", status: .connected)
        google.hasGoogleUISignIn = false
        google.googleUISignInEnded = true
        let never = try record(.outlookMail, account: "new@example.com", status: .signInRequired)
        let center = self.center([outlook, plans, google, never])
        let mail = center.mailAccounts()
        XCTAssertEqual(mail.map(\.0.address), ["dana@example.com"])
        XCTAssertEqual(mail.first?.0.needsSignIn, true)
        XCTAssertEqual(center.calendarAccounts().map(\.0.address), ["dana@example.com", "kim@example.com"])
        XCTAssertEqual(center.calendarAccounts().map(\.0.needsSignIn), [true, true])
        do {
            _ = try await XCTUnwrap(mail.first?.1).inbox(pageToken: nil)
            XCTFail("An ended sign-in reads nothing")
        } catch let failure as MailFailure {
            XCTAssertEqual(failure.kind, .signInRequired)
        }
        center.removeAccount(outlook.credentialID)
        XCTAssertTrue(center.mailAccounts().isEmpty)
    }

    func testAChosenCalendarStaysChosenThroughAnEndedSignIn() async throws {
        let suite = "YardletEndedSignIn-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let choices = [id.uuidString + " work": false]
        defaults.set(choices, forKey: CalendarPreference.choicesKey)
        let calendar = CalendarCenter(defaults: defaults)
        calendar.setEnabled(true)
        let account = CalendarAccount(id: id, provider: .outlook, address: "dana@example.com", needsSignIn: true)
        calendar.setAccounts([(account, SignedOutCalendarTransport())])
        XCTAssertEqual(defaults.dictionary(forKey: CalendarPreference.choicesKey) as? [String: Bool], choices)
        calendar.setAccounts([])
        XCTAssertNil(defaults.dictionary(forKey: CalendarPreference.choicesKey))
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

    func testARefusedZoomProductEndsTheRestAndSaysWhy() async throws {
        let center = center()
        let products = Array(ConnectorSetupAssistant.zoomPresets.prefix(3))
        XCTAssertEqual(products.count, 3)
        do {
            try await center.connectZoom(products, clientID: "client", secret: "secret")
            XCTFail("Nothing answers, so nothing connects")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertEqual(center.zoomConnectors.compactMap(\.presetID), [products[0].id], "The next products aren't tried")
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

    func testASignInCancelledWhileTheServerAnswersLeavesNoAccountBehind() async throws {
        let server = SlowServer()
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(
                records: [], microsoftApp: MicrosoftOAuth.App(clientID: "11111111-2222-3333-4444-555555555555", tenant: nil)),
            credentials: InMemoryConnectorCredentialStore(), http: server, userAgent: SignedInAgent(),
            sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1"))
        let account = try XCTUnwrap(center.addAccount(services: [.outlookMail]))
        for _ in 0..<1_500 {
            guard await server.asked == 0 else { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let asked = await server.asked
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(center.accounts(.microsoft).count, 1)
        center.cancelConnect(account.id)
        await center.waitForConnection(account.id)
        XCTAssertTrue(center.connectors.isEmpty)
    }

    func testConnectingAgainEndsTheWaitingSignInAndStartsAnother() async throws {
        let server = SlowServer()
        let connector = ConnectorRecord(name: "Notes", slug: "notes",
                                        serverURL: try XCTUnwrap(URL(string: "https://notes.example/mcp")),
                                        authorization: .oauth, status: .signInRequired)
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(records: [connector]), credentials: InMemoryConnectorCredentialStore(),
            http: server, userAgent: SignedInAgent(), sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1"))
        func waitForAttempts(_ count: Int) async throws {
            for _ in 0..<1_500 {
                guard await server.asked < count else { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let asked = await server.asked
            XCTAssertEqual(asked, count)
        }
        center.connect(connector.id)
        try await waitForAttempts(1)
        center.reconnect(connector.id)
        try await waitForAttempts(2)
        XCTAssertTrue(center.isConnecting(connector.id))

        center.reconnect(connector.id)
        center.cancelConnect(connector.id)
        await center.waitForConnection(connector.id)
        XCTAssertFalse(center.isConnecting(connector.id))
        let ended = await server.asked
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(center.isConnecting(connector.id))
        let asked = await server.asked
        XCTAssertEqual(asked, ended)
    }

    func testConnectingAgainKeepsAnAccountThatIsNotSignedInYet() async throws {
        let server = SlowServer()
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(
                records: [], microsoftApp: MicrosoftOAuth.App(clientID: "11111111-2222-3333-4444-555555555555", tenant: nil)),
            credentials: InMemoryConnectorCredentialStore(), http: server, userAgent: SignedInAgent(),
            sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1"))
        let account = try XCTUnwrap(center.addAccount(services: [.outlookMail]))
        for attempt in 1...2 {
            if attempt == 2 { center.reconnect(account.id) }
            for _ in 0..<1_500 {
                guard await server.asked < attempt else { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let asked = await server.asked
            XCTAssertEqual(asked, attempt)
            XCTAssertEqual(center.accounts(.microsoft).count, 1)
        }
        center.cancelConnect(account.id)
        await center.waitForConnection(account.id)
        XCTAssertTrue(center.connectors.isEmpty)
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

    func testATileSaysHowFarAServiceIs() throws {
        func tile(_ id: String, in center: ConnectorCenter) throws -> ConnectorSetupTile {
            try XCTUnwrap(ConnectorSetupTile.all(in: center).first { $0.id == id })
        }
        for tile in ConnectorSetupTile.all(in: center()) {
            XCTAssertEqual([tile.status, tile.action], [L10n.string("Not set up"), L10n.string("Set up…")], tile.id)
        }
        let app = "123-abc.apps.googleusercontent.com"
        XCTAssertEqual(try tile("gmail", in: center(googleClient: app)).status, L10n.string("App saved · no account yet"))

        let waiting = try record(.gmail, account: "dana@example.com", status: .signInRequired)
        let gmail = try tile("gmail", in: center([waiting], googleClient: app))
        XCTAssertEqual(gmail.status, L10n.format("%lld Google account", Int64(1)))
        XCTAssertFalse(gmail.isDone)
        let connected = try record(.gmail, account: "dana@example.com", status: .connected)
        let done = try tile("gmail", in: center([connected], googleClient: app))
        XCTAssertEqual([done.isDone, try tile("outlook-mail", in: center([connected], googleClient: app)).isDone], [true, false])
        XCTAssertEqual(done.action, L10n.string("Open"))

        let outlook = try record(.outlookMail, account: "dana@example.com", status: .connected)
        XCTAssertFalse(try tile("outlook-mail", in: center([outlook])).isDone, "Nothing can sign in without the app")
        let microsoft = MicrosoftOAuth.App(clientID: "11111111-2222-3333-4444-555555555555", tenant: nil)
        XCTAssertTrue(try tile("outlook-mail", in: center([outlook], microsoftApp: microsoft)).isDone)
    }

    func testTheWordsNameThisComputerAndNotAKeychain() {
        let words = [AppStoreConnectWords.intro, AppStoreConnectWords.connecting, AppStoreConnectWords.trashAdvice]
            + ConnectorSetupAssistant.zoom(opened: [], products: [], clientEntered: false, connected: false).steps.compactMap(\.detail)
        for word in words {
            XCTAssertFalse(word.localizedCaseInsensitiveContains("keychain") || word.contains("키체인"), word)
        }
    }

    func testALongListIsMadeAFewRowsAtATime() {
        var steps = ConnectorRowSteps(), shown = [steps.shown(of: 60)]
        XCTAssertFalse(steps.isGrowing(to: 10))
        while steps.isGrowing(to: 60) {
            steps.grow()
            shown.append(steps.shown(of: 60))
        }
        XCTAssertEqual(shown, [10, 20, 30])
        XCTAssertTrue(steps.hidesSome(of: 60))
        XCTAssertFalse(steps.hidesSome(of: 30))
        steps.showMore()
        XCTAssertEqual(steps.shown(of: 60), 40)
        XCTAssertTrue(steps.isGrowing(to: 60))
        XCTAssertFalse(steps.hidesSome(of: 60))
    }

    func testARowInUseIsMadeAndANewOneIsReached() {
        var steps = ConnectorRowSteps()
        steps.hold(44)
        XCTAssertEqual(steps.shown(of: 60), 45)
        XCTAssertTrue(steps.hidesSome(of: 60))
        steps.hold(3)
        XCTAssertEqual(steps.shown(of: 60), 45)
        steps.reach(59)
        XCTAssertEqual(steps.shown(of: 60), 45)
        XCTAssertFalse(steps.hidesSome(of: 60))
        while steps.isGrowing(to: 60) { steps.grow() }
        XCTAssertEqual(steps.shown(of: 60), 60)
    }

    func testAListKeepsItsOrderWhileSomethingIsTyped() {
        let (a, b, c, new) = (UUID(), UUID(), UUID(), UUID())
        XCTAssertEqual(ConnectorSettings.keeping([a, b, c], in: [b, new, a, c], id: { $0 }), [a, b, c, new])
        XCTAssertEqual(ConnectorSettings.keeping([a, b, c], in: [c, a], id: { $0 }), [a, c])
        XCTAssertEqual(ConnectorSettings.keeping([], in: [b, a], id: { $0 }), [b, a])
    }
}
