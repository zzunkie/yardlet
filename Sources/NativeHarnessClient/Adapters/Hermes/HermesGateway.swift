import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import YardletRemote
#endif

struct HermesGatewayEndpoint: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    static let protocolName = "hermes-gateway-v1"
    static let ticketPrefix = "hermes-gateway-ticket."

    let url: URL
    let protocols: [String]
    let profileID: String?
    let instanceID: String?

    var description: String { "HermesGatewayEndpoint(\(url.host() ?? "?"))" }
    var debugDescription: String { description }

    init?(url: URL, protocols: [String], profileID: String? = nil, instanceID: String? = nil) {
        guard Self.isAllowed(url), protocols.count == 2, protocols[0] == Self.protocolName,
              protocols[1].hasPrefix(Self.ticketPrefix), protocols[1].count > Self.ticketPrefix.count,
              protocols[1].count <= 512, protocols[1].allSatisfy(Self.isTokenCharacter) else { return nil }
        self.url = url
        self.protocols = protocols
        self.profileID = profileID
        self.instanceID = instanceID
    }

    static func isTokenCharacter(_ character: Character) -> Bool {
        guard character.isASCII, let value = character.asciiValue else { return false }
        return (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value)
            || "!#$%&'*+-.^_`|~".contains(character)
    }

    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(), !host.isEmpty,
              url.user() == nil, url.password() == nil, url.query() == nil, url.fragment() == nil,
              url.path(percentEncoded: true) == "/api/ws" else { return false }
        let loopback = ["127.0.0.1", "::1", "[::1]", "localhost"].contains(host)
        switch scheme {
        case "ws": return loopback
        case "wss": return true
        default: return false
        }
    }
}

enum HermesGatewayAttachMode: Equatable, Sendable {
    case discover, start, recover

    var flags: [String] {
        switch self {
        case .discover: []
        case .start: ["--start"]
        case .recover: ["--recover"]
        }
    }
}

enum HermesGatewayAttachOutcome: Equatable, Sendable {
    case attached(HermesGatewayEndpoint)
    case notRunning
    case unsupported
}

protocol HermesGatewayAttaching: Sendable {
    func attach(profile: String?, mode: HermesGatewayAttachMode) async -> HermesGatewayAttachOutcome
}

struct HermesGatewayCLIAttach: HermesGatewayAttaching {
    let executable: URL
    var timeout: Duration = .seconds(75)

    func attach(profile: String?, mode: HermesGatewayAttachMode) async -> HermesGatewayAttachOutcome {
        if let profile, !HermesProfileFolders.isProfileName(profile) { return .notRunning }
        let arguments = (profile.map { ["-p", $0] } ?? []) + ["gateway", "attach", "--json"] + mode.flags
        let result = await HermesCLIRun.run(executable, arguments: arguments,
                                            timeout: mode == .discover ? .seconds(15) : timeout,
                                            startsGateway: mode != .discover)
        return HermesGatewayAttachReply.outcome(exitCode: result.exitCode, stdout: result.stdout)
    }
}

enum HermesCLIRun {
    private final class Running: @unchecked Sendable {
        let process = Process()
        let output = Pipe.childOutput()
        private let lock = NSLock()
        private let ended = DispatchSemaphore(value: 0)
        private let startsGateway: Bool
        private var data = Data()
        private var stopped = false

        init(startsGateway: Bool) { self.startsGateway = startsGateway }

