#if DEBUG
import Foundation

actor StandInAgents: PersonalAgentClient {
    private struct Details: Decodable {
        var activity: [JSONValue]?
        var schedules: JSONValue?
        var jobs: [JSONValue]?
        var heartbeat: JSONValue?
        var computers: JSONValue?
        var threads: [String]?
        var memory: [String: String]?
    }

    private struct Work: Decodable {
        var thread: JSONValue
        var turns: [JSONValue]
        var items: [String: [JSONValue]]
    }

    private struct Contents: Decodable {
        var agents: [PersonalAgent]
        var messages: [String: [PersonalAgentMessage]]
        var earlier: [String: [PersonalAgentMessage]] = [:]
        var replies: [String: [PersonalAgentMessage]] = [:]
        var files: [String: String] = [:]
        var avatars: [String: String] = [:]
        var sheets: [String: String] = [:]
        var details: [String: Details] = [:]
        var work: [String: Work] = [:]
    }

    private static let shared: (dots: StandInAgents, hermes: StandInAgents)? = {
        guard let file = ProcessInfo.processInfo.environment["YARDLET_AGENTS_QA_FILE"] else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let contents = try decoder.decode(Contents.self, from: Data(contentsOf: URL(filePath: file)))
            return (StandInAgents(contents, for: .dots), StandInAgents(contents, for: .hermes))
        } catch {
            Task { @MainActor in QAEventLog.shared.write("stand-in agents: \(error)") }
            return nil
        }
    }()

    @MainActor static var providers: [PersonalAgentProvider]? {
        guard QABackground.isOn, let shared else { return nil }
        return [.dots { shared.dots }, .hermes { shared.hermes }]
    }

    @MainActor
    static func follow(_ model: AppModel) {
        guard QABackground.isOn, let shared else { return }
        let watch = model.personalAgentWatch
        watch.isActive = { [weak model] in model?.applicationAttention?.isActive ?? false }
        watch.announce = { [weak model] in await model?.postPersonalAgentNotification($0) }
        watch.follow(PersonalAgentWatch.Source(key: "stand-in", accountChoiceID: AccountChoice.nativeID(for: .codex)),
                     makeClient: { shared.dots })
    }

    private let contents: Contents
    private let provider: PersonalAgentProviderID
    private var messages: [String: [PersonalAgentMessage]]
    private var uploads: [String: PersonalAgentPreparedFile] = [:]
    private var readers: [UUID: AsyncStream<PersonalAgentUpdate>.Continuation] = [:]
    private var rooms: [UUID: AsyncStream<PersonalAgentRoomUpdate>.Continuation] = [:]
    private var states: [UUID: AsyncStream<PersonalAgentLiveUpdate>.Continuation] = [:]
    private var revision: Int64 = 0
    private var answered: [String: DotsInputResult] = [:]
    private var memory: [String: [String: (text: String, revision: Int)]] = [:]

    private init(_ contents: Contents, for provider: PersonalAgentProviderID) {
        self.contents = contents
        self.provider = provider
        messages = contents.messages
        memory = contents.details.compactMapValues { $0.memory?.mapValues { ($0, 1) } }
    }

    func agents() async throws -> [PersonalAgent] {
        try await Task.sleep(for: .milliseconds(300))
        return contents.agents.filter { $0.id.provider == provider }
    }

    func messages(for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
        try await Task.sleep(for: .milliseconds(200))
        let id = agent.id.agentID
        if before != nil { return PersonalAgentPage(messages: contents.earlier[id] ?? [], before: nil) }
        let more = contents.earlier[id]?.isEmpty == false ? "earlier" : nil
        return PersonalAgentPage(messages: messages[id] ?? [], before: more)
    }

    func replies(to rootID: String, for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
        try await Task.sleep(for: .milliseconds(400))
        let id = agent.id.agentID, all = (contents.earlier[id] ?? []) + (messages[id] ?? [])
        if all.first(where: { $0.id == rootID })?.text.contains("unreadable") == true { throw PersonalAgentFailure.network }
        let thread = (contents.replies[rootID] ?? []) + all.filter { $0.id == rootID || $0.replyRootMessageID == rootID }
        let ordered = thread.sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
        let end = before.flatMap(Int.init) ?? ordered.count, start = max(0, end - 20)
        return PersonalAgentPage(messages: Array(ordered[start..<max(start, min(end, ordered.count))]),
                                 before: start > 0 ? "\(start)" : nil)
    }

    func updates(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: PersonalAgentUpdate.self)
        readers[UUID()] = continuation
        continuation.yield(.connected)
        return stream
    }

    func roomUpdates(for agents: [PersonalAgent]) async -> AsyncStream<PersonalAgentRoomUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: PersonalAgentRoomUpdate.self)
        rooms[UUID()] = continuation
        continuation.yield(.connected)
        return stream
    }

    func liveState(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentLiveUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: PersonalAgentLiveUpdate.self)
        states[UUID()] = continuation
        return stream
    }

    func send(_ submission: PersonalAgentSubmission, to agent: PersonalAgent) async throws -> PersonalAgentMessage {
        try await Task.sleep(for: .milliseconds(400))
        if submission.text.contains("refuse") { throw PersonalAgentFailure.sendRejected }
        let files = submission.attachments.map {
            PersonalAgentAttachment(fileID: $0.fileID, name: $0.name, type: "file", mimeType: $0.mimeType)
        }
        var message = PersonalAgentMessage(id: submission.requestID, author: .person, text: submission.text, createdAt: Date(),
                                           isDeleted: false, attachments: files, requestID: submission.requestID)
        message.replyToMessageID = submission.replyTarget?.messageID ?? submission.replyToMessageID
        message.replyRootMessageID = submission.replyTarget?.rootID
        if let choice = submission.optionSelection {
            message.metadata = .object(["option_picker": .object(["selection": .integer(Int64(choice))])])
        }
        add(message, to: agent)
        let size = "\(submission.text.count) characters, \(files.count) files"
        await QAEventLog.shared.write("stand-in agents: \(agent.name) got a message of " + size)
        Task { await self.answer(message, for: agent) }
        return message
    }

    private func answer(_ question: PersonalAgentMessage, for agent: PersonalAgent) async {
        show(isWorking: true, for: agent)
        try? await Task.sleep(for: .seconds(3))
        show(isWorking: false, for: agent)
        var answer = PersonalAgentMessage(id: UUID().uuidString, author: .agent, text: "**Got it:** " + question.text,
                                          createdAt: Date(), isDeleted: false, attachments: [])
        if let root = question.replyRootMessageID {
            answer.replyToMessageID = question.id
            answer.replyRootMessageID = root
        }
        add(answer, to: agent)
    }

    func inspectRequest(in messageID: String, for agent: PersonalAgent) async throws -> DotsRequestInspection {
        try await Task.sleep(for: .milliseconds(400))
        guard let request = messages[agent.id.agentID]?.first(where: { $0.id == messageID })?.inputRequest else {
            throw PersonalAgentFailure.missing
        }
        return try DotsRequestInspection(.object([
            "elicitation": request, "can_respond": .bool(answered[messageID] == nil),
            "runtime_status": .string(answered[messageID] == nil ? "pending" : "resolved"),
            "request_fingerprint": .string("stand-in-" + messageID)
        ]))
    }

    func respond(_ result: DotsInputResult, fingerprint: String, in messageID: String,
                 for agent: PersonalAgent) async throws -> DotsResponseOutcome {
        try await Task.sleep(for: .milliseconds(700))
        answered[messageID] = result
        let fields = result.content.objectValue?.count ?? 0
        let words = "\(result.action.rawValue), \(fields) fields, \(result.persist?.rawValue ?? "once")"
        await QAEventLog.shared.write("stand-in agents: \(messageID) answered: " + words)
        return .applied
    }

    private func add(_ message: PersonalAgentMessage, to agent: PersonalAgent) {
        messages[agent.id.agentID, default: []].append(message)
        for reader in readers.values { reader.yield(.changed) }
        for room in rooms.values { room.yield(.changed(roomID: agent.id.roomID)) }
    }

    private func show(isWorking: Bool, for agent: PersonalAgent) {
        revision += 1
        let thread = PersonalAgentLiveThread(
            threadID: agent.rootThreadID ?? "thread", streamState: .attached, turnID: "turn",
            turnStatus: isWorking ? .inProgress : .completed,
            isActive: isWorking, activityType: isWorking ? "searching" : "ready", activityLabel: nil)
        let state = PersonalAgentLiveState(roomID: agent.id.roomID, subscriptionID: "stand-in", revision: revision,
                                           threads: [thread])
        for reader in states.values { reader.yield(.state(state)) }
    }

    func upload(_ file: PersonalAgentPreparedFile, to agent: PersonalAgent) async throws -> PersonalAgentUploadedFile {
        try await Task.sleep(for: .milliseconds(600))
        let id = "upload-\(uploads.count)"
        uploads[id] = file
        return PersonalAgentUploadedFile(fileID: id, name: file.name, mimeType: file.mimeType, sizeBytes: file.data.count)
    }

    func download(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
        PersonalAgentDownload(data: try await image(attachment, for: agent), name: attachment.name)
    }

    func image(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> Data {
        try await Task.sleep(for: .milliseconds(300))
        guard let id = attachment.fileID else { throw PersonalAgentFailure.attachmentUnavailable }
        if let file = uploads[id] { return file.data }
        return try read(contents.files[id])
    }

    func avatar(for agent: PersonalAgent) async throws -> Data { try read(contents.avatars[agent.id.agentID]) }

    func pet(_ id: String, for agent: PersonalAgent) async throws -> PersonalAgentPet? {
        contents.sheets[id].map { PersonalAgentPet(id: id, location: $0, version: "stand-in-" + id) }
    }

    func spriteSheet(_ pet: PersonalAgentPet, for agent: PersonalAgent) async throws -> Data { try read(pet.location) }

    private func read(_ path: String?) throws -> Data {
        guard let path, let data = try? Data(contentsOf: URL(filePath: path)) else {
            throw PersonalAgentFailure.attachmentUnavailable
        }
        return data
    }

    func activity(for agent: PersonalAgent, cursor: String?) async throws -> PersonalAgentActivityPage {
        try await Task.sleep(for: .milliseconds(300))
        let pages = contents.details[agent.id.agentID]?.activity ?? []
        if pages.isEmpty { return PersonalAgentActivityPage(items: [], cursor: nil) }
        return try DotsProjection.activity(page(cursor, of: pages))
    }

    func schedules(for agent: PersonalAgent) async throws -> [PersonalAgentSchedule] {
        try await Task.sleep(for: .milliseconds(300))
        guard let details = contents.details[agent.id.agentID] else { return [] }
        if let page = details.schedules { return try DotsProjection.schedules(page) }
        let heartbeat = details.heartbeat.flatMap(HermesPersonalAgentService.heartbeat)
        return (heartbeat.map { [$0] } ?? []) + (details.jobs ?? []).compactMap(HermesPersonalAgentService.schedule)
    }

    func computers(for agent: PersonalAgent) async throws -> [PersonalAgentComputer] {
        guard let root = agent.rootThreadID, let list = contents.details[agent.id.agentID]?.computers else {
            throw PersonalAgentFailure.unavailable
        }
        return try DotsProjection.computers(list, rootThreadID: root)
    }

    func boundThreads(for agent: PersonalAgent) async throws -> [PersonalAgentThreadBinding] {
        let threads = contents.details[agent.id.agentID]?.threads ?? [], root = agent.rootThreadID
        return threads.map { PersonalAgentThreadBinding(id: $0, parentID: $0 == root ? nil : root, attachedAt: nil) }
    }

    func outputThreads(for agent: PersonalAgent) async throws -> [String] { try await boundThreads(for: agent).map(\.id) }

    func activityThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        try await Task.sleep(for: .milliseconds(300))
        return try PersonalAgentActivityHistory.thread(.object(["thread": work(threadID).thread]), id: threadID)
    }

    func activityTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        try PersonalAgentActivityHistory.turnPage(page(cursor, of: work(threadID).turns))
    }

    func activityItems(_ threadID: String, turnID: String, cursor: String?,
                       for agent: PersonalAgent) async throws -> CodexItemPage {
        try PersonalAgentActivityHistory.itemPage(page(cursor, of: work(threadID).items[turnID] ?? []), turnID: turnID)
    }

    func outputThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        try await activityThread(threadID, for: agent)
    }

    func outputTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        try await activityTurns(threadID, cursor: cursor, for: agent)
    }

    func outputItems(_ threadID: String, turnID: String, cursor: String?,
                     for agent: PersonalAgent) async throws -> CodexItemPage {
        try await activityItems(threadID, turnID: turnID, cursor: cursor, for: agent)
    }

    func outputFile(_ file: PersonalAgentRemoteFile, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
        try await Task.sleep(for: .milliseconds(300))
        return PersonalAgentDownload(data: try read(contents.files[file.path]), name: file.name)
    }

    func memoryFiles(for agent: PersonalAgent) async throws -> [PersonalAgentMemoryFile] {
        try await Task.sleep(for: .milliseconds(300))
        let files = memory[agent.id.agentID] ?? [:]
        return PersonalAgentMemoryFile.Kind.allCases.compactMap { kind in files[kind.rawValue].map { Self.file(kind, $0) } }
    }

    func saveMemoryFile(_ kind: PersonalAgentMemoryFile.Kind, text: String, replacing revision: String,
                        for agent: PersonalAgent) async throws -> PersonalAgentMemoryFile {
        try await Task.sleep(for: .milliseconds(600))
        let old = memory[agent.id.agentID]?[kind.rawValue]
        guard let old, !text.contains("refuse") else { throw PersonalAgentFailure.unavailable }
        guard "\(old.revision)" == revision else { throw PersonalAgentFailure.memoryChanged }
        let new = (text: text, revision: old.revision + 1)
        memory[agent.id.agentID]?[kind.rawValue] = new
        await QAEventLog.shared.write("stand-in agents: \(kind.rawValue) saved with \(text.count) characters")
        return Self.file(kind, new)
    }

    private static func file(_ kind: PersonalAgentMemoryFile.Kind,
                             _ saved: (text: String, revision: Int)) -> PersonalAgentMemoryFile {
        PersonalAgentMemoryFile(kind: kind, text: saved.text, revision: "\(saved.revision)",
                                characterLimit: kind == .soul ? nil : 240)
    }

    private func work(_ id: String) throws -> Work {
        guard let work = contents.work[id] else { throw PersonalAgentFailure.missing }
        return work
    }

    private func page(_ cursor: String?, of pages: [JSONValue]) throws -> JSONValue {
        let index = cursor.flatMap(Int.init) ?? 0
        guard pages.indices.contains(index) else { throw PersonalAgentFailure.invalidResponse }
        return pages[index]
    }

    func stop() async {}
}
#endif
