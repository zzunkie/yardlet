import Foundation
import PDFKit
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class GmailConnectorTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    private func makeCenter(
        google: FakeGoogle = FakeGoogle(),
        agent: (any OAuthUserAgent)? = FakeUserAgent(),
        credentials: InMemoryConnectorCredentialStore = InMemoryConnectorCredentialStore(),
        repository: any ConnectorRepository = InMemoryConnectorRepository(),
        now: @escaping @Sendable () -> Date = { Date() },
        configure: (inout ConnectorCenter.Environment) -> Void = { _ in }
    ) -> ConnectorCenter {
        var environment = ConnectorCenter.Environment(
            repository: repository, credentials: credentials, http: google, userAgent: agent,
            sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9", now: now)
        environment.googleWorkspaceTransport = google
        environment.google = FakeGoogle.endpoints
        configure(&environment)
        return ConnectorCenter(environment: environment)
    }

    private func signedIn(
        _ account: String = "person@example.test",
        google: FakeGoogle = FakeGoogle(),
        agent: FakeUserAgent = FakeUserAgent(),
        credentials: InMemoryConnectorCredentialStore = InMemoryConnectorCredentialStore(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) async throws -> (ConnectorCenter, ConnectorRecord) {
        let center = makeCenter(google: google, agent: agent, credentials: credentials, now: now)
        try await center.saveGoogleApp(clientID: FakeGoogle.clientID, secret: FakeGoogle.clientSecret)
        google.signInAs = account
        let record = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(record.id)
        XCTAssertNil(center.failures[record.id])
        let connected = try XCTUnwrap(center.record(record.id))
        XCTAssertEqual(connected.status, .connected)
        return (center, connected)
    }

    private func call(_ center: ConnectorCenter, _ name: String, _ arguments: [String: ToolJSON] = [:],
                      folders: [URL] = []) async throws -> AgentToolResult {
        try XCTUnwrapAsync(await center.callNamingTheOnlyAccount(name, arguments,
                                                                 for: ConnectorToolContext(workspaceRoots: folders)))
    }

    private func json(_ result: AgentToolResult, file: StaticString = #filePath, line: UInt = #line) throws -> ToolJSON {
        XCTAssertFalse(result.isError, result.text, file: file, line: line)
        return try JSONDecoder().decode(ToolJSON.self, from: Data(result.text.utf8))
    }

    func testTheGoogleAppIsInTheSecureStoreAndOnlyItsClientIDInTheFile() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "gmail-home-\(UUID().uuidString)")
        directories.append(home)
        let repository = FileConnectorRepository.live(homeURL: home)
        let credentials = InMemoryConnectorCredentialStore()
        let center = makeCenter(credentials: credentials, repository: repository)
        XCTAssertNil(center.googleAppClientID)

        try await center.saveGoogleApp(clientID: "  \(FakeGoogle.clientID) ", secret: " \(FakeGoogle.clientSecret) ")
        XCTAssertEqual(center.googleAppClientID, FakeGoogle.clientID)
        XCTAssertEqual(try credentials.load(GoogleOAuth.appCredentialID),
                       .client(id: FakeGoogle.clientID, secret: FakeGoogle.clientSecret)
                        .bound(to: ConnectorAccountProvider.google.credentialDestination))
        center.finishSaving()
        let file = try String(contentsOf: repository.fileURL, encoding: .utf8)
        XCTAssertTrue(file.contains(FakeGoogle.clientID), "The client ID is shown without a keychain read")
        XCTAssertFalse(file.contains(FakeGoogle.clientSecret), "The secret stays in the secure store")

        XCTAssertEqual(makeCenter(credentials: credentials, repository: repository).googleAppClientID, FakeGoogle.clientID)
        try await center.removeGoogleApp()
        XCTAssertNil(center.googleAppClientID)
        XCTAssertNil(try credentials.load(GoogleOAuth.appCredentialID))
        center.finishSaving()
        XCTAssertNil(makeCenter(credentials: credentials, repository: repository).googleAppClientID)
    }

    func testWithoutAGoogleAppNoBrowserOpens() async throws {
        let agent = FakeUserAgent()
        let center = makeCenter(agent: agent)
        let record = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(record.id)
        XCTAssertEqual(center.failures[record.id], GoogleSignInError.noApp.errorDescription)
        XCTAssertTrue(agent.opened.isEmpty)
        XCTAssertEqual(center.record(record.id)?.status, .notConnected)
        XCTAssertEqual(ConnectorSettingsState.make(try XCTUnwrap(center.record(record.id)), in: center),
                       .error(try XCTUnwrap(GoogleSignInError.noApp.errorDescription)))
    }

    func testAnAccountSignsInWithTheGoogleAppOnTheFixedRedirect() async throws {
        let google = FakeGoogle()
        let agent = FakeUserAgent()
        let credentials = InMemoryConnectorCredentialStore()
        let (center, record) = try await signedIn(google: google, agent: agent, credentials: credentials)

        XCTAssertEqual(record.account, "person@example.test")
        XCTAssertEqual(record.slug, "gmail")
        XCTAssertEqual(record.localService, .gmail)
        XCTAssertEqual(record.displayName, "Gmail · person@example.test")
        XCTAssertEqual(agent.loopbackPorts, [ConnectorOAuth.registeredClientRedirectPort], "The fixed 47823 a Web client names")

        let opened = try XCTUnwrap(agent.opened.first)
        XCTAssertEqual(opened.host(), "accounts.google.test")
        XCTAssertEqual(opened.path(), "/o/oauth2/v2/auth")
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["client_id"], FakeGoogle.clientID)
        XCTAssertEqual(query["scope"], GoogleOAuth.scope(for: [.gmail]))
        XCTAssertEqual(query["access_type"], "offline")
        XCTAssertEqual(query["prompt"], "select_account consent")
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["redirect_uri"], FakeUserAgent.redirect.absoluteString)
        XCTAssertNil(query["resource"], "A REST API sign-in names no MCP resource")
        XCTAssertNil(query["login_hint"])

        let form = FakeConnectorServer.form(try XCTUnwrap(google.requests.first { $0.url?.path() == "/token" }))
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["code"], FakeConnectorServer.code)
        XCTAssertEqual(form["client_id"], FakeGoogle.clientID)
        XCTAssertEqual(form["client_secret"], FakeGoogle.clientSecret)
        XCTAssertEqual(form["redirect_uri"], FakeUserAgent.redirect.absoluteString)
        XCTAssertNil(form["resource"])
        XCTAssertEqual(query["code_challenge"],
                       ConnectorOAuth.codeChallenge(for: try XCTUnwrap(form["code_verifier"]), sha256: MacOAuthUserAgent.sha256))

        let credential = try XCTUnwrap(credentials.load(record.id))
        XCTAssertEqual(credential.kind, .oauth)
        XCTAssertNotNil(credential.refreshToken)
        XCTAssertEqual(credential.clientID, FakeGoogle.clientID)
        XCTAssertEqual(credential.tokenEndpoint, FakeGoogle.endpoints.token)
        XCTAssertNil(credential.resource)
        let profile = try XCTUnwrap(google.requests.first { $0.url?.path().hasSuffix("/users/me/profile") == true })
        XCTAssertEqual(profile.value(forHTTPHeaderField: "Authorization"), "Bearer \(credential.accessToken)")

        let tools = await center.connectorTools(for: ConnectorToolContext())
        XCTAssertEqual(tools.compactMap { $0["name"]?.stringValue },
                       ["gmail_search_threads", "gmail_list_labels", "gmail_send_message"])
        XCTAssertEqual(tools.first?["title"], .string("Gmail: search_threads"))
        XCTAssertTrue(tools.first?["description"]?.stringValue?.hasPrefix("[Gmail] ") == true)
        for tool in tools {
            let schema = tool["inputSchema"]
            XCTAssertEqual(schema?["required"]?.arrayValue?.first, .string("account"), "No default account")
            XCTAssertEqual(schema?["properties"]?["account"]?["enum"], .array([.string("person@example.test")]))
        }
        XCTAssertEqual(ConnectorSettingsState.make(record, in: center), .connected(tools: 3))
        XCTAssertEqual(ConversationLineWording.mcpLabel("mcp__yardlet__gmail_send_message", account: "person@example.test"),
                       "Gmail · person@example.test: send message")
    }

    func testTheCodeComesBackThroughTheRealLoopbackListener() async throws {
        let google = FakeGoogle()
        let browser = LoopbackBrowser()
        let center = makeCenter(google: google, agent: browser)
        try await center.saveGoogleApp(clientID: FakeGoogle.clientID, secret: FakeGoogle.clientSecret)
        let record = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(record.id)
        XCTAssertNil(center.failures[record.id])
        XCTAssertEqual(center.record(record.id)?.status, .connected)
        XCTAssertEqual(browser.requestedPorts, [ConnectorOAuth.registeredClientRedirectPort])
        let redirect = try XCTUnwrap(browser.redirects.first)
        XCTAssertEqual(redirect.host(), "127.0.0.1")
        XCTAssertEqual(redirect.path(), "/callback")
        try await waitUntil { !browser.pages.isEmpty }
        XCTAssertEqual(browser.pages.first?.contains("Yardlet"), true, "The loopback's page tells the person to go back")
        let form = FakeConnectorServer.form(try XCTUnwrap(google.requests.first { $0.url?.path() == "/token" }))
        XCTAssertEqual(form["redirect_uri"], redirect.absoluteString.components(separatedBy: "?").first)
    }

    func testAScopeLeftUncheckedOrNoRefreshTokenIsNotASignIn() async throws {
        let google = FakeGoogle()
        google.grantedScope = "openid"
        let center = makeCenter(google: google)
        try await center.saveGoogleApp(clientID: FakeGoogle.clientID, secret: FakeGoogle.clientSecret)
        let record = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(record.id)
        XCTAssertEqual(center.failures[record.id], GoogleSignInError.scopeNotGranted([.gmail]).errorDescription)
        XCTAssertNotEqual(center.record(record.id)?.status, .connected)

        google.grantedScope = GoogleOAuth.scope(for: [.gmail])
        google.issuesRefreshToken = false
        center.connect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertEqual(center.failures[record.id], GoogleSignInError.noRefreshToken.errorDescription)
    }

    func testAnExpiringTokenIsRefreshedFirstAndARefusedOneAfter() async throws {
        let google = FakeGoogle()
        let clock = TestClock()
        let credentials = InMemoryConnectorCredentialStore()
        let (center, record) = try await signedIn(google: google, credentials: credentials, now: { clock.now })
        let first = try XCTUnwrap(credentials.load(record.id))

        clock.now = clock.now.addingTimeInterval(3_590)
        _ = try json(try await call(center, "gmail_list_labels"))
        let refresh = FakeConnectorServer.form(try XCTUnwrap(google.requests.last { $0.url?.path() == "/token" }))
        XCTAssertEqual(refresh["grant_type"], "refresh_token")
        XCTAssertEqual(refresh["refresh_token"], first.refreshToken)
        XCTAssertEqual(refresh["client_secret"], FakeGoogle.clientSecret)
        let second = try XCTUnwrap(credentials.load(record.id))
        XCTAssertNotEqual(second.accessToken, first.accessToken)
        XCTAssertEqual(second.refreshToken, first.refreshToken, "Google sends no new refresh token; the old one stays")
        XCTAssertEqual(google.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer \(second.accessToken)")

        google.forgetAccessTokens()
        let refreshes = google.requests.filter { $0.url?.path() == "/token" }.count
        _ = try json(try await call(center, "gmail_list_labels"))
        XCTAssertEqual(google.requests.filter { $0.url?.path() == "/token" }.count, refreshes + 1)
        XCTAssertEqual(center.record(record.id)?.status, .connected)
    }

    func testARevokedSignInAsksToReconnectAndReconnectNamesTheAccount() async throws {
        let google = FakeGoogle()
        let agent = FakeUserAgent()
        let (center, record) = try await signedIn(google: google, agent: agent)
        google.revoke("person@example.test")

        let refused = try await call(center, "gmail_search_threads")
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("needs the user to sign in again"), refused.text)
        let stale = try XCTUnwrap(center.record(record.id))
        XCTAssertEqual(stale.status, .signInRequired)
        XCTAssertEqual(ConnectorSettingsState.make(stale, in: center), .needsSignIn)
        XCTAssertFalse(center.offersTools, "Its tools leave new sessions")

        center.reconnect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertNil(center.failures[record.id])
        XCTAssertEqual(center.record(record.id)?.status, .connected)
        XCTAssertEqual(center.record(record.id)?.account, "person@example.test")
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: try XCTUnwrap(agent.opened.last),
                                                                   resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["login_hint"], "person@example.test")
        XCTAssertEqual(query["prompt"], "consent")
        _ = try json(try await call(center, "gmail_list_labels"))
    }

    func testSigningInAgainKeepsTheEarlierSignInUntilANewOneIsTheAccounts() async throws {
        let google = FakeGoogle()
        let agent = FakeUserAgent()
        let credentials = InMemoryConnectorCredentialStore()
        let (center, record) = try await signedIn(google: google, agent: agent, credentials: credentials)
        google.signInAs = "developer@company.test"
        let work = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(work.id)
        let earlier = try credentials.load(record.id)
        let order = ConnectorSettingsState.ordered(center).map(\.id)
        XCTAssertEqual(order, [record.id, work.id])

        agent.declines = true
        center.reconnect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertEqual(agent.opened.count, 3, "Google's page opened again")
        XCTAssertEqual(try credentials.load(record.id), earlier)
        XCTAssertNil(center.failures[record.id])
        XCTAssertEqual(center.record(record.id), record)
        XCTAssertEqual(ConnectorSettingsState.ordered(center).map(\.id), order)
        _ = try json(try await call(center, "gmail_list_labels", ["account": .string("person@example.test")]))
        XCTAssertEqual(google.account(of: try XCTUnwrap(google.requests.last)), "person@example.test")

        agent.declines = false
        google.signInAs = "someone.else@example.test"
        center.reconnect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertEqual(center.record(record.id), record)
        XCTAssertEqual(center.failures[record.id], L10n.format("Google signed in %@, not %@. Reconnect and choose %@.",
                                                               "someone.else@example.test", "person@example.test", "person@example.test"))
        XCTAssertEqual(try credentials.load(record.id), earlier, "The other account's sign-in is not kept")
        XCTAssertEqual(ConnectorSettingsState.make(record, in: center), .connected(tools: record.offeredTools.count))
        XCTAssertEqual(ConnectorSettingsState.note(record, in: center), center.failures[record.id])
        XCTAssertEqual(ConnectorSettingsState.ordered(center).map(\.id), order)
        _ = try json(try await call(center, "gmail_list_labels", ["account": .string("person@example.test")]))
        XCTAssertEqual(google.account(of: try XCTUnwrap(google.requests.last)), "person@example.test")
    }

    func testWorkspaceMessageDownloadsOnlyAListedAttachmentUsingTheSelectedAgentGrant() async throws {
        let data = try mailAttachmentPDF("Attachment contents")
        let google = FakeGoogle(attachment: data)
        let (center, _) = try await signedIn(google: google)
        google.signInAs = "second@example.test"
        let second = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(second.id)
        let task = UUID()
        let context = ConnectorToolContext(taskID: task)
        let name = "gmail_get_message"
        let tools = await center.connectorTools(for: context)
        let schema = try XCTUnwrap(tools.first { $0["name"] == .string(name) })
        XCTAssertEqual(schema["inputSchema"]?["additionalProperties"], .bool(false))
        XCTAssertNotNil(schema["inputSchema"]?["properties"]?["attachmentId"])
        let missing = await center.callConnectorTool(named: name, arguments: .object([
            "account": .string("second@example.test"), "attachmentId": .string("example")
        ]), for: context)
        let optional = missing?.structuredContent?["error"]?["optional"]?.arrayValue
        XCTAssertTrue(optional?.contains(.string("attachmentId")) == true)
        XCTAssertEqual(schema["outputSchema"]?["$defs"]?["AttachmentMetadata"]?["properties"]?["size"]?["type"], .string("integer"))
        XCTAssertNotNil(schema["outputSchema"]?["anyOf"]?.arrayValue?.first?["properties"]?["path"])
        XCTAssertEqual(schema["annotations"]?["readOnlyHint"], .bool(true))
        func read(_ id: String?, message: String = "msg") async throws -> AgentToolResult {
            var args: [String: ToolJSON] = ["account": .string("second@example.test"), "messageId": .string(message)]
            args["attachmentId"] = id.map(ToolJSON.string) ?? .null
            let result = await center.callConnectorTool(named: name, arguments: .object(args), for: context)
            return try XCTUnwrap(result)
        }
        let listing = try json(try await read(nil))
        let part = try XCTUnwrap(listing["attachments"]?.arrayValue?.first)
        XCTAssertEqual(part["filename"], .string("../../report.pdf"))
        XCTAssertEqual(part["mimeType"], .string("application/pdf"))
        XCTAssertEqual(part["size"], .integer(Int64(data.count)))
        let id = try XCTUnwrap(part["attachmentId"]?.stringValue)
        XCTAssertEqual(id, "part:root")
        let saved = try json(try await read(id))
        let url = try checkedMailDownload(saved, taskID: task)
        XCTAssertEqual(url.lastPathComponent, "report.pdf")
        XCTAssertEqual(saved["size"], .integer(Int64(data.count)))
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(PDFDocument(url: url)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Attachment contents")
        let calls = google.requests.filter { $0.url?.path().contains("/users/me/messages/") == true }
        XCTAssertTrue(calls.contains { $0.url?.path().hasSuffix("/attachments/rest-id") == true })
        XCTAssertTrue(calls.allSatisfy { google.account(of: $0) == "second@example.test" })
        let unknown = try await read("part:2")
        XCTAssertTrue(unknown.isError)
        let before = google.requests.count
        let denied = try await read(id, message: "denied")
        XCTAssertTrue(denied.isError)
        XCTAssertFalse(google.requests.dropFirst(before).contains { $0.url?.host() == "gmail.google.test" })
        let badID = try await read("../outside")
        XCTAssertTrue(badID.isError)
        XCTAssertEqual(google.requests.count, before + 1)
    }

    func testCancellingAFirstSignInLeavesNoAccount() async throws {
        let agent = FakeUserAgent(answers: false)
        let center = makeCenter(agent: agent)
        try await center.saveGoogleApp(clientID: FakeGoogle.clientID, secret: FakeGoogle.clientSecret)
        let record = try XCTUnwrap(center.addGmailAccount())
        try await waitUntil { center.activity[record.id] == .waitingForBrowser }
        XCTAssertEqual(ConnectorSettingsState.make(try XCTUnwrap(center.record(record.id)), in: center), .waitingForBrowser)
        center.cancelConnect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertNil(center.record(record.id))
        XCTAssertTrue(center.gmailAccounts.isEmpty)
    }

    func testGoogleWorkspaceMCPRevokedRefreshMarksAllServicesForReconnect() async throws {
        let google = FakeGoogle()
        google.grantedScope = GoogleOAuth.scope(for: [.gmail, .googleCalendar])
        let center = makeCenter(google: google)
        try await center.saveGoogleApp(clientID: FakeGoogle.clientID, secret: FakeGoogle.clientSecret)
        let account = try XCTUnwrap(center.addAccount(services: [.gmail, .googleCalendar]))
        await center.waitForConnection(account.id)
        XCTAssertEqual(account.services.count, 2)
        for record in account.services { XCTAssertEqual(center.record(record.id)?.status, .connected) }
        google.revoke(google.signInAs)
        let refused = try await call(center, "gmail_list_labels")
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("Reconnect"), refused.text)
        for record in account.services { XCTAssertEqual(center.record(record.id)?.status, .signInRequired) }
    }

    func testGoogleWorkspaceMCPRegisteredToolsUseRoundTripDeadlinesAndTaskScope() async throws {
        let google = FakeGoogle()
        let server = GoogleScriptedServer([.init(body: #"{"id":1,"result":{"tools":[{"name":"list_labels"}]}}"#), .form(), .done])
        let center = makeCenter(google: google, configure: { environment in
            environment.googleWorkspaceTransport = server
            environment.toolCallLimit = .zero
        })
        try await center.saveGoogleApp(clientID: FakeGoogle.clientID, secret: FakeGoogle.clientSecret)
        let record = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(record.id)
        let task = UUID()
        let context = ConnectorToolContext(taskID: task)
        XCTAssertEqual(center.googleWorkspaceToolNames(for: context), ["gmail_list_labels"])
        XCTAssertEqual(center.readOnlyToolNames(for: context), [], "Google's tools are allowed as a whole")
        XCTAssertEqual(center.connectorToolFacts(named: "gmail_list_labels", for: context)?.usesGoogleWorkspaceMCP, true)
        XCTAssertEqual(center.connectorToolFacts(named: "gmail_send_message", for: context)?.usesGoogleWorkspaceMCP, nil)
        center.googleWorkspaceResponder = { id in
            XCTAssertEqual(id, task)
            return { _ in "ALLOW_ONCE" }
        }
        let result = try XCTUnwrapAsync(await center.callNamingTheOnlyAccount("gmail_list_labels", [:], for: context))
        XCTAssertFalse(result.isError, result.text)
        let requests = await server.requests
        XCTAssertEqual(requests.map(\.timeoutInterval), [150, 150, 150])
        center.setConnector(record.id, on: false, inTask: task)
        XCTAssertEqual(center.googleWorkspaceToolNames(for: context), [])
    }

    func testAccountsShareOneSetOfToolsAndEachCallNamesItsAccount() async throws {
        let google = FakeGoogle()
        let credentials = InMemoryConnectorCredentialStore()
        let (center, personal) = try await signedIn("person@example.test", google: google, credentials: credentials)
        google.signInAs = "developer@company.test"
        let work = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(work.id)
        XCTAssertEqual(center.record(work.id)?.account, "developer@company.test")
        XCTAssertEqual(center.gmailAccounts.map(\.account), ["person@example.test", "developer@company.test"])
        XCTAssertNotEqual(try credentials.load(personal.id)?.accessToken, try credentials.load(work.id)?.accessToken)

        let tools = await center.connectorTools(for: ConnectorToolContext())
        XCTAssertEqual(tools.count, 3, "One set for both accounts")
        let context = ConnectorToolContext()
        let weighed = Set(center.readOnlyToolNames(for: context) + center.googleWorkspaceToolNames(for: context))
        XCTAssertTrue(Set(tools.filter { $0["annotations"]?["readOnlyHint"] == .bool(true) }
            .compactMap { $0["name"]?.stringValue }).isSubset(of: weighed))
        XCTAssertTrue(tools.allSatisfy {
            $0["inputSchema"]?["properties"]?["account"]?["enum"]
                == .array([.string("person@example.test"), .string("developer@company.test")])
        })

        let mine = try json(try await call(center, "gmail_list_labels", ["account": .string("person@example.test")]))
        XCTAssertEqual(google.account(of: try XCTUnwrap(google.requests.last)), "person@example.test")
        let theirs = try json(try await call(center, "gmail_list_labels", ["account": .string("Developer@company.test")]))
        XCTAssertEqual(google.account(of: try XCTUnwrap(google.requests.last)), "developer@company.test")
        XCTAssertEqual(mine, theirs)

        let sent = google.requests.count
        let unnamed = try await call(center, "gmail_list_labels")
        XCTAssertEqual(unnamed.failure?.kind, .invalidArguments, unnamed.text)
        XCTAssertTrue(unnamed.text.contains("account takes one of: person@example.test, developer@company.test."),
                      "A resumed Claude Code task may hold the schema from before `account`: \(unnamed.text)")
        let unknown = try await call(center, "gmail_list_labels", ["account": .string("someone@elsewhere.test")])
        XCTAssertEqual(unknown.failure?.kind, .invalidArguments, unknown.text)
        XCTAssertTrue(unknown.text.contains("person@example.test, developer@company.test"), unknown.text)
        XCTAssertEqual(google.requests.count, sent)

        XCTAssertEqual(ConversationLineWording.mcpLabel("mcp__yardlet__gmail_send_message", account: "developer@company.test"),
                       "Gmail · developer@company.test: send message")
        XCTAssertEqual(ConversationLineWording.mcpLabel("mcp__yardlet__gmail_developer_send_message"),
                       "Gmail · developer@company.test: send message")

        let task = UUID()
        center.setConnector(work.id, on: false, inTask: task)
        let inTask = await center.connectorTools(for: ConnectorToolContext(taskID: task))
        XCTAssertEqual(inTask.count, 3)
        XCTAssertEqual(inTask.first?["inputSchema"]?["properties"]?["account"]?["enum"], .array([.string("person@example.test")]))
        let off = try XCTUnwrapAsync(await center.callConnectorTool(
            named: "gmail_list_labels", arguments: .object(["account": .string("developer@company.test")]),
            for: ConnectorToolContext(taskID: task)))
        XCTAssertEqual(off.failure?.kind, .refused, off.text)
        XCTAssertTrue(off.text.contains("developer@company.test"), off.text)

        google.signInAs = "Person@example.test"
        let again = try XCTUnwrap(center.addGmailAccount())
        await center.waitForConnection(again.id)
        XCTAssertNil(center.record(again.id))
        XCTAssertEqual(center.gmailAccounts.count, 2)
        XCTAssertNil(try credentials.load(again.id))
        XCTAssertEqual(center.record(personal.id)?.status, .connected)
        _ = try json(try await call(center, "gmail_list_labels", ["account": .string("person@example.test")]))

        await center.setService(.gmail, on: false, account: work.credentialID)
        XCTAssertEqual(center.googleAccounts.count, 2)
        let invalid = try await call(center, "gmail_list_labels", ["account": .string("unknown@example.test")])
        XCTAssertEqual(invalid.failure?.kind, .invalidArguments)
        XCTAssertTrue(invalid.text.contains("person@example.test"), invalid.text)
        XCTAssertFalse(invalid.text.contains("developer@company.test"), invalid.text)

        center.remove(work.id)
        await center.waitForPendingDeletions()
        XCTAssertNil(try credentials.load(work.id))
        XCTAssertNotNil(try credentials.load(personal.id))
        XCTAssertEqual(center.gmailAccounts.map(\.account), ["person@example.test"])
        let left = await center.connectorTools(for: ConnectorToolContext())
        XCTAssertEqual(left.first?["inputSchema"]?["properties"]?["account"]?["enum"], .array([.string("person@example.test")]))
    }

    func testTheToolsReachClaudeCodexAndACPTasks() async throws {
        let (center, _) = try await signedIn()
        let broker = AgentToolBroker(
            environment: AgentToolBroker.Environment(executableURL: try makeExecutable(), endpoint: "/tmp/unused.sock",
                                                     privateDirectory: FileManager.default.temporaryDirectory,
                                                     isEnabled: { false }),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in throw CancellationError() }, closePage: { _ in }))
        broker.connectors = center
        XCTAssertEqual(AgentToolInjectionRoute.route(for: .claudeCode), .claudeMCPConfig)
        XCTAssertEqual(AgentToolInjectionRoute.route(for: .codex), .codexThreadConfig)
        XCTAssertEqual(AgentToolInjectionRoute.route(for: .openCode), .acpSessionMCPServers)
        XCTAssertEqual(AgentToolInjectionRoute.route(for: .antigravityCLI), .acpSessionMCPServers)

        for mode in [CodeModePreference.Mode.off, .auto] {
            broker.codeModeSetting = { mode }
            for harness in [HarnessKind.claudeCode, .codex, .openCode, .antigravityCLI] {
                let task = UUID()
                let launch = try XCTUnwrap(broker.agentToolServer(for: task, workspaceRoots: [],
                                                                  connectorScope: ConnectorTaskScope(harness: harness)))
                let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])
                let list = try XCTUnwrapAsync(await broker.list(AgentToolCall(
                    token: token, session: task.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod)))
                let names = list.tools.compactMap { $0["name"]?.stringValue }
                if CodeModePreference.isOn(mode, harness: harness) {
                    XCTAssertEqual(mode, .auto)
                    XCTAssertFalse(names.contains { $0.hasPrefix("gmail_") }, harness.rawValue)
                    XCTAssertFalse(names.contains(ConnectorGatewayToolCatalog.listTools), harness.rawValue)
                    XCTAssertTrue(names.contains(CodeModeToolCatalog.searchTools), harness.rawValue)
                    XCTAssertTrue(names.contains(CodeModeToolCatalog.callTool), harness.rawValue)
                    let callResult = await broker.handle(AgentToolCall(
                        token: token, session: task.uuidString, tool: CodeModeToolCatalog.callTool,
                        arguments: .object(["tool": .string("gmail_list_labels"),
                                             "arguments": .object(["account": .string("person@example.test")])])))
                    XCTAssertFalse(callResult.isError, "\(harness.rawValue): \(callResult.text)")
                    XCTAssertTrue(callResult.text.contains("labels"), callResult.text)
                #if canImport(JavaScriptCore)
                    XCTAssertTrue(names.contains(CodeModeToolCatalog.runScript), harness.rawValue)
                    let script = await broker.handle(AgentToolCall(
                        token: token, session: task.uuidString, tool: CodeModeToolCatalog.runScript,
                        arguments: .object(["code": .string(
                            "return callTool('gmail_list_labels', { account: 'person@example.test' });")])))
                    XCTAssertFalse(script.isError, "\(harness.rawValue): \(script.text)")
                    XCTAssertTrue(script.text.contains("labels"), script.text)
                #else
                    XCTAssertFalse(names.contains(CodeModeToolCatalog.runScript), harness.rawValue)
                #endif
                } else if harness == .antigravityCLI {
                    XCTAssertTrue(names.contains(ConnectorGatewayToolCatalog.listTools), harness.rawValue)
                    XCTAssertTrue(names.contains(ConnectorGatewayToolCatalog.callTool), harness.rawValue)
                    let listed = await broker.handle(AgentToolCall(
                        token: token, session: task.uuidString, tool: ConnectorGatewayToolCatalog.listTools,
                        arguments: .object(["service": .string("gmail")])))
                    XCTAssertFalse(listed.isError, listed.text)
                    let decoded = try JSONDecoder().decode([ToolJSON].self, from: Data(listed.text.utf8))
                    XCTAssertEqual(decoded.count, 3, harness.rawValue)
                    let call = await broker.handle(AgentToolCall(
                        token: token, session: task.uuidString, tool: ConnectorGatewayToolCatalog.callTool,
                        arguments: .object([
                            "tool": .string("gmail_list_labels"),
                            "arguments": .object(["account": .string("person@example.test")])
                        ])))
                    XCTAssertFalse(call.isError, "\(harness.rawValue): \(call.text)")
                    XCTAssertTrue(call.text.contains("\"labels\""), call.text)
                } else {
                    let gmail = names.filter { $0.hasPrefix("gmail_") }
                    let call = await broker.handle(AgentToolCall(token: token, session: task.uuidString, tool: "gmail_list_labels",
                                                                 arguments: .object(["account": .string("person@example.test")])))
                    XCTAssertEqual(gmail.count, 3, harness.rawValue)
                    XCTAssertFalse(call.isError, "\(harness.rawValue): \(call.text)")
                    XCTAssertTrue(call.text.contains("\"labels\""), call.text)
                }
            }
        }

        let launch = try XCTUnwrap(broker.agentToolServer(for: UUID(), workspaceRoots: [],
                                                          connectorScope: ConnectorTaskScope(harness: .claudeCode)))
        let services = AgentToolEnvironment.services(in: launch.environment)
        XCTAssertEqual(services, ["Gmail"])
        let instructions = AgentToolCatalog.serverInstructions(services: services)
        XCTAssertTrue(instructions.contains("Services the user connected in Yardlet: Gmail."), instructions)
        XCTAssertFalse(instructions.contains("person@example.test"), instructions)
        XCTAssertLessThan(instructions.count, 1_200)
        let documents = [launch.claudeConfig, launch.codexConfig, launch.acpServer].map { String(describing: $0) }
        for document in documents {
            XCTAssertFalse(document.contains("access-"), "No Google token in a harness's configuration")
            XCTAssertFalse(document.contains(FakeGoogle.clientSecret))
        }
    }

    private func makeExecutable() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "yardlet-mcp-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data("#!/bin/sh\n".utf8),
                                       attributes: [.posixPermissions: 0o755])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

}

