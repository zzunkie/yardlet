import Foundation

actor TurnSnapshotEngine {
    struct Baseline: Sendable {
        let root: URL
        let files: [String: RewindCapturedFile]
    }

    private struct RunningTurn {
        let taskID: UUID
        let workspace: URL
        let startedAt: Date
        var messageID: String?
        var root: URL?
        var overlaps: Set<UUID> = []
        var baseline: Baseline?
        var failure: TurnSnapshotIneligibility?
        var capture: Task<Void, Never>?
    }

    private struct FinishedTurn {
        let turnID: UUID
        let taskID: UUID
        let root: String
        let startedAt: Date
        let finishedAt: Date
    }

    nonisolated let store: RewindSnapshotStore
    nonisolated let limits: FileRewindLimits
    nonisolated let willWrite: @Sendable (String) -> Void
    private let git: RewindGitListing
    private var running: [UUID: RunningTurn] = [:]
    private var finished: [FinishedTurn] = []
    private var previews: [UUID: TurnRewindPreview] = [:]
    private var busy = 0
    private var evictedAt = Date.distantPast
    private var deletedTasks = Set<UUID>()
    private var cleansUp = false

    init(store: RewindSnapshotStore, limits: FileRewindLimits = .standard, git: RewindGitListing? = nil,
         willWrite: @escaping @Sendable (String) -> Void = { _ in }) {
        self.store = store
        self.willWrite = willWrite
        self.limits = limits
        self.git = git ?? RewindGitListing(timeout: limits.gitTimeout)
    }

    func begin(turnID: UUID, taskID: UUID, workspace: URL, messageID: String?, startedAt: Date) {
        var turn = RunningTurn(taskID: taskID, workspace: workspace.standardizedFileURL, startedAt: startedAt, messageID: messageID)
        for (id, other) in running where other.taskID != taskID && Self.sameFolder(other.workspace, turn.workspace) {
            turn.overlaps.insert(other.taskID)
            running[id]?.overlaps.insert(taskID)
        }
        busy += 1
        let (git, store, limits) = (git, store, limits)
        turn.capture = Task.detached(priority: .utility) { [self] in
            let result = await Self.captureBaseline(of: workspace, startedAt: startedAt, git: git, store: store,
                                                    limits: limits) { root in await self.rootResolved(turnID, root) }
            await baselineCaptured(turnID, result)
        }
        running[turnID] = turn
    }

    func noteFileActivity(turnID: UUID) {
        guard var turn = running[turnID], turn.baseline == nil, turn.failure == nil else { return }
        turn.failure = .unfinished
        turn.capture?.cancel()
        running[turnID] = turn
    }

    func cancel(turnID: UUID) {
        running.removeValue(forKey: turnID)?.capture?.cancel()
    }

    func isCaptureReady(turnID: UUID) -> Bool {
        running[turnID].map { $0.baseline != nil && $0.failure == nil } ?? false
    }

    private func rootResolved(_ turnID: UUID, _ root: URL) {
        guard var turn = running[turnID] else { return }
        turn.root = root
        for (id, other) in running where id != turnID && other.taskID != turn.taskID
            && other.root.map({ Self.sameRoot($0.nativePath, root.nativePath) }) == true {
            turn.overlaps.insert(other.taskID)
            running[id]?.overlaps.insert(turn.taskID)
        }
        for other in finished where other.taskID != turn.taskID && Self.sameRoot(other.root, root.nativePath)
            && other.finishedAt >= turn.startedAt {
            turn.overlaps.insert(other.taskID)
            markOverlap(of: other, with: turn.taskID)
        }
        running[turnID] = turn
    }

    private func baselineCaptured(_ turnID: UUID, _ result: Result<Baseline, TurnSnapshotIneligibility>) {
        busy -= 1
        defer { cleanUpIfIdle() }
        guard var turn = running[turnID] else { return }
        switch result {
        case let .success(baseline) where turn.failure == nil: turn.baseline = baseline
        case .success: break
        case let .failure(reason): turn.failure = turn.failure ?? reason
        }
        running[turnID] = turn
    }

    @discardableResult
    func finish(turnID: UUID, at end: Date = Date()) async -> TurnSnapshotRecord? {
        guard let capture = running[turnID]?.capture else { return nil }
        await capture.value
        guard var turn = running.removeValue(forKey: turnID) else { return nil }
        let root = turn.root ?? turn.workspace
        for other in finished where other.taskID != turn.taskID && Self.sameRoot(other.root, root.nativePath)
            && other.finishedAt >= turn.startedAt {
            turn.overlaps.insert(other.taskID)
            markOverlap(of: other, with: turn.taskID)
        }
        var record = TurnSnapshotRecord(
            id: turnID, taskID: turn.taskID, messageID: turn.messageID, workspaceRoot: root.nativePath,
            startedAt: turn.startedAt, finishedAt: end, lastUsedAt: end, ineligibility: turn.failure,
            overlappingTaskIDs: turn.overlaps.sorted { $0.uuidString < $1.uuidString }, changes: [], skipped: [])
        if let baseline = turn.baseline, turn.failure == nil {
            busy += 1
            let (git, store, limits) = (git, store, limits)
            let after = await Task.detached(priority: .utility) {
                await Self.captureAfter(baseline, git: git, store: store, limits: limits)
            }.value
            busy -= 1
            switch after {
            case let .success(files):
                let fileSystem = RewindFileSystem(root: baseline.root), start = turn.startedAt
                (record.changes, record.skipped) = RewindWorkspaceScan.changes(from: baseline.files, to: files, startedAt: start) {
                    fileSystem.wasMade($0, after: start)
                }
            case let .failure(reason): record.ineligibility = reason
            }
        }
        finished.append(FinishedTurn(turnID: turnID, taskID: turn.taskID, root: root.nativePath,
                                     startedAt: turn.startedAt, finishedAt: end))
        finished.removeAll { $0.finishedAt < end.addingTimeInterval(-limits.retention) }
        defer { cleanUpIfIdle() }
        guard !deletedTasks.contains(turn.taskID) else { return nil }
        try? store.save(record)
        evictIfIdle()
        return record
    }

    private func markOverlap(of other: FinishedTurn, with taskID: UUID) {
        guard var record = store.turns(of: other.taskID).first(where: { $0.id == other.turnID }),
              !record.overlappingTaskIDs.contains(taskID) else { return }
        record.overlappingTaskIDs.append(taskID)
        try? store.save(record)
    }

    func deleteTask(_ taskID: UUID) {
        for turn in running.values where turn.taskID == taskID { turn.capture?.cancel() }
        running = running.filter { $0.value.taskID != taskID }
        previews = previews.filter { $0.value.taskID != taskID }
        finished.removeAll { $0.taskID == taskID }
        deletedTasks.insert(taskID)
        store.deleteTask(taskID)
        cleansUp = true
        cleanUpIfIdle()
    }

    private func cleanUpIfIdle() {
        guard cleansUp, busy == 0 else { return }
        cleansUp = false
        store.removeCaches(keeping: Set(running.values.compactMap { $0.root?.nativePath }))
        evictedAt = Date()
        store.evict(limits: limits, now: evictedAt, keeping: held())
    }

    func turns(of taskID: UUID) -> [TurnSnapshotRecord] {
        store.turns(of: taskID)
    }

    func rewindPoints(of taskID: UUID) -> [TurnSnapshotRecord] {
        var points: [TurnSnapshotRecord] = []
        for record in store.turns(of: taskID).reversed() {
            guard record.isEligible else { break }
            points.insert(record, at: 0)
        }
        return points
    }

    func evictIfIdle(now: Date = Date()) {
        guard busy == 0, now.timeIntervalSince(evictedAt) >= limits.evictionInterval else { return }
        evictedAt = now
        store.evict(limits: limits, now: now, keeping: held())
    }

    private func held() -> Set<String> {
        let baselines = running.values.compactMap(\.baseline).flatMap { $0.files.values.compactMap { $0.state?.digest } }
        let previewed = previews.values.flatMap { $0.files.compactMap(\.target.digest) }
        return Set(baselines + previewed)
    }

    private static func sameFolder(_ one: URL, _ other: URL) -> Bool {
        let rules = PathRules.current
        return rules.isInside(one, folder: other) || rules.isInside(other, folder: one)
    }

    private static func sameRoot(_ one: String, _ other: String) -> Bool {
        PathRules.current.key(one) == PathRules.current.key(other)
    }

    func remember(_ preview: TurnRewindPreview) {
        previews[preview.id] = preview
    }

    func previewIsKnown(_ preview: TurnRewindPreview) -> Bool {
        previews[preview.id] == preview
    }

    func forget(_ previewID: UUID) {
        previews.removeValue(forKey: previewID)
    }

    func touch(_ records: [TurnSnapshotRecord], at now: Date = Date()) {
        for var record in records {
            record.lastUsedAt = now
            try? store.save(record)
        }
    }

    func reapplyRecord(_ id: UUID, of taskID: UUID) -> RewindReapplyRecord? {
        store.reapplyRecord(id, of: taskID)
    }

    func reapplyRecords(of taskID: UUID) -> [RewindReapplyRecord] {
        store.reapplyRecords(of: taskID)
    }
}

