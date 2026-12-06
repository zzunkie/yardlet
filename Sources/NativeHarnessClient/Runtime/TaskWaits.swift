import Foundation

struct TaskWaitTiming {
    var moveSpacing: Duration = .seconds(1)
    var moveFallback: Duration = .seconds(10)
    var toolSpacing: Duration = .milliseconds(250)
    var toolFallback: Duration = .seconds(5)
    var notificationSpacing: Duration = .seconds(1)
    var notificationFallback: Duration = .seconds(10)
}

@MainActor
final class TaskWaits {
    private enum Resumed { case fallback, wake, urgentWake, cancelled }

    private struct Waiter {
        let ids: Set<UUID>
        let urgentOnly: Bool
        let continuation: CheckedContinuation<Resumed, Never>
        var fallback: Task<Void, Never>?
    }

    private var waiters: [UUID: Waiter] = [:]
    private var waitersByTask: [UUID: Set<UUID>] = [:]
    private var lastWake: [UUID: ContinuousClock.Instant] = [:]
    private var lastUrgentWake: [UUID: ContinuousClock.Instant] = [:]

    func isWaiting(on id: UUID) -> Bool {
        waitersByTask[id] != nil
    }

    func wake(_ id: UUID, urgent: Bool = false) {
        let now = ContinuousClock.now
        lastWake[id] = now
        if urgent { lastUrgentWake[id] = now }
        if lastWake.count > 1_024 {
            lastWake = lastWake.filter { $0.value.duration(to: now) < .seconds(60) }
            lastUrgentWake = lastUrgentWake.filter { $0.value.duration(to: now) < .seconds(60) }
        }
        guard let tokens = waitersByTask[id] else { return }
        for token in tokens where urgent || waiters[token]?.urgentOnly == false {
            resume(token, as: urgent ? .urgentWake : .wake)
        }
    }

    func wait(for ids: some Sequence<UUID>, since lastLook: ContinuousClock.Instant, spacing: Duration,
              fallback: Duration) async {
        let ids = Set(ids)
        func woken(_ wakes: [UUID: ContinuousClock.Instant]) -> Bool {
            ids.contains { wakes[$0].map { $0 > lastLook } == true }
        }
        if !woken(lastWake) {
            guard await suspend(on: ids, for: fallback, urgentOnly: false) == .wake else { return }
        }
        let spaced = ContinuousClock.now.duration(to: lastLook.advanced(by: spacing))
        guard spaced > .zero, !woken(lastUrgentWake) else { return }
        _ = await suspend(on: ids, for: spaced, urgentOnly: true)
    }

    private func suspend(on ids: Set<UUID>, for duration: Duration, urgentOnly: Bool) async -> Resumed {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Resumed, Never>) in
                guard !Task.isCancelled, !ids.isEmpty else { return continuation.resume(returning: .cancelled) }
                var waiter = Waiter(ids: ids, urgentOnly: urgentOnly, continuation: continuation)
                waiter.fallback = Task { [weak self] in
                    try? await Task.sleep(for: duration)
                    self?.resume(token, as: .fallback)
                }
                waiters[token] = waiter
                for id in ids { waitersByTask[id, default: []].insert(token) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resume(token, as: .cancelled) }
        }
    }

    private func resume(_ token: UUID, as resumed: Resumed) {
        guard let waiter = waiters.removeValue(forKey: token) else { return }
        for id in waiter.ids {
            waitersByTask[id]?.remove(token)
            if waitersByTask[id]?.isEmpty == true { waitersByTask.removeValue(forKey: id) }
        }
        waiter.fallback?.cancel()
        waiter.continuation.resume(returning: resumed)
    }
}
