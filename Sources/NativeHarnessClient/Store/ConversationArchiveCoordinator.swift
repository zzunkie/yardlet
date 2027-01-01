import Foundation

struct ConversationArchiveSegment: Equatable, Sendable {
    let afterKey: String?
    let startedAt: Date

    func holds(_ date: Date) -> Bool { date >= startedAt.addingTimeInterval(-1) }
}

@MainActor
final class ConversationArchiveCoordinator {
    nonisolated static let blockingLimit: TimeInterval = 1
    nonisolated static let shutdownLimit: Duration = .seconds(2)

    let store: any ConversationArchiveStore
    private let streamingDebounce: Duration
    private let workingDebounce: Duration
    private let blockingLimit: TimeInterval
    private var enrollmentCache: [UUID: Bool] = [:]
    private var enrollmentEpochs: [UUID: UInt64] = [:]
    private var probingEnrollment: [UUID: Task<Void, Never>] = [:]
    private var pendingTranscripts: [UUID: PendingTranscriptSync] = [:]
    private var pendingCodexStates: [UUID: PendingCodexSync] = [:]
    private var debounceTasks: [UUID: Task<Void, Never>] = [:]
    private var syncTasks: [UUID: Task<Void, Never>] = [:]
    private var syncTokens: [UUID: UInt64] = [:]
    private let codexDiffTracker = CodexTurnSyncTracker()
    private let progress = WriteProgress()
    private var gaveUpClosing = false
    private var segments: [UUID: ConversationArchiveSegment] = [:]

    private struct PendingTranscriptSync {
        var entries: [TranscriptEntry]
        var change: TranscriptChange?
    }

    private struct PendingCodexSync {
        var state: CodexTaskState
        var force: Bool
    }

    private final class WriteProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var identities: [UUID: ConversationArchiveTaskIdentity] = [:]
        private var enrolled = Set<UUID>()
        private var missed = Set<UUID>()
        private var undeleted = Set<UUID>()

        func enroll(_ identity: ConversationArchiveTaskIdentity) {
            lock.withLock {
                identities[identity.taskID] = identity.following(identities[identity.taskID])
                enrolled.remove(identity.taskID)
                undeleted.remove(identity.taskID)
            }
        }

        func waitingIdentity(of taskID: UUID) -> ConversationArchiveTaskIdentity? {
            lock.withLock { enrolled.contains(taskID) ? nil : identities[taskID] }
        }

        func didEnroll(_ identity: ConversationArchiveTaskIdentity) {
            lock.withLock { if identities[identity.taskID] == identity { enrolled.insert(identity.taskID) } }
        }

        func enrollAgain(_ taskID: UUID) -> Bool {
            lock.withLock { identities[taskID] != nil && enrolled.remove(taskID) != nil }
        }

        func hasMissed(_ taskID: UUID) -> Bool { lock.withLock { missed.contains(taskID) } }
        func didMiss(_ taskID: UUID) { lock.withLock { _ = missed.insert(taskID) } }
        func didWrite(_ taskID: UUID) { lock.withLock { _ = missed.remove(taskID) } }

        func forget(_ taskID: UUID) {
            lock.withLock {
                identities.removeValue(forKey: taskID)
                enrolled.remove(taskID)
                missed.remove(taskID)
            }
        }

