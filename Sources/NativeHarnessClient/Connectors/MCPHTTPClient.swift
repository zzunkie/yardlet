import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import YardletAgentTools

protocol ConnectorHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse)
    func send(_ request: URLRequest, maximumBytes: Int,
              progress: @escaping @Sendable (Int) -> Void) async throws -> (Data, HTTPURLResponse)
    func send(_ request: URLRequest,
              until isAnswered: @escaping @Sendable (HTTPURLResponse, Data) -> Bool) async throws -> (Data, HTTPURLResponse)
}

extension ConnectorHTTPTransport {
    func send(_ request: URLRequest,
              until isAnswered: @escaping @Sendable (HTTPURLResponse, Data) -> Bool) async throws -> (Data, HTTPURLResponse) {
        try await send(request)
    }

    func send(_ request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await send(request)
        guard data.count <= maximumBytes, response.expectedContentLength <= Int64(maximumBytes)
        else { throw ConnectorResponseLimit(maximumBytes: maximumBytes) }
        return (data, response)
    }

    func send(_ request: URLRequest, maximumBytes: Int,
              progress: @escaping @Sendable (Int) -> Void) async throws -> (Data, HTTPURLResponse) {
        let answer = try await send(request, maximumBytes: maximumBytes)
        progress(answer.0.count)
        return answer
    }
}

struct URLSessionConnectorTransport: ConnectorHTTPTransport {
    let session: URLSession

    init(session: URLSession = URLSessionConnectorTransport.makeSession()) {
        self.session = session
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ProxySignIn.named(error)
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

#if !canImport(FoundationNetworking)
extension URLSessionConnectorTransport {
    func send(_ request: URLRequest,
              until isAnswered: @escaping @Sendable (HTTPURLResponse, Data) -> Bool) async throws -> (Data, HTTPURLResponse) {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            var data = Data()
            guard !isAnswered(http, data) else { return (data, http) }
            for try await byte in bytes {
                data.append(byte)
                if byte == 0x0A || byte == 0x0D, isAnswered(http, data) { break }
            }
            return (data, http)
        } catch {
            throw ProxySignIn.named(error)
        }
    }
}
#else
extension URLSessionConnectorTransport {
    func send(_ request: URLRequest,
              until isAnswered: @escaping @Sendable (HTTPURLResponse, Data) -> Bool) async throws -> (Data, HTTPURLResponse) {
        let (results, completion) = AsyncThrowingStream<(Data, HTTPURLResponse), Error>.makeStream()
        let receiver = StreamedConnectorResponse(isAnswered: isAnswered, redirects: session.delegate as? any URLSessionTaskDelegate,
                                                 completion: completion)
        let streamed = URLSession(configuration: session.configuration, delegate: receiver, delegateQueue: nil)
        defer { streamed.invalidateAndCancel() }
        streamed.dataTask(with: request).resume()
        var iterator = results.makeAsyncIterator()
        let result = try await iterator.next()
        try Task.checkCancellation()
        guard let result else { throw URLError(.badServerResponse) }
        return result
    }
}

private final class StreamedConnectorResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let isAnswered: @Sendable (HTTPURLResponse, Data) -> Bool
    private let redirects: (any URLSessionTaskDelegate)?
    private let completion: AsyncThrowingStream<(Data, HTTPURLResponse), Error>.Continuation
    private var response: HTTPURLResponse?
    private var body = Data()

    init(isAnswered: @escaping @Sendable (HTTPURLResponse, Data) -> Bool, redirects: (any URLSessionTaskDelegate)?,
         completion: AsyncThrowingStream<(Data, HTTPURLResponse), Error>.Continuation) {
        self.isAnswered = isAnswered
        self.redirects = redirects
        self.completion = completion
    }

