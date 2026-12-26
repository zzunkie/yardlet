import Foundation

@MainActor
final class ConversationArchiveCoordinator {
    let store: any ConversationArchiveStore
    private let streamingDebounce: Duration
    private var enrollmentCache: [UUID: Bool] = [:]
    private var enrollmentEpochs: [UUID: UInt64] = [:]
    private var probingEnrollment = Set<UUID>()
    private var pendingTranscripts: [UUID: PendingTranscriptSync] = [:]
    private var pendingCodexStates: [UUID: PendingCodexSync] = [:]
    private var debounceTasks: [UUID: Task<Void, Never>] = [:]
    private var syncTasks: [UUID: Task<Void, Never>] = [:]
    private var syncTokens: [UUID: UInt64] = [:]
    private let codexDiffTracker = CodexTurnSyncTracker()

    private struct PendingTranscriptSync {
        var entries: [TranscriptEntry]
        var change: TranscriptChange?
    }

    private struct PendingCodexSync {
        var state: CodexTaskState
        var force: Bool
    }

    private actor CodexTurnSyncTracker {
        struct CachedTurn {
            let turn: CodexTurnState
            let lastItemKey: String?
        }

        struct TaskCache {
            var threadID: String
            var turns: [CachedTurn]
        }

        private var caches: [UUID: TaskCache] = [:]

        func reset(taskID: UUID) {
            caches.removeValue(forKey: taskID)
        }

        func buildSyncBatch(
            for taskID: UUID,
            state: CodexTaskState,
            force: Bool
        ) -> (records: [ConversationArchiveRecordInput], anchorKey: String?, isFullSnapshot: Bool)? {
            guard let thread = state.thread, !thread.turns.isEmpty else { return nil }
            let previous = caches[taskID]

            if !force, let previous, previous.threadID == thread.id, thread.turns.count >= previous.turns.count {
                let firstDiff = findFirstChangedTurnIndex(old: previous.turns, new: thread.turns)
                guard let firstDiff else { return nil }
                if firstDiff > 0 {
                    let anchorKey = previous.turns[firstDiff - 1].lastItemKey
                    var updatedTurns = Array(previous.turns[..<firstDiff])
                    var batchRecords: [ConversationArchiveRecordInput] = []
                    var lastKey = anchorKey
                    for turn in thread.turns[firstDiff...] {
                        let projected = projectSingleTurn(turn, thread: thread)
                        batchRecords.append(contentsOf: projected)
                        if let tail = projected.last?.itemKey { lastKey = tail }
                        updatedTurns.append(CachedTurn(turn: turn, lastItemKey: lastKey))
                    }
                    caches[taskID] = TaskCache(threadID: thread.id, turns: updatedTurns)
                    return (batchRecords, anchorKey, anchorKey == nil)
                }
            }

            var updatedTurns: [CachedTurn] = []
            updatedTurns.reserveCapacity(thread.turns.count)
            var allRecords: [ConversationArchiveRecordInput] = []
            var lastKey: String?
            for turn in thread.turns {
                let projected = projectSingleTurn(turn, thread: thread)
                allRecords.append(contentsOf: projected)
                if let tail = projected.last?.itemKey { lastKey = tail }
                updatedTurns.append(CachedTurn(turn: turn, lastItemKey: lastKey))
            }
            caches[taskID] = TaskCache(threadID: thread.id, turns: updatedTurns)
            return (allRecords, nil, true)
        }

        private func findFirstChangedTurnIndex(old: [CachedTurn], new: [CodexTurnState]) -> Int? {
            let sharedCount = min(old.count, new.count)
            for index in 0..<sharedCount {
                if old[index].turn != new[index] {
                    return index
                }
            }
            return new.count > old.count ? old.count : nil
        }

        private func projectSingleTurn(_ turn: CodexTurnState, thread: CodexThreadState) -> [ConversationArchiveRecordInput] {
            var singleThread = thread
            singleThread.turns = [turn]
            var wrapper = CodexTaskState.empty
            wrapper.thread = singleThread
            return ConversationArchiveProjection.records(from: wrapper)
        }
    }

