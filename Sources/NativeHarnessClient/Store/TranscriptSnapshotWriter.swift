import Foundation

@MainActor
final class TranscriptSnapshotWriter {
    private struct Repository: @unchecked Sendable {
        let base: any TranscriptRepository
    }

    private let repository: Repository
    private let queue = DispatchQueue(label: "Yardlet.TranscriptSnapshots", qos: .utility)
    private let delay: Duration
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

    init(repository: any TranscriptRepository, delay: Duration = .seconds(1)) {
        self.repository = Repository(base: repository)
        self.delay = delay
    }

    func load(for sessionID: UUID) -> [TranscriptEntry] {
        let repository = repository
        return queue.sync { repository.base.load(for: sessionID) }
    }

    func restore<Value: Sendable>(
        _ sessionIDs: [UUID],
        _ restore: @escaping @Sendable (_ id: UUID, _ saved: [TranscriptEntry])
            -> (value: Value?, repaired: [TranscriptEntry]?)
    ) async -> [UUID: Value] {
        let repository = repository, queue = queue, restoring = Restoring<Value>(sessionIDs)
        return await withCheckedContinuation { (done: CheckedContinuation<[UUID: Value], Never>) in
            @Sendable func step() {
                queue.async(qos: .userInitiated, flags: .enforceQoS) {
                    guard let id = restoring.remaining.popFirst() else {
                        done.resume(returning: restoring.values)
                        return
                    }
                    let restored = restore(id, repository.base.load(for: id))
                    if let repaired = restored.repaired { repository.base.save(repaired, for: id) }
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
        guard timers[sessionID] == nil else { return }
        let delay = delay
        timers[sessionID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.writePending(for: sessionID)
        }
    }

    func saveSoon(_ entries: [TranscriptEntry], for sessionID: UUID) {
        cancelPending(for: sessionID)
        let repository = repository
        queue.async { repository.base.save(entries, for: sessionID) }
    }

    func saveSoon(for sessionID: UUID, entries: @escaping @Sendable () -> [TranscriptEntry]) {
        cancelPending(for: sessionID)
        heldSources.insert(sessionID)
        let repository = repository, requests = newestRequests
        let request = requests.next(for: sessionID)
        queue.async {
            guard requests.take(request, for: sessionID) else { return }
            let entries = entries()
            if entries.isEmpty {
                repository.base.remove(for: sessionID)
            } else {
                repository.base.save(entries, for: sessionID)
            }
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
        queue.sync { repository.base.remove(for: sessionID) }
    }

    func removeSoon(for sessionID: UUID) {
        cancelPending(for: sessionID)
        let repository = repository
        queue.async { repository.base.remove(for: sessionID) }
    }

    func flush() {
        for id in Array(pending.keys) { writePending(for: id) }
        queue.sync {}
    }

    func flushed() async {
        for id in Array(pending.keys) { writePending(for: id) }
        let queue = queue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
    }

    private func writePending(for sessionID: UUID) {
        timers.removeValue(forKey: sessionID)?.cancel()
        guard let entries = pending.removeValue(forKey: sessionID) else { return }
        let repository = repository
        queue.async { repository.base.save(entries, for: sessionID) }
    }

    private func cancelPending(for sessionID: UUID) {
        timers.removeValue(forKey: sessionID)?.cancel()
        pending.removeValue(forKey: sessionID)
        heldSources.remove(sessionID)
    }
}