    private func finishIfAnswered() -> Bool {
        guard let response, isAnswered(response, body) else { return false }
        completion.yield((body, response))
        completion.finish()
        return true
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        self.response = response as? HTTPURLResponse
        completionHandler(finishIfAnswered() ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        body.append(data)
        if finishIfAnswered() { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let redirects else { return completionHandler(request) }
        redirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request,
                             completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            completion.finish(throwing: ProxySignIn.named(error))
        } else if let response = task.response as? HTTPURLResponse {
            completion.yield((body, response))
            completion.finish()
        } else {
            completion.finish(throwing: URLError(.badServerResponse))
        }
    }
}
#endif

final class MCPReplyWatch: @unchecked Sendable {
    private let id: Int64?
    private let lock = NSLock()
    private var readBytes = 0
    private var eventEnds = EventStreamEnds()

    init(id: Int64?) {
        self.id = id
    }

    func isAnswered(_ response: HTTPURLResponse, _ data: Data) -> Bool {
        let type = response.value(forHTTPHeaderField: "Content-Type")
        guard (200..<300).contains(response.statusCode), type?.lowercased().contains("text/event-stream") == true else { return false }
        guard let id else { return true }
        return lock.withLock {
            let end = eventEnds.last(in: data)
            guard end > readBytes else { return false }
            let news = Data(data.prefix(end).dropFirst(readBytes))
            readBytes = end
            return (try? MCPHTTPClient.reply(to: id, in: news, contentType: type)) != nil
        }
    }
}

struct EventStreamEnds {
    private var seen = 0
    private var end = 0
    private var isLineEmpty = true
    private var isAfterReturn = false

    mutating func last(in data: Data) -> Int {
        for byte in data.dropFirst(seen) {
            seen += 1
            switch byte {
            case 0x0A where isAfterReturn:
                if end == seen - 1 { end = seen }
                isAfterReturn = false
            case 0x0A, 0x0D:
                if isLineEmpty { end = seen }
                isLineEmpty = true
                isAfterReturn = byte == 0x0D
            default:
                isLineEmpty = false
                isAfterReturn = false
            }
        }
        return end
    }
}

struct BearerChallenge: Equatable, Sendable {
    var resourceMetadata: URL?
    var scope: String?
    var error: String?

    init(resourceMetadata: URL? = nil, scope: String? = nil, error: String? = nil) {
        self.resourceMetadata = resourceMetadata
        self.scope = scope
        self.error = error
    }

    init?(header: String?) {
        guard let header, let range = header.range(of: "bearer", options: [.caseInsensitive, .anchored]) else {
            return nil
        }
        let parameters = Self.parameters(String(header[range.upperBound...]))
        resourceMetadata = parameters["resource_metadata"].flatMap(URL.init(string:))
        scope = parameters["scope"]
        error = parameters["error"]
    }

    private static let parameterPattern = try! NSRegularExpression(
        pattern: #"([A-Za-z_]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^\s,]+))"#
    )

    static func parameters(_ text: String) -> [String: String] {
        let range = NSRange(text.startIndex..., in: text)
        var parameters: [String: String] = [:]
        for match in parameterPattern.matches(in: text, range: range) {
            guard let key = Range(match.range(at: 1), in: text) else { continue }
            let value = Range(match.range(at: 2), in: text) ?? Range(match.range(at: 3), in: text)
            guard let value else { continue }
            parameters[text[key].lowercased()] = text[value].replacingOccurrences(of: #"\""#, with: #"""#)
        }
        return parameters
    }
}

enum MCPHTTPError: Error, Equatable, LocalizedError {
    case unauthorized(BearerChallenge?)
    case http(status: Int, body: String)
    case rpc(code: Int64, message: String)
    case invalidResponse(String)
    case webPage
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .unauthorized: L10n.string("The server asked for a new sign-in.")
        case .http(let status, let body): body.isEmpty ? ConnectionWords.status(status) : "HTTP \(status): \(body)"
        case .rpc(_, let message): message
        case .invalidResponse(let detail): L10n.format("The server sent a reply Yardlet could not read (%@).", detail)
        case .webPage:
            L10n.string("The server answered with a web page. Check the address, and whether this network wants a sign-in in the browser.")
        case .sessionExpired: L10n.string("The server ended the session.")
        }
    }
}

