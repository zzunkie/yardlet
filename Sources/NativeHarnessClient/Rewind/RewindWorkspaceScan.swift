import Foundation

enum RewindCapturedFile: Equatable, Sendable {
    case absent
    case file(RewindFileState, RewindFileStamp)
    case excluded(RewindSkipReason, RewindFileStamp?)

    var state: RewindFileState? {
        switch self {
        case .absent: .absent
        case let .file(state, _): state
        case .excluded: nil
        }
    }

    private var stamp: RewindFileStamp? {
        switch self {
        case .absent: nil
        case let .file(_, stamp): stamp
        case let .excluded(_, stamp): stamp
        }
    }

    func isSameReading(as other: RewindCapturedFile) -> Bool {
        guard let stamp, let otherStamp = other.stamp else { return false }
        return stamp == otherStamp
    }
}

struct RewindWorkspaceScan: Sendable {
    enum Failure: Error, Equatable {
        case changedDuringCapture
        case tooLarge
        case timedOut
    }

    let fileSystem: RewindFileSystem
    let store: RewindSnapshotStore
    let limits: FileRewindLimits

    func capture(_ listed: [String: Bool], also extra: some Sequence<String> = [String](),
                 cache: inout RewindWorkspaceCache, notChangedAfter start: Date?,
                 deadline: ContinuousClock.Instant) throws -> [String: RewindCapturedFile] {
        var paths = listed
        let earlier = Set(extra)
        for (path, renamed) in fileSystem.sameFiles(as: earlier, among: earlier.isEmpty ? [] : listed.keys.filter { !earlier.contains($0) }) {
            paths[path] = paths[path] ?? paths[renamed]
            paths[renamed] = nil
        }
        for path in earlier where paths[path] == nil { paths[path] = true }
        guard paths.count <= limits.fileCountLimit else { throw Failure.tooLarge }
        var captured: [String: RewindCapturedFile] = [:]
        var total: Int64 = 0
        var folders: [String: RewindSkipReason?] = [:]
        for (path, tracked) in paths {
            if ContinuousClock.now > deadline { throw Failure.timedOut }
            try Task.checkCancellation()
            let file = try capture(path, tracked: tracked, cache: &cache, folders: &folders, notChangedAfter: start)
            if case let .file(_, stamp) = file {
                total += stamp.size
                guard total <= limits.workspaceByteLimit else { throw Failure.tooLarge }
            }
            captured[path] = file
        }
        cache.entries = cache.entries.filter { captured[$0.key] != nil }
        return captured
    }

    private func capture(_ path: String, tracked: Bool, cache: inout RewindWorkspaceCache,
                         folders: inout [String: RewindSkipReason?], notChangedAfter start: Date?) throws -> RewindCapturedFile {
        if let problem = fileSystem.folderProblem(of: path, known: &folders) { return .excluded(problem, nil) }
        switch fileSystem.kind(of: path) {
        case .missing:
            if let start, !tracked || fileSystem.nearestFolderChanged(above: path, after: start) {
                throw Failure.changedDuringCapture
            }
            return .absent
        case .symbolicLink: return .excluded(.symbolicLink, nil)
        case .other: return .excluded(.notAFile, nil)
        case let .unreadable(stamp): return .excluded(.unreadable, stamp)
        case let .file(stamp):
            if let start, stamp.modified > start.timeIntervalSince1970 { throw Failure.changedDuringCapture }
            let limit = tracked ? limits.fileByteLimit : limits.newFileByteLimit
            guard stamp.size <= limit else { return .excluded(tracked ? .tooLargeFile : .tooLargeNewFile, stamp) }
            if let entry = cache.entries[path], entry.stamp == stamp,
               stamp.modified < cache.savedAt.timeIntervalSince1970 - limits.trustedStampAge {
                return .file(.file(digest: entry.digest, size: stamp.size, executable: stamp.executable), stamp)
            }
            guard let blob = try? store.ingest(fileSystem.url(of: path)) else { return .excluded(.unreadable, stamp) }
            guard case let .file(after) = fileSystem.kind(of: path), after == stamp, blob.size == stamp.size else {
                if start != nil { throw Failure.changedDuringCapture }
                return .excluded(.unreadable, stamp)
            }
            cache.entries[path] = .init(stamp: stamp, digest: blob.digest)
            return .file(.file(digest: blob.digest, size: stamp.size, executable: stamp.executable), stamp)
        }
    }

    static func changes(from baseline: [String: RewindCapturedFile], to after: [String: RewindCapturedFile],
                        startedAt: Date, rules: PathRules = .current,
                        wasMadeInTurn: (String) -> Bool = { _ in false }) -> (changes: [TurnFileChange], skipped: [RewindSkippedFile]) {
        var changes: [TurnFileChange] = []
        var skipped: [RewindSkippedFile] = []
        let gone = rules.isWindows ? Set(baseline.filter { after[$0.key] ?? .absent == .absent }.compactMap(\.value.state?.digest)) : []
        for path in Set(baseline.keys).union(after.keys).sorted() {
            let after = after[path] ?? .absent
            let before: RewindCapturedFile
            if let known = baseline[path] {
                before = known
            } else if case let .file(state, stamp) = after, stamp.modified < startedAt.timeIntervalSince1970, !wasMadeInTurn(path) {
                if let digest = state.digest, gone.contains(digest) { skipped.append(RewindSkippedFile(path: path, reason: .unreadable)) }
                continue
            } else {
                before = .absent
            }
            guard before != after else { continue }
            if let from = before.state, let to = after.state {
                if from != to { changes.append(TurnFileChange(path: path, before: from, after: to)) }
                continue
            }
            if rules.isWindows, before.isSameReading(as: after) { continue }
            switch (before, after) {
            case let (.excluded(reason, _), _), let (_, .excluded(reason, _)):
                skipped.append(RewindSkippedFile(path: path, reason: reason))
            default: continue
            }
        }
        return (changes, skipped)
    }
}
