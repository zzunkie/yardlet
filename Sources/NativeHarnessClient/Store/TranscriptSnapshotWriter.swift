import Foundation

@MainActor
final class TranscriptSnapshotWriter {
    private struct Repository: @unchecked Sendable {
        let base: any TranscriptRepository
    }

    private let repository: Repository
    let conversationArchive: ConversationArchiveCoordinator
    var fileRewind: FileRewindCenter?
    private let queue = DispatchQueue(label: "Yardlet.TranscriptSnapshots", qos: .utility)
    private let delay: Duration
    private let retryDelay: Duration
    private var retries: [UUID: Int] = [:]
    private var waitsToRetry = Set<UUID>()
    private var changes: [UUID: UInt64] = [:]
    private var pending: [UUID: [TranscriptEntry]] = [:]
    private var timers: [UUID: Task<Void, Never>] = [:]
    private let newestRequests = NewestRequests()
    private var heldSources = Set<UUID>()

    private final class NewestRequests: @unchecked Sendable {
        private let lock = NSLock()
        private var count: UInt64 = 0
        private var newest: [UUID: UInt64] = [:]

        func next(for sessionID: UUID) -> UInt64 {
            lock.withLock {
                count += 1
                newest[sessionID] = count
                return count
            }
        }

        func take(_ request: UInt64, for sessionID: UUID) -> Bool {
            lock.withLock {
                guard newest[sessionID] == request else { return false }
                newest[sessionID] = nil
                return true
            }
        }
    }

    init(
        repository: any TranscriptRepository,
        conversationArchiveStore: (any ConversationArchiveStore)? = nil,
        delay: Duration = .seconds(1),
        retryDelay: Duration = .seconds(5)
    ) {
        self.repository = Repository(base: repository)
        self.conversationArchive = ConversationArchiveCoordinator(
            store: conversationArchiveStore ?? SQLiteConversationArchiveStore(inMemory: true)
        )
        self.delay = delay
        self.retryDelay = retryDelay
    }

    func load(for sessionID: UUID) -> [TranscriptEntry] {
        let repository = repository
        return queue.sync { repository.base.load(for: sessionID) }
    }

    typealias Restore<Value> = @Sendable (_ id: UUID, _ saved: [TranscriptEntry])
        -> (value: Value?, repaired: [TranscriptEntry]?)

    func restoreNow<Value: Sendable>(_ id: UUID, _ restore: Restore<Value>) -> Value? {
        let repository = repository
        let (value, repaired, isUnsaved) = queue.sync { () -> (Value?, [TranscriptEntry]?, Bool) in
            let restored = restore(id, repository.base.load(for: id))
            guard let repaired = restored.repaired else { return (restored.value, nil, false) }
            repository.base.save(repaired, for: id)
            return (restored.value, repaired, repository.base.isUnsaved(id))
        }
        if let repaired { wrote(repaired, for: id, at: changes[id], isUnsaved: isUnsaved) }
        return value
    }

    func restore<Value: Sendable>(
        _ sessionIDs: [UUID],
        _ restore: @escaping Restore<Value>
    ) async -> [UUID: Value] {
        let repository = repository, queue = queue, restoring = Restoring<Value>(sessionIDs)
        return await withCheckedContinuation { (done: CheckedContinuation<[UUID: Value], Never>) in
            @Sendable func step() {
                queue.async(qos: .userInitiated, flags: .enforceQoS) { [weak self] in
                    guard let id = restoring.remaining.popFirst() else {
                        done.resume(returning: restoring.values)
                        return
                    }
                    let restored = restore(id, repository.base.load(for: id))
                    if let repaired = restored.repaired {
                        repository.base.save(repaired, for: id)
                        let isUnsaved = repository.base.isUnsaved(id)
                        Task { @MainActor in self?.wrote(repaired, for: id, at: nil, isUnsaved: isUnsaved) }
                    }
                    restoring.values[id] = restored.value
                    step()
                }
            }
            step()
        }
    }

