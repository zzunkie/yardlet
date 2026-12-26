import Foundation

@MainActor
final class ConversationArchiveCoordinator {
    let store: any ConversationArchiveStore
    private var enrolledTaskIDs = Set<UUID>()
    private var syncTasks: [UUID: Task<Void, Never>] = [:]
    private var syncTokens: [UUID: UInt64] = [:]
    private var codexCheckpointSignatures: [UUID: CodexSyncSignature] = [:]

    private struct CodexSyncSignature: Equatable {
        let threadID: String
        let turnCount: Int
        let lastTurnID: String?
        let lastTurnItemCount: Int
        let lastTurnStatus: CodexTurnStatus?
        let totalItemCount: Int
    }

    init(store: any ConversationArchiveStore = SQLiteConversationArchiveStore(inMemory: true)) {
        self.store = store
    }

    func enroll(_ identity: ConversationArchiveTaskIdentity) {
        enrolledTaskIDs.insert(identity.taskID)
        let store = self.store
        enqueue(for: identity.taskID) {
            try? await store.enrollTask(identity)
        }
    }

    func isKnownEnrolled(_ taskID: UUID) -> Bool {
        enrolledTaskIDs.contains(taskID)
    }

    func syncTranscript(
        _ entries: [TranscriptEntry],
        change: TranscriptChange?,
        for taskID: UUID,
        forceCheckPersistedEnrollment: Bool = false
    ) {
        guard !entries.isEmpty else { return }
        let knownEnrolled = enrolledTaskIDs.contains(taskID)
        guard knownEnrolled || forceCheckPersistedEnrollment else { return }

        let slice: [TranscriptEntry]
        let anchorKey: String?
        let droppedFromHead: Int
        let isFullSnapshot: Bool

        if let change, change != .unknown, change.kept > 0, change.kept <= entries.count {
            slice = Array(entries[change.kept...])
            anchorKey = entries[change.kept - 1].id.uuidString
            droppedFromHead = change.dropped
            isFullSnapshot = false
        } else {
            slice = entries
            anchorKey = nil
            droppedFromHead = change?.dropped ?? 0
            isFullSnapshot = true
        }

        let store = self.store
        let now = Date()
        enqueue(for: taskID) {
            if !knownEnrolled {
                let enrolled = (try? await store.isTaskEnrolled(taskID)) ?? false
                guard enrolled else { return }
            }
            let records = ConversationArchiveProjection.records(from: slice)
            _ = try? await store.syncItems(
                taskID: taskID,
                items: records,
                anchorKey: anchorKey,
                droppedFromHead: droppedFromHead,
                isFullSnapshot: isFullSnapshot,
                timestamp: now
            )
        }
    }

    func syncCodexState(
        _ state: CodexTaskState,
        for taskID: UUID,
        force: Bool = false,
        forceCheckPersistedEnrollment: Bool = false
    ) {
        guard let thread = state.thread, !thread.turns.isEmpty else { return }
        let knownEnrolled = enrolledTaskIDs.contains(taskID)
        guard knownEnrolled || forceCheckPersistedEnrollment else { return }

        let totalItems = thread.turns.reduce(0) { $0 + $1.items.count }
        let signature = CodexSyncSignature(
            threadID: thread.id,
            turnCount: thread.turns.count,
            lastTurnID: thread.turns.last?.id,
            lastTurnItemCount: thread.turns.last?.items.count ?? 0,
            lastTurnStatus: thread.turns.last?.status,
            totalItemCount: totalItems
        )
        let previous = codexCheckpointSignatures[taskID]
        codexCheckpointSignatures[taskID] = signature

        let isIncrementalTailOnly = !force
            && previous?.threadID == signature.threadID
            && previous != nil
            && signature.turnCount >= (previous?.turnCount ?? 0)
            && signature.turnCount > 1

        let store = self.store
        let now = Date()
        if isIncrementalTailOnly, let prev = previous {
            let startTurnIndex = max(0, prev.turnCount - 1)
            let tailTurns = Array(thread.turns[startTurnIndex...])
            let anchorKey: String? = startTurnIndex > 0
                ? Self.lastStableKey(in: thread.turns[startTurnIndex - 1], threadID: thread.id)
                : nil
            var partialThread = thread
            partialThread.turns = tailTurns
            var partialState = CodexTaskState.empty
            partialState.thread = partialThread
            let snapshot = partialState
            enqueue(for: taskID) {
                if !knownEnrolled {
                    let enrolled = (try? await store.isTaskEnrolled(taskID)) ?? false
                    guard enrolled else { return }
                }
                let records = ConversationArchiveProjection.records(from: snapshot)
                _ = try? await store.syncItems(
                    taskID: taskID,
                    items: records,
                    anchorKey: anchorKey,
                    droppedFromHead: 0,
                    isFullSnapshot: anchorKey == nil,
                    timestamp: now
                )
            }
        } else {
            enqueue(for: taskID) {
                if !knownEnrolled {
                    let enrolled = (try? await store.isTaskEnrolled(taskID)) ?? false
                    guard enrolled else { return }
                }
                let records = ConversationArchiveProjection.records(from: state)
                _ = try? await store.syncItems(
                    taskID: taskID,
                    items: records,
                    anchorKey: nil,
                    droppedFromHead: 0,
                    isFullSnapshot: true,
                    timestamp: now
                )
            }
        }
    }

