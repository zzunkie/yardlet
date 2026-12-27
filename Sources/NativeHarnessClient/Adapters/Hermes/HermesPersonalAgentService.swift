import Foundation

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct HermesGatewayTiming: Sendable {
    var firstRetry: Duration = .seconds(1)
    var longestRetry: Duration = .seconds(30)
    var changeInterval: Duration = .milliseconds(250)
    var recoveriesPerMinute = 3
}

struct HermesPrompt: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case approval, clarify }
    enum Route: Equatable, Sendable { case authority(generation: Int64), serverRequest(JSONValue) }

    struct Question: Equatable, Sendable {
        let id: String
        let text: String
        let choices: [String]
    }

    let id: String
    let kind: Kind
    let route: Route
    let sessionID: String
    var command: String? = nil
    var description: String? = nil
    var questions: [Question] = []

    var messageID: String { "prompt-" + id }

    var fingerprint: String {
        switch route {
        case let .authority(generation): "\(id)@\(generation)"
        case .serverRequest: "\(id)@request"
        }
    }

    var text: String {
        switch kind {
        case .approval: [description, command].compactMap { $0?.trimmed.isEmpty == false ? $0 : nil }.joined(separator: "\n")
        case .clarify: questions.count == 1 ? questions[0].text : ""
        }
    }

    var request: JSONValue {
        var properties: [String: JSONValue] = [:]
        for question in questions {
            var field: [String: JSONValue] = ["type": .string("string"),
                "title": .string(questions.count == 1 ? L10n.string("Answer") : question.text)]
            if !question.choices.isEmpty { field["enum"] = .array(question.choices.map(JSONValue.string)) }
            properties[question.id] = .object(field)
        }
        var schema: [String: JSONValue] = ["type": .string("object"), "properties": .object(properties)]
        if !questions.isEmpty { schema["required"] = .array(questions.map { .string($0.id) }) }
        let message = text.trimmed.isEmpty ? L10n.string("Hermes is waiting for your answer.") : text
        return .object([
            "request_id": .string(id), "thread_id": .string(sessionID), "turn_id": .null, "status": .string("pending"),
            "params": .object(["threadId": .string(sessionID), "turnId": .null, "message": .string(message),
                               "serverName": .string("Hermes"), "requestedSchema": .object(schema)])
        ])
    }

    static func authority(_ value: JSONValue, sessionID: String, generation fallback: Int64?) -> HermesPrompt? {
        guard let id = value["prompt_id"]?.stringValue, !id.isEmpty,
              let kind: Kind = switch value["kind"]?.stringValue {
                  case "approval": .approval
                  case "clarify": .clarify
                  default: value["question"] != nil ? .clarify : value["command"] != nil ? .approval : nil
              } else { return nil }
        let generation: Int64? = if case let .integer(number)? = value["execution_generation"] { number } else { fallback }
        guard let generation else { return nil }
        guard kind == .approval || value["multi_select"] != .bool(true) else { return nil }
        let questions = kind == .clarify ? [Question(id: "answer", text: value["question"]?.stringValue ?? "",
            choices: value["choices"]?.arrayValue?.compactMap(\.stringValue) ?? [])] : []
        return HermesPrompt(id: id, kind: kind, route: .authority(generation: generation), sessionID: sessionID,
                            command: value["command"]?.stringValue, description: value["description"]?.stringValue,
                            questions: questions)
    }

    static func serverRequest(id: JSONValue, method: String, params: JSONValue, sessionID: String) -> HermesPrompt? {
        switch method {
        case "approval":
            guard let request = params["request_id"]?.stringValue, !request.isEmpty,
                  params["kind"] == nil || params["kind"] == .string("command") else { return nil }
            return HermesPrompt(id: request, kind: .approval, route: .serverRequest(id), sessionID: sessionID,
                                command: params["command"]?.stringValue, description: params["description"]?.stringValue)
        case "clarify":
            guard params["owner"] == nil || params["owner"] == .null, let raw = id.stringValue,
                  let items = params["questions"]?.arrayValue, (1...5).contains(items.count) else { return nil }
            var questions: [Question] = []
            for item in items {
                guard let qid = item["qid"]?.stringValue, !qid.isEmpty, let text = item["question"]?.stringValue,
                      item["multi_select"] != .bool(true) else { return nil }
                questions.append(Question(id: qid, text: text, choices: item["choices"]?.arrayValue?.compactMap(\.stringValue) ?? []))
            }
            guard Set(questions.map(\.id)).count == questions.count else { return nil }
            return HermesPrompt(id: "request-" + raw, kind: .clarify, route: .serverRequest(id), sessionID: sessionID,
                                questions: questions)
        default:
            return nil
        }
    }
}