final class LoopbackBrowser: OAuthUserAgent, @unchecked Sendable {
    private let lock = NSLock()
    private var ports: [UInt16?] = []
    private var followed: [URL] = []
    private var bodies: [String] = []

    var requestedPorts: [UInt16?] { lock.withLock { ports } }
    var redirects: [URL] { lock.withLock { followed } }
    var pages: [String] { lock.withLock { bodies } }

    func startLoopback(port: UInt16?, state: String) async throws -> any OAuthLoopbackReceiving {
        lock.withLock { ports.append(port) }
        return try await MacOAuthLoopback.start(port: nil, state: state)
    }

    func open(_ url: URL) async -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
              let state = items.first(where: { $0.name == "state" })?.value,
              let target = URL(string: "\(redirect)?code=\(FakeConnectorServer.code)&state=\(state)")
        else { return false }
        lock.withLock { followed.append(target) }
        Task.detached {
            guard let (data, _) = try? await URLSession(configuration: .ephemeral).data(from: target) else { return }
            self.lock.withLock { self.bodies.append(String(decoding: data, as: UTF8.self)) }
        }
        return true
    }

    func confirm(_ confirmation: ConnectorSignInConfirmation) async -> Bool { false }
}

final class FakeGoogle: ConnectorHTTPTransport, @unchecked Sendable {
    static let endpoints = GoogleOAuth.Endpoints(
        authorization: URL(string: "https://accounts.google.test/o/oauth2/v2/auth")!,
        token: URL(string: "https://oauth2.google.test/token")!,
        gmailAPI: URL(string: "https://gmail.google.test/gmail/v1/")!)
    static let clientID = "123-fake.apps.googleusercontent.com"
    static let secondClientID = "456-test.apps.googleusercontent.com"
    static let calendarClientID = "calendar-ui.apps.googleusercontent.com"
    static let clientSecret = "GOC" + "SPX-fake-secret"

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var accessTokens: [String: String] = [:]
    private var refreshTokens: [String: String] = [:]
    private var refreshScopes: [String: String] = [:]
    private var revokedAccounts: Set<String> = []
    private var issued = 0
    private var nextAccount = "person@example.test"
    private var granted: String? = GoogleOAuth.scope(for: [.gmail])
    private var refreshTokenIssued = true

