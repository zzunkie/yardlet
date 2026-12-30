import Foundation

@MainActor
final class KeptRows {
    nonisolated static let time: Duration = {
        guard QABackground.isOn, let text = ProcessInfo.processInfo.environment["YARDLET_KEPT_ROWS_QA_SECONDS"],
              let seconds = Double(text), seconds > 0 else { return .seconds(600) }
        return .seconds(seconds)
    }()

    private let wait: @Sendable () async -> Void
    private var leaving: Task<Void, Never>?

    init(wait: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: KeptRows.time) }) {
        self.wait = wait
    }

    func leave(_ letGo: @escaping @MainActor () -> Void) {
        leaving?.cancel()
        leaving = Task { [wait] in
            await wait()
            if !Task.isCancelled { letGo() }
        }
    }

    func comeBack() {
        leaving?.cancel()
        leaving = nil
    }
}

struct KeptProjections<Projection> {
    let limit: Int
    private var kept: [(id: UUID, projection: Projection, usedAt: ContinuousClock.Instant)] = []

    init(limit: Int) {
        self.limit = limit
    }

    var ids: [UUID] { kept.map(\.id) }

    mutating func take(_ id: UUID, at now: ContinuousClock.Instant, or make: () -> Projection) -> Projection {
        if let last = kept.last, last.id == id {
            kept[kept.count - 1].usedAt = now
            return last.projection
        }
        let projection = kept.firstIndex { $0.id == id }.map { kept.remove(at: $0).projection } ?? make()
        kept.append((id, projection, now))
        if kept.count > limit { kept.removeFirst() }
        return projection
    }

    mutating func note(_ id: UUID, at now: ContinuousClock.Instant) {
        if let index = kept.firstIndex(where: { $0.id == id }) { kept[index].usedAt = now }
    }

    mutating func letGo(unusedFor time: Duration, at now: ContinuousClock.Instant, except isShown: (UUID) -> Bool) {
        kept.removeAll { now - $0.usedAt >= time && !isShown($0.id) }
    }
}
