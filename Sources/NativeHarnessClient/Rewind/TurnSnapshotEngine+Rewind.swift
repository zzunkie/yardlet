import Foundation

extension TurnSnapshotEngine {
    private struct Plan {
        let path: String
        let target: RewindFileState
        let expected: RewindFileState
        var reason: RewindUnselectedReason?
    }

    func previewRewind(taskID: UUID, from turnID: UUID) throws -> TurnRewindPreview {
        let points = rewindPoints(of: taskID)
        guard let start = points.firstIndex(where: { $0.id == turnID }) else { throw FileRewindError.unavailable }
        let turns = Array(points[start...])
        guard let root = turns.first?.workspaceRoot, turns.allSatisfy({ $0.workspaceRoot == root }) else {
            throw FileRewindError.unavailable
        }
        var plans: [String: Plan] = [:]
        var order: [String] = []
        for turn in turns {
            for change in turn.changes {
                if var plan = plans[change.path] {
                    if plan.expected != change.before { plan.reason = .changedAfterward }
                    plans[change.path] = Plan(path: plan.path, target: plan.target, expected: change.after, reason: plan.reason)
                } else {
                    plans[change.path] = Plan(path: change.path, target: change.before, expected: change.after)
                    order.append(change.path)
                }
                if !turn.overlappingTaskIDs.isEmpty, plans[change.path]?.reason == nil {
                    plans[change.path]?.reason = .anotherTaskRanAlongside
                }
            }
        }
        var skipped: [RewindSkippedFile] = []
        var seen = Set<String>()
        for item in turns.flatMap(\.skipped) where seen.insert(item.path).inserted { skipped.append(item) }
        let preview = try makePreview(taskID: taskID, kind: .rewind(turnIDs: turns.map(\.id)), root: root,
                                      plans: order.compactMap { plans[$0] }, skipped: skipped)
        touch(turns)
        return preview
    }

    func previewReapply(taskID: UUID, recordID: UUID) throws -> TurnRewindPreview {
        guard var record = reapplyRecord(recordID, of: taskID) else { throw FileRewindError.unavailable }
        record.lastUsedAt = Date()
        try? store.save(record)
        let plans = record.entries.map { Plan(path: $0.path, target: $0.beforeRewind, expected: $0.afterRewind) }
        return try makePreview(taskID: taskID, kind: .reapply(recordID: recordID), root: record.workspaceRoot,
                               plans: plans, skipped: [])
    }

    private func makePreview(taskID: UUID, kind: TurnRewindKind, root: String, plans: [Plan],
                             skipped: [RewindSkippedFile]) throws -> TurnRewindPreview {
        let rootURL = URL(filePath: root, directoryHint: .isDirectory)
        let fileSystem = RewindFileSystem(root: rootURL)
        var files: [TurnRewindFile] = []
        var skipped = skipped
        let renamed = fileSystem.sameFiles(as: plans.filter { $0.target == .absent }.map(\.path),
                                           among: plans.filter { $0.target != .absent }.map(\.path))
        for plan in plans where renamed[plan.path] == nil {
            if let problem = fileSystem.containmentProblem(of: plan.path) {
                skipped.append(RewindSkippedFile(path: plan.path, reason: problem))
                continue
            }
            if let digest = plan.target.digest, !store.hasWholeBlob(digest) {
                skipped.append(RewindSkippedFile(path: plan.path, reason: .unreadable))
                continue
            }
            let fingerprint = fileSystem.fingerprint(of: plan.path)
            if fingerprint.isSymbolicLink {
                skipped.append(RewindSkippedFile(path: plan.path, reason: .symbolicLink))
                continue
            }
            if fingerprint.exists, !fingerprint.isRegularFile {
                skipped.append(RewindSkippedFile(path: plan.path, reason: .notAFile))
                continue
            }
            guard !fingerprint.isUnreadable else {
                skipped.append(RewindSkippedFile(path: plan.path, reason: .unreadable))
                continue
            }
            if fingerprint.matches(plan.target) { continue }
            let reason = fingerprint.matches(plan.expected) ? plan.reason : .changedAfterward
            let action: RewindFileAction = plan.target == .absent ? .remove : fingerprint.exists ? .restore : .recreate
            files.append(TurnRewindFile(path: plan.path, action: action, target: plan.target, fingerprint: fingerprint,
                                        isSelectedByDefault: reason == nil, unselectedReason: reason))
        }
        let preview = TurnRewindPreview(id: UUID(), taskID: taskID, kind: kind, workspaceRoot: rootURL, files: files,
                                        skipped: skipped, route: .snapshot)
        remember(preview)
        return preview
    }

