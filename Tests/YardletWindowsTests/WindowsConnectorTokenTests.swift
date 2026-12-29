import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import YardletAgentTools
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsConnectorTokenTests: XCTestCase {
    private struct Held: LocalizedError {
        var errorDescription: String? { "held" }
    }

    private final class Credentials: ConnectorCredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var isHeld = false

        func hold(_ held: Bool) { lock.withLock { isHeld = held } }

        func load(_ id: UUID) throws -> ConnectorCredential? {
            if lock.withLock({ isHeld }) { throw Held() }
            return .token("made-up")
        }

        func save(_ credential: ConnectorCredential, for id: UUID) throws {}
        func delete(_ id: UUID) throws {}
    }

    private actor Server: ConnectorHTTPTransport {
        private let isOpen: Bool
        private(set) var asked = 0

        init(isOpen: Bool = false) { self.isOpen = isOpen }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            asked += 1
            let message = try JSONDecoder().decode(ToolJSON.self, from: request.httpBody ?? Data())
            guard isOpen || request.value(forHTTPHeaderField: "Authorization") == "Bearer made-up" else {
                return try answer(request, 401)
            }
            let result: ToolJSON
            switch message["method"]?.stringValue {
            case "initialize":
                result = .object(["protocolVersion": .string("2025-06-18"), "capabilities": .object([:]),
                                  "serverInfo": .object(["name": .string("example"), "version": .string("1")])])
            case "tools/call":
                result = .object(["content": .array([.object(["type": .string("text"), "text": .string("done")])])])
            case "tools/list": result = .object(["tools": .array([Self.tool])])
            default: return try answer(request, 202)
            }
            let reply = ToolJSON.object(["jsonrpc": .string("2.0"), "id": message["id"] ?? .null, "result": result])
            return try answer(request, 200, JSONEncoder().encode(reply))
        }

        static let tool = ToolJSON.object(["name": .string("look"), "inputSchema": .object(["type": .string("object")])])

        private func answer(_ request: URLRequest, _ status: Int, _ body: Data = Data()) throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            return (body, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                       headerFields: ["Content-Type": "application/json"])))
        }
    }

    private func center(_ authorization: ConnectorRecord.Authorization, server: Server,
                        credentials: Credentials) throws -> (ConnectorCenter, UUID) {
        let record = ConnectorRecord(name: "Example", slug: "example",
                                     serverURL: try XCTUnwrap(URL(string: "https://mcp.example.test/mcp")),
                                     authorization: authorization, status: .connected, tools: [Server.tool], toolsUpdatedAt: Date())
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(records: [record]), credentials: credentials, http: server, userAgent: nil,
            sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1"))
        return (center, record.id)
    }

    private func look(_ center: ConnectorCenter) async -> AgentToolResult? {
        await center.callConnectorTool(named: "example_look", arguments: .object([:]), for: ConnectorToolContext())
    }

    func testATokenThatCouldNotBeReadIsReadAgainAtTheNextCall() async throws {
        let server = Server(), credentials = Credentials()
        let (center, id) = try center(.token, server: server, credentials: credentials)
        credentials.hold(true)
        let refused = await look(center)
        XCTAssertEqual(refused?.isError, true)
        XCTAssertEqual(refused?.failure?.retry, .later)
        XCTAssertEqual(center.record(id)?.status, .connected)
        let words = L10n.format("Yardlet could not read the saved sign-in or access token: %@", "held")
        XCTAssertEqual(center.failures[id], words)
        let asked = await server.asked
        XCTAssertEqual(asked, 0, "Nothing goes out without the token")

        center.connect(id)
        await center.waitForConnection(id)
        XCTAssertEqual(center.failures[id], words)
        XCTAssertEqual(center.record(id)?.status, .connected)

        _ = await look(center)
        credentials.hold(false)
        let answered = await look(center)
        XCTAssertEqual(answered?.isError, false, answered?.text ?? "")
        XCTAssertNil(center.failures[id])
    }

    func testAServerWithoutASignInAnswersWhileCredentialsCannotBeRead() async throws {
        let credentials = Credentials()
        let (center, id) = try center(.none, server: Server(isOpen: true), credentials: credentials)
        credentials.hold(true)
        let answered = await look(center)
        XCTAssertEqual(answered?.isError, false, answered?.text ?? "")
        XCTAssertNil(center.failures[id])
    }

    private struct Browser: OAuthUserAgent {
        func startLoopback(port: UInt16?, state: String) async throws -> any OAuthLoopbackReceiving { throw Held() }
        func open(_ url: URL) async -> Bool { false }
        func confirm(_ confirmation: ConnectorSignInConfirmation) async -> Bool { false }
    }

    @MainActor
    private final class Host {
        private(set) var requests: [RemoteConnectorSetupRequest] = []
        private var waiting: [(RemoteConnectorSetupRequest, CheckedContinuation<RemoteResponse, Never>)] = []

        func ask(_ request: RemoteConnectorSetupRequest) async -> RemoteResponse {
            requests.append(request)
            return await withCheckedContinuation { waiting.append((request, $0)) }
        }

        func answer(_ status: RemoteConnectorSetupState.Status, step: RemoteConnectorSetupStep? = nil) {
            guard !waiting.isEmpty else { return XCTFail("Nothing was asked") }
            let (request, reply) = waiting.removeFirst()
            var response = RemoteResponse(re: request.operationID)
            response.connectorSetup = .init(operationID: request.operationID, status: status, step: step)
            reply.resume(returning: response)
        }

        func refuse() {
            guard !waiting.isEmpty else { return XCTFail("Nothing was asked") }
            let (request, reply) = waiting.removeFirst()
            reply.resume(returning: .failure(request.operationID, RemoteError(.badRequest)))
        }

        func waits(for count: Int) async throws {
            for _ in 0..<500 where requests.count < count { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(requests.count, count)
        }
    }

    func testASignInOnABusyHostIsCancelledAtOnceAndItsLateAnswerIsDropped() async throws {
        let host = Host()
        let client = RemoteConnectorSetupClient(host: "Studio", userAgent: Browser(), request: { await host.ask($0) })
        client.start(draft: .init(presetID: "linear"))
        try await host.waits(for: 1)
        client.cancel()
        XCTAssertFalse(client.isRunning)
        XCTAssertEqual(client.state?.status, .cancelled)
        try await host.waits(for: 2)

        client.start(draft: .init(presetID: "linear"))
        XCTAssertTrue(client.isRunning)
        try await host.waits(for: 3)
        let first = host.requests[0].operationID, second = host.requests[2].operationID
        host.answer(.working, step: .init(id: UUID().uuidString, kind: .listen, state: "late"))
        try await host.waits(for: 4)
        XCTAssertEqual(host.requests.map(\.action), [.start, .cancel, .start, .cancel])
        XCTAssertEqual(host.requests.map(\.operationID), [first, first, second, first])
        XCTAssertNil(client.error)
        XCTAssertNil(client.state)

        host.answer(.cancelled)
        host.answer(.connected)
        host.answer(.cancelled)
        for _ in 0..<500 where client.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(client.state?.operationID, second)
        XCTAssertEqual(client.state?.status, .connected)
    }

    func testALateRefusalOfACancelledSignInIsNotShown() async throws {
        let host = Host()
        var refreshes = 0
        let client = RemoteConnectorSetupClient(host: "Studio", userAgent: Browser(), request: { await host.ask($0) },
                                                finished: { refreshes += 1 })
        client.start(connectorID: UUID().uuidString)
        try await host.waits(for: 1)
        client.cancel()
        try await host.waits(for: 2)
        host.refuse()
        host.refuse()
        for _ in 0..<500 where refreshes == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(refreshes, 1)
        XCTAssertNil(client.error)
        XCTAssertEqual(client.state?.status, .cancelled)
        XCTAssertEqual(host.requests.count, 2)
    }

    func testASignInThatTakesTooLongEndsWhileTheHostIsSilent() async throws {
        let host = Host()
        let client = RemoteConnectorSetupClient(host: "Studio", userAgent: Browser(), timeout: .milliseconds(1),
                                                request: { await host.ask($0) })
        client.start(draft: .init(presetID: "linear"))
        for _ in 0..<500 where client.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(client.isRunning)
        XCTAssertEqual(client.error, L10n.string("Sign-in did not finish in time."))
        try await host.waits(for: 2)
        host.answer(.connected)
        host.answer(.cancelled)
    }
}
