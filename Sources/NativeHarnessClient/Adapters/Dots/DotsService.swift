import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import YardletRemote
#endif

private final class DotsRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor DotsService: PersonalAgentClient {
    struct Identity: Equatable { let account: String; let user: String }
    struct Credential { let identity: Identity; let token: String; let expires: TimeInterval? }
    private let mayReadLogin: (@Sendable (Bool) async -> Bool)?
    private let transport: any CodexTransport
    private let session: URLSession
    private let uploadSession: URLSession
    private let uploads: (any ConnectorHTTPTransport)?
    let streamSession: URLSession
    let liveTiming: DotsLiveTiming
    private let makeSocket: @Sendable (URL, URLSession) -> any DotsEventSocket
    private let redirectPolicy = DotsRedirectPolicy()
    private var initialized = false
    private var initializing: Task<Void, Error>?
    private var requestID: Int64 = 2
    private var identity: Identity?
    private(set) var stopped = false
    private var eventTask: Task<Void, Never>?
    private var eventSocket: (any DotsEventSocket)?
    private var watchID: UUID?
    var openSocket: (any DotsEventSocket)?
    var live: DotsRoomLive?
    var nextCommand: Int64 = 3
    private var profileRoots: [PersonalAgentIdentity: String] = [:]
    private var listedTasks: [PersonalAgentIdentity: Set<String>] = [:]
    private var threadProducts: [PersonalAgentIdentity: [String: String]] = [:]
    private var outputScopes: [PersonalAgentIdentity: Set<String>] = [:]
    private var outputParents: [PersonalAgentIdentity: [String: String]] = [:]
    private let makeDurableSocket: @Sendable (URLRequest, URLSession) -> any DotsEventSocket