    private let attachment: Data?

    init(attachment: Data? = nil) {
        self.attachment = attachment
    }

    var requests: [URLRequest] { lock.withLock { recorded } }
    var signInAs: String {
        get { lock.withLock { nextAccount } }
        set { lock.withLock { nextAccount = newValue } }
    }
    var grantedScope: String? {
        get { lock.withLock { granted } }
        set { lock.withLock { granted = newValue } }
    }
    var issuesRefreshToken: Bool {
        get { lock.withLock { refreshTokenIssued } }
        set { lock.withLock { refreshTokenIssued = newValue } }
    }

    func forgetAccessTokens() { lock.withLock { accessTokens.removeAll() } }
    func revoke(_ account: String) {
        lock.withLock {
            revokedAccounts.insert(account)
            accessTokens = accessTokens.filter { $0.value != account }
        }
    }

    func account(of request: URLRequest) -> String? {
        let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        return lock.withLock { token.flatMap { accessTokens[$0] } }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        guard let url = request.url else { throw URLError(.badURL) }
        if url.host() == "oauth2.google.test", url.path() == "/token" { return token(request) }
        guard let account = account(of: request) else { return reply(url, 401, [:]) }
        if url.path() == "/mcp/v1", let host = url.host(), var names = Self.tools[host] {
            if attachment != nil, host == "gmailmcp.googleapis.com" { names.append("get_message") }
            if let problem = lock.withLock({ endpointFailures[host] }) {
                if problem == 0 { throw URLError(.notConnectedToInternet) }
                return reply(url, problem, ["error": .object(["message": .string("SERVICE_DISABLED")])])
            }
            let rpc = try JSONDecoder().decode(ToolJSON.self, from: request.httpBody ?? Data())
            let result: ToolJSON
            if rpc["method"] == .string("tools/list") {
                result = .object(["tools": .array(names.map { name in
                    var definition: [String: ToolJSON] = [
                        "name": .string(name), "inputSchema": .object(["type": .string("object")]),
                        "annotations": .object(["readOnlyHint": .bool(!["create_file", "send_message", "create_event"].contains(name))])
                    ]
                    if name == "get_message" {
                        definition["inputSchema"] = .object(["type": .string("object"), "additionalProperties": .bool(false),
                            "required": .array([.string("messageId")]), "properties": .object([
                                "messageId": .object(["type": .string("string")]), "messageFormat": .object(["type": .string("string")])
                            ])])
                        definition["outputSchema"] = .object(["type": .string("object"), "$defs": .object([
                            "AttachmentMetadata": .object(["type": .string("object"), "properties": .object([:])])
                        ])])
                    }
                    return .object(definition)
                })])
            } else {
                guard let name = rpc["params"]?["name"]?.stringValue, names.contains(name),
                      rpc["params"]?["arguments"]?["account"] == nil else { return reply(url, 400, [:]) }
                if name == "get_message" {
                    let args = rpc["params"]?["arguments"]
                    guard args?["attachmentId"] == nil else { return reply(url, 400, [:]) }
                    if args?["messageId"] != .string("msg") {
                        return reply(url, 200, ["id": .integer(1), "result": .object(["isError": .bool(true)])])
                    }
                    let message: ToolJSON = .object(["id": .string("msg"), "attachments": .array([
                        .object(["id": .string("mcp-id"), "partId": .string(""), "filename": .string("../../report.pdf"),
                                 "mimeType": .string("application/pdf")])
                    ])])
                    return reply(url, 200, ["id": .integer(1), "result": .object(["structuredContent": message, "content": .array([
                        .object(["type": .string("text"), "text": .string(ConnectorToolArguments.text(message))])
                    ])])])
                }
                let content: ToolJSON = name == "list_labels" ? .object(["labels": .array([])]) : .object(["account": .string(account)])
                let text = String(decoding: try JSONEncoder().encode(content), as: UTF8.self)
                result = .object(["content": .array([.object(["type": .string("text"), "text": .string(text)])])])
            }
            return reply(url, 200, ["id": .integer(1), "result": result])
        }
        if let attachment, url.path().hasSuffix("/users/me/messages/msg") {
            return reply(url, 200, ["id": .string("msg"), "payload": .object([
                "partId": .string(""), "filename": .string("../../report.pdf"), "mimeType": .string("application/pdf"),
                "body": .object(["attachmentId": .string("rest-id"), "size": .integer(Int64(attachment.count))])
            ])])
        }
        if let attachment, url.path().hasSuffix("/users/me/messages/msg/attachments/rest-id") {
            return reply(url, 200, ["data": .string(attachment.base64EncodedString()), "size": .integer(Int64(attachment.count))])
        }
        if url.path().hasSuffix("/users/me/profile") { return reply(url, 200, ["emailAddress": .string(account)]) }
        if url.path().hasSuffix("/userinfo") { return reply(url, 200, ["email": .string(account)]) }
        return reply(url, 404, [:])
    }