        func start() -> ProcessExit? {
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard let self else { return }
                guard !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    self.ended.signal()
                    return
                }
                self.lock.withLock { if self.data.count < 64 * 1024 { self.data.append(chunk) } }
            }
            let exit = lock.withLock { () -> ProcessExit? in
                guard !stopped else { return nil }
                let runsAlone = startsGateway || process.executableURL.map(ExecutableLookup.current.isBatchFile) == true
                return try? ProcessExit(of: process) { try runsAlone ? $0.runChild() : NativeProcessTree.run($0) }
            }
            if exit == nil { output.fileHandleForReading.readabilityHandler = nil }
            return exit
        }

        func stop() {
            let isRunning = lock.withLock {
                stopped = true
                return process.isRunning
            }
            guard isRunning else { return }
            guard !startsGateway else { return process.terminate() }
            DispatchQueue.global(qos: .utility).async { [self] in NativeProcessTree.terminate(process: process) }
        }

        func collected() -> Data {
            _ = ended.wait(timeout: .now() + 2)
            output.fileHandleForReading.readabilityHandler = nil
            return lock.withLock { data }
        }
    }

    static func run(_ executable: URL, arguments: [String], timeout: Duration,
                    startsGateway: Bool = false) async -> (exitCode: Int32, stdout: String) {
        let running = Running(startsGateway: startsGateway)
        let process = running.process
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.childNullDevice()
        process.standardOutput = running.output
        process.standardError = FileHandle.childNullDevice()
        process.environment = RuntimeProcessEnvironment.values(executableURL: executable, overrides: ["NO_COLOR": "1"])
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<(exitCode: Int32, stdout: String), Never>) in
                DispatchQueue.global(qos: .utility).async {
                    guard let exit = running.start() else { return done.resume(returning: (-1, "")) }
                    if !exit.waitBlockingThread(timeout: timeout) {
                        running.stop()
                        _ = exit.waitBlockingThread(timeout: .seconds(5))
                    }
                    let data = running.collected()
                    if !running.process.isRunning { running.process.waitUntilExit() }
                    let status = exit.end?.endedItself == true ? exit.status : -1
                    done.resume(returning: (status, String(decoding: data, as: UTF8.self)))
                }
            }
        } onCancel: {
            running.stop()
        }
    }
}

enum HermesGatewayAttachReply {
    static func outcome(exitCode: Int32, stdout: String) -> HermesGatewayAttachOutcome {
        let lines = stdout.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let line = lines.last(where: { $0.hasPrefix("{") }),
              let reply = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
              case .object = reply else { return exitCode == 2 ? .unsupported : .notRunning }
        guard exitCode == 0, let text = reply["url"]?.stringValue, let url = URL(string: text),
              reply["protocol"]?.stringValue == HermesGatewayEndpoint.protocolName,
              let values = reply["protocols"]?.arrayValue,
              case let protocols = values.compactMap(\.stringValue), protocols.count == values.count,
              let endpoint = HermesGatewayEndpoint(url: url, protocols: protocols,
                  profileID: reply["endpoint"]?["profile_id"]?.stringValue,
                  instanceID: reply["endpoint"]?["instance_id"]?.stringValue) else { return .notRunning }
        return .attached(endpoint)
    }
}

protocol HermesGatewaySocket: AnyObject, Sendable {
    var selectedProtocol: String? { get }
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

protocol HermesGatewayDialing: Sendable {
    func dial(_ endpoint: HermesGatewayEndpoint) async throws -> any HermesGatewaySocket
}

struct HermesGatewayURLSessionDialer: HermesGatewayDialing {
    static let maximumMessageBytes = 16 * 1024 * 1024

#if os(Windows)
    func dial(_ endpoint: HermesGatewayEndpoint) async throws -> any HermesGatewaySocket {
        let socket = RemoteRequestWebSocket(URLRequest(url: endpoint.url), protocols: endpoint.protocols,
                                            maximumMessageSize: Self.maximumMessageBytes)
        socket.resume()
        return HermesWindowsSocket(socket: socket)
    }
#else
    func dial(_ endpoint: HermesGatewayEndpoint) async throws -> any HermesGatewaySocket {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: HermesRedirectPolicy(), delegateQueue: nil)
        let task = session.webSocketTask(with: endpoint.url, protocols: endpoint.protocols)
        task.maximumMessageSize = Self.maximumMessageBytes
        task.resume()
        return HermesURLSessionSocket(session: session, task: task)
    }
#endif
}