    init(executable: URL, environmentManager: CodexEnvironmentManager?, connection: ProviderConnection?,
         transport: (any CodexTransport)? = nil, configuration: URLSessionConfiguration? = nil,
         uploads: (any ConnectorHTTPTransport)? = nil,
         mayReadLogin: (@Sendable (Bool) async -> Bool)? = nil,
         liveTiming: DotsLiveTiming = .init(),
         socket: (@Sendable (URL, URLSession) -> any DotsEventSocket)? = nil,
         durableSocket: (@Sendable (URLRequest, URLSession) -> any DotsEventSocket)? = nil) {
        self.mayReadLogin = mayReadLogin
        self.uploads = uploads
        self.transport = transport ?? CodexProcessTransport(executableURL: executable,
            environmentManager: connection?.codexEnvironmentManager() ?? environmentManager
                ?? CodexEnvironmentManager(paths: .live()), environmentScope: .native,
            resourceOwner: .codexAppServer(.init(connection: connection, environmentScope: .native)))
        let config = configuration ?? URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config, delegate: redirectPolicy, delegateQueue: nil)
        let uploads = config.copy() as! URLSessionConfiguration
        uploads.timeoutIntervalForRequest = 60
        uploads.timeoutIntervalForResource = 600
        uploadSession = URLSession(configuration: uploads, delegate: redirectPolicy, delegateQueue: nil)
        let stream = config.copy() as! URLSessionConfiguration
        stream.timeoutIntervalForRequest = 60
        stream.timeoutIntervalForResource = 7 * 24 * 60 * 60
        streamSession = URLSession(configuration: stream, delegate: redirectPolicy, delegateQueue: nil)
        self.liveTiming = liveTiming
        makeSocket = socket ?? { url, session in
#if os(Windows)
            RemoteRequestWebSocket(URLRequest(url: url), maximumMessageSize: 512 * 1024)
#else
            let task = session.webSocketTask(with: url)
            task.maximumMessageSize = 512 * 1024
            return task
#endif
        }
        makeDurableSocket = durableSocket ?? { request, session in
#if os(Windows)
            RemoteRequestWebSocket(request, maximumMessageSize: DotsDurableFiles.maximumMessageBytes)
#else
            let task = session.webSocketTask(with: request)
            task.maximumMessageSize = DotsDurableFiles.maximumMessageBytes
            return task
#endif
        }
    }

    func agents() async throws -> [PersonalAgent] {
        let auth = try await credentials()
        async let primaryRead = read("/tbo/primary")
        var items: [JSONValue] = [], cursor: String?, seen = Set<String>()
        repeat {
            var query = [URLQueryItem(name: "limit", value: "25"), URLQueryItem(name: "include_room_preview", value: "false")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            let page = try await read("/tbo", query: query)
            guard case let .array(next)? = page["items"] else { throw PersonalAgentFailure.invalidResponse }
            items += next
            cursor = page["cursor"]?.stringValue
            if let cursor, !seen.insert(cursor).inserted { throw PersonalAgentFailure.invalidResponse }
            guard items.count <= 1_000 else { throw PersonalAgentFailure.invalidResponse }
        } while cursor != nil
        let primary = try await primaryRead
        let agents = try DotsProjection.agents(catalog: .object(["items": .array(items)]), primary: primary,
                                               accountID: auth.identity.account, userID: auth.identity.user)
        profileRoots = Dictionary(agents.compactMap { agent in agent.rootThreadID.map { (agent.id, $0) } },
                                  uniquingKeysWith: { first, _ in first })
        return agents
    }

    func messages(for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
        let auth = try await credentials()
        guard auth.identity.account == agent.id.accountID, auth.identity.user == agent.id.userID else {
            throw PersonalAgentFailure.accountChanged
        }
        let path = "/messaging/rooms/" + component(agent.id.roomID)
        var query = [URLQueryItem(name: "limit", value: "20")]
        if let before { query.append(.init(name: "before", value: before)) }
        async let roomRead = read(path)
        async let pageRead = read(path + "/messages", query: query)
        let room = try await roomRead
        let page = try await pageRead
        let projected = try DotsProjection.messages(page, room: room, agent: agent)
        if let before, projected.before == before {
            return .init(messages: projected.messages, before: nil, roomLifecycle: projected.roomLifecycle)
        }
        return projected
    }

    func replies(to rootID: String, for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
        guard !rootID.isEmpty else { throw PersonalAgentFailure.invalidResponse }
        try await verify(agent)
        let path = "/messaging/rooms/" + component(agent.id.roomID)
        var query = [URLQueryItem(name: "limit", value: "20"), URLQueryItem(name: "reply_root_message_id", value: rootID)]
        if let before { query.append(.init(name: "before", value: before)) }
        async let roomRead = read(path)
        async let pageRead = read(path + "/messages", query: query)
        let room = try await roomRead
        let page = try await pageRead
        let projected = try DotsProjection.messages(page, room: room, agent: agent, thread: true)
        if let before, projected.before == before {
            return .init(messages: projected.messages, before: nil, roomLifecycle: projected.roomLifecycle)
        }
        return projected
    }

    func send(_ submission: PersonalAgentSubmission, to agent: PersonalAgent) async throws -> PersonalAgentMessage {
        guard !submission.isEmpty, let reply = submission.reply else { throw PersonalAgentFailure.sendRejected }
        try await verify(agent)
        let path = "/messaging/rooms/" + component(agent.id.roomID)
        let room = try await read(path)
        if case .ordinary = reply {
            try DotsProjection.attachmentRoom(room, agent: agent, refusal: .repliesNotAllowed)
        } else if submission.attachments.isEmpty {
            _ = try DotsProjection.messages(.object(["items": .array([])]), room: room, agent: agent)
        } else {
            try DotsProjection.attachmentRoom(room, agent: agent)
        }
        let attachments = submission.attachments.map {
            JSONValue.object(["type": .string("file"), "file_id": .string($0.fileID)])
        }
        var body: [String: JSONValue] = [
            "content": .object(["text": .string(submission.text), "attachments": .array(attachments)]),
            "request_id": .string(submission.requestID), "idempotency_token": .string(submission.requestID),
            "timezone_offset_min": .integer(Int64(submission.timezoneOffsetMinutes))
        ]
        switch reply {
        case .message: break
        case let .ordinary(parent):
            body["reply_to"] = .object(["message_id": .string(parent)])
        case let .option(question, selection):
            body["reply_to"] = .object(["message_id": .string(question)])
            body["message_metadata"] = .object(["option_picker": .object(["selection": .integer(Int64(selection))])])
        }
        let result = try await requestJSON(path + "/messages", method: "POST", body: .json(.object(body)))
        guard let message = try? DotsProjection.messages(.object(["items": .array([result])]), room: room, agent: agent).messages.first,
              message.author == .person, message.requestID == submission.requestID else {
            throw PersonalAgentFailure.deliveryUnknown
        }
        return message
    }

    func upload(_ file: PersonalAgentPreparedFile, to agent: PersonalAgent) async throws -> PersonalAgentUploadedFile {
        guard PersonalAgentFileRules.accepts(size: file.data.count) else { throw PersonalAgentFailure.attachmentLimit }
        try await verify(agent)
        let path = "/messaging/rooms/" + component(agent.id.roomID)
        try DotsProjection.attachmentRoom(try await read(path), agent: agent)
        let boundary = "YardletFormBoundary" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let value: JSONValue
        do {
            value = try await requestJSON(path + "/files", method: "POST",
                                          body: .multipart(Self.multipart(file, boundary: boundary), boundary: boundary))
        } catch let failure as PersonalAgentFailure {
            switch failure {
            case .accountChanged, .signInRequired, .stopped, .runtimeUnavailable: throw failure
            default: throw PersonalAgentFailure.uploadFailed
            }
        }
        try await verify(agent)
        guard let id = value["id"]?.stringValue, !id.isEmpty else { throw PersonalAgentFailure.uploadFailed }
        return .init(fileID: id, name: file.name, mimeType: file.mimeType, sizeBytes: file.data.count)
    }

    static func multipart(_ file: PersonalAgentPreparedFile, boundary: String) -> Data {
        let name = file.name.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
        var body = Data("--\(boundary)\r\n".utf8)
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\n".utf8))
        body.append(Data("Content-Type: \(file.mimeType)\r\n\r\n".utf8))
        body.append(file.data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    func download(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
        try await roomFile(attachment, for: agent, imageOnly: false)
    }

    func image(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> Data {
        guard attachment.isImage else { throw PersonalAgentFailure.attachmentUnavailable }
        return try await roomFile(attachment, for: agent, imageOnly: true).data
    }

    private func roomFile(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent,
                          imageOnly: Bool) async throws -> PersonalAgentDownload {
        try await verify(agent)
        guard attachment.type == "file", let fileID = attachment.fileID, !fileID.isEmpty else {
            throw PersonalAgentFailure.attachmentUnavailable
        }
        let metadata = try await read("/messaging/rooms/" + component(agent.id.roomID) + "/files/" + component(fileID))
        guard let raw = metadata["download_url"]?.stringValue else { throw PersonalAgentFailure.attachmentUnavailable }
        let data = try await fetch(DotsAttachmentLocation(raw), limit: 25 * 1024 * 1024, imageOnly: imageOnly)
        try await verify(agent)
        return .init(data: data, name: metadata["name"]?.stringValue ?? attachment.name)
    }

    func avatar(for agent: PersonalAgent) async throws -> Data {
        try await verify(agent)
        guard let avatar = agent.avatar else { throw PersonalAgentFailure.attachmentUnavailable }
        let data = try await fetch(DotsAttachmentLocation(avatar.location), limit: 4 * 1024 * 1024, imageOnly: true)
        try await verify(agent)
        return data
    }

    func pet(_ id: String, for agent: PersonalAgent) async throws -> PersonalAgentPet? {
        try await verify(agent)
        var cursor: String?, seen = Set<String>(), count = 0
        repeat {
            var query = [URLQueryItem(name: "limit", value: "20")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            let page = try DotsProjection.pets(try await read("/pets", query: query))
            if let pet = page.pets.first(where: { $0.id == id }) {
                try await verify(agent)
                return pet
            }
            cursor = page.cursor
            count += page.pets.count
            if let cursor, !seen.insert(cursor).inserted { throw PersonalAgentFailure.invalidResponse }
            guard count <= 1_000, seen.count <= 100 else { throw PersonalAgentFailure.invalidResponse }
        } while cursor != nil
        return nil
    }

    func spriteSheet(_ pet: PersonalAgentPet, for agent: PersonalAgent) async throws -> Data {
        try await verify(agent)
        let data = try await fetch(DotsAttachmentLocation(pet.location), limit: 20 * 1024 * 1024, imageOnly: true)
        try await verify(agent)
        return data
    }

    func activity(for agent: PersonalAgent, cursor: String?) async throws -> PersonalAgentActivityPage {
        try await verify(agent)
        var query = [URLQueryItem(name: "limit", value: "5")]
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let page = try DotsProjection.activity(try await read("/tbo/" + component(agent.id.agentID) + "/activity", query: query))
        try await verify(agent)
        listedTasks[agent.id, default: []].formUnion(page.items.map(\.id))
        return page.cursor == cursor ? .init(items: page.items, cursor: nil) : page
    }

    func schedules(for agent: PersonalAgent) async throws -> [PersonalAgentSchedule] {
        try await verify(agent)
        var schedules: [PersonalAgentSchedule] = [], cursor: String?, seen = Set<String>()
        repeat {
            var query = [URLQueryItem(name: "limit", value: "100")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            let page = try await read("/tbo/" + component(agent.id.agentID) + "/automations", query: query)
            schedules += try DotsProjection.schedules(page)
            cursor = page["cursor"]?.stringValue
            if let cursor, !seen.insert(cursor).inserted { throw PersonalAgentFailure.invalidResponse }
            guard schedules.count <= 1_000 else { throw PersonalAgentFailure.invalidResponse }
        } while cursor != nil
        return schedules
    }

    func computers(for agent: PersonalAgent) async throws -> [PersonalAgentComputer] {
        try await verify(agent)
        guard let root = agent.rootThreadID, !root.isEmpty else { return [] }
        let value = try await read("/tbo/" + component(agent.id.agentID) + "/computers",
                                   query: [.init(name: "expected_thread_id", value: root)])
        return try DotsProjection.computers(value, rootThreadID: root)
    }

    func inspectRequest(in messageID: String, for agent: PersonalAgent) async throws -> DotsRequestInspection {
        try await verify(agent)
        let value = try await read(requestPath(messageID, for: agent), query: [.init(name: "inspect", value: "true")])
        try await verify(agent)
        return try DotsRequestInspection(value)
    }

    func respond(_ result: DotsInputResult, fingerprint: String, in messageID: String,
                 for agent: PersonalAgent) async throws -> DotsResponseOutcome {
        var request: URLRequest
        do {
            try Task.checkCancellation()
            let auth = try await credentials()
            guard auth.identity.account == agent.id.accountID, auth.identity.user == agent.id.userID else {
                throw PersonalAgentFailure.accountChanged
            }
            request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api" + requestPath(messageID, for: agent) + "/response")!)
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(JSONValue.object([
                "request_fingerprint": .string(fingerprint), "result": result.json
            ]))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Yardlet/PersonalAgents", forHTTPHeaderField: "User-Agent")
            request.setValue("Bearer " + auth.token, forHTTPHeaderField: "Authorization")
            request.setValue(auth.identity.account, forHTTPHeaderField: "ChatGPT-Account-Id")
            try Task.checkCancellation()
        } catch {
            throw DotsResponseFailure.notDispatched(error as? PersonalAgentFailure ?? .stopped)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw DotsResponseFailure.uncertain(.deliveryUnknown) }
        guard let http = response as? HTTPURLResponse else { throw DotsResponseFailure.uncertain(.invalidResponse) }
        guard (200...299).contains(http.statusCode) else {
            let failure: PersonalAgentFailure = switch http.statusCode {
            case 401: .signInRequired
            case 403: .verificationRequired
            case 400...499 where http.statusCode != 408: .sendRejected
            default: .deliveryUnknown
            }
            throw DotsResponseFailure.uncertain(failure)
        }
        do {
            let auth = try await credentials()
            guard auth.identity.account == agent.id.accountID, auth.identity.user == agent.id.userID else {
                throw PersonalAgentFailure.accountChanged
            }
        } catch { throw DotsResponseFailure.uncertain(error as? PersonalAgentFailure ?? .stopped) }
        guard data.count <= 1024 * 1024, let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw DotsResponseFailure.uncertain(.invalidResponse)
        }
        return value["status"]?.stringValue == "applied" ? .applied : .unconfirmed
    }

    private func requestPath(_ messageID: String, for agent: PersonalAgent) -> String {
        "/messaging/rooms/" + component(agent.id.roomID) + "/messages/" + component(messageID) + "/elicitation"
    }

    private static let historyOrigin = "https://codex-cloud-backend.chatgpt.com"

    func activityThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        try await verifyListed(threadID, for: agent)
        return try await threadMetadata(threadID, for: agent)
    }

    private func verifyListed(_ threadID: String, for agent: PersonalAgent) async throws {
        try await verify(agent)
        guard listedTasks[agent.id]?.contains(threadID) == true else { throw PersonalAgentFailure.accessDenied }
    }

    private func productSKU(_ threadID: String, for agent: PersonalAgent) -> String {
        if profileRoots[agent.id] == threadID { return "aeon" }
        return threadProducts[agent.id]?[threadID] ?? "unknown"
    }

    func activityTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        try await verifyListed(threadID, for: agent)
        return try await threadTurns(threadID, cursor: cursor, for: agent)
    }

    func activityItems(_ threadID: String, turnID: String, cursor: String?,
                       for agent: PersonalAgent) async throws -> CodexItemPage {
        try await verifyListed(threadID, for: agent)
        return try await threadItems(threadID, turnID: turnID, cursor: cursor, for: agent)
    }

    private func threadMetadata(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        let value = try await requestJSON("/v1/threads/" + component(threadID), origin: Self.historyOrigin,
                                          product: productSKU(threadID, for: agent))
        let thread = try PersonalAgentActivityHistory.thread(value, id: threadID)
        try await verify(agent)
        threadProducts[agent.id, default: [:]][threadID] = thread.raw["threadSource"]?.stringValue == "aeon" ? "aeon" : "codex"
        return thread
    }

    private func threadTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        var query = [URLQueryItem(name: "limit", value: String(PersonalAgentActivityHistory.initialTurnCount)),
                     URLQueryItem(name: "sortDirection", value: "desc"), URLQueryItem(name: "itemsView", value: "notLoaded")]
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        let value = try await requestJSON("/v2/threads/" + component(threadID) + "/turns", query: query,
                                          origin: Self.historyOrigin, product: productSKU(threadID, for: agent))
        let page = try PersonalAgentActivityHistory.turnPage(value)
        try await verify(agent)
        return page
    }

    private func threadItems(_ threadID: String, turnID: String, cursor: String?,
                             for agent: PersonalAgent) async throws -> CodexItemPage {
        var limit = PersonalAgentActivityHistory.itemPageSize
        while true {
            var query = [URLQueryItem(name: "turnId", value: turnID), URLQueryItem(name: "limit", value: String(limit)),
                         URLQueryItem(name: "sortDirection", value: "asc")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            do {
                let value = try await requestJSON("/v2/threads/" + component(threadID) + "/items", query: query,
                                                  origin: Self.historyOrigin, product: productSKU(threadID, for: agent))
                let page = try PersonalAgentActivityHistory.itemPage(value, turnID: turnID)
                try await verify(agent)
                return page
            } catch PersonalAgentFailure.tooLarge where limit > 1 {
                limit /= 2
            }
        }
    }

    func outputThreads(for agent: PersonalAgent) async throws -> [String] {
        try await boundThreads(for: agent).map(\.id)
    }

    func boundThreads(for agent: PersonalAgent) async throws -> [PersonalAgentThreadBinding] {
        try await verify(agent)
        guard let root = agent.rootThreadID, !root.isEmpty, profileRoots[agent.id] == root else { return [] }
        let profile = try await read("/tbo/by-thread/" + component(root))
        guard profile["id"]?.stringValue == agent.id.agentID, profile["active_root_thread_id"]?.stringValue == root else {
            throw PersonalAgentFailure.invalidResponse
        }
        var bindings = [PersonalAgentThreadBinding(id: root, parentID: nil, attachedAt: nil)]
        var cursor: String?, cursors = Set<String>()
        repeat {
            var query = [URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "include_hidden", value: "false")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            let page = try await read("/tbo/" + component(agent.id.agentID) + "/threads", query: query)
            guard case let .array(items)? = page["items"] else { throw PersonalAgentFailure.invalidResponse }
            for item in items {
                guard let id = item["thread_id"]?.stringValue, !id.isEmpty else { throw PersonalAgentFailure.invalidResponse }
                let binding = PersonalAgentThreadBinding(
                    id: id, parentID: item["parent_thread_id"]?.stringValue.flatMap { $0.isEmpty || $0 == id ? nil : $0 },
                    attachedAt: DotsProjection.time(item["attached_at"]))
                if let index = bindings.firstIndex(where: { $0.id == id }) {
                    if index == 0, id == root { bindings[0] = .init(id: root, parentID: nil, attachedAt: binding.attachedAt) }
                } else {
                    bindings.append(binding)
                }
            }
            cursor = page["cursor"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            if let cursor, !cursors.insert(cursor).inserted { throw PersonalAgentFailure.invalidResponse }
            guard bindings.count <= 1_000 else { throw PersonalAgentFailure.invalidResponse }
        } while cursor != nil
        try await verify(agent)
        outputScopes[agent.id, default: []].formUnion(bindings.map(\.id))
        return bindings
    }

    private func verifyOutput(_ threadID: String, for agent: PersonalAgent) async throws {
        try await verify(agent)
        guard outputScopes[agent.id]?.contains(threadID) == true else { throw PersonalAgentFailure.accessDenied }
    }

    func outputThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        try await verifyOutput(threadID, for: agent)
        return try await threadMetadata(threadID, for: agent)
    }

    func outputChild(_ threadID: String, of parentID: String, for agent: PersonalAgent) async throws -> CodexThreadState? {
        try await verifyOutput(parentID, for: agent)
        let thread = try await threadMetadata(threadID, for: agent)
        guard PersonalAgentOutputEnvironment.parent(of: thread.raw) == parentID else { return nil }
        outputScopes[agent.id, default: []].insert(threadID)
        outputParents[agent.id, default: [:]][threadID] = parentID
        return thread
    }

    func outputTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        try await verifyOutput(threadID, for: agent)
        return try await threadTurns(threadID, cursor: cursor, for: agent)
    }

    func outputItems(_ threadID: String, turnID: String, cursor: String?,
                     for agent: PersonalAgent) async throws -> CodexItemPage {
        try await verifyOutput(threadID, for: agent)
        return try await threadItems(threadID, turnID: turnID, cursor: cursor, for: agent)
    }

    func outputFile(_ file: PersonalAgentRemoteFile, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
        try await verifyOutput(file.threadID, for: agent)
        guard PersonalAgentOutputScan.normalized(file.path) == file.path else {
            throw PersonalAgentFailure.remoteFile
        }
        var current = file.threadID, visited = Set<String>()
        var environment = PersonalAgentOutputEnvironment.unavailable
        while visited.insert(current).inserted {
            let thread = try await threadMetadata(current, for: agent)
            environment = PersonalAgentOutputEnvironment(thread: thread.raw)
            guard environment == .parents, let parent = outputParents[agent.id]?[current] else { break }
            current = parent
        }
        guard case let .computer(id, _) = environment, file.environmentID == nil || file.environmentID == id else {
            throw PersonalAgentFailure.computerUnavailable
        }
        let auth = try await credentials()
        guard auth.identity.account == agent.id.accountID, auth.identity.user == agent.id.userID else {
            throw PersonalAgentFailure.accountChanged
        }
        let socket = makeDurableSocket(DotsDurableFiles.request(token: auth.token, account: auth.identity.account), streamSession)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let data = try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await DotsDurableFiles.read(file.path, environmentID: id, socket: socket, version: version) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(DotsDurableFiles.timeout * 1_000_000_000))
                throw PersonalAgentFailure.network
            }
            defer { group.cancelAll(); socket.cancel(with: .normalClosure, reason: nil) }
            return try await group.next()!
        }
        try await verify(agent)
        return .init(data: data, name: file.name)
    }

    private func fetch(_ location: DotsAttachmentLocation, limit: Int, imageOnly: Bool = false) async throws -> Data {
        var request = URLRequest(url: location.url)
        request.setValue("Yardlet/PersonalAgents", forHTTPHeaderField: "User-Agent")
        if location.authenticated {
            let auth = try await credentials()
            request.setValue("Bearer " + auth.token, forHTTPHeaderField: "Authorization")
            request.setValue(auth.identity.account, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= limit,
                  !imageOnly || http.mimeType?.hasPrefix("image/") == true else {
                throw PersonalAgentFailure.attachmentUnavailable
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw PersonalAgentFailure.attachmentUnavailable }
                data.append(byte)
            }
            return data
        } catch let error as PersonalAgentFailure { throw error }
        catch { throw PersonalAgentFailure.network }
    }

    private func verify(_ agent: PersonalAgent) async throws {
        let auth = try await credentials()
        guard auth.identity.account == agent.id.accountID, auth.identity.user == agent.id.userID else {
            throw PersonalAgentFailure.accountChanged
        }
    }

    func updates(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentUpdate> {
        let pair = AsyncStream<PersonalAgentUpdate>.makeStream(bufferingPolicy: .bufferingNewest(2))
        let id = startWatch(agent.id, rooms: [agent.id.roomID], finish: { pair.continuation.finish() }) { event in
            switch event {
            case .connected:
                pair.continuation.yield(.connected)
                pair.continuation.yield(.changed)
            case .changed: pair.continuation.yield(.changed)
            case .reconnecting: pair.continuation.yield(.reconnecting)
            case let .failed(failure): pair.continuation.yield(.failed(failure))
            }
        }
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.stopWatching(ifCurrent: id) } }
        return pair.stream
    }

    func roomUpdates(for agents: [PersonalAgent]) async -> AsyncStream<PersonalAgentRoomUpdate> {
        guard let first = agents.first?.id,
              agents.allSatisfy({ $0.id.accountID == first.accountID && $0.id.userID == first.userID }) else {
            return AsyncStream { $0.finish() }
        }
        let pair = AsyncStream<PersonalAgentRoomUpdate>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let id = startWatch(first, rooms: Set(agents.map(\.id.roomID)), finish: { pair.continuation.finish() }) {
            pair.continuation.yield($0)
        }
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.stopWatching(ifCurrent: id) } }
        return pair.stream
    }

    private func startWatch(_ identity: PersonalAgentIdentity, rooms: Set<String>, finish: @escaping @Sendable () -> Void,
                            emit: @escaping @Sendable (PersonalAgentRoomUpdate) -> Void) -> UUID {
        stopWatching()
        let id = UUID()
        watchID = id
        eventTask = Task { [weak self] in
            defer { finish() }
            guard let self else { return }
            await self.watch(identity, rooms: rooms, id: id, emit: emit)
        }
        return id
    }

    private func stopWatching(ifCurrent id: UUID? = nil) {
        if let id, id != watchID { return }
        watchID = nil
        eventTask?.cancel()
        eventTask = nil
        eventSocket?.cancel(with: .normalClosure, reason: nil)
        if let eventSocket { liveSocketClosed(eventSocket) }
        eventSocket = nil
    }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        initializing?.cancel()
        stopLive()
        stopWatching()
        session.invalidateAndCancel()
        uploadSession.invalidateAndCancel()
        streamSession.invalidateAndCancel()
        await transport.stop()
    }

    func credentials(refresh: Bool = false) async throws -> Credential {
        if let mayReadLogin, !(await mayReadLogin(refresh)) { throw PersonalAgentFailure.accountChanged }
        guard !stopped else { throw PersonalAgentFailure.stopped }
        if !initialized {
            if initializing == nil {
                let transport = transport
                initializing = Task {
                    try await transport.start()
                    _ = try await transport.request(CodexProtocol.initialize(id: 1, clientVersion: "0.1"))
                }
            }
            do { try await initializing?.value; initialized = true }
            catch { throw PersonalAgentFailure.runtimeUnavailable }
        }
        let id = requestID
        requestID += 1
        let response: CodexRPCIncomingMessage
        do {
            response = try await transport.request(.init(id: id, method: "getAuthStatus",
                params: .object(["includeToken": .bool(true), "refreshToken": .bool(refresh)])))
        } catch { throw PersonalAgentFailure.runtimeUnavailable }
        guard !stopped else { throw PersonalAgentFailure.stopped }
        guard response.result?["authMethod"]?.stringValue == "chatgpt",
              let token = response.result?["authToken"]?.stringValue else { throw PersonalAgentFailure.signInRequired }
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { throw PersonalAgentFailure.signInRequired }
        var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded), let claims = try? JSONDecoder().decode(JSONValue.self, from: data),
              let fields = claims["https://api.openai.com/auth"],
              let account = fields["chatgpt_account_id"]?.stringValue ?? fields["account_id"]?.stringValue,
              let user = fields["user_id"]?.stringValue ?? fields["chatgpt_user_id"]?.stringValue else {
            throw PersonalAgentFailure.signInRequired
        }
        let current = Identity(account: account, user: user)
        if let identity, identity != current { throw PersonalAgentFailure.accountChanged }
        identity = current
        let expiry: TimeInterval?
        switch claims["exp"] {
        case let .integer(value)?: expiry = Double(value)
        case let .number(value)?: expiry = value
        default: expiry = nil
        }
        if !refresh, let expiry, expiry - Date().timeIntervalSince1970 <= 60 { return try await credentials(refresh: true) }
        if let expiry, expiry <= Date().timeIntervalSince1970 { throw PersonalAgentFailure.signInRequired }
        return Credential(identity: current, token: token, expires: expiry)
    }

    private func read(_ path: String, query: [URLQueryItem] = []) async throws -> JSONValue {
        try await requestJSON(path, query: query)
    }

    private enum Body {
        case json(JSONValue)
        case multipart(Data, boundary: String)
    }

    private func requestJSON(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Body? = nil,
                             origin: String = "https://chatgpt.com/backend-api", product: String? = nil) async throws -> JSONValue {
        let writing = method != "GET"
        for attempt in 0...1 {
            try Task.checkCancellation()
            let auth = try await credentials(refresh: attempt == 1)
            var components = URLComponents(string: origin + path)!
            if !query.isEmpty { components.queryItems = query }
            var request = URLRequest(url: components.url!)
            request.httpMethod = method
            switch body {
            case let .json(value)?:
                request.httpBody = try JSONEncoder().encode(value)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            case let .multipart(data, boundary)?:
                request.httpBody = data
                request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            case nil: break
            }
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Yardlet/PersonalAgents", forHTTPHeaderField: "User-Agent")
            request.setValue("Bearer " + auth.token, forHTTPHeaderField: "Authorization")
            request.setValue(auth.identity.account, forHTTPHeaderField: "ChatGPT-Account-Id")
            if let product { request.setValue(product, forHTTPHeaderField: "X-OpenAI-Product-Sku") }
            let data: Data, response: URLResponse
            let isUpload = if case .multipart? = body { true } else { false }
            do { (data, response) = try await answer(to: request, isUpload: isUpload) }
            catch {
                if writing { throw PersonalAgentFailure.deliveryUnknown }
                if Task.isCancelled { throw CancellationError() }
                throw PersonalAgentFailure.network
            }
            guard let http = response as? HTTPURLResponse else { throw PersonalAgentFailure.invalidResponse }
            if http.statusCode == 401, attempt == 0 { continue }
            if http.statusCode == 401 { throw PersonalAgentFailure.signInRequired }
            if http.statusCode == 403 { throw writing ? PersonalAgentFailure.verificationRequired : .accessDenied }
            if http.statusCode == 404, origin == Self.historyOrigin { throw PersonalAgentFailure.missing }
            if origin == Self.historyOrigin, !(200...299).contains(http.statusCode),
               let error = try? JSONDecoder().decode(JSONValue.self, from: data),
               error["error"]?["message"]?.stringValue?.contains("decoded message length too large") == true {
                throw PersonalAgentFailure.tooLarge
            }
            guard (200...299).contains(http.statusCode) else {
                if writing {
                    throw (400...499).contains(http.statusCode) && http.statusCode != 408
                        ? PersonalAgentFailure.sendRejected : .deliveryUnknown
                }
                throw PersonalAgentFailure.unavailable
            }
            if origin == Self.historyOrigin, data.count > PersonalAgentActivityHistory.maximumPageBytes {
                throw PersonalAgentFailure.tooLarge
            }
            guard data.count <= 8 * 1024 * 1024, http.mimeType?.contains("json") == true,
                  let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
                throw writing ? PersonalAgentFailure.deliveryUnknown : .invalidResponse
            }
            _ = try await credentials()
            return value
        }
        throw PersonalAgentFailure.signInRequired
    }

    private func answer(to request: URLRequest, isUpload: Bool) async throws -> (Data, URLResponse) {
        if isUpload, let uploads { return try await uploads.send(request) }
        return try await (isUpload ? uploadSession : session).data(for: request)
    }

    private func watch(_ identity: PersonalAgentIdentity, rooms: Set<String>, id: UUID,
                       emit: @Sendable (PersonalAgentRoomUpdate) -> Void) async {
        var delay: UInt64 = 1
        let topic = "calpico-chatgpt-messaging"
        while !Task.isCancelled, !stopped, watchID == id {
            do {
                let auth = try await credentials()
                guard auth.identity.account == identity.accountID, auth.identity.user == identity.userID else {
                    throw PersonalAgentFailure.accountChanged
                }
                let info = try await read("/celsius/ws/user")
                try Task.checkCancellation()
                guard watchID == id else { return }
                guard let raw = info["websocket_url"]?.stringValue, let url = URL(string: raw),
                      url.scheme == "wss", url.host == "ws.chatgpt.com", url.port == nil else {
                    throw PersonalAgentFailure.invalidResponse
                }
                let socket = makeSocket(url, streamSession)
                defer {
                    socket.cancel(with: .normalClosure, reason: nil)
                    liveSocketClosed(socket)
                }
                eventSocket = socket
                socket.resume()
                let commands: JSONValue = .array([
                    .object(["id": .integer(1), "command": .object(["type": .string("connect"),
                        "presence": .object(["state": .string("background"), "type": .string("presence")])])]),
                    .object(["id": .integer(2), "command": .object(["type": .string("subscribe"), "topic_id": .string(topic)])])
                ])
                try await socket.send(.string(String(decoding: JSONEncoder().encode(commands), as: UTF8.self)))
                guard watchID == id, !Task.isCancelled else { return }
                liveSocketOpened(socket)
                while !Task.isCancelled, !stopped {
                    let incoming = try await socket.receive()
                    let data: Data
                    switch incoming {
                    case let .data(value): data = value
                    case let .string(value): data = Data(value.utf8)
                    @unknown default: continue
                    }
                    guard let value = try? JSONDecoder().decode(JSONValue.self, from: data),
                          case let .array(frames) = value else { continue }
                    for frame in frames {
                        if let command = frame["id"], let reply = frame["reply"] {
                            if command == .integer(2) {
                                if reply["type"]?.stringValue == "subscribe" {
                                    emit(.connected)
                                    delay = 1
                                }
                            } else {
                                liveReply(command, reply)
                            }
                        }
                        if frame["topic_id"]?.stringValue == topic {
                            if let room = frame["payload"]?["payload"]?["room_id"]?.stringValue, rooms.contains(room) {
                                emit(.changed(roomID: room))
                            }
                        } else if frame["type"]?.stringValue == "message", let other = frame["topic_id"]?.stringValue {
                            liveMessage(topic: other, payload: frame["payload"])
                        }
                    }
                }
                socket.cancel(with: .normalClosure, reason: nil)
            } catch let failure as PersonalAgentFailure where failure == .accountChanged || failure == .signInRequired
                || failure == .accessDenied || failure == .invalidResponse || failure == .runtimeUnavailable || failure == .stopped {
                if !stopped { emit(.failed(failure)) }
                return
            } catch {
                if Task.isCancelled || stopped { return }
                eventSocket?.cancel(with: .goingAway, reason: nil)
                emit(.reconnecting)
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(30, delay * 2)
            }
        }
    }

    func component(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_~")))!
    }
}
