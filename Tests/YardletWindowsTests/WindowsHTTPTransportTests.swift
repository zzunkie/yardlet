import Foundation
import FoundationNetworking
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

private actor PictureServer: ConnectorHTTPTransport {
    private(set) var asked: [String] = []
    let place: String
    let picture: Data

    init(place: String, picture: Data) {
        self.place = place
        self.picture = picture
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        asked.append(url.absoluteString)
        let moves = asked.count == 1
        guard let response = HTTPURLResponse(url: url, statusCode: moves ? 302 : 200, httpVersion: nil,
                                             headerFields: moves ? ["Location": place] : [:]) else { throw URLError(.badURL) }
        return (moves ? Data() : picture, response)
    }
}

final class WindowsHTTPTransportTests: XCTestCase {
    private func call(_ address: String = "https://tools.example/mcp", method: String = "POST") throws -> URLRequest {
        var request = URLRequest(url: try XCTUnwrap(URL(string: address)))
        request.httpMethod = method
        request.setValue("Bearer made-up", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if method == "POST" { request.httpBody = Data("{}".utf8) }
        return request
    }

    func testACallThatMovedKeepsItsContent() throws {
        for status in [307, 308] {
            let next = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: status, to: "/mcp/"))
            XCTAssertEqual(next.url?.absoluteString, "https://tools.example/mcp/")
            XCTAssertEqual(next.httpMethod, "POST")
            XCTAssertEqual(next.httpBody, Data("{}".utf8))
            XCTAssertEqual(next.value(forHTTPHeaderField: "Authorization"), "Bearer made-up")
        }
        for status in [301, 302, 303] {
            let next = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: status, to: "/done"))
            XCTAssertEqual(next.httpMethod, "GET")
            XCTAssertNil(next.httpBody)
            XCTAssertNil(next.value(forHTTPHeaderField: "Content-Type"))
        }
    }

    func testAnotherServerNeverGetsTheSignIn() throws {
        for place in ["https://other.example/mcp", "https://tools.example:8443/mcp", "//other.example/mcp"] {
            let next = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: 307, to: place))
            XCTAssertNil(next.value(forHTTPHeaderField: "Authorization"), place)
        }
        let same = try XCTUnwrap(WindowsHTTPTransport.redirected(call(), status: 307, to: "https://TOOLS.example:443/x"))
        XCTAssertNotNil(same.value(forHTTPHeaderField: "Authorization"))
    }

    func testOnlyARealMoveIsFollowed() throws {
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 200, to: "/x"))
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 307, to: nil))
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 307, to: "http://tools.example/mcp"))
        XCTAssertNil(WindowsHTTPTransport.redirected(try call(), status: 307, to: "file:///C:/x"))
        XCTAssertNotNil(WindowsHTTPTransport.redirected(try call("http://localhost:3845/mcp"), status: 307, to: "/mcp/"))
    }

    func testRepeatedFieldsAreJoined() {
        let fields = WindowsHTTPTransport.fields(
            in: "HTTP/1.1 200 OK\r\nLink: <a>; rel=next\r\nlink: <b>; rel=last\r\nMcp-Session-Id: s:1\r\nEmpty:\r\n\r\n")
        XCTAssertEqual(fields, ["Link": "<a>; rel=next, <b>; rel=last", "Mcp-Session-Id": "s:1", "Empty": ""])
    }

    func testAProxyOfTheEnvironmentIsUsed() {
        XCTAssertEqual(WindowsHTTPTransport.proxy(in: [:]), .system)
        XCTAssertEqual(WindowsHTTPTransport.proxy(in: ["HTTPS_PROXY": "http://10.0.0.2:7890", "NO_PROXY": ".corp.example"]),
                       .named("10.0.0.2:7890", exceptions: "<local>;*.corp.example"))
        XCTAssertEqual(WindowsHTTPTransport.proxy(in: ["HTTPS_PROXY": "https://proxy.example"]),
                       .named("https://proxy.example:443", exceptions: "<local>"))
        XCTAssertNil(WindowsHTTPTransport.proxy(in: ["ALL_PROXY": "socks5://10.0.0.2:1080"]))
    }

    func testAProxysPasswordIsUsedAndNeverWritten() {
        let proxy = WindowsHTTPTransport.proxy(in: ["HTTPS_PROXY": "http://name:made%2Dup@10.0.0.2:7890"])
        let key = WindowsHTTP.ProxyKey(name: "name", password: "made-up")
        XCTAssertEqual(proxy, .named("10.0.0.2:7890", exceptions: "<local>", signIn: key))
        XCTAssertNotEqual(proxy, .named("10.0.0.2:7890", exceptions: "<local>"))
        var dumped = ""
        dump(proxy, to: &dumped)
        for text in [String(describing: proxy), String(reflecting: proxy), dumped] { XCTAssertFalse(text.contains("made-up")) }
        XCTAssertNil(WindowsHTTPTransport.proxy(in: ["HTTPS_PROXY": "http://name:%C3%B6@10.0.0.2:7890"]))
    }

    func testAnExceptedServerNeedsNoProxy() throws {
        let environment = ["ALL_PROXY": "socks5://10.0.0.2:1080", "NO_PROXY": "corp.example, .inside.example,10.1.2.3,port.example:8443"]
        func isExcepted(_ address: String, _ values: [String: String]) throws -> Bool {
            WindowsHTTPTransport.isExcepted(try XCTUnwrap(URL(string: address)), in: values)
        }
        for address in ["https://corp.example/mcp", "https://a.CORP.example/", "https://a.inside.example/", "http://10.1.2.3:80/",
                        "https://port.example:8443/", "http://printer/"] {
            XCTAssertTrue(try isExcepted(address, environment), address)
        }
        for address in ["https://notcorp.example/", "https://tools.example/", "https://port.example/", "http://10.1.2.30/"] {
            XCTAssertFalse(try isExcepted(address, environment), address)
        }
        XCTAssertTrue(try isExcepted("https://tools.example/", ["ALL_PROXY": "socks5://10.0.0.2:1080", "NO_PROXY": "*"]))
        XCTAssertFalse(try isExcepted("https://corp.example/", ["NO_PROXY": "corp.example"]))
    }

    func testAServerOnThisPCIsAskedDirectly() throws {
        for address in ["http://localhost:3845/mcp", "http://127.0.0.1:1/", "http://[::1]:8080/"] {
            XCTAssertTrue(WindowsHTTPTransport.goesDirect(try XCTUnwrap(URL(string: address))), address)
        }
        XCTAssertFalse(WindowsHTTPTransport.goesDirect(try XCTUnwrap(URL(string: "https://tools.example/"))))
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

    func testASlidePictureIsFetchedLikeEveryOtherRequest() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1])
        for (place, isShown) in [("https://b.googleusercontent.com/two", true), ("https://elsewhere.example/two", false)] {
            let server = PictureServer(place: place, picture: png)
            let text = ToolJSON.object(["type": .string("text"),
                                        "text": .string(#"{"contentUrl":"https://a.googleusercontent.com/one"}"#)])
            let result = try await GoogleWorkspaceMCPBridge.augmentResult(
                name: "read_slide_page_thumbnail", result: .object(["content": .array([text])]), transport: server)
            XCTAssertEqual(result["content"]?.arrayValue?.count, isShown ? 2 : 1)
            if isShown { XCTAssertEqual(result["content"]?.arrayValue?.last?["data"], .string(png.base64EncodedString())) }
            let asked = await server.asked
            XCTAssertEqual(asked, ["https://a.googleusercontent.com/one"] + (isShown ? [place] : []))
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

    func testAnUnreachableServerSaysSo() {
        XCTAssertEqual(WindowsHTTPTransport.failure(12029).code, .cannotConnectToHost)
        XCTAssertEqual(WindowsSystemErrorWords.of(WindowsHTTPTransport.failure(12029) as NSError), L10n.string("Couldn't connect to the server."))
        let expired = WindowsHTTPTransport.failure(12175, certificateFaults: 0x28)
        XCTAssertEqual(WindowsSystemErrorWords.of(expired as NSError),
                       L10n.string("The server's certificate has expired, or the date and time of this PC are wrong."))
        XCTAssertEqual(WindowsHTTPTransport.failure(12175, certificateFaults: 0x8).code, .secureConnectionFailed)
        XCTAssertEqual(WindowsHTTPTransport.failure(12030).code, .networkConnectionLost)
        XCTAssertEqual(WindowsHTTPTransport.failure(12002).code, .timedOut)
        XCTAssertEqual(WindowsHTTPTransport.failure(12017).code, .cancelled)
        XCTAssertEqual(WindowsSystemErrorWords.of(WindowsHTTPTransport.failure(12999) as NSError),
                       L10n.format("The connection failed: %@", "WinHTTP 12999"))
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
