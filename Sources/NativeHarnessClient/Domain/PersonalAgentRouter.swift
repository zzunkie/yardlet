import Foundation

struct PersonalAgentProvider {
    let id: PersonalAgentProviderID
    let makeClient: () -> any PersonalAgentClient

    static func dots(_ makeClient: @escaping () -> any PersonalAgentClient) -> PersonalAgentProvider {
        .init(id: .dots, makeClient: makeClient)
    }

    static func hermes(_ makeClient: @escaping () -> any PersonalAgentClient) -> PersonalAgentProvider {
        .init(id: .hermes, makeClient: makeClient)
    }
}

extension [PersonalAgentProvider] {
    func makeRouter() -> PersonalAgentRouter {
        PersonalAgentRouter(map { ($0.id, $0.makeClient()) })
    }
}

actor PersonalAgentRouter: PersonalAgentClient {
    nonisolated let providerIDs: [PersonalAgentProviderID]
    private let clients: [PersonalAgentProviderID: any PersonalAgentClient]
    private var failures: [PersonalAgentProviderID: PersonalAgentFailure] = [:]

    init(_ entries: [(PersonalAgentProviderID, any PersonalAgentClient)]) {
        var ids: [PersonalAgentProviderID] = []
        var clients: [PersonalAgentProviderID: any PersonalAgentClient] = [:]
        for (id, client) in entries where clients[id] == nil {
            ids.append(id)
            clients[id] = client
        }
        providerIDs = ids
        self.clients = clients
    }

    func providerFailures() -> [PersonalAgentProviderID: PersonalAgentFailure] { failures }

    private func client(for agent: PersonalAgent) throws -> any PersonalAgentClient {
        guard let client = clients[agent.id.provider] else { throw PersonalAgentFailure.unavailable }
        return client
    }

    func agents() async throws -> [PersonalAgent] {
        let ids = providerIDs
        let clients = clients
        let results = await withTaskGroup(of: (Int, Result<[PersonalAgent], Error>).self) { group in
            for (index, id) in ids.enumerated() {
                guard let client = clients[id] else { continue }
                group.addTask {
                    do {
                        let values = try await client.agents()
                        guard values.allSatisfy({ $0.id.provider == id }) else { throw PersonalAgentFailure.invalidResponse }
                        return (index, .success(values))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var collected: [(Int, Result<[PersonalAgent], Error>)] = []
            for await result in group { collected.append(result) }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        var values: [PersonalAgent] = []
        var failed: [PersonalAgentProviderID: PersonalAgentFailure] = [:]
        var first: Error?
        for (id, result) in zip(ids, results) {
            switch result {
            case let .success(list): values += list
            case let .failure(error):
                failed[id] = error as? PersonalAgentFailure ?? .network
                if first == nil { first = error }
            }
        }
        failures = failed
        if let first, failed.count == ids.count { throw first }
        return values
    }

    func messages(for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
        try await client(for: agent).messages(for: agent, before: before)
    }

    func rereadMessages(for agent: PersonalAgent) async throws {
        try await client(for: agent).rereadMessages(for: agent)
    }

    func replies(to rootID: String, for agent: PersonalAgent, before: String?) async throws -> PersonalAgentPage {
        guard agent.capabilities.contains(.replies) else { throw PersonalAgentFailure.unavailable }
        return try await client(for: agent).replies(to: rootID, for: agent, before: before)
    }

    func updates(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentUpdate> {
        guard let client = try? client(for: agent) else { return AsyncStream { $0.finish() } }
        return await client.updates(for: agent)
    }

    func roomUpdates(for agents: [PersonalAgent]) async -> AsyncStream<PersonalAgentRoomUpdate> {
        var streams: [(PersonalAgentProviderID, AsyncStream<PersonalAgentRoomUpdate>)] = []
        for id in providerIDs {
            let owned = agents.filter { $0.id.provider == id }
            guard !owned.isEmpty, let client = clients[id] else { continue }
            streams.append((id, await client.roomUpdates(for: owned)))
        }
        let merged = AsyncStream<PersonalAgentRoomUpdate>.makeStream()
        let state = PersonalAgentRoomMerge(count: streams.count)
        let tasks = streams.map { id, stream in
            Task {
                for await update in stream {
                    guard !Task.isCancelled else { return }
                    if let next = await state.accept(update, from: id) { merged.continuation.yield(next) }
                }
                let (update, isLast) = await state.finish(id)
                if let update { merged.continuation.yield(update) }
                if isLast { merged.continuation.finish() }
            }
        }
        if streams.isEmpty { merged.continuation.finish() }
        merged.continuation.onTermination = { _ in tasks.forEach { $0.cancel() } }
        return merged.stream
    }

    func liveState(for agent: PersonalAgent) async -> AsyncStream<PersonalAgentLiveUpdate> {
        guard let client = try? client(for: agent) else { return AsyncStream { $0.finish() } }
        return await client.liveState(for: agent)
    }

    func send(_ submission: PersonalAgentSubmission, to agent: PersonalAgent) async throws -> PersonalAgentMessage {
        try await client(for: agent).send(submission, to: agent)
    }

    func upload(_ file: PersonalAgentPreparedFile, to agent: PersonalAgent) async throws -> PersonalAgentUploadedFile {
        guard agent.capabilities.contains(.attachments) else { throw PersonalAgentFailure.attachmentsNotAllowed }
        return try await client(for: agent).upload(file, to: agent)
    }

    func download(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
        try await client(for: agent).download(attachment, for: agent)
    }

    func image(_ attachment: PersonalAgentAttachment, for agent: PersonalAgent) async throws -> Data {
        try await client(for: agent).image(attachment, for: agent)
    }

    func avatar(for agent: PersonalAgent) async throws -> Data {
        try await client(for: agent).avatar(for: agent)
    }

    func pet(_ id: String, for agent: PersonalAgent) async throws -> PersonalAgentPet? {
        guard agent.capabilities.contains(.pets) else { return nil }
        return try await client(for: agent).pet(id, for: agent)
    }

    func spriteSheet(_ pet: PersonalAgentPet, for agent: PersonalAgent) async throws -> Data {
        try await client(for: agent).spriteSheet(pet, for: agent)
    }

    func activity(for agent: PersonalAgent, cursor: String?) async throws -> PersonalAgentActivityPage {
        guard agent.capabilities.contains(.cloudActivity) else { return .init(items: [], cursor: nil) }
        return try await client(for: agent).activity(for: agent, cursor: cursor)
    }

    func schedules(for agent: PersonalAgent) async throws -> [PersonalAgentSchedule] {
        guard agent.capabilities.contains(.schedules) else { return [] }
        return try await client(for: agent).schedules(for: agent)
    }

    func computers(for agent: PersonalAgent) async throws -> [PersonalAgentComputer] {
        guard agent.capabilities.contains(.computers) else { return [] }
        return try await client(for: agent).computers(for: agent)
    }

    func inspectRequest(in messageID: String, for agent: PersonalAgent) async throws -> DotsRequestInspection {
        guard agent.capabilities.contains(.inputRequests) else { throw PersonalAgentFailure.unavailable }
        return try await client(for: agent).inspectRequest(in: messageID, for: agent)
    }

    func respond(_ result: DotsInputResult, fingerprint: String, in messageID: String,
                 for agent: PersonalAgent) async throws -> DotsResponseOutcome {
        guard agent.capabilities.contains(.inputRequests), let client = try? client(for: agent) else {
            throw DotsResponseFailure.notDispatched(.unavailable)
        }
        return try await client.respond(result, fingerprint: fingerprint, in: messageID, for: agent)
    }

    func activityThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        try await client(for: agent).activityThread(threadID, for: agent)
    }

    func activityTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        try await client(for: agent).activityTurns(threadID, cursor: cursor, for: agent)
    }

    func activityItems(_ threadID: String, turnID: String, cursor: String?,
                       for agent: PersonalAgent) async throws -> CodexItemPage {
        try await client(for: agent).activityItems(threadID, turnID: turnID, cursor: cursor, for: agent)
    }

    func outputThreads(for agent: PersonalAgent) async throws -> [String] {
        guard agent.capabilities.contains(.threads) else { return [] }
        return try await client(for: agent).outputThreads(for: agent)
    }

    func boundThreads(for agent: PersonalAgent) async throws -> [PersonalAgentThreadBinding] {
        guard agent.capabilities.contains(.threads) else { return [] }
        return try await client(for: agent).boundThreads(for: agent)
    }

    func outputThread(_ threadID: String, for agent: PersonalAgent) async throws -> CodexThreadState {
        try await client(for: agent).outputThread(threadID, for: agent)
    }

    func outputChild(_ threadID: String, of parentID: String, for agent: PersonalAgent) async throws -> CodexThreadState? {
        try await client(for: agent).outputChild(threadID, of: parentID, for: agent)
    }

    func outputTurns(_ threadID: String, cursor: String?, for agent: PersonalAgent) async throws -> CodexTurnPage {
        try await client(for: agent).outputTurns(threadID, cursor: cursor, for: agent)
    }

    func outputItems(_ threadID: String, turnID: String, cursor: String?,
                     for agent: PersonalAgent) async throws -> CodexItemPage {
        try await client(for: agent).outputItems(threadID, turnID: turnID, cursor: cursor, for: agent)
    }

    func outputFile(_ file: PersonalAgentRemoteFile, for agent: PersonalAgent) async throws -> PersonalAgentDownload {
        try await client(for: agent).outputFile(file, for: agent)
    }

    func memoryFiles(for agent: PersonalAgent) async throws -> [PersonalAgentMemoryFile] {
        guard agent.capabilities.contains(.memoryFiles) else { return [] }
        return try await client(for: agent).memoryFiles(for: agent)
    }

    func saveMemoryFile(_ kind: PersonalAgentMemoryFile.Kind, text: String, replacing revision: String,
                        for agent: PersonalAgent) async throws -> PersonalAgentMemoryFile {
        guard agent.capabilities.contains(.memoryFiles) else { throw PersonalAgentFailure.unavailable }
        return try await client(for: agent).saveMemoryFile(kind, text: text, replacing: revision, for: agent)
    }

    func cancelTurn(for agent: PersonalAgent) async throws {
        guard agent.capabilities.contains(.stopTurn) else { throw PersonalAgentFailure.unavailable }
        try await client(for: agent).cancelTurn(for: agent)
    }

    func stop() async {
        for id in providerIDs { await clients[id]?.stop() }
    }
}

private actor PersonalAgentRoomMerge {
    private let count: Int
    private var connected: Set<PersonalAgentProviderID> = []
    private var failed: Set<PersonalAgentProviderID> = []
    private var finished: Set<PersonalAgentProviderID> = []
    private var announcedConnection = false
    private var firstFailure: PersonalAgentFailure?

    init(count: Int) { self.count = count }

    private var ended: Set<PersonalAgentProviderID> { failed.union(finished) }

    private func firstConnection() -> PersonalAgentRoomUpdate? {
        guard !announcedConnection, !connected.isEmpty, connected.count == count - ended.count else { return nil }
        announcedConnection = true
        return .connected
    }

    func accept(_ update: PersonalAgentRoomUpdate, from provider: PersonalAgentProviderID) -> PersonalAgentRoomUpdate? {
        switch update {
        case .connected:
            let first = connected.insert(provider).inserted
            return first ? firstConnection() : .connected
        case let .changed(roomID):
            return .changed(roomID: provider.scoped(roomID))
        case .reconnecting:
            return .reconnecting
        case let .failed(failure):
            failed.insert(provider)
            connected.remove(provider)
            if firstFailure == nil { firstFailure = failure }
            return failed.count == count ? .failed(firstFailure ?? failure) : firstConnection()
        }
    }

    func finish(_ provider: PersonalAgentProviderID) -> (update: PersonalAgentRoomUpdate?, isLast: Bool) {
        finished.insert(provider)
        connected.remove(provider)
        return (firstConnection(), finished.count == count)
    }
}
