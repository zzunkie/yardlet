import Foundation
import YardletRemote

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
                switch problem {
                case .outsideWorkspace: throw FileRewindError.unsafePath(file.path)
                case .unreadable: throw FileRewindError.writeFailed(file.path)
                default: changed.append(file.path)
                }
                continue
            }
            let current = fileSystem.fingerprint(of: file.path)
            guard !current.isUnreadable else { throw FileRewindError.writeFailed(file.path) }
            if current != file.fingerprint { changed.append(file.path) }
        }
        guard changed.isEmpty else { throw FileRewindError.changedSincePreview(changed) }
        guard Set(chosen.compactMap(\.target.digest)).allSatisfy(store.hasWholeBlob) else { throw FileRewindError.unavailable }
        for file in chosen where file.fingerprint.exists {
            do { try fileSystem.checkMayChange(file.path) } catch { throw FileRewindError.writeFailed(file.path) }
        }
        var saved: [RewindReapplyEntry] = []
        for file in chosen {
            let current: RewindFileState
            switch fileSystem.kind(of: file.path) {
            case let .file(stamp):
                guard let blob = try? store.ingestWhole(fileSystem.url(of: file.path)), blob.digest == file.fingerprint.digest else {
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
        switch preview.kind {
        case let .rewind(turnIDs): return try rewind(saved, turnIDs, of: preview, in: fileSystem)
        case let .reapply(recordID): return try reapply(saved, recordID, of: preview, in: fileSystem)
        }
    }

    private func rewind(_ entries: [RewindReapplyEntry], _ turnIDs: [UUID], of preview: TurnRewindPreview,
                        in fileSystem: RewindFileSystem) throws -> FileRewindOutcome {
        let paths = entries.map(\.path)
        func record(_ entries: [RewindReapplyEntry], _ changes: [RewindTurnChange], _ id: UUID) -> RewindReapplyRecord {
            RewindReapplyRecord(id: id, taskID: preview.taskID, workspaceRoot: preview.workspaceRoot.nativePath,
                                createdAt: Date(), lastUsedAt: Date(), entries: entries, turnChanges: changes)
        }
        let kept = record(entries, changes(of: Set(paths), from: turnIDs, in: preview.taskID, fileSystem), UUID())
        do { try store.save(kept) } catch { throw FileRewindError.recordNotSaved }
        do {
            try write(entries, in: fileSystem)
        } catch let FileRewindError.writeFailed(path, left) {
            if left.isEmpty {
                store.removeReapplyRecord(kept.id, of: preview.taskID)
            } else {
                let rest = record(kept.entries.filter { left.contains($0.path) },
                                  kept.turnChanges.filter { left.contains($0.change.path) }, kept.id)
                try? store.save(rest)
                removeChanges(rest.turnChanges, in: preview.taskID)
            }
            throw FileRewindError.writeFailed(path, stillChanged: left)
        }
        removeChanges(kept.turnChanges, in: preview.taskID)
        return FileRewindOutcome(reapplyRecordID: kept.id, paths: paths, notice: FileRewindNotice(kind: .reverted, paths: paths))
    }

    private func reapply(_ entries: [RewindReapplyEntry], _ recordID: UUID, of preview: TurnRewindPreview,
                         in fileSystem: RewindFileSystem) throws -> FileRewindOutcome {
        let paths = entries.map(\.path)
        guard let record = store.reapplyRecord(recordID, of: preview.taskID) else { throw FileRewindError.unavailable }
        do {
            try write(entries, in: fileSystem)
        } catch let FileRewindError.writeFailed(path, left) {
            putBack(record.turnChanges.filter { left.contains($0.change.path) }, in: preview.taskID)
            throw FileRewindError.writeFailed(path, stillChanged: left)
        }
        let listed = Set(record.entries.map(\.path))
        let returning = record.turnChanges.filter { paths.contains($0.change.path) || !listed.contains($0.change.path) }
        if putBack(returning, in: preview.taskID) { store.removeReapplyRecord(recordID, of: preview.taskID) }
        return FileRewindOutcome(reapplyRecordID: nil, paths: paths, notice: FileRewindNotice(kind: .reapplied, paths: paths))
    }

    private func write(_ entries: [RewindReapplyEntry], in fileSystem: RewindFileSystem) throws {
        var written: [RewindReapplyEntry] = []
        for entry in entries.filter({ $0.afterRewind == .absent }) + entries.filter({ $0.afterRewind != .absent }) {
            do {
                willWrite(entry.path)
                try write(entry.afterRewind, to: entry.path, in: fileSystem)
                written.append(entry)
            } catch {
                var isGone = false
                if entry.beforeRewind != .absent, case .missing = fileSystem.kind(of: entry.path) { isGone = true }
                let left = ((isGone ? [entry] : []) + written.reversed()).filter { done in
                    (try? KeptFile.patiently { try write(done.beforeRewind, to: done.path, in: fileSystem) }) == nil
                }
                throw FileRewindError.writeFailed(entry.path, stillChanged: left.map(\.path).sorted())
            }
        }
    }

    func changes(of paths: Set<String>, from turnIDs: [UUID], in taskID: UUID, _ fileSystem: RewindFileSystem) -> [RewindTurnChange] {
        let turns = store.turns(of: taskID).filter { turnIDs.contains($0.id) }
        let others = Set(turns.flatMap(\.changes).map(\.path)).subtracting(paths)
        let renamed = fileSystem.sameFiles(as: others, among: paths)
        return turns.flatMap { turn in
            turn.changes.filter { paths.contains($0.path) || renamed[$0.path] != nil }
                .map { RewindTurnChange(turnID: turn.id, change: $0) }
        }
    }

    func removeChanges(_ taken: [RewindTurnChange], in taskID: UUID) {
        let paths = Dictionary(grouping: taken, by: \.turnID).mapValues { Set($0.map(\.change.path)) }
        for var turn in store.turns(of: taskID) {
            guard let gone = paths[turn.id] else { continue }
            turn.changes.removeAll { gone.contains($0.path) }
            try? store.save(turn)
        }
    }

    @discardableResult
    private func putBack(_ changes: [RewindTurnChange], in taskID: UUID) -> Bool {
        var isSaved = true
        for var turn in store.turns(of: taskID) {
            let returning = changes.filter { $0.turnID == turn.id }.map(\.change)
            guard !returning.isEmpty else { continue }
            let paths = Set(returning.map(\.path))
            turn.changes = (turn.changes.filter { !paths.contains($0.path) } + returning).sorted { $0.path < $1.path }
            do { try store.save(turn) } catch { isSaved = false }
        }
        return isSaved
    }

    private func write(_ state: RewindFileState, to path: String, in fileSystem: RewindFileSystem) throws {
        guard fileSystem.containmentProblem(of: path) == nil else { throw FileRewindError.unsafePath(path) }
        let url = fileSystem.url(of: path)
        let manager = FileManager.default
        switch state {
        case .absent:
            switch fileSystem.kind(of: path) {
            case .missing: break
            case .file: try KeptFile.remove(url)
            case .symbolicLink, .other, .unreadable: throw FileRewindError.unsafePath(path)
            }
            guard case .missing = fileSystem.kind(of: path) else { throw FileRewindError.unsafePath(path) }
            fileSystem.removeEmptyFolders(above: path)
        case let .file(digest, _, executable):
            let data = try store.checkedBlob(digest)
            var isNewFolder = false
            if case .missing = RewindFileSystem.kind(at: url.deletingLastPathComponent()) { isNewFolder = true }
            var isWritten = false
            defer { if isNewFolder, !isWritten { fileSystem.removeEmptyFolders(above: path) } }
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fileSystem.containmentProblem(of: path) == nil else { throw FileRewindError.unsafePath(path) }
            try fileSystem.replace(path, with: data)
            isWritten = true
            if !PathRules.current.isWindows {
                let mode = (try? manager.attributesOfItem(atPath: url.nativePath)[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                let wanted = executable ? mode | 0o111 : mode & ~0o111
                if wanted != mode { try? manager.setAttributes([.posixPermissions: wanted], ofItemAtPath: url.nativePath) }
            }
        }
    }
}