    func apply(_ preview: TurnRewindPreview, selecting selection: Set<String>) throws -> FileRewindOutcome {
        guard previewIsKnown(preview) else { throw FileRewindError.unknownPreview }
        defer { forget(preview.id) }
        let chosen = preview.files.filter { selection.contains($0.path) }
        guard !chosen.isEmpty, chosen.count == selection.count else { throw FileRewindError.nothingSelected }
        let fileSystem = RewindFileSystem(root: preview.workspaceRoot)
        var changed: [String] = []
        for file in chosen {
            if let problem = fileSystem.containmentProblem(of: file.path) {
                guard problem == .outsideWorkspace else { changed.append(file.path); continue }
                throw FileRewindError.unsafePath(file.path)
            }
            if fileSystem.fingerprint(of: file.path) != file.fingerprint { changed.append(file.path) }
        }
        guard changed.isEmpty else { throw FileRewindError.changedSincePreview(changed) }
        guard Set(chosen.compactMap(\.target.digest)).allSatisfy(store.hasWholeBlob) else { throw FileRewindError.unavailable }
        var saved: [RewindReapplyEntry] = []
        for file in chosen {
            let current: RewindFileState
            switch fileSystem.kind(of: file.path) {
            case let .file(stamp):
                guard let blob = try? store.ingest(fileSystem.url(of: file.path)), blob.digest == file.fingerprint.digest else {
                    throw FileRewindError.changedSincePreview([file.path])
                }
                current = .file(digest: blob.digest, size: blob.size, executable: stamp.executable)
            case .missing where !file.fingerprint.exists:
                current = .absent
            default:
                throw FileRewindError.changedSincePreview([file.path])
            }
            saved.append(RewindReapplyEntry(path: file.path, beforeRewind: current, afterRewind: file.target))
        }
        var written: [RewindReapplyEntry] = []
        for entry in saved.filter({ $0.afterRewind == .absent }) + saved.filter({ $0.afterRewind != .absent }) {
            do {
                try write(entry.afterRewind, to: entry.path, in: fileSystem)
                written.append(entry)
            } catch {
                for done in written.reversed() { try? write(done.beforeRewind, to: done.path, in: fileSystem) }
                throw FileRewindError.writeFailed(entry.path)
            }
        }
        let paths = saved.map(\.path)
        switch preview.kind {
        case let .rewind(turnIDs):
            let record = RewindReapplyRecord(id: UUID(), taskID: preview.taskID, workspaceRoot: preview.workspaceRoot.nativePath,
                                             createdAt: Date(), lastUsedAt: Date(), entries: saved,
                                             turnChanges: takeChanges(of: Set(paths), from: turnIDs, in: preview.taskID))
            try? store.save(record)
            return FileRewindOutcome(reapplyRecordID: record.id, paths: paths,
                                     notice: FileRewindNotice(kind: .reverted, paths: paths))
        case let .reapply(recordID):
            if let record = store.reapplyRecord(recordID, of: preview.taskID) {
                putBack(record.turnChanges.filter { paths.contains($0.change.path) }, in: preview.taskID)
            }
            store.removeReapplyRecord(recordID, of: preview.taskID)
            return FileRewindOutcome(reapplyRecordID: nil, paths: paths,
                                     notice: FileRewindNotice(kind: .reapplied, paths: paths))
        }
    }

    func takeChanges(of paths: Set<String>, from turnIDs: [UUID], in taskID: UUID) -> [RewindTurnChange] {
        var taken: [RewindTurnChange] = []
        for var turn in store.turns(of: taskID) where turnIDs.contains(turn.id) {
            let moved = turn.changes.filter { paths.contains($0.path) }
            guard !moved.isEmpty else { continue }
            taken += moved.map { RewindTurnChange(turnID: turn.id, change: $0) }
            turn.changes.removeAll { paths.contains($0.path) }
            try? store.save(turn)
        }
        return taken
    }

    private func putBack(_ changes: [RewindTurnChange], in taskID: UUID) {
        for var turn in store.turns(of: taskID) {
            let returning = changes.filter { $0.turnID == turn.id }.map(\.change)
            guard !returning.isEmpty else { continue }
            let paths = Set(returning.map(\.path))
            turn.changes = (turn.changes.filter { !paths.contains($0.path) } + returning).sorted { $0.path < $1.path }
            try? store.save(turn)
        }
    }

    private func write(_ state: RewindFileState, to path: String, in fileSystem: RewindFileSystem) throws {
        guard fileSystem.containmentProblem(of: path) == nil else { throw FileRewindError.unsafePath(path) }
        let url = fileSystem.url(of: path)
        let manager = FileManager.default
        switch state {
        case .absent:
            switch fileSystem.kind(of: path) {
            case .missing: break
            case .file: try manager.removeItem(at: url)
            case .symbolicLink, .other, .unreadable: throw FileRewindError.unsafePath(path)
            }
            fileSystem.removeEmptyFolders(above: path)
        case let .file(digest, _, executable):
            let data = try store.checkedBlob(digest)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fileSystem.containmentProblem(of: path) == nil else { throw FileRewindError.unsafePath(path) }
            try data.write(to: url, options: .atomic)
            if !PathRules.current.isWindows {
                let mode = (try? manager.attributesOfItem(atPath: url.nativePath)[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                let wanted = executable ? mode | 0o111 : mode & ~0o111
                if wanted != mode { try? manager.setAttributes([.posixPermissions: wanted], ofItemAtPath: url.nativePath) }
            }
        }
    }
}