extension TurnSnapshotEngine {
    static func captureBaseline(of workspace: URL, startedAt: Date, git: RewindGitListing, store: RewindSnapshotStore,
                                limits: FileRewindLimits, rootResolved: @Sendable (URL) async -> Void = { _ in }) async
        -> Result<Baseline, TurnSnapshotIneligibility> {
        let deadline = ContinuousClock.now + limits.captureBudget
        let root: URL
        let listed: [String: Bool]
        guard DiskLook.isQuick(workspace) else { return .failure(.failed) }
        do {
            root = try await git.repositoryRoot(of: workspace)
            guard DiskLook.isQuick(root) else { return .failure(.failed) }
            await rootResolved(root)
            listed = try await git.files(in: root)
        } catch RewindGitListing.Failure.timedOut {
            return .failure(.timedOut)
        } catch {
            return .failure(Task.isCancelled ? .unfinished : .notGitRepository)
        }
        let scanStart = Date()
        var cache = store.cache(for: root.nativePath)
            ?? RewindWorkspaceCache(root: root.nativePath, savedAt: .distantPast, lastUsedAt: scanStart, entries: [:])
        let scan = RewindWorkspaceScan(fileSystem: RewindFileSystem(root: root), store: store, limits: limits)
        let result: Result<Baseline, TurnSnapshotIneligibility>
        do {
            let files = try scan.capture(listed, cache: &cache, notChangedAfter: startedAt, deadline: deadline)
            result = .success(Baseline(root: root, files: files))
        } catch {
            result = .failure(ineligibility(for: error))
        }
        cache.savedAt = scanStart
        cache.lastUsedAt = scanStart
        try? store.save(cache)
        return result
    }