    private final class Restoring<Value>: @unchecked Sendable {
        var remaining: ArraySlice<UUID>
        var values: [UUID: Value] = [:]
        init(_ ids: [UUID]) { remaining = ids[...] }
    }

    func scheduleSave(_ entries: [TranscriptEntry], for sessionID: UUID) {
        pending[sessionID] = entries
        heldSources.remove(sessionID)
        noteChange(of: sessionID)
        if waitsToRetry.remove(sessionID) != nil { timers.removeValue(forKey: sessionID)?.cancel() }
        guard timers[sessionID] == nil else { return }
        startTimer(for: sessionID, after: delay)
    }

    func saveSoon(_ entries: [TranscriptEntry], for sessionID: UUID) {
        cancelPending(for: sessionID)
        write(for: sessionID) { entries }
    }

    func saveSoon(for sessionID: UUID, entries: @escaping @Sendable () -> [TranscriptEntry]) {
        cancelPending(for: sessionID)
        heldSources.insert(sessionID)
        let repository = repository, requests = newestRequests
        let request = requests.next(for: sessionID)
        write(for: sessionID) {
            guard requests.take(request, for: sessionID) else { return nil }
            let entries = entries()
            guard entries.isEmpty else { return entries }
            repository.base.remove(for: sessionID)
            return nil
        }
    }

    func holdsSource(of sessionID: UUID) -> Bool {
        heldSources.contains(sessionID)
    }

    func sourceChanged(for sessionID: UUID) {
        heldSources.remove(sessionID)
    }

    func remove(for sessionID: UUID) {
        cancelPending(for: sessionID)
        let repository = repository
        queue.async { repository.base.remove(for: sessionID) }
    }

    func keepSaved(_ sessionID: UUID) {
        if pending[sessionID] != nil { writePending(for: sessionID) }
        heldSources.remove(sessionID)
    }

    func flush() {
        for id in Array(pending.keys) { writePending(for: id) }
        queue.sync {}
        conversationArchive.flush()
    }

    func flushed() async {
        for id in Array(pending.keys) { writePending(for: id) }
        let queue = queue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
        conversationArchive.writePending()
    }

    private func writePending(for sessionID: UUID) {
        waitsToRetry.remove(sessionID)
        timers.removeValue(forKey: sessionID)?.cancel()
        guard let entries = pending.removeValue(forKey: sessionID) else { return }
        write(for: sessionID) { entries }
    }

    private func write(for sessionID: UUID, _ entries: @escaping @Sendable () -> [TranscriptEntry]?) {
        let repository = repository, change = changes[sessionID]
        queue.async { [weak self] in
            guard let entries = entries() else { return }
            repository.base.save(entries, for: sessionID)
            let isUnsaved = repository.base.isUnsaved(sessionID)
            Task { @MainActor in self?.wrote(entries, for: sessionID, at: change, isUnsaved: isUnsaved) }
        }
    }

    private func wrote(_ entries: [TranscriptEntry], for sessionID: UUID, at change: UInt64?, isUnsaved: Bool) {
        guard isUnsaved else {
            retries[sessionID] = nil
            return
        }
        guard changes[sessionID] == change, pending[sessionID] == nil else { return }
        let failures = retries[sessionID, default: 0]
        retries[sessionID] = min(failures + 1, 5)
        pending[sessionID] = entries
        waitsToRetry.insert(sessionID)
        startTimer(for: sessionID, after: retryDelay * (1 << failures))
    }

    private func startTimer(for sessionID: UUID, after delay: Duration) {
        timers[sessionID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.writePending(for: sessionID)
        }
    }

    private func noteChange(of sessionID: UUID) {
        changes[sessionID, default: 0] += 1
    }

    private func cancelPending(for sessionID: UUID) {
        timers.removeValue(forKey: sessionID)?.cancel()
        pending.removeValue(forKey: sessionID)
        heldSources.remove(sessionID)
        waitsToRetry.remove(sessionID)
        noteChange(of: sessionID)
    }
}
