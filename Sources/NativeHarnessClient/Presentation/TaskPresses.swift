import Foundation
import Observation

@MainActor
@Observable
final class TaskPresses {
    struct Pace {
        var beforeSign: Duration = .milliseconds(300)
        var afterEnd: Duration = .milliseconds(500)
        var stopTurnsOff: Duration = .seconds(2)
        var stopPatience: Duration = .seconds(10)
    }

    private(set) var renaming: Set<UUID> = []
    private(set) var signs: Set<UUID> = []
    private var underWay: [UUID: Int] = [:]
    private var stops: [UUID: Int] = [:]
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private let pace: Pace

    init(pace: Pace = Pace()) {
        self.pace = pace
    }

    func holds(_ id: UUID) -> Bool { underWay[id] != nil }

    func isStopping(_ id: UUID) -> Bool { stops[id] != nil }

    func beginRenaming(_ id: UUID) -> Bool { renaming.insert(id).inserted }

    func endRenaming(_ id: UUID) { renaming.remove(id) }

    func begin(_ id: UUID) -> @MainActor () -> Void {
        underWay[id, default: 0] += 1
        Task {
            try? await Task.sleep(for: pace.beforeSign)
            if holds(id) { signs.insert(id) }
        }
        var isOver = false
        return { [weak self] in
            guard let self, !isOver else { return }
            isOver = true
            end(id)
        }
    }

    func begin(_ ids: [UUID]) -> @MainActor (UUID) -> Void {
        let ends = Dictionary(uniqueKeysWithValues: Set(ids).map { ($0, begin($0)) })
        return { ends[$0]?() }
    }

    func during<Value>(_ id: UUID, _ work: () async -> Value) async -> Value {
        let end = begin(id)
        defer { end() }
        return await work()
    }

    private func end(_ id: UUID) {
        let left = (underWay[id] ?? 1) - 1
        underWay[id] = left > 0 ? left : nil
        guard left <= 0, signs.contains(id) else { return }
        Task {
            try? await Task.sleep(for: pace.afterEnd)
            if !holds(id) { signs.remove(id) }
        }
    }

    func beginStop(_ id: UUID) -> Int? {
        guard stops[id] == nil else { return nil }
        asked += 1
        stops[id] = asked
        endStop(id, asked, after: pace.stopPatience)
        return asked
    }

    func endStop(_ id: UUID, _ stop: Int, stillRuns: Bool) {
        if stillRuns { return endStop(id, stop, after: pace.stopTurnsOff) }
        if stops[id] == stop { stops[id] = nil }
    }

    func turnEnded(_ id: UUID) {
        if stops[id] != nil { stops[id] = nil }
    }

    private func endStop(_ id: UUID, _ stop: Int, after patience: Duration) {
        Task {
            try? await Task.sleep(for: patience)
            if stops[id] == stop { stops[id] = nil }
        }
    }
}
