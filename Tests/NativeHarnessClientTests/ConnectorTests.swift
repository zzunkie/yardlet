import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class ConnectorTests: XCTestCase {

    func testSlugsAreShortLowercaseUniqueAndNeverTheBrowserPrefix() {
        XCTAssertEqual(ConnectorToolNaming.slug(for: "Linear", taken: []), "linear")
        XCTAssertEqual(ConnectorToolNaming.slug(for: "My Jira (work)", taken: []), "my_jira_work")
        XCTAssertEqual(ConnectorToolNaming.slug(for: "Linear", taken: ["linear"]), "linear2")
        XCTAssertEqual(ConnectorToolNaming.slug(for: "Browser", taken: []), "browser2")
        XCTAssertEqual(ConnectorToolNaming.slug(for: "노션", taken: []), "connector")
        XCTAssertLessThanOrEqual(ConnectorToolNaming.slug(for: String(repeating: "a", count: 60), taken: []).count, 20)
    }

    func testToolNamesFitTheModelLimitAndStayDistinct() {
        XCTAssertEqual(ConnectorToolNaming.name(slug: "notion", tool: "notion-search"), "notion_notion-search")
        XCTAssertEqual(ConnectorToolNaming.name(slug: "x", tool: "a.b/c"), "x_a_b_c")
        let first = ConnectorToolNaming.name(slug: "atlassian", tool: "getConfluencePageFooterCommentsForSpaceWithLongName")
        let second = ConnectorToolNaming.name(slug: "atlassian", tool: "getConfluencePageFooterCommentsForSpaceWithOtherName")
        XCTAssertEqual(first.count, ConnectorToolNaming.maximumLength)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, ConnectorToolNaming.name(slug: "atlassian", tool: "getConfluencePageFooterCommentsForSpaceWithLongName"))
        XCTAssertLessThanOrEqual(("mcp__yardlet__" + first).count, 64)
        XCTAssertLessThanOrEqual(("mcp_yardlet_921068d5_" + first).count, 64)
    }

    func testBearerChallengesAsRealServersSendThem() {
        let linear = BearerChallenge(header: #"Bearer realm="OAuth", resource_metadata="https://mcp.linear.app/.well-known/oauth-protected-resource/mcp", scope="read write""#)
        XCTAssertEqual(linear?.resourceMetadata?.absoluteString, "https://mcp.linear.app/.well-known/oauth-protected-resource/mcp")
        XCTAssertEqual(linear?.scope, "read write")
        let github = BearerChallenge(header: #"Bearer error="invalid_request", error_description="No access token was provided in this request", resource_metadata="https://api.githubcopilot.com/.well-known/oauth-protected-resource/mcp/""#)
        XCTAssertEqual(github?.error, "invalid_request")
        XCTAssertEqual(github?.resourceMetadata?.path(), "/.well-known/oauth-protected-resource/mcp/")
        let atlassian = BearerChallenge(header: #"Bearer realm="OAuth", error="invalid_token", error_description="Missing or invalid access token""#)
        XCTAssertNotNil(atlassian)
        XCTAssertNil(atlassian?.resourceMetadata)
        XCTAssertNil(BearerChallenge(header: #"Basic realm="x""#))
        XCTAssertNil(BearerChallenge(header: nil))
    }

    func testAnEventStreamReplyIsFoundAmongOtherMessages() throws {
        let stream = "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{}}\r\n\r\n"
            + "id: 7\ndata: {\"jsonrpc\":\"2.0\",\n" + "data: \"id\":3,\"result\":{\"ok\":true}}\n\n"
        let reply = try MCPHTTPClient.reply(to: 3, in: Data(stream.utf8), contentType: "text/event-stream")
        XCTAssertEqual(reply["result"]?["ok"], .bool(true))
        XCTAssertThrowsError(try MCPHTTPClient.reply(to: 4, in: Data(stream.utf8), contentType: "text/event-stream"))
    }

    func testAReplyIsFoundWhenEveryLineEndsTheWindowsWay() throws {
        let stream = "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"ok\":true}}\r\n\r\n"
        let reply = try MCPHTTPClient.reply(to: 3, in: Data(stream.utf8), contentType: "text/event-stream")
        XCTAssertEqual(reply["result"]?["ok"], .bool(true))
    }

    func testACallIsAnsweredAtItsReplyWhileTheStreamStaysOpen() throws {
        let url = try XCTUnwrap(URL(string: "https://tools.example/mcp"))
        func answer(_ status: Int, _ type: String) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type]))
        }
        let stream = try answer(200, "text/event-stream; charset=utf-8")
        for end in ["\n", "\r\n"] {
            let watch = MCPReplyWatch(id: 3)
            var data = Data()
            func isAnswered(after text: String) -> Bool {
                data.append(Data(text.utf8))
                return watch.isAnswered(stream, data)
            }
            XCTAssertFalse(isAnswered(after: ""))
            XCTAssertFalse(isAnswered(after: "data: {\"method\":\"notifications/progress\"}\(end)\(end)"))
            XCTAssertFalse(isAnswered(after: "data: {\"id\":2,\"result\":{}}\(end)\(end)"))
            XCTAssertFalse(isAnswered(after: "data: {\"id\":3,\"res"))
            XCTAssertFalse(isAnswered(after: "ult\":{\"ok\":true}}\(end)"))
            XCTAssertTrue(isAnswered(after: end))
            XCTAssertEqual(try MCPHTTPClient.reply(to: 3, in: data, contentType: "text/event-stream")["result"]?["ok"], .bool(true))
        }
        let reply = Data("data: {\"id\":3,\"result\":{}}\n\n".utf8)
        XCTAssertFalse(MCPReplyWatch(id: 3).isAnswered(try answer(200, "application/json"), reply))
        XCTAssertFalse(MCPReplyWatch(id: 3).isAnswered(try answer(500, "text/event-stream"), reply))
        XCTAssertTrue(MCPReplyWatch(id: nil).isAnswered(stream, Data()), "A notification has no reply to wait for")
        XCTAssertFalse(MCPReplyWatch(id: nil).isAnswered(try answer(202, "application/json"), Data()))
    }

    func testAReplyIsTakenHoweverTheBytesOfTheStreamCome() throws {
        let url = try XCTUnwrap(URL(string: "https://tools.example/mcp"))
        let stream = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                   headerFields: ["Content-Type": "text/event-stream"]))
        for end in ["\n", "\r\n", "\r"] {
            let before = ": hello\(end)\(end)event: message\(end)data: {\"id\":2,\"result\":{}}\(end)\(end)"
            let answer = "event: message\(end)data: {\"id\":3,\(end)data: \"result\":{\"word\":\"\u{AC00}\"}}\(end)\(end)"
            for after in [": ping\(end)", ": ping\(end)\(end)", "data: {\"id\":4,", "\(end)\(end)"] {
                let watch = MCPReplyWatch(id: 3)
                XCTAssertTrue(watch.isAnswered(stream, Data((before + answer + after).utf8)), "\(end.utf8.map(\.self)) \(after)")
            }
            let whole = Data((before + answer).utf8)
            for first in 0..<whole.count {
                let watch = MCPReplyWatch(id: 3)
                let isEarly = end == "\r\n" && first == whole.count - 1
                XCTAssertEqual(watch.isAnswered(stream, whole.prefix(first)), isEarly, "\(first)")
                XCTAssertEqual(watch.isAnswered(stream, whole), !isEarly, "\(first)")
            }
            XCTAssertEqual(try MCPHTTPClient.reply(to: 3, in: whole + Data(": ping\(end)".utf8), contentType: "text/event-stream")["result"]?["word"],
                           .string("\u{AC00}"))
        }
    }

    func testCancellingEndsTheFirstRequestOnceNobodyWaitsForIt() async throws {
        let server = SilentConnectorServer()
        let client = MCPHTTPClient(endpoint: try XCTUnwrap(URL(string: "https://tools.example/mcp")), transport: server,
                                   clientVersion: "1")
        let calls = (0..<2).map { _ in Task { try await client.listTools() } }
        while await server.asked == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(500))
        calls[0].cancel()
        if case .success = await calls[0].result { XCTFail("no server answered") }
        try await Task.sleep(for: .milliseconds(500))
        let stillWaiting = await server.left
        XCTAssertEqual(stillWaiting, 0)
        calls[1].cancel()
        if case .success = await calls[1].result { XCTFail("no server answered") }
        try await Task.sleep(for: .milliseconds(500))
        let asked = await server.asked, left = await server.left
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(left, 1)
    }

    func testACancelledCallLeavesTheRenewalOfItsTokenRunning() async throws {
        let server = SilentConnectorServer(), credentials = InMemoryConnectorCredentialStore(), id = UUID()
        let url = try XCTUnwrap(URL(string: "https://tools.example/mcp"))
        try credentials.save(ConnectorCredential(kind: .oauth, accessToken: "old", refreshToken: "renews", expiresAt: .distantPast,
                                                 clientID: "client", tokenEndpoint: url), for: id)
        let session = ConnectorSession(id: id, endpoint: url, credentials: credentials, http: server, clientVersion: "1",
                                       now: { Date() })
        let call = Task { try await session.listTools() }
        while await server.asked == 0 { try await Task.sleep(for: .milliseconds(10)) }
        call.cancel()
        if case .success = await call.result { XCTFail("no server answered") }
        try await Task.sleep(for: .milliseconds(500))
        let left = await server.left
        XCTAssertEqual(left, 0)
    }

    func testARenewalThatAnswersLateLeavesANewSignInAlone() async throws {
        let server = SlowRenewalServer(), credentials = InMemoryConnectorCredentialStore(), id = UUID()
        let session = try renewingSession(server, credentials, id: id)
        let call = Task { try await session.listTools() }
        while await !server.isRenewing { try await Task.sleep(for: .milliseconds(10)) }
        call.cancel()
        _ = await call.result
        let signedIn = ConnectorCredential(kind: .oauth, accessToken: "other", refreshToken: "others")
        try credentials.save(signedIn, for: id)
        await session.use(signedIn)
        await server.answerRenewal()
        try await Task.sleep(for: .milliseconds(500))
        _ = try? await session.listTools()
        XCTAssertEqual(try credentials.load(id), signedIn)
        let tokens = await server.tokens
        XCTAssertEqual(tokens, ["Bearer other"])
    }

    func testACancelledRequestLeavesTheRenewalOfAnAccountsTokenRunning() async throws {
        let server = SlowRenewalServer(), credentials = InMemoryConnectorCredentialStore(), id = UUID()
        try credentials.save(ConnectorCredential(kind: .oauth, accessToken: "old", refreshToken: "renews", expiresAt: .distantPast,
                                                 clientID: "client", tokenEndpoint: URL(string: "https://tools.example/token")),
                             for: id)
        let session = OAuthAPISession(id: id, credentials: credentials, http: server, now: { Date() })
        let call = Task { try await session.accessToken() }
        while await !server.isRenewing { try await Task.sleep(for: .milliseconds(10)) }
        call.cancel()
        let late = Task {
            try await Task.sleep(for: .seconds(10))
            await server.answerRenewal()
        }
        if case .success = await call.result { XCTFail("the cancelled request waited for the renewal") }
        late.cancel()
        await server.answerRenewal()
        try await Task.sleep(for: .milliseconds(500))
        let token = try await session.accessToken()
        XCTAssertEqual(token, "new")
        XCTAssertEqual(try credentials.load(id)?.refreshToken, "renewed")
    }

    func testANewSignInOfAnAccountStaysWhenAnOlderRenewalAnswersLate() async throws {
        let server = SlowRenewalServer(), credentials = InMemoryConnectorCredentialStore(), id = UUID()
        try credentials.save(ConnectorCredential(kind: .oauth, accessToken: "old", refreshToken: "renews", expiresAt: .distantPast,
                                                 clientID: "client", tokenEndpoint: URL(string: "https://tools.example/token")),
                             for: id)
        let session = OAuthAPISession(id: id, credentials: credentials, http: server, now: { Date() })
        let call = Task { try await session.accessToken() }
        while await !server.isRenewing { try await Task.sleep(for: .milliseconds(10)) }
        let signedIn = ConnectorCredential(kind: .oauth, accessToken: "other", refreshToken: "others")
        try credentials.save(signedIn, for: id)
        await session.use(signedIn)
        await server.answerRenewal()
        let token = try await call.value
        XCTAssertEqual(token, "other")
        XCTAssertEqual(try credentials.load(id), signedIn)
    }

    func testAnOlderRenewalThatIsRefusedLeavesANewSignInAlone() async throws {
        let server = SlowRenewalServer(), credentials = InMemoryConnectorCredentialStore(), id = UUID()
        let session = try renewingSession(server, credentials, id: id, expiresAt: nil)
        let call = Task { try await session.listTools() }
        while await !server.isRenewing { try await Task.sleep(for: .milliseconds(10)) }
        let signedIn = ConnectorCredential(kind: .oauth, accessToken: "other", refreshToken: "others")
        try credentials.save(signedIn, for: id)
        await session.use(signedIn)
        await server.answerRenewal(status: 400)
        do {
            _ = try await call.value
            XCTFail("no server answered")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut, "\(error)") }
        let tokens = await server.tokens
        XCTAssertEqual(tokens, ["Bearer old", "Bearer other"])
    }

    func testAnAccountSignedOutDuringARenewalStaysSignedOut() async throws {
        let server = SlowRenewalServer(), credentials = InMemoryConnectorCredentialStore(), id = UUID()
        try credentials.save(ConnectorCredential(kind: .oauth, accessToken: "old", refreshToken: "renews", expiresAt: .distantPast,
                                                 clientID: "client", tokenEndpoint: URL(string: "https://tools.example/token")),
                             for: id)
        let session = OAuthAPISession(id: id, credentials: credentials, http: server, now: { Date() })
        let call = Task { try await session.accessToken() }
        while await !server.isRenewing { try await Task.sleep(for: .milliseconds(10)) }
        try credentials.delete(id)
        await server.answerRenewal()
        _ = try await call.value
        XCTAssertNil(try credentials.load(id))
    }

    func testTwoCallsWhoseSessionEndedShareTheNextOne() async throws {
        let server = EndedSessionServer()
        let client = MCPHTTPClient(endpoint: try XCTUnwrap(URL(string: "https://tools.example/mcp")), transport: server,
                                   clientVersion: "1")
        _ = try await client.listTools()
        await server.endSession()
        let calls = (0..<2).map { _ in Task { try await client.listTools() } }
        while await server.refusals.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        await server.refuseNext()
        while await server.sessions < 2 { try await Task.sleep(for: .milliseconds(10)) }
        await server.refuseNext()
        try await Task.sleep(for: .milliseconds(500))
        await server.openSession()
        for call in calls { _ = try await call.value }
        let sessions = await server.sessions
        XCTAssertEqual(sessions, 2)
    }

    private func renewingSession(_ server: SlowRenewalServer, _ credentials: InMemoryConnectorCredentialStore,
                                 id: UUID, expiresAt: Date? = .distantPast) throws -> ConnectorSession {
        let url = try XCTUnwrap(URL(string: "https://tools.example/mcp"))
        try credentials.save(ConnectorCredential(kind: .oauth, accessToken: "old", refreshToken: "renews", expiresAt: expiresAt,
                                                 clientID: "client", tokenEndpoint: url), for: id)
        return ConnectorSession(id: id, endpoint: url, credentials: credentials, http: server, clientVersion: "1", now: { Date() })
    }

    func testATokenRenewedAfterEveryCallLeftIsSaved() async throws {
        let server = SlowRenewalServer(), credentials = InMemoryConnectorCredentialStore(), id = UUID()
        let session = try renewingSession(server, credentials, id: id)
        let call = Task { try await session.listTools() }
        while await !server.isRenewing { try await Task.sleep(for: .milliseconds(10)) }
        call.cancel()
        if case .success = await call.result { XCTFail("no server answered") }
        await server.answerRenewal()
        _ = try? await session.listTools()
        XCTAssertEqual(try credentials.load(id)?.refreshToken, "renewed")
        let tokens = await server.tokens
        XCTAssertEqual(tokens, ["Bearer new"])
    }

    func testDiscoveryAddressesFollowTheMCPSpecificationOrder() {
        let named = URL(string: "https://mcp.linear.app/.well-known/oauth-protected-resource/mcp")!
        XCTAssertEqual(
            ConnectorOAuth.protectedResourceMetadataURLs(
                serverURL: URL(string: "https://mcp.linear.app/mcp")!,
                challenge: BearerChallenge(resourceMetadata: named)
            ).map(\.absoluteString),
            ["https://mcp.linear.app/.well-known/oauth-protected-resource/mcp",
             "https://mcp.linear.app/.well-known/oauth-protected-resource"]
        )
        XCTAssertEqual(
            ConnectorOAuth.authorizationServerMetadataURLs(issuer: URL(string: "https://github.com/login/oauth")!).map(\.absoluteString),
            ["https://github.com/.well-known/oauth-authorization-server/login/oauth",
             "https://github.com/.well-known/openid-configuration/login/oauth",
             "https://github.com/login/oauth/.well-known/openid-configuration"]
        )
        XCTAssertEqual(
            ConnectorOAuth.authorizationServerMetadataURLs(issuer: URL(string: "https://mcp.linear.app")!).map(\.absoluteString),
            ["https://mcp.linear.app/.well-known/oauth-authorization-server",
             "https://mcp.linear.app/.well-known/openid-configuration"]
        )
    }

    func testAServerWithoutResourceMetadataIsItsOwnAuthorizationServer() async throws {
        let server = FakeConnectorServer(publishesResourceMetadata: false)
        let plan = try await ConnectorOAuth.discover(
            serverURL: FakeConnectorServer.mcpURL,
            challenge: BearerChallenge(error: "invalid_token"),
            http: server
        )
        XCTAssertEqual(plan.server.authorizationEndpoint.absoluteString, "https://mcp.example.test/authorize")
        XCTAssertEqual(plan.resource, "https://mcp.example.test/mcp")
        XCTAssertNil(plan.scope)

        for page in ["https://auth.example.test/authorize", "http://127.0.0.1:8080/authorize", "http://localhost/authorize"] {
            XCTAssertTrue(ConnectorOAuth.isSignInPage(try XCTUnwrap(URL(string: page))), page)
        }
        for page in ["http://auth.example.test/authorize", "file:///Applications/Calculator.app", "smb://files.example.test/share",
                     "x-apple.systempreferences:com.apple.preference.security", "https:///authorize"] {
            XCTAssertFalse(ConnectorOAuth.isSignInPage(try XCTUnwrap(URL(string: page))), page)
        }
        let elsewhere = FakeConnectorServer(publishesResourceMetadata: false, authorizationEndpoint: "file:///tmp/authorize")
        do {
            _ = try await ConnectorOAuth.discover(serverURL: FakeConnectorServer.mcpURL,
                                                  challenge: BearerChallenge(error: "invalid_token"), http: elsewhere)
            XCTFail("A sign-in page that is no web page is not used")
        } catch {
            XCTAssertEqual(error as? ConnectorOAuthError, .noAuthorizationServer)
        }
    }

    func testResourceMetadataMustNameTheServer() async throws {
        for (first, second) in [("mcp.linear.app", "linear.app"), ("mcp.atlassian.com", "auth.atlassian.com"),
                                ("MCP.Example.com.", "example.com"), ("mcp.example.co.uk", "login.example.co.uk"),
                                ("mcp.example.co.kr", "example.co.kr"), ("huggingface.co", "auth.huggingface.co"),
                                ("my.vercel.app", "my.vercel.app"), ("127.0.0.1", "127.0.0.1")] {
            XCTAssertTrue(ConnectorOAuth.sameSite(first, second), "\(first) \(second)")
        }
        for (first, second) in [("mcp.example.com", "github.com"), ("a.co.uk", "b.co.uk"), ("example.co.kr", "example.or.kr"),
                                ("mine.vercel.app", "theirs.vercel.app"), ("one.supabase.co", "two.supabase.co"), ("x.us-east-1.amazonaws.com", "y.us-east-1.amazonaws.com"),
                                ("localhost", "127.0.0.1"), ("10.0.0.1", "10.0.0.2"), ("co.uk", "example.co.uk")] {
            XCTAssertFalse(ConnectorOAuth.sameSite(first, second), "\(first) \(second)")
        }
        XCTAssertNil(ConnectorSignInConfirmation(connector: "Linear", serverURL: URL(string: "https://mcp.linear.app/mcp")!,
                                                 signInPage: URL(string: "https://linear.app/oauth/authorize")!))
        XCTAssertEqual(
            ConnectorSignInConfirmation(connector: "Linear", serverURL: URL(string: "https://mcp.example.com:8443/mcp")!,
                                        signInPage: URL(string: "https://github.com/login/oauth/authorize")!),
            ConnectorSignInConfirmation(connector: "Linear", serverHost: "mcp.example.com:8443", signInHost: "github.com"))

        let server = URL(string: "https://mcp.example.test/mcp")!
        for named in ["https://mcp.example.test/mcp", "https://MCP.example.test:443/mcp/", "https://mcp.example.test",
                      "https://mcp.example.test/"] {
            XCTAssertTrue(ConnectorOAuth.resource(named, covers: server), named)
        }
        for named in ["https://other.example.test/mcp", "http://mcp.example.test/mcp", "https://mcp.example.test:8443/mcp",
                      "https://mcp.example.test/mcp/v2", "https://mcp.example.test/mc", "not a url"] {
            XCTAssertFalse(ConnectorOAuth.resource(named, covers: server), named)
        }

        let elsewhere = URL(string: "https://elsewhere.example.test/mcp")!
        let metadata = URL(string: "https://mcp.example.test/.well-known/oauth-protected-resource/mcp")!
        let fake = FakeConnectorServer()
        do {
            _ = try await ConnectorOAuth.discover(serverURL: elsewhere, challenge: BearerChallenge(resourceMetadata: metadata),
                                                  http: fake)
            XCTFail("Metadata naming another server is not used")
        } catch {
            XCTAssertEqual(error as? ConnectorOAuthError, .resourceMismatch("https://mcp.example.test/mcp"))
        }
        XCTAssertFalse(fake.requests.contains { $0.url?.host() == "auth.example.test" })
    }

    func testTheAuthorizationRequestCarriesPKCEStateAndResource() throws {
        let plan = OAuthPlan(
            server: OAuthAuthorizationServer(
                authorizationEndpoint: URL(string: "https://auth.example.test/authorize?prompt=consent")!,
                tokenEndpoint: URL(string: "https://auth.example.test/token")!
            ),
            resource: "https://mcp.example.test/mcp",
            scope: "read write"
        )
        let url = ConnectorOAuth.authorizationURL(
            plan: plan,
            client: OAuthClient(id: "client+1", authMethod: "none"),
            redirectURI: URL(string: "http://127.0.0.1:5555/callback")!,
            state: "s1",
            codeChallenge: "c1"
        )
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["prompt"], "consent", "The endpoint's own query stays")
        XCTAssertEqual(items["response_type"], "code")
        XCTAssertEqual(items["client_id"], "client+1")
        XCTAssertTrue(url.absoluteString.contains("client_id=client%2B1"))
        XCTAssertEqual(items["redirect_uri"], "http://127.0.0.1:5555/callback")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["code_challenge"], "c1")
        XCTAssertEqual(items["state"], "s1")
        XCTAssertEqual(items["resource"], "https://mcp.example.test/mcp")
        XCTAssertEqual(items["scope"], "read write")

        XCTAssertEqual(try ConnectorOAuth.code(fromCallback: URL(string: "http://127.0.0.1:5555/callback?code=abc&state=s1")!, expectedState: "s1"), "abc")
        XCTAssertThrowsError(try ConnectorOAuth.code(fromCallback: URL(string: "http://127.0.0.1:5555/callback?code=abc&state=other")!, expectedState: "s1")) {
            XCTAssertEqual($0 as? ConnectorOAuthError, .stateMismatch)
        }
        XCTAssertThrowsError(try ConnectorOAuth.code(fromCallback: URL(string: "http://127.0.0.1:5555/callback?error=access_denied&state=s1")!, expectedState: "s1")) {
            XCTAssertEqual($0 as? ConnectorOAuthError, .declined)
        }
        XCTAssertThrowsError(try ConnectorOAuth.code(fromCallback: URL(string: "http://127.0.0.1:5555/callback?error=invalid_scope&error_description=Unknown%20scope&state=s1")!, expectedState: "s1")) {
            XCTAssertEqual($0 as? ConnectorOAuthError, .authorizationDenied("Unknown scope"))
        }
    }

    func testThePKCEChallengeIsTheRFC7636Example() {
        XCTAssertEqual(
            ConnectorOAuth.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", sha256: MacOAuthUserAgent.sha256),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
        XCTAssertEqual(ConnectorOAuth.randomToken().count, 43)
        XCTAssertNotEqual(ConnectorOAuth.randomToken(), ConnectorOAuth.randomToken())
    }

    func testAConfidentialClientSendsItsSecretTheWayItRegistered() async throws {
        let server = FakeConnectorServer(authMethods: ["client_secret_basic"])
        let plan = try await ConnectorOAuth.discover(serverURL: FakeConnectorServer.mcpURL, challenge: nil, http: server)
        let client = try await ConnectorOAuth.register(with: plan.server, redirectURI: URL(string: "http://127.0.0.1:1/callback")!, http: server)
        XCTAssertEqual(client.authMethod, "client_secret_basic")
        XCTAssertEqual(client.secret, "secret-1")
        let registration = try XCTUnwrap(server.requests.last { $0.url?.path() == "/register" })
        let body = try JSONDecoder().decode(ToolJSON.self, from: registration.httpBody ?? Data())
        XCTAssertEqual(body["token_endpoint_auth_method"], .string("client_secret_basic"))
        XCTAssertEqual(body["redirect_uris"], .array([.string("http://127.0.0.1:1/callback")]))

        server.expectedVerifier = "v1"
        _ = try await ConnectorOAuth.exchange(
            code: FakeConnectorServer.code, verifier: "v1", plan: plan, client: client,
            redirectURI: URL(string: "http://127.0.0.1:1/callback")!, http: server, now: Date()
        )
        XCTAssertTrue(server.verifierMatched)
        let token = try XCTUnwrap(server.requests.last { $0.url?.path() == "/token" })
        XCTAssertEqual(token.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("client-1:secret-1".utf8).base64EncodedString())
        XCTAssertFalse(FakeConnectorServer.form(token)["client_secret"] != nil, "A basic client keeps its secret out of the form")
    }

    private func makeCenter(
        server: FakeConnectorServer,
        agent: FakeUserAgent? = FakeUserAgent(),
        credentials: InMemoryConnectorCredentialStore = InMemoryConnectorCredentialStore(),
        repository: InMemoryConnectorRepository = InMemoryConnectorRepository(),
        now: @escaping @Sendable () -> Date = { Date() },
        toolCallLimit: Duration = AgentToolTimeLimits.connectorCall
    ) -> ConnectorCenter {
        var environment = ConnectorCenter.Environment(
            repository: repository,
            credentials: credentials,
            http: server,
            userAgent: agent,
            sha256: MacOAuthUserAgent.sha256,
            clientVersion: "9.9",
            now: now,
            refreshRetrySleep: { _ in }
        )
        environment.toolCallLimit = toolCallLimit
        environment.toolRetrySleep = { _ in }
        return ConnectorCenter(environment: environment)
    }

    func testConnectingSignsInOnceAndOffersTheServersTools() async throws {
        let server = FakeConnectorServer()
        let agent = FakeUserAgent()
        let credentials = InMemoryConnectorCredentialStore()
        let repository = InMemoryConnectorRepository()
        let center = makeCenter(server: server, agent: agent, credentials: credentials, repository: repository)
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        XCTAssertFalse(center.offersTools)

        center.connect(record.id)
        await center.waitForConnection(record.id)

        XCTAssertNil(center.failures[record.id])
        let connected = try XCTUnwrap(center.record(record.id))
        XCTAssertEqual(connected.status, .connected)
        XCTAssertEqual(connected.authorization, .oauth)
        XCTAssertEqual(connected.tools.count, 3, "Both pages of tools/list")
        XCTAssertTrue(center.offersTools)
        XCTAssertEqual(repository.records, center.connectors, "Saved as it changes")

        let opened = try XCTUnwrap(agent.opened.first)
        XCTAssertEqual(opened.host(), "auth.example.test")
        XCTAssertTrue(agent.confirmations.isEmpty, "A sign-in page on the server's own site is opened without asking")
        let credential = try XCTUnwrap(credentials.load(record.id))
        XCTAssertEqual(credential.accessToken, "access-1")
        XCTAssertEqual(credential.refreshToken, "refresh-1")
        XCTAssertEqual(credential.clientID, "client-1")
        XCTAssertEqual(credential.resource, "https://mcp.example.test/mcp")
        XCTAssertEqual(credential.scope, "read write")
        let tokenForm = FakeConnectorServer.form(try XCTUnwrap(server.requests.last { $0.url?.path() == "/token" }))
        let openedQuery = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(
            openedQuery.first { $0.name == "code_challenge" }?.value,
            ConnectorOAuth.codeChallenge(for: try XCTUnwrap(tokenForm["code_verifier"]), sha256: MacOAuthUserAgent.sha256),
            "The token request proves the verifier behind the challenge the browser carried"
        )
        XCTAssertEqual(openedQuery.first { $0.name == "scope" }?.value, "read write")
        XCTAssertEqual(tokenForm["redirect_uri"], FakeUserAgent.redirect.absoluteString)
        XCTAssertEqual(tokenForm["client_id"], "client-1")
        XCTAssertEqual(tokenForm["resource"], "https://mcp.example.test/mcp")

        let list = try XCTUnwrap(server.requests.last { FakeConnectorServer.rpcMethod($0) == "tools/list" })
        XCTAssertEqual(list.value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
        XCTAssertEqual(list.value(forHTTPHeaderField: "Mcp-Session-Id"), "session-1")
        XCTAssertEqual(list.value(forHTTPHeaderField: "MCP-Protocol-Version"), "2025-06-18")
        XCTAssertEqual(list.value(forHTTPHeaderField: "Accept"), "application/json, text/event-stream")
        XCTAssertTrue(server.requests.contains { FakeConnectorServer.rpcMethod($0) == "notifications/initialized" })

        let tools = await center.connectorTools(for: ConnectorToolContext())
        XCTAssertEqual(tools.compactMap { $0["name"]?.stringValue }, ["example_list_issues", "example_create_issue", "example_whoami"])
        XCTAssertEqual(tools.first?["description"], .string("[Example] List issues"))
        XCTAssertEqual(tools.first?["title"], .string("Example: list_issues"), "No title: the tool's name")
        XCTAssertEqual(tools[1]["title"], .string("Example: Create issue"))
        XCTAssertEqual(tools.first?["annotations"]?["readOnlyHint"], .bool(true))
        let reads = center.readOnlyToolNames(for: ConnectorToolContext())
        XCTAssertTrue(reads.contains("example_list_issues"), "\(reads)")
        XCTAssertFalse(reads.contains("example_create_issue"))
        XCTAssertEqual(tools.last?["inputSchema"], .object(["type": .string("object")]), "A tool with no schema gets an empty object one")

        let result = try XCTUnwrapAsync(await center.callConnectorTool(named: "example_create_issue", arguments: .object(["title": .string("Hi")]), for: ConnectorToolContext()))
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.content, [.json(.object(["type": .string("text"), "text": .string("created Hi")])),
                                        .json(.object(["type": .string("resource_link"), "uri": .string("https://example.test/1"), "name": .string("1")]))])
        XCTAssertEqual(result.structuredContent, .object(["id": .integer(1)]))
        let call = try XCTUnwrap(server.requests.last { FakeConnectorServer.rpcMethod($0) == "tools/call" })
        XCTAssertEqual(FakeConnectorServer.rpcParams(call)?["name"], .string("create_issue"))
        let unknown = await center.callConnectorTool(named: "other_tool", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertNil(unknown, "A name no connector owns is left to the broker")
    }

    func testAnExpiringTokenIsRefreshedBeforeTheCallAndARefusedOneAfter() async throws {
        let server = FakeConnectorServer()
        let credentials = InMemoryConnectorCredentialStore()
        let clock = TestClock()
        let center = makeCenter(server: server, credentials: credentials, now: { clock.now })
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertEqual(try credentials.load(record.id)?.accessToken, "access-1")

        clock.now = clock.now.addingTimeInterval(3_590)
        let refusedBefore = server.refusedRequests
        _ = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(try credentials.load(record.id)?.accessToken, "access-2")
        XCTAssertEqual(try credentials.load(record.id)?.refreshToken, "refresh-1", "A server that does not rotate keeps the old refresh token")
        XCTAssertEqual(server.refusedRequests, refusedBefore)
        let refresh = FakeConnectorServer.form(try XCTUnwrap(server.requests.last { $0.url?.path() == "/token" }))
        XCTAssertEqual(refresh["grant_type"], "refresh_token")
        XCTAssertEqual(refresh["resource"], "https://mcp.example.test/mcp")

        server.validTokens.remove("access-2")
        let retried = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(retried?.isError, false)
        XCTAssertEqual(try credentials.load(record.id)?.accessToken, "access-3")

        server.validTokens.removeAll()
        server.refreshWorks = false
        let refused = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(refused?.isError, true)
        XCTAssertTrue(refused?.text.contains("sign in again") == true, refused?.text ?? "")
        XCTAssertEqual(center.record(record.id)?.status, .signInRequired)
        XCTAssertFalse(center.offersTools)
        let stillListed = await center.connectorTools(for: ConnectorToolContext()).compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(stillListed, ["example_list_issues", "example_create_issue", "example_whoami"],
                       "Signing in again needs no new list")
        let afterwards = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertTrue(afterwards?.text.contains("needs the user to sign in again") == true, afterwards?.text ?? "")
        center.disconnect(record.id)
        let disconnected = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertNil(disconnected, "Disconnecting forgets the remote tool list")
        let afterDisconnect = await center.connectorTools(for: ConnectorToolContext())
        XCTAssertTrue(afterDisconnect.isEmpty, "A connector the user disconnected leaves the list")
    }

    func testARefreshTheServerCannotAnswerNowKeepsTheSignInAndTriesAgain() async throws {
        let server = FakeConnectorServer()
        let credentials = InMemoryConnectorCredentialStore()
        let clock = TestClock()
        let center = makeCenter(server: server, credentials: credentials, now: { clock.now })
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)

        clock.now = clock.now.addingTimeInterval(3_700)
        server.validTokens.remove("access-1")
        server.failNextTokenRequests([.offline])
        var before = server.tokenRequests
        let recovered = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(recovered?.isError, false, recovered?.text ?? "")
        XCTAssertEqual(server.tokenRequests - before, 2)
        XCTAssertEqual(try credentials.load(record.id)?.accessToken, "access-2")
        let other = try await center.add(name: "Other", serverURL: FakeConnectorServer.mcpURL)
        center.connect(other.id)
        await center.waitForConnection(other.id)

        clock.now = clock.now.addingTimeInterval(3_700)
        server.validTokens.removeAll()
        server.failNextTokenRequests([.offline, .status(503), .status(429), .status(502), .status(500), .offline])
        before = server.tokenRequests
        let failed = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(failed?.isError, true)
        XCTAssertTrue(failed?.text.contains("Could not renew Example's sign-in just now") == true, failed?.text ?? "")
        XCTAssertEqual(server.tokenRequests - before, 3, "The early refresh tries three times; the refused call does not start over")
        XCTAssertEqual(center.record(record.id)?.status, .connected)
        XCTAssertTrue(center.offersTools)
        XCTAssertEqual(try credentials.load(record.id)?.refreshToken, "refresh-1", "The sign-in is kept")

        server.failNextTokenRequests([.offline, .offline, .offline])
        center.connect(record.id)
        await center.waitForConnection(record.id)
        let kept = try XCTUnwrap(center.record(record.id))
        XCTAssertNotNil(center.failures[record.id])
        XCTAssertEqual(ConnectorSettingsState.make(kept, in: center), .connected(tools: kept.offeredTools.count))
        XCTAssertEqual(ConnectorSettingsState.note(kept, in: center), center.failures[record.id])
        XCTAssertEqual(ConnectorSettingsState.ordered(center).map(\.id), [record.id, other.id])

        server.failNextTokenRequests([])
        let later = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(later?.isError, false, later?.text ?? "")
        XCTAssertEqual(center.record(record.id)?.status, .connected)
    }

    func testAnotherCopysRefreshIsReadFromTheStoreInsteadOfSpendingTheOldToken() async throws {
        let server = FakeConnectorServer()
        server.rotatesRefreshTokens = true
        let credentials = InMemoryConnectorCredentialStore()
        let repository = InMemoryConnectorRepository()
        let clock = TestClock()
        let first = makeCenter(server: server, credentials: credentials, repository: repository, now: { clock.now })
        let record = try await first.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        first.connect(record.id)
        await first.waitForConnection(record.id)
        let second = makeCenter(server: server, credentials: credentials, repository: repository, now: { clock.now })
        let warmUp = await second.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(warmUp?.isError, false)

        clock.now = clock.now.addingTimeInterval(3_590)
        _ = await first.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        let rotated = try XCTUnwrap(try credentials.load(record.id))
        XCTAssertEqual(rotated.refreshToken, "refresh-r1")

        let before = server.tokenRequests
        let result = await second.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(result?.isError, false, result?.text ?? "")
        XCTAssertEqual(server.tokenRequests, before)
        XCTAssertEqual(second.record(record.id)?.status, .connected)
        XCTAssertEqual(try credentials.load(record.id), rotated)
    }

    func testARefusalRightAfterAnotherCopysRefreshTakesThatCopysTokens() async throws {
        let server = FakeConnectorServer()
        server.rotatesRefreshTokens = true
        let credentials = InMemoryConnectorCredentialStore()
        let clock = TestClock()
        let center = makeCenter(server: server, credentials: credentials, now: { clock.now })
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        let signedIn = try XCTUnwrap(try credentials.load(record.id))

        clock.now = clock.now.addingTimeInterval(3_590)
        let id = record.id
        let now = clock.now
        server.beforeRefresh = { [server, credentials] in
            server.beforeRefresh = nil
            let (access, refresh) = server.refreshElsewhere()
            var other = signedIn
            other.accessToken = access
            other.refreshToken = refresh
            other.expiresAt = now.addingTimeInterval(3_600)
            try? credentials.save(other, for: id)
        }
        let result = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(result?.isError, false, result?.text ?? "")
        XCTAssertEqual(center.record(record.id)?.status, .connected)
        XCTAssertEqual(try credentials.load(record.id)?.refreshToken, "refresh-r1", "The other copy's save stands")
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer access-2")
    }

    func testOnlyARealRefusalOfTheTokenRequestSignsOut() async throws {
        let server = FakeConnectorServer()
        let credentials = InMemoryConnectorCredentialStore()
        let clock = TestClock()
        let center = makeCenter(server: server, credentials: credentials, now: { clock.now })
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        clock.now = clock.now.addingTimeInterval(3_700)
        server.validTokens.removeAll()
        server.failNextTokenRequests([.status(401)])
        let refused = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertTrue(refused?.text.contains("sign in again") == true, refused?.text ?? "")
        XCTAssertEqual(center.record(record.id)?.status, .signInRequired)
    }

    func testARefusedGrantSignsOutWhateverTheStatusAndAnUnreadableReplyDoesNot() async throws {
        let refusals = ["invalid_grant", "invalid_refresh_token", "token_revoked", "token_expired", "invalid_auth",
                        "account_inactive"].map { (200, #"{"ok":false,"error":"\#($0)"}"#) }
            + [(400, #"{"error":"invalid_grant"}"#), (401, #"{"error":"invalid_grant"}"#)]
        let temporary = [
            (200, "<html><body>Sign in to this Wi-Fi network</body></html>"), (200, ""), (200, #"{"ok":true}"#),
            (200, #"{"ok":false,"error":"internal_error"}"#), (200, #"{"error":"temporarily_unavailable"}"#),
            (400, #"{"error":"server_error"}"#), (408, ""), (429, #"{"ok":false,"error":"ratelimited"}"#),
            (503, #"{"error":"invalid_grant"}"#)
        ]
        for (replies, signsOut) in [(refusals, true), (temporary, false)] {
            for (status, body) in replies {
                let server = FakeConnectorServer()
                let credentials = InMemoryConnectorCredentialStore()
                let clock = TestClock()
                let center = makeCenter(server: server, credentials: credentials, now: { clock.now })
                let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
                center.connect(record.id)
                await center.waitForConnection(record.id)
                let credential = try XCTUnwrap(try credentials.load(record.id))

                server.failNextTokenRequests([.reply(status, body)])
                do {
                    _ = try await ConnectorOAuth.refresh(credential, http: server, now: clock.now)
                    XCTFail("\(status) \(body)")
                } catch ConnectorOAuthError.invalidGrant {
                    XCTAssertTrue(signsOut, "\(status) \(body)")
                } catch ConnectorOAuthError.serverUnavailable {
                    XCTAssertFalse(signsOut, "\(status) \(body)")
                }

                clock.now = clock.now.addingTimeInterval(3_700)
                server.validTokens.removeAll()
                server.failNextTokenRequests(Array(repeating: .reply(status, body), count: 3))
                let before = server.tokenRequests
                let result = await center.callConnectorTool(
                    named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
                XCTAssertEqual(result?.isError, true, "\(status) \(body)")
                XCTAssertEqual(server.tokenRequests - before, signsOut ? 1 : 3, "\(status) \(body)")
                XCTAssertEqual(center.record(record.id)?.status, signsOut ? .signInRequired : .connected, "\(status) \(body)")
                XCTAssertEqual(result?.text.contains("sign in again"), signsOut, result?.text ?? "")
            }
        }
    }

    func testACallEndsWithinItsLimitAndOnlyAReadIsSentAgain() async throws {
        let server = FakeConnectorServer()
        let center = makeCenter(server: server, toolCallLimit: .seconds(1))
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        func call(_ name: String, _ arguments: [String: ToolJSON] = [:]) async -> AgentToolResult? {
            await center.callConnectorTool(named: name, arguments: .object(arguments), for: ConnectorToolContext())
        }
        func calls() -> Int { server.requests.filter { FakeConnectorServer.rpcMethod($0) == "tools/call" }.count }

        server.callDelay = .seconds(60)
        let started = ContinuousClock.now
        let write = await call("example_create_issue", ["title": .string("Hi")])
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(30), "The limit ends the call, not the server")
        XCTAssertEqual(write?.failure?.kind, .outcomeUnknown, write?.text ?? "")
        XCTAssertEqual(write?.failure?.retry, .afterChecking)
        XCTAssertTrue(write?.text.contains("Whether example_create_issue took effect is unknown") == true, write?.text ?? "")
        let read = await call("example_list_issues")
        XCTAssertEqual(read?.failure?.kind, .timedOut, read?.text ?? "")
        XCTAssertEqual(read?.failure?.retry, .later)
        server.callDelay = nil

        var before = calls()
        server.failNextCalls([.networkConnectionLost])
        let readAgain = await call("example_list_issues")
        XCTAssertEqual(readAgain?.isError, false, readAgain?.text ?? "")
        XCTAssertEqual(calls(), before + 2, "A read the server could not answer goes once more")
        before = calls()
        server.failNextCalls([.networkConnectionLost])
        let writeOnce = await call("example_create_issue", ["title": .string("Hi")])
        XCTAssertEqual(writeOnce?.failure?.kind, .outcomeUnknown, writeOnce?.text ?? "")
        XCTAssertEqual(calls(), before + 1, "A call that changes something goes once")
        server.failNextCalls([.cannotConnectToHost])
        let unsent = await call("example_create_issue", ["title": .string("Hi")])
        XCTAssertEqual(unsent?.failure?.kind, .unreachable, unsent?.text ?? "")
        XCTAssertEqual(unsent?.failure?.retry, .later)

        let refused = await call("example_create_issue")
        XCTAssertEqual(refused?.failure?.kind, .invalidArguments, refused?.text ?? "")
        XCTAssertEqual(refused?.failure?.retry, .withChanges)
        XCTAssertEqual(refused?.text, "Example refused the arguments: MCP error -32602: Input validation error: Invalid "
                       + "arguments for tool create_issue: title: Required (expected string)")
    }

    func testTheServerForgettingTheSessionStartsANewOne() async throws {
        let server = FakeConnectorServer()
        let center = makeCenter(server: server)
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        let initializations = server.requests.filter { FakeConnectorServer.rpcMethod($0) == "initialize" }.count
        server.forgetSessions()
        let result = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(result?.isError, false)
        XCTAssertEqual(server.requests.filter { FakeConnectorServer.rpcMethod($0) == "initialize" }.count, initializations + 1)
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "Mcp-Session-Id"), "session-2")
    }

    func testAServerWithoutSignInConnectsDirectlyAndAPastedTokenIsSentAsIs() async throws {
        let open = FakeConnectorServer(requiresToken: false)
        let center = makeCenter(server: open, agent: nil)
        let record = try await center.add(name: "Docs", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertEqual(center.record(record.id)?.authorization, ConnectorRecord.Authorization.none)
        XCTAssertEqual(center.record(record.id)?.status, .connected)

        let guarded = FakeConnectorServer()
        guarded.validTokens.insert("pasted")
        let credentials = InMemoryConnectorCredentialStore()
        let tokenCenter = makeCenter(server: guarded, agent: nil, credentials: credentials)
        let good = try await tokenCenter.add(name: "GitHub", serverURL: FakeConnectorServer.mcpURL, token: "  pasted \n")
        XCTAssertEqual(try credentials.load(good.id), .token("pasted").bound(to: "https://mcp.example.test/mcp"))
        tokenCenter.connect(good.id)
        await tokenCenter.waitForConnection(good.id)
        XCTAssertEqual(tokenCenter.record(good.id)?.status, .connected)
        XCTAssertEqual(guarded.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer pasted")

        let bad = try await tokenCenter.add(name: "GitHub", serverURL: FakeConnectorServer.mcpURL, token: "wrong")
        XCTAssertEqual(tokenCenter.record(bad.id)?.slug, "github2")
        tokenCenter.connect(bad.id)
        await tokenCenter.waitForConnection(bad.id)
        XCTAssertEqual(tokenCenter.record(bad.id)?.status, .notConnected)
        XCTAssertEqual(tokenCenter.failures[bad.id], L10n.string("The server did not accept the access token."))
        XCTAssertFalse(guarded.requests.contains { $0.url?.path() == "/register" }, "A token connector never starts a sign-in")
    }

    private final class HeldCredentials: ConnectorCredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var isHeld = true

        func release() { lock.withLock { isHeld = false } }

        func load(_ id: UUID) throws -> ConnectorCredential? {
            if lock.withLock({ isHeld }) { throw CocoaError(.fileReadNoPermission) }
            return .token("pasted")
        }

        func save(_ credential: ConnectorCredential, for id: UUID) throws {}
        func delete(_ id: UUID) throws {}
    }

    func testATokenThatCouldNotBeReadIsReadAgainAtTheNextCall() async throws {
        let server = FakeConnectorServer(), credentials = HeldCredentials()
        server.validTokens.insert("pasted")
        let tool = ToolJSON.object(["name": .string("whoami"), "inputSchema": .object(["type": .string("object")])])
        let record = ConnectorRecord(name: "Example", slug: "example", serverURL: FakeConnectorServer.mcpURL,
                                     authorization: .token, status: .connected, tools: [tool], toolsUpdatedAt: Date())
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(records: [record]), credentials: credentials, http: server,
            userAgent: nil, sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9"))
        let refused = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(refused?.failure?.retry, .later)
        XCTAssertEqual(center.record(record.id)?.status, .connected)
        XCTAssertNotNil(center.failures[record.id])
        XCTAssertTrue(server.requests.isEmpty)

        credentials.release()
        let answered = await center.callConnectorTool(named: "example_whoami", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(answered?.isError, false, answered?.text ?? "")
        XCTAssertNil(center.failures[record.id])
    }

    func testASecretGoesOnlyWhereItIsBound() async throws {
        let server = FakeConnectorServer(publishesResourceMetadata: false)
        server.validTokens.insert("pasted")
        let destination = "https://mcp.example.test/mcp"
        let saved = ConnectorRecord(name: "Saved", slug: "saved", serverURL: FakeConnectorServer.mcpURL, authorization: .token)
        let moved = ConnectorRecord(name: "Moved", slug: "moved", serverURL: URL(string: "https://elsewhere.example.test/mcp")!,
                                    authorization: .token)
        let client = ConnectorRecord(name: "Client", slug: "client", serverURL: URL(string: "https://mcp.example.test/other")!,
                                     authorization: .oauth, oauthClientID: "client-x")
        XCTAssertEqual(saved.credentialDestination, destination)
        let credentials = InMemoryConnectorCredentialStore([
            saved.id: .token("pasted"),
            moved.id: .token("pasted").bound(to: destination),
            client.id: .client(id: "client-x", secret: "secret-x").bound(to: destination)
        ])
        let center = makeCenter(server: server, credentials: credentials,
                                repository: InMemoryConnectorRepository(records: [saved, moved, client]))

        center.connect(saved.id)
        await center.waitForConnection(saved.id)
        XCTAssertEqual(center.record(saved.id)?.status, .connected, center.failures[saved.id] ?? "")
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer pasted")
        XCTAssertEqual(try credentials.load(saved.id), .token("pasted").bound(to: destination))

        center.connect(moved.id)
        await center.waitForConnection(moved.id)
        let elsewhere = server.requests.filter { $0.url?.host() == "elsewhere.example.test" }
        XCTAssertFalse(elsewhere.isEmpty)
        XCTAssertTrue(elsewhere.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        XCTAssertEqual(try credentials.load(moved.id), .token("pasted").bound(to: destination), "It stays bound where it was")

        center.connect(client.id)
        await center.waitForConnection(client.id)
        let tokenRequest = try XCTUnwrap(server.requests.last { $0.url?.path() == "/token" })
        XCTAssertEqual(FakeConnectorServer.form(tokenRequest)["client_id"], "client-x")
        XCTAssertFalse(server.requests.contains { String(decoding: $0.httpBody ?? Data(), as: UTF8.self).contains("secret-x") })
        XCTAssertNil(tokenRequest.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try credentials.load(client.id)?.destination, "https://mcp.example.test/other",
                       "The sign-in for the other address replaces the credential")
    }

    func testAServerWithoutDynamicRegistrationAsksForAToken() async throws {
        let server = FakeConnectorServer(supportsRegistration: false)
        let center = makeCenter(server: server)
        let record = try await center.add(name: "Slack", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertEqual(center.record(record.id)?.status, .notConnected)
        XCTAssertEqual(center.failures[record.id], ConnectorOAuthError.noDynamicRegistration.errorDescription)
    }

    func testAConnectorWithoutRegistrationConnectsOnceATokenIsGiven() async throws {
        let server = FakeConnectorServer(supportsRegistration: false)
        server.validTokens.insert("personal")
        let credentials = InMemoryConnectorCredentialStore()
        let center = makeCenter(server: server, credentials: credentials)
        let record = try await center.add(name: "GitHub", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertNotNil(center.failures[record.id])

        try await center.useToken(" personal ", for: record.id)
        await center.waitForConnection(record.id)
        XCTAssertNil(center.failures[record.id])
        XCTAssertEqual(center.record(record.id)?.authorization, .token)
        XCTAssertEqual(center.record(record.id)?.status, .connected)
        XCTAssertEqual(try credentials.load(record.id), .token("personal").bound(to: record.credentialDestination))
    }

    func testCancellingASignInLeavesTheConnectorAsItWas() async throws {
        let server = FakeConnectorServer()
        let agent = FakeUserAgent(answers: false)
        let center = makeCenter(server: server, agent: agent)
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        while center.activity[record.id] != .waitingForBrowser { await Task.yield() }
        center.cancelConnect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertNil(center.activity[record.id])
        XCTAssertNil(center.failures[record.id])
        XCTAssertEqual(center.record(record.id)?.status, .notConnected)

        let elsewhere = FakeConnectorServer(authorizationHost: "login.other.test")
        let asking = FakeUserAgent()
        asking.confirms = false
        let credentials = InMemoryConnectorCredentialStore()
        let other = makeCenter(server: elsewhere, agent: asking, credentials: credentials)
        let linked = try await other.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        other.connect(linked.id)
        await other.waitForConnection(linked.id)
        XCTAssertEqual(asking.confirmations, [ConnectorSignInConfirmation(
            connector: "Example", serverHost: "mcp.example.test", signInHost: "login.other.test")])
        XCTAssertTrue(asking.opened.isEmpty)
        XCTAssertTrue(asking.loopbackPorts.isEmpty)
        XCTAssertFalse(elsewhere.requests.contains { $0.url?.path() == "/register" })
        XCTAssertNil(try credentials.load(linked.id))
        XCTAssertNil(other.failures[linked.id])
        XCTAssertEqual(other.record(linked.id)?.status, .notConnected)
        XCTAssertNil(other.record(linked.id)?.approvedSignIn)

        asking.confirms = true
        other.connect(linked.id)
        await other.waitForConnection(linked.id)
        XCTAssertEqual(other.record(linked.id)?.status, .connected)
        XCTAssertEqual(asking.opened.first?.host(), "login.other.test")
        other.reconnect(linked.id)
        await other.waitForConnection(linked.id)
        XCTAssertEqual(asking.opened.count, 2)
        XCTAssertEqual(asking.confirmations.count, 2, "Signing in again on the same page does not ask again")

        let todoist = try XCTUnwrap(ConnectorPreset.preset(id: "todoist"))
        let vetted = FakeConnectorServer(authorizationHost: "todoist.com", serverHost: "ai.todoist.net")
        let trusting = FakeUserAgent()
        trusting.confirms = false
        let directory = makeCenter(server: vetted, agent: trusting)
        let listed = try await directory.add(name: "", serverURL: todoist.serverURL, preset: todoist)
        directory.connect(listed.id)
        await directory.waitForConnection(listed.id)
        XCTAssertTrue(trusting.confirmations.isEmpty)
        XCTAssertEqual(trusting.opened.first?.host(), "todoist.com")
        XCTAssertEqual(directory.record(listed.id)?.status, .connected)
        XCTAssertNil(directory.record(listed.id)?.approvedSignIn)

        for (server, address) in [(FakeConnectorServer(authorizationHost: "todoist.com"), FakeConnectorServer.mcpURL),
                                  (FakeConnectorServer(authorizationHost: "login.other.test", serverHost: "ai.todoist.net"),
                                   todoist.serverURL)] {
            let wary = FakeUserAgent()
            wary.confirms = false
            let center = makeCenter(server: server, agent: wary)
            let moved = try await center.add(name: "", serverURL: address, preset: todoist)
            center.connect(moved.id)
            await center.waitForConnection(moved.id)
            XCTAssertEqual(wary.confirmations.count, 1, address.absoluteString)
            XCTAssertTrue(wary.opened.isEmpty, address.absoluteString)
        }
    }

    func testDisconnectAndRemoveForgetTheCredential() async throws {
        let server = FakeConnectorServer()
        let credentials = InMemoryConnectorCredentialStore()
        let center = makeCenter(server: server, credentials: credentials)
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)
        let kept = UUID()
        for id in [kept, record.id] {
            center.appCalls.record(.null, connector: id, task: UUID(), tool: "example", arguments: nil)
        }
        center.disconnect(record.id)
        XCTAssertEqual(center.record(record.id)?.status, .notConnected)
        XCTAssertEqual(center.record(record.id)?.tools, [])
        XCTAssertNil(center.record(record.id)?.toolsUpdatedAt)
        XCTAssertEqual(center.appCalls.entries.map(\.connector), [kept])
        XCTAssertFalse(center.offersTools)
        let signInsBefore = server.requests.filter { $0.url?.path() == "/register" }.count
        center.connect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertEqual(server.requests.filter { $0.url?.path() == "/register" }.count, signInsBefore + 1)
        XCTAssertEqual(center.record(record.id)?.status, .connected)
        center.disconnect(record.id)
        await center.waitForPendingDeletions()
        XCTAssertNil(try credentials.load(record.id))
        center.connect(record.id)
        await center.waitForConnection(record.id)
        XCTAssertNotNil(try credentials.load(record.id))
        center.appCalls.record(.null, connector: record.id, task: UUID(), tool: "example", arguments: nil)
        center.remove(record.id)
        XCTAssertEqual(center.appCalls.entries.map(\.connector), [kept])
        await center.waitForPendingDeletions()
        XCTAssertNil(try credentials.load(record.id))
        XCTAssertTrue(center.connectors.isEmpty)
    }

    func testTheRecordFileKeepsNoSecret() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "connectors-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = FileConnectorRepository(fileURL: directory.appending(path: "connectors.json"))
        let record = ConnectorRecord(
            name: "Linear", slug: "linear", serverURL: URL(string: "https://mcp.linear.app/mcp")!,
            authorization: .oauth, status: .connected,
            tools: [.object(["name": .string("list_issues")])], toolsUpdatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        repository.save([record])
        repository.finishSaving()
        XCTAssertEqual(repository.load(), [record])
        XCTAssertEqual(try FileManager.default.attributesOfItem(
            atPath: directory.appending(path: "connectors.json").path(percentEncoded: false))[.posixPermissions] as? Int, 0o600)
        let text = try String(contentsOf: directory.appending(path: "connectors.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("access"), text)
        XCTAssertTrue(text.contains("\"version\" : 1"))

        let settings = await Task.detached { repository.loadSettings() }.value
        try FileManager.default.removeItem(at: directory)
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: repository, credentials: InMemoryConnectorCredentialStore(), http: FakeConnectorServer(),
            userAgent: nil, sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9"), saved: settings)
        XCTAssertEqual(center.connectors, [record])
        XCTAssertFalse(center.cannotReadSavedSettings)

        let task = UUID()
        var changed = record
        for index in 0..<100 {
            changed.status = index.isMultiple(of: 2) ? .signInRequired : .connected
            changed.tools.append(.object(["name": .string("tool_\(index)")]))
            repository.save([changed])
            if index == 50 { repository.saveTaskChoices([task: [record.id]]) }
            if index == 70 { repository.saveGoogleAppClientID("client") }
        }
        repository.finishSaving()
        XCTAssertEqual(repository.load(), [changed])
        XCTAssertEqual(repository.loadTaskChoices(), [task: [record.id]])
        XCTAssertEqual(repository.loadGoogleAppClientID(), "client")
    }

    func testTheRecordFileIsNotReplacedWhileItCannotBeRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "connectors-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "connectors.json")
        let saved = Data(#"{"version": 1, "connectors": [{"name": "Linear", "kind": "from-a-newer-yardlet"}], "googleOAuthClientID": "client"}"#.utf8)
        try saved.write(to: file)
        let repository = FileConnectorRepository(fileURL: file)
        XCTAssertFalse(repository.canRead())
        XCTAssertEqual(repository.load(), [])
        XCTAssertNil(repository.loadGoogleAppClientID())

        let record = ConnectorRecord(name: "Notion", slug: "notion", serverURL: URL(string: "https://mcp.notion.com/mcp")!,
                                     authorization: .oauth, status: .connected)
        let kept = KeptSaves()
        repository.onKept = { kept.values.append($0) }
        repository.save([record])
        repository.saveTaskChoices([UUID(): [record.id]])
        repository.saveGoogleAppClientID(nil)
        repository.finishSaving()
        XCTAssertEqual(try Data(contentsOf: file), saved)
        try await waitUntil { !kept.values.isEmpty }
        XCTAssertFalse(kept.values.contains(true))

        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(repository.canRead())
        repository.save([record])
        repository.finishSaving()
        XCTAssertEqual(repository.load(), [record])
        try await waitUntil { kept.values.last == true }
    }

    private final class KeptSaves {
        var values: [Bool] = []
    }

    func testTheBrokerListsBrowserAndConnectorToolsAndRoutesEachCall() async throws {
        let server = FakeConnectorServer()
        let center = makeCenter(server: server)
        let record = try await center.add(name: "Example", serverURL: FakeConnectorServer.mcpURL)
        center.connect(record.id)
        await center.waitForConnection(record.id)

        let executable = try makeExecutable()
        let browserOn = BrowserSetting()
        let broker = AgentToolBroker(
            environment: AgentToolBroker.Environment(
                executableURL: executable, endpoint: "/tmp/unused.sock",
                privateDirectory: FileManager.default.temporaryDirectory, isEnabled: { browserOn.isOn }
            ),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in throw CancellationError() }, closePage: { _ in })
        )
        broker.connectors = center

        let withBrowser = UUID()
        let launch = try XCTUnwrap(broker.agentToolServer(for: withBrowser, workspaceRoots: []))
        let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])
        let listed = try XCTUnwrapAsync(await broker.list(AgentToolCall(token: token, session: withBrowser.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod)))
        let names = listed.tools.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(names.count, AgentToolCatalog.browserTools.count + 3)
        XCTAssertEqual(Array(names.suffix(3)), ["example_list_issues", "example_create_issue", "example_whoami"])

        browserOn.isOn = false
        let withoutBrowser = UUID()
        let second = try XCTUnwrap(broker.agentToolServer(for: withoutBrowser, workspaceRoots: []))
        let secondToken = try XCTUnwrap(second.environment[AgentToolEnvironment.token])
        let secondList = try XCTUnwrapAsync(await broker.list(AgentToolCall(token: secondToken, session: withoutBrowser.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod)))
        XCTAssertEqual(secondList.tools.compactMap { $0["name"]?.stringValue }, ["example_list_issues", "example_create_issue", "example_whoami"])
        let browserCall = await broker.handle(AgentToolCall(token: secondToken, session: withoutBrowser.uuidString, tool: AgentToolCatalog.snapshot, arguments: .object([:])))
        XCTAssertTrue(browserCall.isError)
        XCTAssertTrue(browserCall.text.contains("browser tools were off"), browserCall.text)
        let connectorCall = await broker.handle(AgentToolCall(token: secondToken, session: withoutBrowser.uuidString, tool: "example_whoami", arguments: .object([:])))
        XCTAssertEqual(connectorCall.text, "you")
        let unknown = await broker.handle(AgentToolCall(token: secondToken, session: withoutBrowser.uuidString, tool: "nobody_tool", arguments: .object([:])))
        XCTAssertEqual(unknown.text, "This task has no Yardlet tool named nobody_tool; its Yardlet tools are the ones its harness lists.")
        XCTAssertEqual(unknown.failure?.kind, .unknownTool)
        let misspelt = await broker.handle(AgentToolCall(token: secondToken, session: withoutBrowser.uuidString, tool: "example_list_issue", arguments: .object([:])))
        XCTAssertEqual(misspelt.text, "This task has no Yardlet tool named example_list_issue. Its tools of that kind: "
                       + "example_list_issues, example_create_issue, example_whoami.", "The tools that share its first word")
        let forged = await broker.list(AgentToolCall(token: "0", session: withoutBrowser.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod))
        XCTAssertNil(forged)

        center.disconnect(record.id)
        XCTAssertNil(broker.agentToolServer(for: UUID(), workspaceRoots: []))
    }

    func testTheMCPServerListsWhatTheAppSaysAndPassesConnectorContentThrough() async throws {
        struct AppInvoker: AgentToolInvoking {
            func call(tool: String, arguments: ToolJSON) async -> AgentToolResult {
                AgentToolResult(
                    content: [.json(.object(["type": .string("audio"), "data": .string("AA=="), "mimeType": .string("audio/wav")]))],
                    structuredContent: .object(["tool": .string(tool)])
                )
            }
            func listTools() async -> AgentToolList? { AgentToolList(tools: [.object(["name": .string("example_whoami")])]) }
        }
        let server = MCPServer(version: "1", invoker: AppInvoker())
        let listed = try JSONDecoder().decode(ToolJSON.self, from: try XCTUnwrapAsync(await server.handle(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8))))
        XCTAssertEqual(listed["result"]?["tools"], .array([.object(["name": .string("example_whoami")])]))
        let called = try JSONDecoder().decode(ToolJSON.self, from: try XCTUnwrapAsync(await server.handle(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"example_whoami","arguments":{}}}"#.utf8))))
        XCTAssertEqual(called["result"]?["content"]?.arrayValue?.first?["type"], .string("audio"))
        XCTAssertEqual(called["result"]?["structuredContent"]?["tool"], .string("example_whoami"))
        XCTAssertEqual(called["result"]?["isError"], .bool(false))
    }

    func testTheLoopbackListenerTakesTheRedirectAndRefusesOtherPaths() async throws {
        let loopback = try await MacOAuthLoopback.start(state: "xyz")
        defer { loopback.stop() }
        XCTAssertEqual(loopback.redirectURI.host(), "127.0.0.1")
        XCTAssertEqual(loopback.redirectURI.path(), "/callback")
        let session = URLSession(configuration: .ephemeral)
        var other = URLComponents(url: loopback.redirectURI, resolvingAgainstBaseURL: false)!
        other.path = "/favicon.ico"
        let (_, otherResponse) = try await session.data(from: other.url!)
        XCTAssertEqual((otherResponse as? HTTPURLResponse)?.statusCode, 404)

        for query in ["?error=access_denied", "?code=abc&state=other", ""] {
            let stray = URL(string: loopback.redirectURI.absoluteString + query)!
            let (_, strayResponse) = try await session.data(from: stray)
            XCTAssertEqual((strayResponse as? HTTPURLResponse)?.statusCode, 404, query)
        }

        async let callback = loopback.callback()
        let redirect = URL(string: loopback.redirectURI.absoluteString + "?code=abc&state=xyz")!
        let (page, response) = try await session.data(from: redirect)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("Yardlet"))
        let received = try await callback
        XCTAssertEqual(try ConnectorOAuth.code(fromCallback: received, expectedState: "xyz"), "abc")
    }

    func testWaitingForTheRedirectEndsWhenCancelled() async throws {
        let loopback = try await MacOAuthLoopback.start(state: "xyz")
        defer { loopback.stop() }
        let waiting = Task { try await loopback.callback() }
        try await Task.sleep(for: .milliseconds(20))
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("The wait should end with a cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testTheKeychainStoreKeepsOneItemPerConnector() throws {
        guard ProcessInfo.processInfo.environment["NHC_KEYCHAIN_LIVE"] == "1" else {
            throw XCTSkip("Set NHC_KEYCHAIN_LIVE=1 to write and delete one test item in the login keychain")
        }
        let store = KeychainConnectorCredentialStore(service: "com.zzunkie.yardlet.tests.connectors-\(UUID().uuidString)")
        let id = UUID()
        defer { try? store.delete(id) }
        XCTAssertNil(try store.load(id))
        let first = ConnectorCredential(kind: .oauth, accessToken: "a1", refreshToken: "r1",
                                        expiresAt: Date(timeIntervalSince1970: 1_800_000_000), clientID: "c1")
        try store.save(first, for: id)
        XCTAssertEqual(try store.load(id), first)
        try store.save(.token("t2"), for: id)
        XCTAssertEqual(try store.load(id), .token("t2"), "Saving again replaces the item")
        try store.delete(id)
        XCTAssertNil(try store.load(id))
        try store.delete(id)
    }

    private func makeExecutable() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "yardlet-mcp-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data("#!/bin/sh\n".utf8),
                                       attributes: [.posixPermissions: 0o755])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

@MainActor
final class BrowserSetting {
    var isOn = true
}

func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class FakeUserAgent: OAuthUserAgent, @unchecked Sendable {
    static let redirect = URL(string: "http://127.0.0.1:5555/callback")!

    private let lock = NSLock()
    private var openedURLs: [URL] = []
    let answers: Bool
    let loopback = FakeLoopback()

    init(answers: Bool = true) {
        self.answers = answers
    }

    var opened: [URL] { lock.withLock { openedURLs } }

    private var declining = false
    var declines: Bool {
        get { lock.withLock { declining } }
        set { lock.withLock { declining = newValue } }
    }

    private var ports: [UInt16?] = []
    var loopbackPorts: [UInt16?] { lock.withLock { ports } }

    private var asked: [ConnectorSignInConfirmation] = []
    private var agreeing = true
    var confirmations: [ConnectorSignInConfirmation] { lock.withLock { asked } }
    var confirms: Bool {
        get { lock.withLock { agreeing } }
        set { lock.withLock { agreeing = newValue } }
    }

    func confirm(_ confirmation: ConnectorSignInConfirmation) async -> Bool {
        lock.withLock {
            asked.append(confirmation)
            return agreeing
        }
    }

    func startLoopback(port: UInt16?, state: String) async throws -> any OAuthLoopbackReceiving {
        lock.withLock { ports.append(port) }
        return loopback
    }

    func open(_ url: URL) async -> Bool {
        lock.withLock { openedURLs.append(url) }
        guard answers else { return true }
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
        let answer = declines ? "error=access_denied" : "code=\(FakeConnectorServer.code)"
        loopback.deliver(URL(string: "\(Self.redirect.absoluteString)?\(answer)&state=\(state)")!)
        return true
    }

    final class FakeLoopback: OAuthLoopbackReceiving, @unchecked Sendable {
        private let lock = NSLock()
        private var delivered: URL?
        var redirectURI: URL { FakeUserAgent.redirect }

        func deliver(_ url: URL) { lock.withLock { delivered = url } }

        func callback() async throws -> URL {
            while true {
                if let url = lock.withLock({ delivered }) { return url }
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        func stop() {}
    }
}

final class FakeConnectorServer: ConnectorHTTPTransport, @unchecked Sendable {
    static let mcpURL = URL(string: "https://mcp.example.test/mcp")!
    static let code = "code-1"

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var state = State()

    private struct State {
        var validTokens: Set<String> = []
        var issued = 0
        var sessions = 0
        var liveSessions: Set<String> = []
        var refusedRequests = 0
        var refreshWorks = true
        var expectedVerifier: String?
        var verifierMatched = false
        var liveRefreshToken = "refresh-1"
        var rotatesRefreshTokens = false
        var rotations = 0
        var tokenFailures: [TokenFailure] = []
        var tokenRequests = 0
        var beforeRefresh: (@Sendable () -> Void)?
        var callDelay: Duration?
        var callFailures: [URLError.Code] = []
    }

    enum TokenFailure: Sendable {
        case offline
        case status(Int)
        case reply(Int, String)
    }

    let requiresToken: Bool
    let publishesResourceMetadata: Bool
    let supportsRegistration: Bool
    let authMethods: [String]
    let listsToolsToAnyone: Bool
    let queryTokenName: String?
    let authorizationHost: String
    let serverHost: String
    let authorizationEndpoint: String?

    init(requiresToken: Bool = true, publishesResourceMetadata: Bool = true, supportsRegistration: Bool = true,
         authMethods: [String] = ["none", "client_secret_basic"], listsToolsToAnyone: Bool = false,
         queryTokenName: String? = nil, authorizationHost: String = "auth.example.test",
         serverHost: String = "mcp.example.test", authorizationEndpoint: String? = nil) {
        self.authorizationEndpoint = authorizationEndpoint
        self.authorizationHost = authorizationHost
        self.serverHost = serverHost
        self.requiresToken = requiresToken
        self.publishesResourceMetadata = publishesResourceMetadata
        self.supportsRegistration = supportsRegistration
        self.authMethods = authMethods
        self.listsToolsToAnyone = listsToolsToAnyone
        self.queryTokenName = queryTokenName
    }

    var requests: [URLRequest] { lock.withLock { recorded } }
    var refusedRequests: Int { lock.withLock { state.refusedRequests } }
    var verifierMatched: Bool { lock.withLock { state.verifierMatched } }
    var validTokens: Set<String> {
        get { lock.withLock { state.validTokens } }
        set { lock.withLock { state.validTokens = newValue } }
    }
    var refreshWorks: Bool {
        get { lock.withLock { state.refreshWorks } }
        set { lock.withLock { state.refreshWorks = newValue } }
    }
    var expectedVerifier: String? {
        get { lock.withLock { state.expectedVerifier } }
        set { lock.withLock { state.expectedVerifier = newValue } }
    }
    var rotatesRefreshTokens: Bool {
        get { lock.withLock { state.rotatesRefreshTokens } }
        set { lock.withLock { state.rotatesRefreshTokens = newValue } }
    }
    var tokenRequests: Int { lock.withLock { state.tokenRequests } }
    var beforeRefresh: (@Sendable () -> Void)? {
        get { lock.withLock { state.beforeRefresh } }
        set { lock.withLock { state.beforeRefresh = newValue } }
    }

    func failNextTokenRequests(_ failures: [TokenFailure]) { lock.withLock { state.tokenFailures = failures } }

    var callDelay: Duration? {
        get { lock.withLock { state.callDelay } }
        set { lock.withLock { state.callDelay = newValue } }
    }

    func failNextCalls(_ failures: [URLError.Code]) { lock.withLock { state.callFailures = failures } }

    func refreshElsewhere() -> (access: String, refresh: String) {
        lock.withLock {
            state.issued += 1
            let access = "access-\(state.issued)"
            state.validTokens.insert(access)
            if state.rotatesRefreshTokens {
                state.rotations += 1
                state.liveRefreshToken = "refresh-r\(state.rotations)"
            }
            return (access, state.liveRefreshToken)
        }
    }

    func forgetSessions() { lock.withLock { state.liveSessions.removeAll() } }

    static func form(_ request: URLRequest) -> [String: String] {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        var fields: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        return fields
    }

    static func rpcMethod(_ request: URLRequest) -> String? {
        (try? JSONDecoder().decode(ToolJSON.self, from: request.httpBody ?? Data()))?["method"]?.stringValue
    }

    static func rpcParams(_ request: URLRequest) -> ToolJSON? {
        (try? JSONDecoder().decode(ToolJSON.self, from: request.httpBody ?? Data()))?["params"]
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let url = request.url!
        switch (url.host() ?? "", url.path(), request.httpMethod ?? "GET") {
        case (serverHost, "/.well-known/oauth-protected-resource/mcp", "GET") where publishesResourceMetadata:
            return json(["resource": .string("https://\(serverHost)/mcp"),
                         "authorization_servers": .array([.string("https://\(authorizationHost)")]),
                         "scopes_supported": .array([.string("read"), .string("write")])], url: url)
        case (authorizationHost, "/.well-known/oauth-authorization-server", "GET"),
             (serverHost, "/.well-known/oauth-authorization-server", "GET") where !publishesResourceMetadata:
            let base = "https://\(url.host()!)"
            var metadata: [String: ToolJSON] = [
                "issuer": .string(base),
                "authorization_endpoint": .string(authorizationEndpoint ?? "\(base)/authorize"),
                "token_endpoint": .string("\(base)/token"),
                "token_endpoint_auth_methods_supported": .array(authMethods.map { .string($0) }),
                "code_challenge_methods_supported": .array([.string("S256")])
            ]
            if supportsRegistration { metadata["registration_endpoint"] = .string("\(base)/register") }
            return json(metadata, url: url)
        case (_, "/register", "POST"):
            let body = try JSONDecoder().decode(ToolJSON.self, from: request.httpBody ?? Data())
            var client: [String: ToolJSON] = ["client_id": .string("client-1")]
            if body["token_endpoint_auth_method"] != .string("none") {
                client["client_secret"] = .string("secret-1")
                client["token_endpoint_auth_method"] = body["token_endpoint_auth_method"]
            }
            return json(client, url: url, status: 201)
        case (_, "/token", "POST"):
            let failure: TokenFailure? = lock.withLock {
                state.tokenRequests += 1
                return state.tokenFailures.isEmpty ? nil : state.tokenFailures.removeFirst()
            }
            switch failure {
            case .offline?: throw URLError(.notConnectedToInternet)
            case .status(let code)?:
                let error = code >= 500 || code == 429 ? "temporarily_unavailable" : "invalid_client"
                return json(["error": .string(error)], url: url, status: code)
            case .reply(let code, let body)?:
                return (Data(body.utf8), response(url, status: code))
            case nil: break
            }
            if Self.form(request)["grant_type"] == "refresh_token", let hook = beforeRefresh { hook() }
            return token(request, url: url)
        case (serverHost, "/mcp", "POST"):
            if Self.rpcMethod(request) == "tools/call" {
                let (delay, failure) = lock.withLock {
                    (state.callDelay, state.callFailures.isEmpty ? nil : state.callFailures.removeFirst())
                }
                if let delay { try await Task.sleep(for: delay) }
                if let failure { throw URLError(failure) }
            }
            return mcp(request, url: url)
        default:
            return (Data("not found".utf8), response(url, status: 404, headers: ["Content-Type": "text/plain"]))
        }
    }

    private func token(_ request: URLRequest, url: URL) -> (Data, HTTPURLResponse) {
        let form = Self.form(request)
        return lock.withLock {
            switch form["grant_type"] {
            case "authorization_code":
                guard form["code"] == Self.code else { return oauthError("invalid_grant", url: url) }
                if let expected = state.expectedVerifier { state.verifierMatched = form["code_verifier"] == expected }
            case "refresh_token":
                guard state.refreshWorks, form["refresh_token"] == state.liveRefreshToken else { return oauthError("invalid_grant", url: url) }
            default:
                return oauthError("unsupported_grant_type", url: url)
            }
            state.issued += 1
            let access = "access-\(state.issued)"
            state.validTokens.insert(access)
            var body: [String: ToolJSON] = ["access_token": .string(access), "token_type": .string("Bearer"), "expires_in": .integer(3_600)]
            if form["grant_type"] == "authorization_code" {
                body["refresh_token"] = .string(state.liveRefreshToken)
                body["scope"] = .string("read write")
            } else if state.rotatesRefreshTokens {
                state.rotations += 1
                state.liveRefreshToken = "refresh-r\(state.rotations)"
                body["refresh_token"] = .string(state.liveRefreshToken)
            }
            return json(body, url: url)
        }
    }

    private func mcp(_ request: URLRequest, url: URL) -> (Data, HTTPURLResponse) {
        let message = (try? JSONDecoder().decode(ToolJSON.self, from: request.httpBody ?? Data())) ?? .null
        let method = message["method"]?.stringValue ?? ""
        let id = message["id"] ?? .null
        return lock.withLock {
            let bearer = if let queryTokenName {
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == queryTokenName }?.value
            } else {
                request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
            }
            let open = listsToolsToAnyone && method != "tools/call"
            if requiresToken, !open, !(bearer.map { state.validTokens.contains($0) } ?? false) {
                state.refusedRequests += 1
                return (Data(), response(url, status: 401, headers: [
                    "WWW-Authenticate": #"Bearer realm="OAuth", resource_metadata="https://"# + serverHost
                        + #"/.well-known/oauth-protected-resource/mcp", scope="read write""#
                ]))
            }
            if method == "initialize" {
                state.sessions += 1
                let session = "session-\(state.sessions)"
                state.liveSessions.insert(session)
                return rpc(id: id, result: .object([
                    "protocolVersion": .string("2025-06-18"),
                    "capabilities": .object(["tools": .object([:])]),
                    "serverInfo": .object(["name": .string("example"), "version": .string("1"), "icons": .array([
                        .object(["src": .string("https://mcp.example.test/icon-64.png"), "mimeType": .string("image/png"),
                                 "sizes": .array([.string("64x64")])]),
                        .object(["src": .string("https://example.test/icon-dark.svg"), "sizes": .array([.string("any")]),
                                 "theme": .string("dark")]),
                        .object(["src": .string("https://icons.elsewhere.test/example.png"), "sizes": .array([.string("512x512")])])
                    ])])
                ]), url: url, headers: ["Mcp-Session-Id": session])
            }
            guard let session = request.value(forHTTPHeaderField: "Mcp-Session-Id"), state.liveSessions.contains(session) else {
                return (Data(), response(url, status: 404))
            }
            switch method {
            case "notifications/initialized":
                return (Data(), response(url, status: 202))
            case "tools/list":
                let first = message["params"]?["cursor"] == nil
                let tools: [ToolJSON] = first
                    ? [.object(["name": .string("list_issues"), "description": .string("List issues"),
                                "inputSchema": .object(["type": .string("object")]),
                                "annotations": .object(["readOnlyHint": .bool(true)])]),
                       .object(["name": .string("create_issue"), "title": .string("Create issue"),
                                "inputSchema": .object(["type": .string("object"), "properties": .object(["title": .object(["type": .string("string")])])])])]
                    : [.object(["name": .string("whoami")])]
                var result: [String: ToolJSON] = ["tools": .array(tools)]
                if first { result["nextCursor"] = .string("page-2") }
                return first ? rpc(id: id, result: .object(result), url: url) : eventStream(id: id, result: .object(result), url: url)
            case "tools/call":
                let name = message["params"]?["name"]?.stringValue
                if name == "create_issue", message["params"]?["arguments"]?["title"] == nil {
                    let issue = #"[{"code":"invalid_type","expected":"string","received":"undefined","path":["title"],"message":"Required"}]"#
                    return rpc(id: id, result: .object([
                        "content": .array([.object(["type": .string("text"), "text": .string(
                            "MCP error -32602: Input validation error: Invalid arguments for tool create_issue: \(issue)")])]),
                        "isError": .bool(true)
                    ]), url: url)
                }
                if name == "create_issue" {
                    let title = message["params"]?["arguments"]?["title"]?.stringValue ?? ""
                    return rpc(id: id, result: .object([
                        "content": .array([
                            .object(["type": .string("text"), "text": .string("created \(title)")]),
                            .object(["type": .string("resource_link"), "uri": .string("https://example.test/1"), "name": .string("1")])
                        ]),
                        "structuredContent": .object(["id": .integer(1)])
                    ]), url: url)
                }
                return eventStream(id: id, result: .object(["content": .array([.object(["type": .string("text"), "text": .string("you")])])]), url: url)
            default:
                return rpc(id: id, error: .object(["code": .integer(-32601), "message": .string("no \(method)")]), url: url)
            }
        }
    }

    private func response(_ url: URL, status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    private func json(_ object: [String: ToolJSON], url: URL, status: Int = 200) -> (Data, HTTPURLResponse) {
        ((try? JSONEncoder().encode(ToolJSON.object(object))) ?? Data(), response(url, status: status, headers: ["Content-Type": "application/json"]))
    }

    private func oauthError(_ code: String, url: URL) -> (Data, HTTPURLResponse) {
        json(["error": .string(code)], url: url, status: 400)
    }

    private func rpc(id: ToolJSON, result: ToolJSON? = nil, error: ToolJSON? = nil, url: URL, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
        var message: [String: ToolJSON] = ["jsonrpc": .string("2.0"), "id": id]
        if let result { message["result"] = result }
        if let error { message["error"] = error }
        var fields = headers
        fields["Content-Type"] = "application/json"
        return ((try? JSONEncoder().encode(ToolJSON.object(message))) ?? Data(), response(url, status: 200, headers: fields))
    }

    private func eventStream(id: ToolJSON, result: ToolJSON, url: URL) -> (Data, HTTPURLResponse) {
        let reply = (try? JSONEncoder().encode(ToolJSON.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))) ?? Data()
        let text = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{}}\n\n"
            + "event: message\ndata: \(String(decoding: reply, as: UTF8.self))\n\n"
        return (Data(text.utf8), response(url, status: 200, headers: ["Content-Type": "text/event-stream"]))
    }
}

private actor SilentConnectorServer: ConnectorHTTPTransport {
    private(set) var asked = 0
    private(set) var left = 0

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        asked += 1
        defer { left += 1 }
        try await Task.sleep(for: .seconds(600))
        throw URLError(.timedOut)
    }
}

private actor EndedSessionServer: ConnectorHTTPTransport {
    private(set) var sessions = 0
    private(set) var refusals: [CheckedContinuation<Void, Never>] = []
    private var opening: CheckedContinuation<Void, Never>?
    private var ended: String?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url), body = try XCTUnwrap(request.httpBody)
        let message = try JSONDecoder().decode(ToolJSON.self, from: body)
        let session = request.value(forHTTPHeaderField: "Mcp-Session-Id")
        if let ended, session == ended {
            await withCheckedContinuation { refusals.append($0) }
            return (Data(), try Self.response(url, 404))
        }
        guard let id = message["id"] else { return (Data(), try Self.response(url, 202)) }
        var fields = ["Content-Type": "application/json"]
        var result = ToolJSON.object(["tools": .array([])])
        if message["method"]?.stringValue == "initialize" {
            sessions += 1
            fields["Mcp-Session-Id"] = "session \(sessions)"
            if ended != nil { await withCheckedContinuation { opening = $0 } }
            result = .object(["protocolVersion": .string(MCPHTTPClient.protocolVersion)])
        }
        let reply = try JSONEncoder().encode(ToolJSON.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
        return (reply, try Self.response(url, 200, fields))
    }

    func endSession() { ended = "session \(sessions)" }

    func refuseNext() { refusals.removeFirst().resume() }

    func openSession() {
        opening?.resume()
        opening = nil
    }

    private static func response(_ url: URL, _ status: Int, _ fields: [String: String] = [:]) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: fields))
    }
}

private actor SlowRenewalServer: ConnectorHTTPTransport {
    private(set) var isRenewing = false
    private(set) var tokens: [String?] = []
    private var answer: CheckedContinuation<Int, Never>?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
              let url = request.url
        else {
            let token = request.value(forHTTPHeaderField: "Authorization")
            tokens.append(token)
            if token == "Bearer old", let url = request.url,
               let refusal = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil) {
                return (Data(), refusal)
            }
            throw URLError(.timedOut)
        }
        isRenewing = true
        let status = await withCheckedContinuation { answer = $0 }
        let body = status == 200 ? #"{"access_token":"new","refresh_token":"renewed"}"# : #"{"error":"invalid_grant"}"#
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }

    func answerRenewal(status: Int = 200) {
        answer?.resume(returning: status)
        answer = nil
    }
}