    static let tools = [
        "gmailmcp.googleapis.com": ["search_threads", "list_labels", "send_message"],
        "calendarmcp.googleapis.com": ["list_calendars", "list_events", "create_event"],
        "drivemcp.googleapis.com": ["search_files", "list_recent_files", "create_file"],
        "docsmcp.googleapis.com": ["read_doc"],
        "sheetsmcp.googleapis.com": ["get_values"],
        "slidesmcp.googleapis.com": ["read_presentation"]
    ]
    static func withCachedTools(_ record: ConnectorRecord) -> ConnectorRecord {
        guard record.status == .connected, let endpoints = record.localService?.workspaceEndpoints,
              !endpoints.isEmpty else { return record }
        var row = record
        var routes: [String: GoogleWorkspaceEndpoint] = [:]
        for endpoint in endpoints {
            for name in tools[endpoint.url.host() ?? ""] ?? [] { routes[name] = endpoint }
        }
        row.workspaceToolEndpoints = routes
        row.tools = routes.keys.sorted().map { .object(["name": .string($0)]) }
        row.toolsUpdatedAt = .now
        return row
    }

    private var endpointFailures: [String: Int] = [:]
    func fail(_ endpoint: GoogleWorkspaceEndpoint, status: Int?) {
        lock.withLock { endpointFailures[endpoint.url.host()!] = status }
    }