    init(
        store: any ConversationArchiveStore = SQLiteConversationArchiveStore(inMemory: true),
        streamingDebounce: Duration = .seconds(1)
    ) {
        self.store = store
        self.streamingDebounce = streamingDebounce
    }

    func enroll(_ identity: ConversationArchiveTaskIdentity) {
        let taskID = identity.taskID
        enrollmentEpochs[taskID, default: 0] &+= 1
        enrollmentCache[taskID] = true
        probingEnrollment.remove(taskID)
        let store = self.store
        enqueue(for: taskID) {
            try? await store.enrollTask(identity)
        }
    }

    func isKnownEnrolled(_ taskID: UUID) -> Bool {
        enrollmentCache[taskID] == true
    }

    func syncTranscript(
        _ entries: [TranscriptEntry],
        change: TranscriptChange?,
        for taskID: UUID,
        forceCheckPersistedEnrollment: Bool = false
    ) {
        guard !entries.isEmpty else { return }
        if enrollmentCache[taskID] == false { return }
        if enrollmentCache[taskID] == nil {
            guard forceCheckPersistedEnrollment else { return }
            mergePendingTranscript(entries, change: change, for: taskID)
            probePersistedEnrollmentIfNeeded(for: taskID)
            return
        }

        mergePendingTranscript(entries, change: change, for: taskID)
        let isStreaming = Self.changedSliceHasInFlightEntries(entries, change: change)
        if isStreaming, streamingDebounce > .zero {
            scheduleDebounce(for: taskID)
        } else {
            flushPending(for: taskID)
        }
    }

    func syncCodexState(
        _ state: CodexTaskState,
        for taskID: UUID,
        force: Bool = false,
        forceCheckPersistedEnrollment: Bool = false
    ) {
        guard let thread = state.thread, !thread.turns.isEmpty else { return }
        if enrollmentCache[taskID] == false { return }
        if enrollmentCache[taskID] == nil {
            guard forceCheckPersistedEnrollment else { return }
            mergePendingCodex(state, force: force, for: taskID)
            probePersistedEnrollmentIfNeeded(for: taskID)
            return
        }

        mergePendingCodex(state, force: force, for: taskID)
        if !force, state.activeTurnID != nil, streamingDebounce > .zero {
            scheduleDebounce(for: taskID)
        } else {
            flushPending(for: taskID)
        }
    }

    func recordRevision(
        taskID: UUID,
        revision: ConversationArchiveRevision,
        rewoundToKey: String? = nil
    ) {
        if enrollmentCache[taskID] == false { return }
        flushPending(for: taskID)
        let knownEnrolled = enrollmentCache[taskID] == true
        let epoch = enrollmentEpochs[taskID, default: 0]
        let store = self.store
        let tracker = self.codexDiffTracker
        let now = Date()
        enqueue(for: taskID) { [weak self] in
            if !knownEnrolled {
                let enrolled = (try? await store.isTaskEnrolled(taskID)) ?? false
                await MainActor.run {
                    guard let self, self.enrollmentEpochs[taskID, default: 0] == epoch else { return }
                    self.enrollmentCache[taskID] = enrolled
                }
                guard enrolled else { return }
            }
            await tracker.reset(taskID: taskID)
            try? await store.recordRevision(
                taskID: taskID,
                revision: revision,
                timestamp: now,
                rewoundToKey: rewoundToKey
            )
        }
    }

