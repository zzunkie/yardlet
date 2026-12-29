import Foundation

protocol BotConversationLog: Sendable {
    func record(sent text: String, reply: String?, compacted: Bool, harnessID: String, sessionID: String?,
                at date: Date) async throws
    func items() async throws -> [ConversationArchiveItem]
    func nextPosition() async -> BotSourceRef?
}

extension BotConversationLog {
    func nextPosition() async -> BotSourceRef? { nil }
}

final class BotArchiveConversationLog: BotConversationLog, @unchecked Sendable {
    let conversationID: UUID
    private let store: any ConversationArchiveStore
    private let lock = NSLock()
    private var enrolled = false

    init(conversationID: UUID, store: any ConversationArchiveStore) {
        self.conversationID = conversationID
        self.store = store
    }

    func record(sent text: String, reply: String?, compacted: Bool, harnessID: String, sessionID: String?,
                at date: Date) async throws {
        if !lock.withLock({ enrolled }) {
            try await store.enrollTask(ConversationArchiveTaskIdentity(taskID: conversationID, harness: harnessID,
                                                                       providerSessionID: sessionID, enrolledReason: .started))
            lock.withLock { enrolled = true }
        }
        var entries = [TranscriptEntry(createdAt: date, content: .user(text: text))]
        if compacted {
            entries.append(TranscriptEntry(createdAt: date, content: .compaction(HarnessContextCompaction(phase: .completed))))
        }
        if let reply, !reply.isEmpty {
            entries.append(TranscriptEntry(createdAt: date, content: .assistant(text: reply, isStreaming: false)))
        }
        _ = try await store.syncItems(taskID: conversationID, items: ConversationArchiveProjection.records(from: entries),
                                      anchorKey: nil, droppedFromHead: 0, isFullSnapshot: false, timestamp: date)
    }

    func items() async throws -> [ConversationArchiveItem] {
        try await store.loadItems(for: conversationID)
    }

    func nextPosition() async -> BotSourceRef? {
        let count = (try? await store.taskMetadata(for: conversationID))?.itemCount ?? 0
        return BotSourceRef(taskID: conversationID.uuidString, position: count)
    }
}
