import Foundation

struct RewindLineCounts: Equatable, Sendable {
    let additions: Int
    let deletions: Int
}

extension TurnSnapshotEngine {
    func currentStates(of paths: [String], root: String, skippingUnreadable: Bool = false) throws -> [String: RewindFileState] {
        let fileSystem = RewindFileSystem(root: URL(filePath: root, directoryHint: .isDirectory))
        var states: [String: RewindFileState] = [:]
        for path in paths where fileSystem.containmentProblem(of: path) == nil {
            switch fileSystem.kind(of: path) {
            case let .file(stamp):
                let blob: (digest: String, size: Int64)
                do { blob = try store.ingest(fileSystem.url(of: path)) } catch {
                    guard skippingUnreadable else { throw error }
                    continue
                }
                states[path] = .file(digest: blob.digest, size: blob.size, executable: stamp.executable)
            case .missing:
                states[path] = .absent
            case .unreadable:
                guard skippingUnreadable else { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: path]) }
            case .symbolicLink, .other:
                continue
            }
        }
        return states
    }

    func recordHarnessRewind(taskID: UUID, turnIDs: [UUID], root: String,
                             before: [String: RewindFileState]) throws -> FileRewindOutcome {
        let after = try currentStates(of: Array(before.keys), root: root, skippingUnreadable: true)
        let entries = before.keys.sorted().compactMap { path -> RewindReapplyEntry? in
            guard let was = before[path], let now = after[path], was != now else { return nil }
            return RewindReapplyEntry(path: path, beforeRewind: was, afterRewind: now)
        }
        let paths = entries.map(\.path)
        guard !entries.isEmpty else {
            return FileRewindOutcome(reapplyRecordID: nil, paths: [], notice: FileRewindNotice(kind: .reverted, paths: []))
        }
        let record = RewindReapplyRecord(id: UUID(), taskID: taskID, workspaceRoot: root, createdAt: Date(),
                                         lastUsedAt: Date(), entries: entries,
                                         turnChanges: changes(of: Set(paths), from: turnIDs, in: taskID,
                                                              RewindFileSystem(root: URL(filePath: root, directoryHint: .isDirectory))))
        try store.save(record)
        removeChanges(record.turnChanges, in: taskID)
        return FileRewindOutcome(reapplyRecordID: record.id, paths: paths, notice: FileRewindNotice(kind: .reverted, paths: paths))
    }

    nonisolated func lineCounts(of changes: [TurnFileChange], lineLimit: Int = 5_000) -> [String: RewindLineCounts] {
        var counts: [String: RewindLineCounts] = [:]
        for change in changes {
            guard let before = lines(of: change.before, limit: lineLimit),
                  let after = lines(of: change.after, limit: lineLimit) else { continue }
            var additions = 0
            var deletions = 0
            for step in after.difference(from: before) {
                switch step {
                case .insert: additions += 1
                case .remove: deletions += 1
                }
            }
            counts[change.path] = RewindLineCounts(additions: additions, deletions: deletions)
        }
        return counts
    }

    private nonisolated func lines(of state: RewindFileState, limit: Int) -> [Substring]? {
        guard case let .file(digest, size, _) = state else { return [] }
        guard size <= 1 << 20, let data = try? store.blobData(digest),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let trimmed = lines.last == "" ? lines.dropLast() : lines[...]
        return trimmed.count <= limit ? Array(trimmed) : nil
    }
}
