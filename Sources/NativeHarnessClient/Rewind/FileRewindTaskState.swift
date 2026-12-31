import Foundation

struct FileRewindTimelineEntry: Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let notice: FileRewindNotice
    let reapplyRecordID: UUID?
}

struct FileRewindTaskState: Equatable, Sendable {
    var turn: TurnSnapshotRecord?
    var lineCounts: [String: RewindLineCounts] = [:]
    var entries: [FileRewindTimelineEntry] = []

    static let empty = FileRewindTaskState()

    var changes: [TurnFileChange] { turn?.changes ?? [] }
    var canRewind: Bool { !changes.isEmpty }
    var revision: [UUID] { [turn?.id].compactMap { $0 } + entries.map(\.id) }
}

extension FileRewindCenter {
    func state(of taskID: UUID) -> FileRewindTaskState {
        taskStates[taskID] ?? .empty
    }

    func refresh(_ taskID: UUID) async {
        let engine = engine
        let turns = await engine.turns(of: taskID)
        let records = await engine.reapplyRecords(of: taskID)
        let last = turns.last
        let latest = last?.isEligible == true ? last : nil
        let known = taskStates[taskID]
        var counts = known?.turn == latest ? known?.lineCounts ?? [:] : [:]
        if let latest, known?.turn != latest {
            let changes = latest.changes
            counts = await Task.detached(priority: .utility) { engine.lineCounts(of: changes) }.value
        }
        let since = last?.finishedAt ?? .distantPast
        var entries = records.filter { $0.createdAt >= since }.map { record in
            FileRewindTimelineEntry(id: record.id, date: record.createdAt,
                                    notice: FileRewindNotice(kind: .reverted, paths: record.entries.map(\.path)),
                                    reapplyRecordID: record.id)
        }
        entries += (reappliedEntries[taskID] ?? []).filter { $0.date >= since }
        entries.sort { $0.date < $1.date }
        let state = FileRewindTaskState(turn: latest, lineCounts: counts, entries: entries)
        if taskStates[taskID] != state { taskStates[taskID] = state }
    }

    func currentStates(of paths: [String], root: String) async throws -> [String: RewindFileState] {
        try await engine.currentStates(of: paths, root: root)
    }

    func recordHarnessRewind(taskID: UUID, turnIDs: [UUID], root: String,
                             before: [String: RewindFileState]) async throws -> FileRewindOutcome {
        let outcome = try await engine.recordHarnessRewind(taskID: taskID, turnIDs: turnIDs, root: root, before: before)
        record(outcome.notice, for: taskID)
        await refresh(taskID)
        return outcome
    }
}