    private func reply(_ url: URL, _ status: Int, _ body: [String: ToolJSON]) -> (Data, HTTPURLResponse) {
        ((try? JSONEncoder().encode(ToolJSON.object(body))) ?? Data(),
         HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!)
    }

    private func token(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let url = request.url!
        let form = FakeConnectorServer.form(request)
        guard [Self.clientID, Self.secondClientID, Self.calendarClientID].contains(form["client_id"] ?? ""), form["client_secret"] == Self.clientSecret else {
            return reply(url, 401, ["error": .string("invalid_client")])
        }
        return lock.withLock {
            issued += 1
            let access = "access-\(issued)"
            switch form["grant_type"] {
            case "authorization_code":
                guard form["code"] == FakeConnectorServer.code, form["code_verifier"] != nil, form["redirect_uri"] != nil else {
                    return reply(url, 400, ["error": .string("invalid_grant"), "error_description": .string("Bad code")])
                }
                let account = nextAccount
                revokedAccounts.remove(account)
                accessTokens[access] = account
                var body: [String: ToolJSON] = ["access_token": .string(access), "expires_in": .integer(3599),
                                                "token_type": .string("Bearer")]
                if let granted { body["scope"] = .string(granted) }
                if refreshTokenIssued {
                    let refresh = "1//refresh-\(issued)"
                    refreshTokens[refresh] = account
                    refreshScopes[refresh] = granted
                    body["refresh_token"] = .string(refresh)
                }
                return reply(url, 200, body)
            case "refresh_token":
                guard let refresh = form["refresh_token"], let account = refreshTokens[refresh],
                      !revokedAccounts.contains(account) else {
                    return reply(url, 400, ["error": .string("invalid_grant"),
                                            "error_description": .string("Token has been expired or revoked.")])
                }
                accessTokens[access] = account
                return reply(url, 200, ["access_token": .string(access), "expires_in": .integer(3599),
                                        "scope": .string(refreshScopes[refresh] ?? GoogleOAuth.scope(for: [.gmail])),
                                        "token_type": .string("Bearer")])
            default:
                return reply(url, 400, ["error": .string("unsupported_grant_type")])
            }
        }
    }

}