    static func captureAfter(_ baseline: Baseline, git: RewindGitListing, store: RewindSnapshotStore,
                             limits: FileRewindLimits) async -> Result<[String: RewindCapturedFile], TurnSnapshotIneligibility> {
        let deadline = ContinuousClock.now + limits.captureBudget
        let listed: [String: Bool]
        do { listed = try await git.files(in: baseline.root) } catch { return .failure(.failed) }
        let scanStart = Date()
        var cache = store.cache(for: baseline.root.nativePath)
            ?? RewindWorkspaceCache(root: baseline.root.nativePath, savedAt: .distantPast, lastUsedAt: scanStart, entries: [:])
        let scan = RewindWorkspaceScan(fileSystem: RewindFileSystem(root: baseline.root), store: store, limits: limits)
        do {
            let files = try scan.capture(listed, also: baseline.files.keys, cache: &cache, notChangedAfter: nil,
                                         deadline: deadline)
            cache.savedAt = scanStart
            cache.lastUsedAt = scanStart
            try? store.save(cache)
            return .success(files)
        } catch {
            return .failure(ineligibility(for: error))
        }
    }

    private static func ineligibility(for error: Error) -> TurnSnapshotIneligibility {
        switch error {
        case RewindWorkspaceScan.Failure.changedDuringCapture: .changedDuringCapture
        case RewindWorkspaceScan.Failure.tooLarge: .tooLarge
        case RewindWorkspaceScan.Failure.timedOut: .timedOut
        case is CancellationError: .unfinished
        default: .failed
        }
    }
}