    func deleteTask(_ taskID: UUID) {
        debounceTasks.removeValue(forKey: taskID)?.cancel()
        pendingTranscripts.removeValue(forKey: taskID)
        pendingCodexStates.removeValue(forKey: taskID)
        probingEnrollment.remove(taskID)
        enrollmentEpochs[taskID, default: 0] &+= 1
        enrollmentCache[taskID] = false
        let store = self.store
        let tracker = self.codexDiffTracker
        enqueue(for: taskID) {
            await tracker.reset(taskID: taskID)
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
        flushAllPending()
        store.flush()
    }

    func flushed() async {
        while true {
            flushAllPending()
            let pending = Array(syncTasks.values)
            if pending.isEmpty { break }
            for task in pending { await task.value }
        }
        await store.flushed()
    }

    private func probePersistedEnrollmentIfNeeded(for taskID: UUID) {
        guard probingEnrollment.insert(taskID).inserted else { return }
        let epoch = enrollmentEpochs[taskID, default: 0]
        let store = self.store
        enqueue(for: taskID) { [weak self] in
            let enrolled = (try? await store.isTaskEnrolled(taskID)) ?? false
            await MainActor.run {
                guard let self else { return }
                self.probingEnrollment.remove(taskID)
                guard self.enrollmentEpochs[taskID, default: 0] == epoch else { return }
                self.enrollmentCache[taskID] = enrolled
                if enrolled {
                    self.flushPending(for: taskID)
                } else {
                    self.debounceTasks.removeValue(forKey: taskID)?.cancel()
                    self.pendingTranscripts.removeValue(forKey: taskID)
                    self.pendingCodexStates.removeValue(forKey: taskID)
                }
            }
        }
    }

    private func mergePendingTranscript(_ entries: [TranscriptEntry], change: TranscriptChange?, for taskID: UUID) {
        if let existing = pendingTranscripts[taskID] {
            let combinedChange: TranscriptChange?
            if let oldChange = existing.change, oldChange != .unknown,
               let newChange = change, newChange != .unknown {
                combinedChange = oldChange.then(newChange)
            } else {
                combinedChange = nil
            }
            pendingTranscripts[taskID] = PendingTranscriptSync(entries: entries, change: combinedChange)
        } else {
            pendingTranscripts[taskID] = PendingTranscriptSync(entries: entries, change: change)
        }
    }

    private func mergePendingCodex(_ state: CodexTaskState, force: Bool, for taskID: UUID) {
        let wasForced = pendingCodexStates[taskID]?.force ?? false
        pendingCodexStates[taskID] = PendingCodexSync(state: state, force: wasForced || force)
    }

    private func scheduleDebounce(for taskID: UUID) {
        guard debounceTasks[taskID] == nil else { return }
        let delay = streamingDebounce
        debounceTasks[taskID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flushPending(for: taskID)
        }
    }

    private func flushAllPending() {
        let ids = Set(pendingTranscripts.keys).union(pendingCodexStates.keys)
        for id in ids {
            guard enrollmentCache[id] == true else { continue }
            flushPending(for: id)
        }
    }

    private func flushPending(for taskID: UUID) {
        debounceTasks.removeValue(forKey: taskID)?.cancel()
        if let pending = pendingTranscripts.removeValue(forKey: taskID) {
            dispatchTranscript(pending, for: taskID)
        }
        if let pending = pendingCodexStates.removeValue(forKey: taskID) {
            dispatchCodex(pending, for: taskID)
        }
    }

    private func dispatchTranscript(_ pending: PendingTranscriptSync, for taskID: UUID) {
        let entries = pending.entries
        let change = pending.change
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

    private func dispatchCodex(_ pending: PendingCodexSync, for taskID: UUID) {
        let state = pending.state
        let force = pending.force
        let store = self.store
        let tracker = self.codexDiffTracker
        let now = Date()
        enqueue(for: taskID) {
            guard let batch = await tracker.buildSyncBatch(for: taskID, state: state, force: force) else { return }
            _ = try? await store.syncItems(
                taskID: taskID,
                items: batch.records,
                anchorKey: batch.anchorKey,
                droppedFromHead: 0,
                isFullSnapshot: batch.isFullSnapshot,
                timestamp: now
            )
        }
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

    private static func changedSliceHasInFlightEntries(_ entries: [TranscriptEntry], change: TranscriptChange?) -> Bool {
        let slice: ArraySlice<TranscriptEntry>
        if let change, change != .unknown, change.kept <= entries.count {
            slice = entries[change.kept...]
        } else {
            slice = entries.suffix(4)
        }
        for entry in slice {
            switch entry.content {
            case let .assistant(_, isStreaming) where isStreaming:
                return true
            case let .reasoning(_, isStreaming) where isStreaming:
                return true
            case .activity(_, .running):
                return true
            case let .compaction(compaction) where compaction.phase == .started:
                return true
            default:
                continue
            }
        }
        return false
    }
}
