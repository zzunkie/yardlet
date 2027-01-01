import Foundation
import Observation

@MainActor
@Observable
final class FileRewindCenter {
    @ObservationIgnored let engine: TurnSnapshotEngine
    nonisolated static let contextSource = "file-rewind"
    @ObservationIgnored private var runningTurns: [UUID: (turnID: UUID, begun: Task<Void, Never>, sawActivity: Bool,
                                                          harnessTurnBefore: String?)] = [:]
    @ObservationIgnored private var pendingNotices: [UUID: [FileRewindNotice]] = [:]
    @ObservationIgnored var reappliedEntries: [UUID: [FileRewindTimelineEntry]] = [:]
    var taskStates: [UUID: FileRewindTaskState] = [:]

    init(engine: TurnSnapshotEngine) {
        self.engine = engine
    }

    convenience init(storageRoot: URL, limits: FileRewindLimits = .standard) {
        let store = RewindSnapshotStore(directory: storageRoot.appending(path: RewindSnapshotStore.folderName,
                                                                         directoryHint: .isDirectory))
        self.init(engine: TurnSnapshotEngine(store: store, limits: limits))
    }

    @discardableResult
    func cleanUp(after delay: Duration = .seconds(60)) -> Task<Void, Never> {
        let engine = engine
        return Task(priority: .background) {
            try? await Task.sleep(for: delay)
            await engine.evictIfIdle()
        }
    }

    static func route(harnessRewindsFiles: Bool) -> FileRewindRoute {
        harnessRewindsFiles ? .harness : .snapshot
    }

    @discardableResult
    func turnStarted(taskID: UUID, workspace: URL, messageID: String? = nil, after harnessTurnBefore: String? = nil,
                     at start: Date = Date()) -> UUID {
        if let running = runningTurns[taskID] { return running.turnID }
        let turnID = UUID()
        let engine = engine
        let begun = Task { await engine.begin(turnID: turnID, taskID: taskID, workspace: workspace, messageID: messageID,
                                              startedAt: start) }
        runningTurns[taskID] = (turnID, begun, false, harnessTurnBefore)
        return turnID
    }

    func wantsFileActivity(of taskID: UUID) -> Bool {
        runningTurns[taskID].map { !$0.sawActivity } ?? false
    }

    func harnessTurnBefore(_ taskID: UUID) -> String? {
        runningTurns[taskID]?.harnessTurnBefore
    }

    func fileActivity(taskID: UUID) {
        guard let turn = runningTurns[taskID], !turn.sawActivity else { return }
        runningTurns[taskID]?.sawActivity = true
        let engine = engine
        Task {
            await turn.begun.value
            await engine.noteFileActivity(turnID: turn.turnID)
        }
    }

    func cancelTurn(taskID: UUID) {
        guard let turn = runningTurns.removeValue(forKey: taskID) else { return }
        let engine = engine
        Task {
            await turn.begun.value
            await engine.cancel(turnID: turn.turnID)
        }
    }

    func isRunningTurn(of taskID: UUID) -> Bool { runningTurns[taskID] != nil }

    @discardableResult
    func turnEnded(taskID: UUID, at end: Date = Date()) -> Task<TurnSnapshotRecord?, Never>? {
        guard let turn = runningTurns.removeValue(forKey: taskID) else { return nil }
        let finished = finish(turn.turnID, after: turn.begun, at: end)
        Task { [weak self] in
            _ = await finished.value
            await self?.refresh(taskID)
        }
        return finished
    }

    @discardableResult
    private func finish(_ turnID: UUID, after begun: Task<Void, Never>, at end: Date) -> Task<TurnSnapshotRecord?, Never> {
        let engine = engine
        return Task {
            await begun.value
            return await engine.finish(turnID: turnID, at: end)
        }
    }

    func deleteTask(_ taskID: UUID) {
        let begun = runningTurns.removeValue(forKey: taskID)?.begun
        pendingNotices.removeValue(forKey: taskID)
        reappliedEntries.removeValue(forKey: taskID)
        taskStates.removeValue(forKey: taskID)
        let engine = engine
        Task {
            await begun?.value
            await engine.deleteTask(taskID)
        }
    }

    func rewindPoints(of taskID: UUID) async -> [TurnSnapshotRecord] {
        await engine.rewindPoints(of: taskID)
    }

    func previewRewind(taskID: UUID, from turnID: UUID) async throws -> TurnRewindPreview {
        try await engine.previewRewind(taskID: taskID, from: turnID)
    }

    func previewReapply(taskID: UUID, recordID: UUID) async throws -> TurnRewindPreview {
        try await engine.previewReapply(taskID: taskID, recordID: recordID)
    }

    func apply(_ preview: TurnRewindPreview, selecting selection: Set<String>) async throws -> FileRewindOutcome {
        let outcome: FileRewindOutcome
        do { outcome = try await engine.apply(preview, selecting: selection) } catch let FileRewindError.writeFailed(path, left) {
            var isReapply = false
            if case .reapply = preview.kind { isReapply = true }
            record(FileRewindNotice(kind: isReapply ? .reapplied : .reverted, paths: left), for: preview.taskID)
            await refresh(preview.taskID)
            throw FileRewindError.writeFailed(path, stillChanged: left)
        }
        record(outcome.notice, for: preview.taskID)
        if case .reapply = preview.kind, !outcome.paths.isEmpty {
            reappliedEntries[preview.taskID, default: []].append(
                FileRewindTimelineEntry(id: UUID(), date: Date(), notice: outcome.notice, reapplyRecordID: nil))
        }
        await refresh(preview.taskID)
        return outcome
    }

    func record(_ notice: FileRewindNotice, for taskID: UUID) {
        guard !notice.paths.isEmpty else { return }
        pendingNotices[taskID, default: []].append(notice)
    }

    func nextTurnContext(for taskID: UUID) -> (envelope: YardletContextEnvelope, count: Int)? {
        let notices = pendingNotices[taskID] ?? []
        guard let note = FileRewindNotice.modelNote(for: notices) else { return nil }
        let section = YardletContextEnvelope.Section(id: "files", title: "Files changed outside your turn", body: note)
        return (YardletContextEnvelope(source: Self.contextSource, sections: [section]), notices.count)
    }

    func noteNextTurnContextDelivered(_ count: Int, for taskID: UUID) {
        guard count > 0, var notices = pendingNotices[taskID] else { return }
        notices.removeFirst(min(count, notices.count))
        pendingNotices[taskID] = notices.isEmpty ? nil : notices
    }

    nonisolated static func harnessUnsupportedFiles(harnessFiles: [String], workspace: URL,
                                                    turns: [TurnSnapshotRecord]) -> [RewindSkippedFile] {
        var result: [RewindSkippedFile] = []
        var seen = Set<String>()
        for turn in turns {
            let root = URL(filePath: turn.workspaceRoot, directoryHint: .isDirectory)
            let covered = Set(harnessFiles.compactMap { relativePath(of: $0, workspace: workspace, root: root) })
            let missed = turn.changes.filter { !covered.contains($0.path) }
                .map { RewindSkippedFile(path: $0.path, reason: .harnessUnsupported) }
            for item in missed + turn.skipped where seen.insert(item.path).inserted { result.append(item) }
        }
        return result
    }

    nonisolated static func relativePath(of path: String, workspace: URL, root: URL) -> String? {
        let rules = PathRules.current
        let full = rules.resolvingLinks(rules.url(for: path, in: workspace)).standardizedFileURL
        let relative = rules.relativePath(of: full, in: rules.resolvingLinks(root).standardizedFileURL)
        return relative?.isEmpty == false ? relative : nil
    }
}