extension Task where Success: Sendable {
    func valueUnlessCancelled() async throws -> Success {
        let (results, continuation) = AsyncStream<Result<Success, Failure>>.makeStream()
        Task<Void, Never> {
            continuation.yield(await self.result)
            continuation.finish()
        }
        for await result in results { return try result.get() }
        throw _Concurrency.CancellationError()
    }
}

actor MCPHTTPClient {
    static let protocolVersion = "2025-11-25"

    let endpoint: URL
    private let transport: any ConnectorHTTPTransport
    private let clientVersion: String
    private var bearer: String?
    private var sessionID: String?
    private var negotiatedVersion: String?
    private var initialized = false
    private(set) var serverIcons: [MCPServerIcon] = []
    private var initialization: Task<Void, Error>?
    private var initializingCalls: Set<UUID> = []
    private var nextID: Int64 = 1
    private let requestTimeout: TimeInterval

    init(endpoint: URL, transport: any ConnectorHTTPTransport, clientVersion: String, requestTimeout: TimeInterval = 100) {
        self.endpoint = endpoint
        self.transport = transport
        self.clientVersion = clientVersion
        self.requestTimeout = requestTimeout
    }

    func setBearer(_ token: String?) {
        bearer = token
    }

    func setQueryToken(name: String, value: String?) {
        queryToken = value.map { (name, $0) }
        bearer = nil
    }

    private var queryToken: (name: String, value: String)?

    func setHeaderToken(name: String, value: String?) {
        headerToken = value.map { (name, $0) }
        bearer = nil
    }

    private var headerToken: (name: String, value: String)?

    private var requestURL: URL {
        guard let queryToken, var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            return endpoint
        }
        components.queryItems = (components.queryItems ?? []).filter { $0.name != queryToken.name }
            + [URLQueryItem(name: queryToken.name, value: queryToken.value)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url ?? endpoint
    }

    func listTools() async throws -> [ToolJSON] {
        var tools: [ToolJSON] = []
        var cursor: String?
        repeat {
            let params: ToolJSON = cursor.map { .object(["cursor": .string($0)]) } ?? .object([:])
            let result = try await request("tools/list", params)
            tools += result["tools"]?.arrayValue ?? []
            cursor = result["nextCursor"]?.stringValue
        } while cursor != nil && tools.count < 2_000
        return tools
    }

    func callTool(name: String, arguments: ToolJSON) async throws -> ToolJSON {
        try await request("tools/call", .object(["name": .string(name), "arguments": arguments]))
    }

    func readResource(uri: String) async throws -> ToolJSON {
        try await request("resources/read", .object(["uri": .string(uri)]))
    }

    func reset() {
        sessionID = nil
        negotiatedVersion = nil
        initialized = false
    }

    private func request(_ method: String, _ params: ToolJSON) async throws -> ToolJSON {
        var usedSession = sessionID
        do {
            try await initializeIfNeeded()
            usedSession = sessionID
            return try await send(method, params)
        } catch MCPHTTPError.sessionExpired {
            if sessionID == usedSession { reset() }
            try await initializeIfNeeded()
            return try await send(method, params)
        }
    }

    private func initializeIfNeeded() async throws {
        guard !initialized else { return }
        let call = UUID(), task = initialization ?? Task { try await self.performInitialize() }
        initialization = task
        initializingCalls.insert(call)
        defer {
            initializingCalls.remove(call)
            if initialization == task, initializingCalls.isEmpty || !Task.isCancelled { initialization = nil }
            if initializingCalls.isEmpty, !initialized { task.cancel() }
        }
        try await task.valueUnlessCancelled()
    }

    private func performInitialize() async throws {
        let result = try await send("initialize", .object([
            "protocolVersion": .string(Self.protocolVersion),
            "capabilities": .object([:]),
            "clientInfo": .object([
                "name": .string("yardlet"),
                "title": .string("Yardlet"),
                "version": .string(clientVersion)
            ])
        ]))
        negotiatedVersion = result["protocolVersion"]?.stringValue
        serverIcons = MCPServerIcon.list(in: result["serverInfo"])
        initialized = true
        await Task {
            _ = try? await post(.object([
                "jsonrpc": .string("2.0"),
                "method": .string("notifications/initialized")
            ]))
        }.value
    }

    private func send(_ method: String, _ params: ToolJSON) async throws -> ToolJSON {
        let id = nextID
        nextID += 1
        let (data, response) = try await post(.object([
            "jsonrpc": .string("2.0"),
            "id": .integer(id),
            "method": .string(method),
            "params": params
        ]), repliesTo: id)
        if method == "initialize", let session = response.value(forHTTPHeaderField: "Mcp-Session-Id"), !session.isEmpty {
            sessionID = session
        }
        let message = try Self.reply(to: id, in: data, contentType: response.value(forHTTPHeaderField: "Content-Type"))
        if let error = message["error"] {
            let code: Int64 = if case .integer(let value) = error["code"] { value } else { 0 }
            throw MCPHTTPError.rpc(code: code, message: error["message"]?.stringValue ?? "Error \(code)")
        }
        guard let result = message["result"] else { throw MCPHTTPError.invalidResponse("no result") }
        return result
    }

    @discardableResult
    private func post(_ body: ToolJSON, repliesTo id: Int64? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: requestURL, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let headerToken { request.setValue(headerToken.value, forHTTPHeaderField: headerToken.name) }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let negotiatedVersion { request.setValue(negotiatedVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        request.httpBody = try JSONEncoder().encode(body)
        let watch = MCPReplyWatch(id: id)
        let (data, response) = try await transport.send(request, until: { watch.isAnswered($0, $1) })
        switch response.statusCode {
        case 200..<300:
            return (data, response)
        case 401:
            throw MCPHTTPError.unauthorized(BearerChallenge(header: response.value(forHTTPHeaderField: "WWW-Authenticate")))
        case 403:
            let challenge = BearerChallenge(header: response.value(forHTTPHeaderField: "WWW-Authenticate"))
            if challenge?.error == "insufficient_scope" { throw MCPHTTPError.unauthorized(challenge) }
            throw MCPHTTPError.http(status: 403, body: Self.excerpt(data))
        case 404 where request.value(forHTTPHeaderField: "Mcp-Session-Id") != nil:
            throw MCPHTTPError.sessionExpired
        default:
            throw MCPHTTPError.http(status: response.statusCode, body: Self.excerpt(data))
        }
    }

    static func reply(to id: Int64, in data: Data, contentType: String?) throws -> ToolJSON {
        let messages: [ToolJSON]
        if contentType?.lowercased().contains("text/event-stream") == true {
            messages = eventStreamMessages(data)
        } else {
            guard let message = try? JSONDecoder().decode(ToolJSON.self, from: data) else {
                throw ConnectionWords.isWebPage(data) ? MCPHTTPError.webPage : MCPHTTPError.invalidResponse("not JSON")
            }
            messages = message.arrayValue ?? [message]
        }
        let reply = messages.first { message in
            message["id"] == .integer(id) && (message["result"] != nil || message["error"] != nil)
        }
        guard let reply else { throw MCPHTTPError.invalidResponse("no reply to request \(id)") }
        return reply
    }

    static func eventStreamMessages(_ data: Data) -> [ToolJSON] {
        let text = String(decoding: data, as: UTF8.self).unicodeScalars
        var messages: [ToolJSON] = []
        var lines: [String] = []
        func flush() {
            defer { lines.removeAll() }
            guard !lines.isEmpty, let message = try? JSONDecoder().decode(ToolJSON.self, from: Data(lines.joined(separator: "\n").utf8)) else { return }
            messages.append(contentsOf: message.arrayValue ?? [message])
        }
        let returns = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.last == "\r" ? $0.dropLast() : $0 }
        for line in returns.flatMap({ $0.split(separator: "\r", omittingEmptySubsequences: false) }).map(String.init) {
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("data:") {
                var value = line.dropFirst(5)
                if value.hasPrefix(" ") { value = value.dropFirst() }
                lines.append(String(value))
            }
        }
        flush()
        return messages
    }

    static func excerpt(_ data: Data) -> String {
        guard !ConnectionWords.isWebPage(data) else { return "" }
        let text = String(decoding: data.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.replacingOccurrences(of: "\n", with: " ")
    }
}