#if os(Windows)
private final class HermesWindowsSocket: HermesGatewaySocket {
    private let socket: RemoteRequestWebSocket

    init(socket: RemoteRequestWebSocket) { self.socket = socket }

    var selectedProtocol: String? { socket.selectedProtocol }

    func send(_ text: String) async throws { try await socket.send(.string(text)) }

    func receive() async throws -> String {
        switch try await socket.receive() {
        case let .string(text): return text
        case let .data(data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw HermesGatewayError.closed
        }
    }

    func close() { socket.cancel(with: .normalClosure, reason: nil) }
}
#else

private final class HermesRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class HermesURLSessionSocket: HermesGatewaySocket, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(session: URLSession, task: URLSessionWebSocketTask) {
        self.session = session
        self.task = task
    }

    var selectedProtocol: String? {
        (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Sec-WebSocket-Protocol")
    }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case let .string(text): return text
        case let .data(data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw HermesGatewayError.closed
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
#endif

enum HermesGatewayError: Error, Equatable, Sendable {
    case closed
    case timedOut
    case handshake
    case rpc(code: Int64, message: String)
    case invalidResponse

    var failure: PersonalAgentFailure {
        switch self {
        case .closed, .timedOut, .handshake: .gatewayUnavailable
        case .rpc, .invalidResponse: .invalidResponse
        }
    }
}

enum HermesGatewayInbound: Sendable {
    case event(type: String, sessionID: String?, payload: JSONValue)
    case request(id: JSONValue, method: String, params: JSONValue)
}

actor HermesGatewayConnection {
    nonisolated let inbound: AsyncStream<HermesGatewayInbound>
    private let continuation: AsyncStream<HermesGatewayInbound>.Continuation
    private let socket: any HermesGatewaySocket
    private var nextID: Int64 = 1
    private var pending: [Int64: CheckedContinuation<JSONValue, Error>] = [:]
    private var reader: Task<Void, Never>?
    private(set) var isClosed = false
    private(set) var serverRequests: [String] = []
    private let callTimeout: Duration

    private init(socket: any HermesGatewaySocket, callTimeout: Duration) {
        self.socket = socket
        self.callTimeout = callTimeout
        (inbound, continuation) = AsyncStream<HermesGatewayInbound>.makeStream()
    }

    static func open(_ endpoint: HermesGatewayEndpoint, dialer: any HermesGatewayDialing, clientVersion: String?,
                     callTimeout: Duration = .seconds(30), readyTimeout: Duration = .seconds(10)) async throws
        -> HermesGatewayConnection {
        let socket = try await dialer.dial(endpoint)
        let connection = HermesGatewayConnection(socket: socket, callTimeout: callTimeout)
        do {
            try await connection.awaitReady(timeout: readyTimeout)
            guard socket.selectedProtocol == HermesGatewayEndpoint.protocolName else { throw HermesGatewayError.handshake }
            await connection.startReading()
            var client: [String: JSONValue] = ["name": .string("yardlet")]
            if let clientVersion, Self.isLabel(clientVersion) { client["version"] = .string(clientVersion) }
            let answer = try await connection.call("client.capabilities",
                ["server_requests": .bool(true), "client": .object(client)])
            await connection.noteServerRequests(answer["server_requests"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            return connection
        } catch {
            await connection.close()
            throw error as? HermesGatewayError ?? .handshake
        }
    }

    private static func isLabel(_ text: String) -> Bool {
        (1...64).contains(text.count) && text.allSatisfy { $0.isASCII && !$0.isWhitespace && !$0.isNewline }
    }

    private func noteServerRequests(_ methods: [String]) { serverRequests = methods }

    private func awaitReady(timeout: Duration) async throws {
        let socket = socket
        let ready = Task {
            while true {
                let frame = try Self.decode(try await socket.receive())
                if frame["method"]?.stringValue == "event", frame["params"]?["type"]?.stringValue == "gateway.ready" { return }
            }
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            ready.cancel()
            socket.close()
        }
        defer { timer.cancel() }
        do {
            try await withTaskCancellationHandler { try await ready.value } onCancel: {
                ready.cancel()
                socket.close()
            }
        } catch { throw HermesGatewayError.handshake }
    }

    private func startReading() {
        let socket = socket
        reader = Task { [weak self] in
            while !Task.isCancelled {
                let text: String
                do { text = try await socket.receive() } catch { break }
                guard let frame = try? Self.decode(text) else { continue }
                await self?.handle(frame)
            }
            await self?.close()
        }
    }

    private static func decode(_ text: String) throws -> JSONValue {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        guard case .object = value else { throw HermesGatewayError.invalidResponse }
        return value
    }

    private func handle(_ frame: JSONValue) {
        let method = frame["method"]?.stringValue
        if let method {
            if method == "event", let params = frame["params"], let type = params["type"]?.stringValue {
                continuation.yield(.event(type: type, sessionID: params["session_id"]?.stringValue,
                                          payload: params["payload"] ?? .object([:])))
            } else if let id = frame["id"], id != .null {
                continuation.yield(.request(id: id, method: method, params: frame["params"] ?? .object([:])))
            }
            return
        }
        guard case let .integer(id)? = frame["id"], let waiter = pending.removeValue(forKey: id) else { return }
        if let error = frame["error"], error != .null {
            let code: Int64 = if case let .integer(value)? = error["code"] { value } else { 0 }
            waiter.resume(throwing: HermesGatewayError.rpc(code: code, message: error["message"]?.stringValue ?? ""))
        } else {
            waiter.resume(returning: frame["result"] ?? .null)
        }
    }

    func call(_ method: String, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard !isClosed else { throw HermesGatewayError.closed }
        let id = nextID
        nextID += 1
        let frame = JSONValue.object(["jsonrpc": .string("2.0"), "id": .integer(id), "method": .string(method),
                                      "params": .object(params)])
        let text = try Self.encode(frame)
        let timeout = callTimeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self?.fail(id, with: .timedOut)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                pending[id] = waiter
                let socket = socket
                Task { [weak self] in
                    do { try await socket.send(text) } catch { await self?.fail(id, with: .closed) }
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.fail(id, with: .closed) }
        }
    }

    private func fail(_ id: Int64, with error: HermesGatewayError) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    func respond(to id: JSONValue, result: JSONValue) async throws {
        try await reply(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
    }

    func decline(_ id: JSONValue) async {
        try? await reply(.object(["jsonrpc": .string("2.0"), "id": id,
                                  "error": .object(["code": .integer(-32601), "message": .string("Method not found")])]))
    }

    private func reply(_ frame: JSONValue) async throws {
        guard !isClosed else { throw HermesGatewayError.closed }
        try await socket.send(try Self.encode(frame))
    }

    private static func encode(_ frame: JSONValue) throws -> String {
        String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        reader?.cancel()
        socket.close()
        for waiter in pending.values { waiter.resume(throwing: HermesGatewayError.closed) }
        pending = [:]
        continuation.finish()
    }
}

actor HermesGatewaySupport {
    static let shared = HermesGatewaySupport()

    private struct Key: Hashable {
        let path: String
        let modified: Date?
    }

    private var known: [Key: Bool] = [:]
    private var running: [Key: Task<(exitCode: Int32, stdout: String), Never>] = [:]

    func supportsAttach(_ executable: URL) async -> Bool {
        let path = executable.resolvingSymlinksInPath().path(percentEncoded: false)
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        let key = Key(path: path, modified: modified)
        if let value = known[key] { return value }
        let task = running[key] ?? Task {
            await HermesCLIRun.run(executable, arguments: ["gateway", "attach", "--help"], timeout: .seconds(15))
        }
        running[key] = task
        let result = await task.value
        running[key] = nil
        let value = result.exitCode == 0 && result.stdout.contains("--json")
        if result.exitCode != -1 {
            known = known.filter { $0.key.path != path }
            known[key] = value
        }
        return value
    }
}