    func recordRevision(
        taskID: UUID,
        revision: ConversationArchiveRevision,
        rewoundToKey: String? = nil
    ) {
        let knownEnrolled = enrolledTaskIDs.contains(taskID)
        let store = self.store
        let now = Date()
        enqueue(for: taskID) {
            if !knownEnrolled {
                let enrolled = (try? await store.isTaskEnrolled(taskID)) ?? false
                guard enrolled else { return }
            }
            try? await store.recordRevision(
                taskID: taskID,
                revision: revision,
                timestamp: now,
                rewoundToKey: rewoundToKey
            )
        }
    }

    func deleteTask(_ taskID: UUID) {
        enrolledTaskIDs.remove(taskID)
        codexCheckpointSignatures.removeValue(forKey: taskID)
        let store = self.store
        enqueue(for: taskID) {
            try? await store.deleteTask(taskID)
        }
    }

    func search(_ query: ConversationArchiveSearchQuery) async throws -> [ConversationArchiveSearchHit] {
        await flushed()
        return try await store.search(query)
    }

    func loadItems(for taskID: UUID, limit: Int? = nil, afterSequence: Int64? = nil) async throws -> [ConversationArchiveItem] {
        await flushed()
        return try await store.loadItems(for: taskID, limit: limit, afterSequence: afterSequence)
    }

    func loadLog(for taskID: UUID) async throws -> [ConversationArchiveItem] {
        await flushed()
        return try await store.loadLog(for: taskID)
    }

    func taskMetadata(for taskID: UUID) async throws -> ConversationArchiveTaskMetadata? {
        await flushed()
        return try await store.taskMetadata(for: taskID)
    }

    func flush() {
        store.flush()
    }

    func flushed() async {
        while true {
            let pending = Array(syncTasks.values)
            if pending.isEmpty { break }
            for task in pending { await task.value }
        }
        await store.flushed()
    }

    private func enqueue(for taskID: UUID, _ work: @escaping @Sendable () async -> Void) {
        let previous = syncTasks[taskID]
        let token = syncTokens[taskID, default: 0] &+ 1
        syncTokens[taskID] = token
        let task = Task(priority: .utility) { [weak self] in
            if let previous { await previous.value }
            await work()
            await MainActor.run {
                guard let self, self.syncTokens[taskID] == token else { return }
                self.syncTasks.removeValue(forKey: taskID)
            }
        }
        syncTasks[taskID] = task
    }

    private static func lastStableKey(in turn: CodexTurnState, threadID: String) -> String? {
        var wrapper = CodexTaskState.empty
        wrapper.thread = CodexThreadState(
            id: threadID,
            preview: "",
            status: .idle,
            turns: [turn],
            raw: .null
        )
        return ConversationArchiveProjection.records(from: wrapper).last?.itemKey
    }
}
