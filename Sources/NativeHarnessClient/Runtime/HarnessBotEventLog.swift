import Foundation

actor HarnessBotEventLog {
    private var events: [HarnessEventEnvelope] = []
    private var waiters: [UUID: (index: Int, continuation: CheckedContinuation<HarnessEventEnvelope?, Never>)] = [:]
    private var finished = false
    private var reader: Task<Void, Never>?

    var count: Int { events.count }

    func follow(_ stream: AsyncStream<HarnessEventEnvelope>) {
        reader = Task { [weak self] in
            for await event in stream { await self?.append(event) }
            await self?.finish()
        }
    }

    func settledCount() async -> Int {
        var seen = -1
        for _ in 0..<40 where seen != events.count {
            seen = events.count
            try? await Task.sleep(for: .milliseconds(25))
        }
        return events.count
    }

    func close() {
        reader?.cancel()
        finish()
    }

    func events(from index: Int) -> [HarnessEventEnvelope] {
        index < events.count ? Array(events[index...]) : []
    }

    func event(at index: Int) async -> HarnessEventEnvelope? {
        if index < events.count { return events[index] }
        if finished { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if index < events.count {
                    continuation.resume(returning: events[index])
                } else if finished || Task.isCancelled {
                    continuation.resume(returning: nil)
                } else {
                    waiters[id] = (index, continuation)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(returning: nil)
    }

    private func append(_ event: HarnessEventEnvelope) {
        events.append(event)
        for (id, waiter) in waiters where waiter.index < events.count {
            waiters.removeValue(forKey: id)
            waiter.continuation.resume(returning: events[waiter.index])
        }
    }

    private func finish() {
        finished = true
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.continuation.resume(returning: nil) }
    }
}
