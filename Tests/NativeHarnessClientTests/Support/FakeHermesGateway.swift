import Foundation
@testable import NativeHarnessClient

final class FakeHermesGateway: @unchecked Sendable {
    struct Call: Equatable {
        let method: String
        let params: JSONValue
    }

    private let lock = NSLock()
    private var answers: [String: @Sendable (JSONValue) -> JSONValue] = [:]
    private var failures: [String: Int64] = [:]
    private var recorded: [Call] = []
    private var replies: [JSONValue] = []
    private var open: [FakeHermesSocket] = []
    private var opened = 0

    init(_ answers: [String: JSONValue] = [:]) {
        for (method, value) in answers { self.answers[method] = { _ in value } }
        if self.answers["client.capabilities"] == nil {
            self.answers["client.capabilities"] = { _ in .object(["server_requests": .array([.string("approval")])]) }
        }
    }

    func answer(_ method: String, with value: @escaping @Sendable (JSONValue) -> JSONValue) {
        lock.withLock { answers[method] = value }
    }

    func answer(_ method: String, _ value: JSONValue) { answer(method) { _ in value } }

    func fail(_ method: String, code: Int64) { lock.withLock { failures[method] = code } }

    var calls: [Call] { lock.withLock { recorded } }
    var clientReplies: [JSONValue] { lock.withLock { replies } }
    var connections: Int { lock.withLock { opened } }
    var liveSockets: Int { lock.withLock { open.filter { !$0.isClosed }.count } }

    func calls(_ method: String) -> [JSONValue] { calls.filter { $0.method == method }.map(\.params) }

    func connect() -> FakeHermesSocket {
        let socket = FakeHermesSocket(gateway: self)
        lock.withLock {
            open.append(socket)
            opened += 1
        }
        socket.deliver(.object(["jsonrpc": .string("2.0"), "method": .string("event"),
            "params": .object(["type": .string("gateway.ready"), "payload": .object(["session_authority": .bool(true)])])]))
        return socket
    }

    func push(event type: String, session: String? = nil, payload: JSONValue = .object([:])) {
        var params: [String: JSONValue] = ["type": .string(type), "payload": payload]
        if let session { params["session_id"] = .string(session) }
        broadcast(.object(["jsonrpc": .string("2.0"), "method": .string("event"), "params": .object(params)]))
    }

    func push(request id: String, method: String, params: JSONValue) {
        broadcast(.object(["jsonrpc": .string("2.0"), "id": .string(id), "method": .string(method), "params": params]))
    }

    func dropConnections() {
        let sockets = lock.withLock { open }
        sockets.forEach { $0.close() }
    }

    private func broadcast(_ frame: JSONValue) {
        let sockets = lock.withLock { open.filter { !$0.isClosed } }
        sockets.forEach { $0.deliver(frame) }
    }

    func handle(_ frame: JSONValue, from socket: FakeHermesSocket) {
        guard let method = frame["method"]?.stringValue, let id = frame["id"] else {
            lock.withLock { replies.append(frame) }
            return
        }
        let params = frame["params"] ?? .object([:])
        let (answer, failure) = lock.withLock {
            recorded.append(Call(method: method, params: params))
            return (answers[method], failures[method])
        }
        if let failure {
            socket.deliver(.object(["jsonrpc": .string("2.0"), "id": id,
                "error": .object(["code": .integer(failure), "message": .string("refused")])]))
            return
        }
        socket.deliver(.object(["jsonrpc": .string("2.0"), "id": id, "result": answer?(params) ?? .object([:])]))
    }
}

final class FakeHermesSocket: HermesGatewaySocket, @unchecked Sendable {
    private let lock = NSLock()
    private var buffered: [String] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var closed = false
    private let gateway: FakeHermesGateway

    init(gateway: FakeHermesGateway) { self.gateway = gateway }

    var selectedProtocol: String? { HermesGatewayEndpoint.protocolName }
    var isClosed: Bool { lock.withLock { closed } }

    func send(_ text: String) async throws {
        guard !isClosed else { throw HermesGatewayError.closed }
        gateway.handle(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), from: self)
    }

    func deliver(_ frame: JSONValue) {
        guard let data = try? JSONEncoder().encode(frame) else { return }
        let text = String(decoding: data, as: UTF8.self)
        let resumed: CheckedContinuation<String, Error>? = lock.withLock {
            guard !closed else { return nil }
            if let waiter {
                self.waiter = nil
                return waiter
            }
            buffered.append(text)
            return nil
        }
        resumed?.resume(returning: text)
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let result: Result<String, Error>? = lock.withLock {
                if !buffered.isEmpty { return .success(buffered.removeFirst()) }
                if closed { return .failure(HermesGatewayError.closed) }
                waiter = continuation
                return nil
            }
            if let result { continuation.resume(with: result) }
        }
    }

    func close() {
        let pending: CheckedContinuation<String, Error>? = lock.withLock {
            closed = true
            defer { waiter = nil }
            return waiter
        }
        pending?.resume(throwing: HermesGatewayError.closed)
    }
}

final class FakeHermesHost: HermesGatewayAttaching, HermesGatewayDialing, @unchecked Sendable {
    private let lock = NSLock()
    private var gateways: [String: FakeHermesGateway]
    private var outcomes: [String: HermesGatewayAttachOutcome] = [:]
    private var attaches: [(profile: String?, mode: HermesGatewayAttachMode)] = []

    init(_ gateways: [String: FakeHermesGateway]) { self.gateways = gateways }

    func set(_ profile: String?, outcome: HermesGatewayAttachOutcome?) {
        lock.withLock { outcomes[profile ?? "default"] = outcome }
    }

    var attachments: [(profile: String?, mode: HermesGatewayAttachMode)] { lock.withLock { attaches } }

    func attach(profile: String?, mode: HermesGatewayAttachMode) async -> HermesGatewayAttachOutcome {
        let key = profile ?? "default"
        return lock.withLock {
            attaches.append((profile, mode))
            if let outcome = outcomes[key] { return outcome }
            guard gateways[key] != nil, let endpoint = HermesGatewayEndpoint(
                url: URL(string: "ws://127.0.0.1:9119/api/ws")!,
                protocols: [HermesGatewayEndpoint.protocolName, HermesGatewayEndpoint.ticketPrefix + "ticket-\(key)"],
                profileID: key, instanceID: "instance") else { return .notRunning }
            return .attached(endpoint)
        }
    }

    func dial(_ endpoint: HermesGatewayEndpoint) async throws -> any HermesGatewaySocket {
        guard let gateway = lock.withLock({ gateways[endpoint.profileID ?? "default"] }) else { throw HermesGatewayError.closed }
        return gateway.connect()
    }
}