actor HermesPersonalAgentService: PersonalAgentClient {
    private struct Unconfirmed {
        let message: PersonalAgentMessage
        let lastRow: Int64
    }

    private final class Room: @unchecked Sendable {
        let profile: String
        var connection: HermesGatewayConnection?
        var events: Task<Void, Never>?
        var connecting: Task<Void, Error>?
        var retry: Task<Void, Never>?
        var sessionWait: Task<Void, Never>?
        var retryDelay: Duration
        var sessionID: String?
        var generation: Int64?
        var history: [PersonalAgentMessage] = []
        var inflight: String?
        var running = false
        var prompts: [String: HermesPrompt] = [:]
        var userRows: [Int64: String] = [:]
        var sent: [PersonalAgentMessage] = []
        var unconfirmed: [Unconfirmed] = []
        var replyRows: Set<String> = []
        var lastRow: Int64 = 0
        var keptReplies: [String: Set<String>] = [:]
        var watchers: [UUID: AsyncStream<PersonalAgentUpdate>.Continuation] = [:]
        var live: [UUID: AsyncStream<PersonalAgentLiveUpdate>.Continuation] = [:]
        var watched = false
        var recoveries: [ContinuousClock.Instant] = []
        var pendingChange: Task<Void, Never>?
        var revision: Int64 = 0

        init(profile: String, retryDelay: Duration) {
            self.profile = profile
            self.retryDelay = retryDelay
        }
    }

    private let attacher: any HermesGatewayAttaching
    private let dialer: any HermesGatewayDialing
    private let memory: HermesMemoryFiles
    private let clientVersion: String?
    private let timing: HermesGatewayTiming
    private let started: HermesStartedSessions
    private var rooms: [String: Room] = [:]
    private var listedSessions: [String: String] = [:]
    private var roomWatch: AsyncStream<PersonalAgentRoomUpdate>.Continuation?
    private var roomWatchID: UUID?
    private var roomWatchTask: Task<Void, Never>?
    private var listedOnce = false
    private var stopped = false

    init(attacher: any HermesGatewayAttaching, dialer: any HermesGatewayDialing = HermesGatewayURLSessionDialer(),
         memory: HermesMemoryFiles = HermesMemoryFiles(folders: .live()), clientVersion: String? = nil,
         timing: HermesGatewayTiming = HermesGatewayTiming(), started: HermesStartedSessions = .shared) {
        self.attacher = attacher
        self.dialer = dialer
        self.memory = memory
        self.clientVersion = clientVersion
        self.timing = timing
        self.started = started
    }

    private func place(of room: Room) -> String { PathRules.current.path(of: memory.folders.root) + "|" + room.profile }

    func agents() async throws -> [PersonalAgent] {
        guard !stopped else { throw PersonalAgentFailure.stopped }
        let mode: HermesGatewayAttachMode = listedOnce ? .recover : .start
        let endpoint: HermesGatewayEndpoint
        switch await attacher.attach(profile: nil, mode: mode) {
        case .unsupported: return []
        case .notRunning: throw PersonalAgentFailure.gatewayUnavailable
        case let .attached(value): endpoint = value
        }
        listedOnce = true
        let connection = try await open(endpoint)
        let reply: JSONValue
        do {
            reply = try await connection.call("profiles.list", ["include_sessions": .bool(true)])
            await connection.close()
        } catch {
            await connection.close()
            throw Self.failure(error)
        }
        guard let rows = reply["profiles"]?.arrayValue else { throw PersonalAgentFailure.invalidResponse }
        let install = reply["install_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "local"
        var agents: [PersonalAgent] = []
        var sessions: [String: String] = [:]
        for row in rows {
            guard row["is_default"] != .bool(true), let name = row["name"]?.stringValue,
                  HermesProfileFolders.isProfileName(name), let path = row["path"]?.stringValue,
                  memory.folders.isProfileFolder(path, named: name), !agents.contains(where: { $0.id.agentID == name })
            else { continue }
            let session = row["canonical_session"]?["resolved_id"]?.stringValue ?? row["last_session"]?["id"]?.stringValue
            if let session { sessions[name] = session }
            let shown = row["display_name"]?.stringValue?.trimmed
            agents.append(PersonalAgent(
                id: PersonalAgentIdentity(accountID: install, userID: "local", agentID: name, roomID: name, provider: .hermes),
                name: shown?.isEmpty == false ? shown! : name, rootThreadID: session, isPaused: false,
                isPrimary: agents.isEmpty))
        }
        listedSessions = sessions
        return agents
    }

    private func open(_ endpoint: HermesGatewayEndpoint) async throws -> HermesGatewayConnection {
        do { return try await HermesGatewayConnection.open(endpoint, dialer: dialer, clientVersion: clientVersion) } catch {
            throw Self.failure(error)
        }
    }

    private static func failure(_ error: Error) -> PersonalAgentFailure {
        if let failure = error as? PersonalAgentFailure { return failure }
        if let gateway = error as? HermesGatewayError { return gateway.failure }
        return .gatewayUnavailable
    }

    private func room(_ agent: PersonalAgent) -> Room {
        if let room = rooms[agent.id.agentID] { return room }
        let room = Room(profile: agent.id.agentID, retryDelay: timing.firstRetry)
        if room.sessionID == nil { room.sessionID = listedSessions[room.profile] }
        rooms[agent.id.agentID] = room
        return room
    }

    private func connected(_ agent: PersonalAgent) async throws -> Room {
        guard !stopped else { throw PersonalAgentFailure.stopped }
        guard agent.provider == .hermes, HermesProfileFolders.isProfileName(agent.id.agentID) else {
            throw PersonalAgentFailure.unavailable
        }
        let room = room(agent)
        if room.connection != nil { return room }
        if let connecting = room.connecting {
            try await connecting.value
            return room
        }
        let task = Task { try await self.connect(room) }
        room.connecting = task
        defer { room.connecting = nil }
        try await task.value
        return room
    }

    private func attachMode(_ room: Room) -> HermesGatewayAttachMode {
        let now = ContinuousClock.now
        room.recoveries.removeAll { now - $0 > .seconds(60) }
        guard room.revision > 0 else { return .start }
        guard room.recoveries.count < timing.recoveriesPerMinute else { return .discover }
        room.recoveries.append(now)
        return .recover
    }

    private func isCurrent(_ room: Room) -> Bool { !stopped && rooms[room.profile] === room }

    private func connect(_ room: Room) async throws {
        guard isCurrent(room) else { throw PersonalAgentFailure.stopped }
        let endpoint: HermesGatewayEndpoint
        switch await attacher.attach(profile: room.profile, mode: attachMode(room)) {
        case .unsupported, .notRunning: throw PersonalAgentFailure.gatewayUnavailable
        case let .attached(value): endpoint = value
        }
        guard isCurrent(room), !Task.isCancelled else { throw PersonalAgentFailure.stopped }
        let connection = try await open(endpoint)
        guard isCurrent(room), !Task.isCancelled else {
            await connection.close()
            throw PersonalAgentFailure.stopped
        }
        room.connection = connection
        room.revision += 1
        room.events = Task { [weak self] in
            for await inbound in connection.inbound {
                await self?.handle(inbound, in: room, from: connection)
            }
            await self?.lost(connection, in: room)
        }
        if let session = room.sessionID ?? started.session(of: place(of: room)) {
            do { try await resume(session, in: room, on: connection) } catch {
                room.connection = nil
                room.events?.cancel()
                room.events = nil
                await connection.close()
                throw Self.failure(error)
            }
        }
        if room.sessionID == nil { waitForSession(room) }
        room.retryDelay = timing.firstRetry
        publish(room, message: true)
        for watcher in room.watchers.values { watcher.yield(.connected) }
        noteRoomConnected()
    }

    private func resume(_ session: String, in room: Room, on connection: HermesGatewayConnection) async throws {
        room.sessionID = session
        do {
            apply(try await connection.call("session.resume", ["session_id": .string(session)]), to: room)
        } catch let HermesGatewayError.rpc(code, _) where code == -32602 || code == 4004 || code == 4040 {
            started.forget(session, of: place(of: room))
            room.sessionID = nil
            keepReply(room.inflight, since: room.replyRows, in: room)
            room.inflight = nil
        }
    }

    private func waitForSession(_ room: Room) {
        guard room.sessionWait == nil else { return }
        let sessions = started.started(in: place(of: room))
        room.sessionWait = Task { [weak self] in
            for await session in sessions {
                guard !Task.isCancelled else { return }
                await self?.adopt(session, in: room)
            }
        }
    }

    private func adopt(_ session: String, in room: Room) async {
        guard isCurrent(room), room.sessionID == nil, let connection = room.connection else { return }
        do { try await resume(session, in: room, on: connection) } catch {
            return await connection.close()
        }
        guard room.sessionID != nil else { return }
        publish(room, message: true)
        if room.watched { roomWatch?.yield(.changed(roomID: room.profile)) }
    }

    private func lost(_ connection: HermesGatewayConnection, in room: Room) {
        guard room.connection === connection else { return }
        room.connection = nil
        room.running = false
        room.prompts = room.prompts.filter { if case .authority = $0.value.route { true } else { false } }
        publishLive(room)
        guard !stopped, !room.watchers.isEmpty || !room.live.isEmpty || room.watched else { return }
        for watcher in room.watchers.values { watcher.yield(.reconnecting) }
        if room.watched { roomWatch?.yield(.reconnecting) }
        scheduleRetry(room)
    }

    private func scheduleRetry(_ room: Room) {
        room.retry?.cancel()
        let delay = room.retryDelay
        room.retryDelay = min(room.retryDelay * 2, timing.longestRetry)
        room.retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.retry(room)
        }
    }

    private func retry(_ room: Room) async {
        guard !stopped, room.connection == nil, room.connecting == nil else { return }
        room.retry = nil
        let task = Task { try await self.connect(room) }
        room.connecting = task
        do { try await task.value } catch { if isCurrent(room) { scheduleRetry(room) } }
        room.connecting = nil
    }

    private func apply(_ snapshot: JSONValue, to room: Room) {
        let streamed = room.inflight, known = room.replyRows
        if let session = snapshot["session_id"]?.stringValue { room.sessionID = session }
        if case let .integer(generation)? = snapshot["execution_generation"] { room.generation = generation }
        if let messages = snapshot["messages"]?.arrayValue, snapshot["messages_omitted"] != .bool(true) {
            take(messages, in: room)
        }
        room.running = snapshot["running"] == .bool(true)
        if let inflight = snapshot["inflight"], case .object = inflight, inflight["display_kind"]?.stringValue != "hidden" {
            room.inflight = inflight["assistant"]?.stringValue ?? ""
            if inflight["streaming"] == .bool(true) { room.running = true }
        } else {
            room.inflight = room.running ? "" : nil
        }
        if room.inflight == nil { keepReply(streamed, since: known, in: room) }
        guard let session = room.sessionID else { return }
        room.prompts = room.prompts.filter { if case .serverRequest = $0.value.route { true } else { false } }
        for value in snapshot["prompts"]?.arrayValue ?? [] {
            if let prompt = HermesPrompt.authority(value, sessionID: session, generation: room.generation) {
                room.prompts[prompt.id] = prompt
            }
        }
        for request in snapshot["open_requests"]?.arrayValue ?? [] {
            guard let id = request["id"], let method = request["method"]?.stringValue else { continue }
            serverRequest(id: id, method: method, params: request["params"] ?? .object([:]), in: room, answer: nil)
        }
    }

    private func project(_ rows: [JSONValue], in room: Room) -> [PersonalAgentMessage] {
        var messages: [PersonalAgentMessage] = []
        room.replyRows = []
        for (index, row) in rows.enumerated() {
            let rowID: Int64? = if case let .integer(value)? = row["row_id"] { value } else { nil }
            if row["role"]?.stringValue == "assistant" { room.replyRows.insert(rowID.map { "row-\($0)" } ?? "index-\(index)") }
            if let rowID { room.lastRow = max(room.lastRow, rowID) }
            guard row["display_kind"]?.stringValue != "hidden" else { continue }
            let author: PersonalAgentMessage.Author
            switch row["role"]?.stringValue {
            case "user": author = .person
            case "assistant": author = .agent
            default: continue
            }
            let text = row["text"]?.stringValue ?? row["content"]?.stringValue ?? ""
            guard !text.trimmed.isEmpty else { continue }
            let submission = rowID.flatMap { room.userRows[$0] }
            let id = submission.map { "sent-" + $0 } ?? rowID.map { "row-\($0)" } ?? "index-\(index)"
            let created: Date? = row["timestamp"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
            var message = PersonalAgentMessage(id: id, author: author, text: text, createdAt: created, isDeleted: false,
                                               attachments: [])
            message.requestID = submission
            messages.append(message)
        }
        return messages
    }

    private func compose(_ room: Room) -> [PersonalAgentMessage] {
        let known = Set(room.history.map(\.id))
        var messages = room.history + room.sent.filter { !known.contains($0.id) }
        if let inflight = room.inflight, !inflight.trimmed.isEmpty {
            let id = PersonalAgentMessage.unfinishedPrefix + (room.sessionID ?? room.profile)
            messages.append(PersonalAgentMessage(id: id, author: .agent,
                                                 text: inflight, createdAt: nil, isDeleted: false, attachments: []))
        }
        for prompt in room.prompts.values.sorted(by: { $0.id < $1.id }) {
            var message = PersonalAgentMessage(id: prompt.messageID, author: .agent, text: "", createdAt: nil,
                                               isDeleted: false, attachments: [])
            message.inputRequest = prompt.request
            messages.append(message)
        }
        return messages
    }

    private func handle(_ inbound: HermesGatewayInbound, in room: Room, from connection: HermesGatewayConnection) async {
        guard room.connection === connection else { return }
        switch inbound {
        case let .request(id, method, params):
            guard serverRequest(id: id, method: method, params: params, in: room, answer: connection) else { return }
            publish(room, message: true)
            if room.watched { roomWatch?.yield(.changed(roomID: room.profile)) }
        case let .event(type, session, payload):
            guard session == nil || session == room.sessionID else { return }
            await event(type, payload: payload, in: room, from: connection)
        }
    }

    @discardableResult
    private func serverRequest(id: JSONValue, method: String, params: JSONValue, in room: Room,
                               answer connection: HermesGatewayConnection?) -> Bool {
        let named = params["session_id"]?.stringValue
        guard let session = named ?? room.sessionID, named == nil || named == room.sessionID,
              let prompt = HermesPrompt.serverRequest(id: id, method: method, params: params, sessionID: session) else {
            if let connection { Task { await connection.decline(id) } }
            return false
        }
        guard room.prompts[prompt.id] == nil else { return false }
        room.prompts[prompt.id] = prompt
        return true
    }

    private func event(_ type: String, payload: JSONValue, in room: Room, from connection: HermesGatewayConnection) async {
        switch type {
        case "message.start":
            room.running = true
            room.inflight = ""
            publish(room, message: false)
        case "message.delta":
            guard let text = payload["text"]?.stringValue else { return }
            room.inflight = (room.inflight ?? "") + text
            publish(room, message: false)
        case "message.complete":
            room.running = false
            if let turn = payload["persisted_turn"], let submission = turn["submission_id"]?.stringValue,
               case let .integer(row)? = turn["user_row_id"] {
                room.userRows[row] = submission
            }
            room.prompts = room.prompts.filter { if case .serverRequest = $0.value.route { true } else { false } }
            let streamed = room.inflight?.trimmed.isEmpty == false ? room.inflight : payload["text"]?.stringValue
            let known = room.replyRows
            try? await readHistory(room, from: connection)
            room.inflight = nil
            keepReply(streamed, since: known, in: room)
            publish(room, message: true)
            if room.watched { roomWatch?.yield(.changed(roomID: room.profile)) }
        case "approval.request", "clarify.request":
            guard let session = room.sessionID,
                  let prompt = HermesPrompt.authority(payload, sessionID: session, generation: room.generation) else { return }
            if case let .authority(generation) = prompt.route, generation > room.generation ?? .min { room.generation = generation }
            let isNew = room.prompts.updateValue(prompt, forKey: prompt.id) == nil
            publish(room, message: true)
            if room.watched, isNew { roomWatch?.yield(.changed(roomID: room.profile)) }
        case "approval.cancelled", "clarify.settled":
            guard let id = payload["prompt_id"]?.stringValue ?? payload["request_id"]?.stringValue,
                  room.prompts.removeValue(forKey: id) != nil else { return }
            publish(room, message: true)
        case "request.cancel":
            let before = room.prompts.count
            room.prompts = room.prompts.filter { if case let .serverRequest(id) = $0.value.route { id != payload["id"] } else { true } }
            if room.prompts.count != before { publish(room, message: true) }
        case "session.info":
            if case let .integer(generation)? = payload["execution_generation"] { room.generation = generation }
            if case let .bool(running)? = payload["running"], running != room.running {
                room.running = running
                publish(room, message: false)
            }
        default:
            break
        }
    }

    private func readHistory(_ room: Room, from connection: HermesGatewayConnection) async throws {
        guard let session = room.sessionID else { return }
        let reply = try await connection.call("session.history", ["session_id": .string(session)])
        guard let rows = reply["messages"]?.arrayValue else { throw HermesGatewayError.invalidResponse }
        take(rows, in: room)
    }

    private func take(_ rows: [JSONValue], in room: Room) {
        var claimed = Set(room.userRows.keys)
        for sent in room.sent.map({ Unconfirmed(message: $0, lastRow: .min) }) + room.unconfirmed {
            guard let request = sent.message.requestID, !room.userRows.values.contains(request),
                  let row = rows.last(where: { row in
                      guard row["role"]?.stringValue == "user", case let .integer(value)? = row["row_id"],
                            value > sent.lastRow, !claimed.contains(value) else { return false }
                      return (row["text"]?.stringValue ?? row["content"]?.stringValue) == sent.message.text
                  }), case let .integer(value)? = row["row_id"] else { continue }
            room.userRows[value] = request
            claimed.insert(value)
        }
        room.history = project(rows, in: room)
        let known = Set(room.history.map(\.id))
        let latest = room.history.last { $0.author == .agent }?.text.trimmed
        room.unconfirmed.removeAll { known.contains($0.message.id) }
        room.sent.removeAll { message in
            if known.contains(message.id) { return true }
            guard let before = room.keptReplies[message.id] else { return false }
            return !room.replyRows.isSubset(of: before) || message.text.trimmed == latest
        }
        let left = Set(room.sent.map(\.id))
        room.keptReplies = room.keptReplies.filter { left.contains($0.key) }
    }

    private func keepReply(_ text: String?, since known: Set<String>, in room: Room) {
        guard let text, !text.trimmed.isEmpty, room.replyRows.isSubset(of: known) else { return }
        if let last = (room.history + room.sent).last, last.author == .agent, last.text.trimmed == text.trimmed { return }
        let reply = PersonalAgentMessage(id: "reply-" + UUID().uuidString, author: .agent, text: text, createdAt: Date(),
                                         isDeleted: false, attachments: [])
        room.sent.append(reply)
        room.keptReplies[reply.id] = known
    }

    func rereadMessages(for agent: PersonalAgent) async throws {
        let room = try await connected(agent)
        guard !room.running, room.sessionID != nil else { return }
        guard let connection = room.connection else { throw PersonalAgentFailure.gatewayUnavailable }
        let streamed = room.inflight, known = room.replyRows
        do { try await readHistory(room, from: connection) } catch { throw Self.failure(error) }
        guard !room.running, streamed != nil, room.inflight == streamed else { return }
        room.inflight = nil
        keepReply(streamed, since: known, in: room)
    }

    private func publish(_ room: Room, message immediate: Bool) {
        publishLive(room)
        guard !room.watchers.isEmpty else { return }
        if immediate {
            room.pendingChange?.cancel()
            room.pendingChange = nil
            for watcher in room.watchers.values { watcher.yield(.changed) }
            return
        }
        guard room.pendingChange == nil else { return }
        let interval = timing.changeInterval
        room.pendingChange = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            await self?.flushChange(room)
        }
    }

    private func flushChange(_ room: Room) {
        room.pendingChange = nil
        for watcher in room.watchers.values { watcher.yield(.changed) }
    }

    private func liveState(_ room: Room) -> PersonalAgentLiveState? {
        guard room.connection != nil else { return nil }
        let waiting = !room.prompts.isEmpty
        let thread = PersonalAgentLiveThread(threadID: room.sessionID ?? room.profile, streamState: .attached,
            turnID: room.running ? "turn" : nil, turnStatus: room.running ? .inProgress : .completed,
            isActive: room.running || waiting, activityType: waiting ? "needs input" : nil, activityLabel: nil)
        return PersonalAgentLiveState(roomID: room.profile, subscriptionID: "", revision: room.revision, threads: [thread])
    }

    private func publishLive(_ room: Room) {
        let state = liveState(room)
        for live in room.live.values { live.yield(.state(state)) }
    }

    func messages(for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
        guard before == nil else { return PersonalAgentPage(messages: [], before: nil) }
        let room = try await connected(agent)
        return PersonalAgentPage(messages: compose(room), before: nil)
    }

    func updates(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentUpdate> {
        let pair = AsyncStream<PersonalAgentUpdate>.makeStream(bufferingPolicy: .bufferingNewest(4))
        guard !stopped else { pair.continuation.finish(); return pair.stream }
        let room = room(agent)
        let id = UUID()
        room.watchers[id] = pair.continuation
        let profile = room.profile
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.forget(watcher: id, in: profile) } }
        return pair.stream
    }

    private func forget(watcher id: UUID, in profile: String) { rooms[profile]?.watchers[id] = nil }

    func liveState(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentLiveUpdate> {
        let pair = AsyncStream<PersonalAgentLiveUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard !stopped else { pair.continuation.finish(); return pair.stream }
        let room = room(agent)
        let id = UUID()
        room.live[id] = pair.continuation
        pair.continuation.yield(.state(liveState(room)))
        let profile = room.profile
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.forget(live: id, in: profile) } }
        return pair.stream
    }

    private func forget(live id: UUID, in profile: String) { rooms[profile]?.live[id] = nil }

    func roomUpdates(for agents: [PersonalAgent]) async -> AsyncStream<PersonalAgentRoomUpdate> {
        roomWatch?.finish()
        roomWatchTask?.cancel()
        let pair = AsyncStream<PersonalAgentRoomUpdate>.makeStream()
        guard !stopped else { pair.continuation.finish(); return pair.stream }
        let token = UUID()
        roomWatch = pair.continuation
        roomWatchID = token
        for room in rooms.values { room.watched = false }
        let watched = agents.filter { $0.provider == .hermes && HermesProfileFolders.isProfileName($0.id.agentID) }.map(room)
        watched.forEach { $0.watched = true }
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.endRoomWatch(token) } }
        roomWatchTask = Task {
            for room in watched where room.connection == nil {
                guard !Task.isCancelled else { return }
                if (try? await self.connect(watchedRoom: room)) == nil, !Task.isCancelled { self.scheduleWatchRetry(room) }
            }
            self.noteRoomConnected()
        }
        return pair.stream
    }

    private func connect(watchedRoom room: Room) async throws {
        guard room.connection == nil else { return }
        if let connecting = room.connecting { try await connecting.value; return }
        let task = Task { try await self.connect(room) }
        room.connecting = task
        defer { room.connecting = nil }
        try await task.value
    }

    private func scheduleWatchRetry(_ room: Room) { if room.retry == nil { scheduleRetry(room) } }

    private func noteRoomConnected() {
        let watched = rooms.values.filter(\.watched)
        guard let roomWatch, !watched.isEmpty, watched.allSatisfy({ $0.connection != nil }) else { return }
        roomWatch.yield(.connected)
    }

    private func endRoomWatch(_ token: UUID) {
        guard roomWatchID == token else { return }
        roomWatch = nil
        roomWatchID = nil
        roomWatchTask?.cancel()
        roomWatchTask = nil
        for room in rooms.values { room.watched = false }
    }

    func send(_ submission: PersonalAgentSubmission, to agent: PersonalAgent) async throws -> PersonalAgentMessage {
        guard submission.attachments.isEmpty else { throw PersonalAgentFailure.attachmentsNotAllowed }
        guard submission.replyTarget == nil, submission.replyToMessageID == nil else {
            throw PersonalAgentFailure.repliesNotAllowed
        }
        let room = try await connected(agent)
        guard let connection = room.connection else { throw PersonalAgentFailure.gatewayUnavailable }
        let session = try await session(for: room, on: connection)
        var message = PersonalAgentMessage(id: "sent-" + submission.requestID, author: .person, text: submission.text,
                                           createdAt: Date(), isDeleted: false, attachments: [])
        message.requestID = submission.requestID
        let lastRow = room.lastRow
        do {
            var steered = false
            if room.running, let generation = room.generation {
                let reply = try await connection.call("session.steer", ["session_id": .string(session),
                    "execution_generation": .integer(generation), "text": .string(submission.text)])
                let status = reply["status"]?.stringValue
                if status == "queued" || status == "redirected" {
                    steered = true
                } else if reply["delivered"] != .bool(false) {
                    throw PersonalAgentFailure.sendRejected
                }
            }
            if !steered {
                _ = try await connection.call("prompt.submit", ["session_id": .string(session),
                    "text": .string(submission.text), "submission_id": .string(submission.requestID)])
            }
        } catch let failure as PersonalAgentFailure {
            throw failure
        } catch HermesGatewayError.rpc {
            throw PersonalAgentFailure.sendRejected
        } catch {
            if !room.unconfirmed.contains(where: { $0.message.id == message.id }) {
                room.unconfirmed.append(Unconfirmed(message: message, lastRow: lastRow))
            }
            throw PersonalAgentFailure.deliveryUnknown
        }
        room.unconfirmed.removeAll { $0.message.id == message.id }
        room.sent.removeAll { $0.id == message.id }
        room.sent.append(message)
        return message
    }

    private func session(for room: Room, on connection: HermesGatewayConnection) async throws -> String {
        if let session = room.sessionID { return session }
        do {
            if let session = started.session(of: place(of: room)) {
                try await resume(session, in: room, on: connection)
                if let session = room.sessionID { return session }
            }
            let runtime = try? await connection.call("runtime.describe")
            let create = runtime?["session_create"]
            let sources = create?["sources"]?.arrayValue?.compactMap(\.stringValue) ?? []
            var params: [String: JSONValue] = ["source": .string(sources.contains("gui") ? "gui" : "tui")]
            if create?["parameters"]?.arrayValue?.contains(.string("client")) == true {
                var client: [String: JSONValue] = ["name": .string("yardlet")]
                if let clientVersion { client["version"] = .string(clientVersion) }
                params["client"] = .object(client)
            }
            let snapshot = try await connection.call("session.create", params)
            apply(snapshot, to: room)
        } catch HermesGatewayError.rpc {
            throw PersonalAgentFailure.sendRejected
        } catch {
            throw Self.failure(error)
        }
        guard let session = room.sessionID else { throw PersonalAgentFailure.invalidResponse }
        listedSessions[room.profile] = session
        started.note(session, of: place(of: room))
        return session
    }

    func cancelTurn(for agent: PersonalAgent) async throws {
        let room = try await connected(agent)
        guard let connection = room.connection, let session = room.sessionID, room.running else { return }
        do {
            if let generation = room.generation {
                _ = try await connection.call("session.interrupt", ["session_id": .string(session),
                    "execution_generation": .integer(generation)])
            } else {
                _ = try await connection.call("prompt.cancel", ["session_id": .string(session)])
            }
        } catch {
            throw Self.failure(error)
        }
    }

    func inspectRequest(in messageID: String, for agent: PersonalAgent) async throws -> DotsRequestInspection {
        let room = try await connected(agent)
        guard let prompt = room.prompts.values.first(where: { $0.messageID == messageID }) else {
            return try DotsRequestInspection(.object(["elicitation": .object(["request_id": .string(messageID)]),
                "can_respond": .bool(false), "runtime_status": .string("resolved")]))
        }
        return try DotsRequestInspection(.object(["elicitation": prompt.request, "can_respond": .bool(true),
            "runtime_status": .string("pending"), "request_fingerprint": .string(prompt.fingerprint)]))
    }

    func respond(_ result: DotsInputResult, fingerprint: String, in messageID: String,
                 for agent: PersonalAgent) async throws -> DotsResponseOutcome {
        let room: Room
        do { room = try await connected(agent) } catch { throw DotsResponseFailure.notDispatched(Self.failure(error)) }
        guard let prompt = room.prompts.values.first(where: { $0.messageID == messageID }), prompt.fingerprint == fingerprint,
              let connection = room.connection else { throw DotsResponseFailure.notDispatched(.unavailable) }
        let accepted = result.action == .accept
        if prompt.kind == .approval, result.persist != nil { throw DotsResponseFailure.notDispatched(.sendRejected) }
        var answers: [String: JSONValue] = [:]
        if prompt.kind == .clarify, accepted {
            for question in prompt.questions {
                guard let value = result.content[question.id]?.stringValue, !value.trimmed.isEmpty,
                      question.choices.isEmpty || question.choices.contains(value) else {
                    throw DotsResponseFailure.notDispatched(.sendRejected)
                }
                answers[question.id] = .string(value)
            }
        }
        let answer = answers["answer"]?.stringValue ?? ""
        do {
            switch prompt.route {
            case let .authority(generation):
                var params: [String: JSONValue] = ["session_id": .string(prompt.sessionID),
                    "execution_generation": .integer(generation), "prompt_id": .string(prompt.id)]
                let method: String
                switch prompt.kind {
                case .approval:
                    method = "approval.respond"
                    params["choice"] = .string(accepted ? "once" : "deny")
                case .clarify:
                    method = "clarify.respond"
                    params["answer"] = .string(answer)
                }
                let reply = try await connection.call(method, params)
                guard ["resolved", "already_resolved"].contains(reply["status"]?.stringValue ?? "") else {
                    throw DotsResponseFailure.uncertain(.invalidResponse)
                }
            case let .serverRequest(id):
                let reply: JSONValue = switch prompt.kind {
                case .approval: .object(["choice": .string(accepted ? "once" : "deny")])
                case .clarify: accepted ? .object(["answers": .object(answers), "outcome": .string("submitted")]) : .object([:])
                }
                do { try await connection.respond(to: id, result: reply) } catch HermesGatewayError.closed {
                    throw DotsResponseFailure.notDispatched(.gatewayUnavailable)
                }
            }
        } catch let failure as DotsResponseFailure {
            throw failure
        } catch {
            throw DotsResponseFailure.uncertain(Self.failure(error))
        }
        room.prompts[prompt.id] = nil
        publish(room, message: true)
        return .applied
    }

    func schedules(for agent: PersonalAgent) async throws -> [PersonalAgentSchedule] {
        let reply = try await call("cron.manage", ["action": .string("list"), "include_disabled": .bool(true)], for: agent)
        if let error = reply["error"]?.stringValue, !error.isEmpty { throw PersonalAgentFailure.invalidResponse }
        let jobs: [PersonalAgentSchedule] = (reply["jobs"]?.arrayValue ?? []).compactMap(Self.schedule)
        return (await heartbeat(for: agent).map { [$0] } ?? []) + jobs
    }

    static func schedule(_ job: JSONValue) -> PersonalAgentSchedule? {
        guard let id = job["job_id"]?.stringValue else { return nil }
        let name = job["name"]?.stringValue?.trimmed
        let preview = job["prompt_preview"]?.stringValue?.trimmed
        let title = name?.isEmpty == false ? name : preview?.isEmpty == false ? preview : nil
        var schedule = PersonalAgentSchedule(id: id, title: title, isEnabled: job["enabled"]?.boolValue)
        schedule.timing = job["schedule"]?.stringValue.flatMap { $0.trimmed.isEmpty || $0 == "?" ? nil : $0.trimmed }
        let model = [job["provider"]?.stringValue, job["model"]?.stringValue].compactMap { $0?.trimmed }.filter { !$0.isEmpty }
        schedule.model = model.isEmpty ? nil : model.joined(separator: " · ")
        if job["last_status"]?.stringValue == "blocked_config" {
            let detail = job["last_error"]?.stringValue?.replacingOccurrences(of: "[blocked_config]", with: "").trimmed
            schedule.blockedReason = detail ?? ""
        }
        return schedule
    }

    static func heartbeat(_ control: JSONValue) -> PersonalAgentSchedule? {
        let beat = control["control"]?["heartbeat"] ?? control["heartbeat"]
        guard let beat, case .object = beat, let status = beat["status"]?.stringValue, status != "cleared" else { return nil }
        let prompt = beat["prompt"]?.stringValue?.trimmed
        var schedule = PersonalAgentSchedule(id: "heartbeat", title: prompt?.isEmpty == false ? prompt : nil,
                                             isEnabled: status == "active")
        schedule.kind = .heartbeat
        if let seconds = beat["interval_seconds"]?.doubleValue, seconds.isFinite, seconds > 0 { schedule.interval = seconds }
        return schedule
    }

    private func heartbeat(for agent: PersonalAgent) async -> PersonalAgentSchedule? {
        guard let room = rooms[agent.id.agentID], let session = room.sessionID,
              let reply = try? await call("session.control.read", ["session_id": .string(session)], for: agent) else { return nil }
        return Self.heartbeat(reply)
    }

    func cronStatus(session: String, admission: String, for agent: PersonalAgent) async throws -> JSONValue {
        try await call("cron.status", ["session_id": .string(session), "admission_id": .string(admission)], for: agent)
    }

    func submitCron(job: String, request: String, for agent: PersonalAgent) async throws -> JSONValue {
        try await call("cron.submit", ["job_id": .string(job), "request_id": .string(request), "extra_prompt": .null],
                       for: agent)
    }

    func cancelCron(session: String, admission: String, for agent: PersonalAgent) async throws -> Bool {
        let reply = try await call("cron.cancel", ["session_id": .string(session), "admission_id": .string(admission)],
                                   for: agent)
        return reply["ok"] == .bool(true)
    }

    private func call(_ method: String, _ params: [String: JSONValue], for agent: PersonalAgent) async throws -> JSONValue {
        let room = try await connected(agent)
        guard let connection = room.connection else { throw PersonalAgentFailure.gatewayUnavailable }
        do { return try await connection.call(method, params) } catch { throw Self.failure(error) }
    }

    func memoryFiles(for agent: PersonalAgent) async throws -> [PersonalAgentMemoryFile] {
        guard agent.provider == .hermes else { throw PersonalAgentFailure.unavailable }
        return try memory.readAll(profile: agent.id.agentID)
    }

    func saveMemoryFile(_ kind: PersonalAgentMemoryFile.Kind, text: String, replacing revision: String,
                        for agent: PersonalAgent) async throws -> PersonalAgentMemoryFile {
        guard agent.provider == .hermes else { throw PersonalAgentFailure.unavailable }
        return try memory.write(kind, text: text, replacing: revision, profile: agent.id.agentID)
    }

    func upload(_ file: PersonalAgentPreparedFile, to agent: PersonalAgent) async throws -> PersonalAgentUploadedFile {
        throw PersonalAgentFailure.attachmentsNotAllowed
    }

    func download(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
        throw PersonalAgentFailure.attachmentUnavailable
    }

    func avatar(for agent: PersonalAgent) async throws -> Data { throw PersonalAgentFailure.unavailable }

    func pet(_ id: String, for agent: PersonalAgent) async throws -> PersonalAgentPet? { nil }

    func spriteSheet(_ pet: PersonalAgentPet, for agent: PersonalAgent) async throws -> Data {
        throw PersonalAgentFailure.unavailable
    }

    func activity(for agent: PersonalAgent, cursor: String?) async throws -> PersonalAgentActivityPage {
        PersonalAgentActivityPage(items: [], cursor: nil)
    }

    func computers(for agent: PersonalAgent) async throws -> [PersonalAgentComputer] { [] }

    func activityThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        throw PersonalAgentFailure.accessDenied
    }

    func activityTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        throw PersonalAgentFailure.accessDenied
    }

    func activityItems(_ threadID: String, turnID: String, cursor: String?,
                       for agent: PersonalAgent) async throws -> CodexItemPage {
        throw PersonalAgentFailure.accessDenied
    }

    func stop() async {
        stopped = true
        roomWatch?.finish()
        roomWatch = nil
        roomWatchID = nil
        roomWatchTask?.cancel()
        roomWatchTask = nil
        for room in rooms.values {
            room.connecting?.cancel()
            room.retry?.cancel()
            room.sessionWait?.cancel()
            room.pendingChange?.cancel()
            room.events?.cancel()
            let connection = room.connection
            room.connection = nil
            await connection?.close()
            room.watchers.values.forEach { $0.finish() }
            room.live.values.forEach { $0.finish() }
            room.watchers = [:]
            room.live = [:]
        }
        rooms = [:]
    }
}
