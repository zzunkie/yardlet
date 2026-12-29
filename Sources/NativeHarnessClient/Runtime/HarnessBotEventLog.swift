import Foundation

actor HarnessBotEventLog {
    private var events: [HarnessEventEnvelope] = []
    private var base = 0
    private var waiters: [UUID: (index: Int, continuation: CheckedContinuation<HarnessEventEnvelope?, Never>)] = [:]
    private var finished = false
    private var reader: Task<Void, Never>?

    var count: Int { base + events.count }
    var isFinished: Bool { finished }

    func follow(_ stream: AsyncStream<HarnessEventEnvelope>) {
        reader = Task { [weak self] in
            for await event in stream { await self?.append(event) }
            await self?.finish()
        }
    }

    func settledCount() async -> Int {
        var seen = -1
        for _ in 0..<40 where seen != count {
            seen = count
            try? await Task.sleep(for: .milliseconds(25))
        }
        return count
    }

    func close() {
        reader?.cancel()
        finish()
    }

    func trim(before index: Int) {
        let drop = min(max(0, index - base), events.count)
        guard drop > 0 else { return }
        events.removeFirst(drop)
        base += drop
    }

    func events(from index: Int) -> [HarnessEventEnvelope] {
        let start = max(index, base) - base
        return start < events.count ? Array(events[start...]) : []
    }

    func event(at index: Int) async -> HarnessEventEnvelope? {
        if let event = stored(at: index) { return event }
        if finished || index < base { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let event = stored(at: index) {
                    continuation.resume(returning: event)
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

    private func stored(at index: Int) -> HarnessEventEnvelope? {
        index >= base && index < count ? events[index - base] : nil
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(returning: nil)
    }

    private func append(_ event: HarnessEventEnvelope) {
        events.append(event)
        for (id, waiter) in waiters {
            guard let event = stored(at: waiter.index) else { continue }
            waiters.removeValue(forKey: id)
            waiter.continuation.resume(returning: event)
        }
    }

    private func finish() {
        finished = true
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.continuation.resume(returning: nil) }
    }
}