        var waitingDeletions: Set<UUID> { lock.withLock { undeleted } }
        func didDelete(_ taskID: UUID) { lock.withLock { _ = undeleted.remove(taskID) } }
        func didNotDelete(_ taskID: UUID) {
            lock.withLock { if identities[taskID] == nil { undeleted.insert(taskID) } }
        }
    }

    private enum WriteOutcome {
        case nothing, written, unknownTask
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
        streamingDebounce: Duration = .seconds(1),
        workingDebounce: Duration = .seconds(10),
        blockingLimit: TimeInterval = ConversationArchiveCoordinator.blockingLimit
    ) {
        self.store = store
        self.streamingDebounce = streamingDebounce
        self.workingDebounce = workingDebounce
        self.blockingLimit = blockingLimit
    }

    func enroll(_ identity: ConversationArchiveTaskIdentity) {
        let taskID = identity.taskID
        enrollmentEpochs[taskID, default: 0] &+= 1
        enrollmentCache[taskID] = true
        probingEnrollment.removeValue(forKey: taskID)
        progress.enroll(identity)
        store.withdrawDeletion(of: taskID)
        enqueueWrite(for: taskID) { _ in .nothing }
    }

    func isKnownEnrolled(_ taskID: UUID) -> Bool {
        enrollmentCache[taskID] == true && progress.waitingIdentity(of: taskID) == nil
    }

    func isEnrolled(_ taskID: UUID) async throws -> Bool {
        await flushed()
        if let cached = enrollmentCache[taskID] {
            return cached
        }
        let enrolled = try await store.isTaskEnrolled(taskID)
        if enrollmentCache[taskID] == nil {
            enrollmentCache[taskID] = enrolled
        }
        return enrollmentCache[taskID] ?? enrolled
    }

    func syncTranscript(
        _ entries: [TranscriptEntry],
        change: TranscriptChange?,
        for taskID: UUID,
        isWorking: Bool = false,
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
        if streamingDebounce > .zero, isWorking || Self.changedSliceHasInFlightEntries(entries, change: change) {
            scheduleDebounce(for: taskID, after: isWorking ? workingDebounce : streamingDebounce)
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
            scheduleDebounce(for: taskID, after: workingDebounce)
        } else {
            flushPending(for: taskID)
        }
    }

    func startSegment(_ segment: ConversationArchiveSegment?, for taskID: UUID) {
        guard segments[taskID] != segment else { return }
        segments[taskID] = segment
        Task { await codexDiffTracker.reset(taskID: taskID) }
    }

    func turnEnded(_ taskID: UUID) {
        if enrollmentCache[taskID] == true { flushPending(for: taskID) }
    }

    func release(_ taskID: UUID) {
        guard enrollmentCache[taskID] == true else { return }
        flushPending(for: taskID)
        let store = self.store
        let tracker = self.codexDiffTracker
        enqueue(for: taskID) {
            await tracker.reset(taskID: taskID)
            await store.release(taskID)
        }
    }

    func recordRevision(
        taskID: UUID,
        revision: ConversationArchiveRevision,
        rewoundToKey: String? = nil
    ) {
        if enrollmentCache[taskID] == false { return }
        flushPending(for: taskID)
        let store = self.store
        let tracker = self.codexDiffTracker
        let now = Date()
        let floorKey = segments[taskID]?.afterKey
        enqueueWrite(for: taskID) { _ in
            await tracker.reset(taskID: taskID)
            try await store.recordRevision(
                taskID: taskID,
                revision: revision,
                timestamp: now,
                rewoundToKey: rewoundToKey,
                notBefore: floorKey
            )
            return .nothing
        }
    }

    func deleteTask(_ taskID: UUID) {
        debounceTasks.removeValue(forKey: taskID)?.cancel()
        pendingTranscripts.removeValue(forKey: taskID)
        pendingCodexStates.removeValue(forKey: taskID)
        probingEnrollment.removeValue(forKey: taskID)
        enrollmentEpochs[taskID, default: 0] &+= 1
        enrollmentCache[taskID] = false
        let store = self.store
        let tracker = self.codexDiffTracker
        let progress = self.progress
        progress.forget(taskID)
        store.noteDeletion(of: taskID)
        enqueue(for: taskID) {
            await tracker.reset(taskID: taskID)
            do { try await store.deleteTask(taskID) } catch { progress.didNotDelete(taskID) }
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

    func loadItems(for taskID: UUID, range: Range<Int>) async throws -> [ConversationArchiveItem] {
        await flushed()
        return try await store.loadItems(for: taskID, range: range)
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
        writePending()
        let writes = Array(syncTasks.values)
        guard !writes.isEmpty, !gaveUpClosing else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            for write in writes { await write.value }
            done.signal()
        }
        _ = done.wait(timeout: .now() + blockingLimit)
    }

    func flushed() async {
        while true {
            flushAllPending()
            let pending = syncTasks, tokens = syncTokens, probes = Array(probingEnrollment.values)
            if pending.isEmpty, probes.isEmpty { break }
            for (taskID, task) in pending {
                await task.value
                finishSync(for: taskID, token: tokens[taskID])
            }
            for probe in probes { await probe.value }
        }
        await store.flushed()
    }

    func close(within limit: Duration) async {
        writePending()
        let writes = Array(syncTasks.values)
        let store = self.store
        let (waiting, end) = AsyncStream<Bool>.makeStream()
        Task.detached(priority: .userInitiated) {
            for write in writes { await write.value }
            await store.close()
            end.yield(true)
            end.finish()
        }
        let timer = Task.detached {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        gaveUpClosing = true
        for await isClosed in waiting { gaveUpClosing = !isClosed }
        timer.cancel()
    }

    func writePending() {
        for id in Set(pendingTranscripts.keys).union(pendingCodexStates.keys) where enrollmentCache[id] != false {
            flushPending(for: id)
        }
    }

    private func probePersistedEnrollmentIfNeeded(for taskID: UUID) {
        guard probingEnrollment[taskID] == nil else { return }
        let epoch = enrollmentEpochs[taskID, default: 0]
        let store = self.store
        probingEnrollment[taskID] = Task(priority: .utility) { [weak self] in
            let answer = try? await store.isTaskEnrolled(taskID)
            guard let self, self.enrollmentEpochs[taskID, default: 0] == epoch else { return }
            self.probingEnrollment.removeValue(forKey: taskID)
            guard let enrolled = answer else { return }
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

    private func scheduleDebounce(for taskID: UUID, after delay: Duration) {
        guard debounceTasks[taskID] == nil else { return }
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
        let droppedFromHead = change?.dropped ?? 0
        var alreadyKept = 0
        if let change, change != .unknown, change.kept > 0, change.kept <= entries.count { alreadyKept = change.kept }

        let store = self.store
        let now = Date()
        if let segment = segments[taskID] {
            enqueueWrite(for: taskID) { _ in
                let records = ConversationArchiveProjection.records(from: entries.filter { segment.holds($0.createdAt) })
                guard !records.isEmpty else { return .nothing }
                let result = try await store.syncItems(taskID: taskID, items: records, anchorKey: segment.afterKey,
                                                       droppedFromHead: 0, isFullSnapshot: segment.afterKey == nil,
                                                       timestamp: now)
                return result.isEmpty && !records.isEmpty ? .unknownTask : .written
            }
            return
        }
        enqueueWrite(for: taskID) { [alreadyKept] isWhole in
            let kept = isWhole ? 0 : alreadyKept
            let records = ConversationArchiveProjection.records(from: Array(entries[kept...]))
            let result = try await store.syncItems(
                taskID: taskID,
                items: records,
                anchorKey: kept > 0 ? entries[kept - 1].id.uuidString : nil,
                droppedFromHead: droppedFromHead,
                isFullSnapshot: kept == 0,
                timestamp: now
            )
            return result.isEmpty && !records.isEmpty ? .unknownTask : .written
        }
    }

    private func dispatchCodex(_ pending: PendingCodexSync, for taskID: UUID) {
        let state = pending.state
        let force = pending.force
        let store = self.store
        let tracker = self.codexDiffTracker
        let now = Date()
        if let segment = segments[taskID] {
            var trimmed = state
            trimmed.thread?.turns.removeAll { !segment.holds($0.startedAt ?? .distantPast) }
            let inSegment = trimmed
            enqueueWrite(for: taskID) { _ in
                let records = ConversationArchiveProjection.records(from: inSegment)
                guard !records.isEmpty else { return .nothing }
                let result = try await store.syncItems(taskID: taskID, items: records, anchorKey: segment.afterKey,
                                                       droppedFromHead: 0, isFullSnapshot: segment.afterKey == nil,
                                                       timestamp: now)
                return result.isEmpty && !records.isEmpty ? .unknownTask : .written
            }
            return
        }
        enqueueWrite(for: taskID) { isWhole in
            guard let batch = await tracker.buildSyncBatch(for: taskID, state: state, force: force || isWhole) else {
                return .nothing
            }
            let result = try await store.syncItems(
                taskID: taskID,
                items: batch.records,
                anchorKey: batch.anchorKey,
                droppedFromHead: 0,
                isFullSnapshot: batch.isFullSnapshot,
                timestamp: now
            )
            return result.isEmpty && !batch.records.isEmpty ? .unknownTask : .written
        }
    }

    private func enqueueWrite(for taskID: UUID, _ write: @escaping @Sendable (_ isWhole: Bool) async throws -> WriteOutcome) {
        let store = self.store
        let tracker = self.codexDiffTracker
        let progress = self.progress
        enqueue(for: taskID) {
            do {
                if let identity = progress.waitingIdentity(of: taskID) {
                    try await store.enrollTask(identity)
                    progress.didEnroll(identity)
                }
                var outcome = try await write(progress.hasMissed(taskID))
                if case .unknownTask = outcome, progress.enrollAgain(taskID), let identity = progress.waitingIdentity(of: taskID) {
                    try await store.enrollTask(identity)
                    progress.didEnroll(identity)
                    outcome = try await write(true)
                }
                if case .written = outcome { progress.didWrite(taskID) }
            } catch {
                progress.didMiss(taskID)
                await tracker.reset(taskID: taskID)
                return
            }
            for deleted in progress.waitingDeletions {
                do { try await store.deleteTask(deleted) } catch { return }
                progress.didDelete(deleted)
            }
        }
    }

    private func enqueue(for taskID: UUID, _ work: @escaping @Sendable () async -> Void) {
        let previous = syncTasks[taskID]
        let token = syncTokens[taskID, default: 0] &+ 1
        syncTokens[taskID] = token
        let task = Task.detached(priority: .utility) {
            if let previous { await previous.value }
            await work()
        }
        syncTasks[taskID] = task
        Task { [weak self] in
            await task.value
            self?.finishSync(for: taskID, token: token)
        }
    }

    private func finishSync(for taskID: UUID, token: UInt64?) {
        guard syncTokens[taskID] == token else { return }
        syncTasks.removeValue(forKey: taskID)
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
